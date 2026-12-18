// Alloy 6 model of LASP's automaton engine cursor: attempts, the rewind after
// a failed attempt (mismatch, rejected dead-end terminal, end of input), the
// rejected terminal that keeps an attempt alive (prefix-continue), span
// captures as a first element, and block-stack tracking across rewinds.
//
// The engine rules modeled here are described in docs/architecture-engine.md
// ("Engine": attempts and rewind, rejected terminals, block marks and
// lookback). The model abstracts optional edges (a mismatch is any failed
// step), partial candidates (they consume no input, so they never move the
// cursor) and confidence scoring (a terminal is accepted when `termFree`
// holds, or `termStartOnly` with the origin at a line start). A span capture
// is modeled only as the first element of an attempt (`Pos.spanEnd`), and
// spans hold no block delimiters.
//
// Config knobs: the four `use*` toggles describe engine designs (the fixed
// engine has all of them on except `useHighWaterBlock`); `useCommittedSkip`,
// `flushAtFirstTerminal`, `resumeAtOrigin` and `resumeInsideSpan` exist only
// as Mutant knobs (each breaks one rule of the fixed engine).
//
// Source-line rule: every assert and run has a `// Source:` comment citing a
// docs section or testing property, never a Zig line number.

module lasp/engine_cursor

open util/ordering[Pos] as posOrd
open util/ordering[State] as stateOrd

// --- Domain signatures (static per trace) ---

abstract sig Sym {}
one sig A, B, C, X, Open, Close extends Sym {}

abstract sig Bool {}
one sig True, False extends Bool {}

sig Frame {
  openPos: one Pos,
  parent: lone Frame
}

sig Pos {
  sym: one Sym,
  atLineStart: one Bool,
  // Ground-truth block stack BEFORE and AFTER this token (left-to-right).
  trueFrameBefore: lone Frame,
  trueFrameAfter: lone Frame,
  // Last token a span capture consumes when it is the first element of an
  // attempt starting here (empty: the first element is this one token).
  spanEnd: lone Pos,
  // Static expectation: the longest accepted end from this origin and the
  // resume target (after the longest accepted end, else after the first element).
  staticBestEnd: lone Pos,
  staticResume: lone Pos
}

// Small deterministic prefix-trie automaton (Root = stateOrd/first).
sig State {
  edge: Sym -> lone State,
  termFree: one Bool,      // terminal pattern without position="start"
  termStartOnly: one Bool  // terminal pattern with position="start"
}

one sig Config {
  usePrefixContinue: one Bool, // True = keep matching if outgoing transitions exist
  useRewind: one Bool,         // True = rewind after the first element or the winner on mismatch
  useEofRewind: one Bool,      // True = also rewind from an open attempt at end of input
  useHighWaterBlock: one Bool, // True = high-water-mark stack; False = origin-synced stack
  useCommittedSkip: one Bool,  // Mutant knob: resume after the first element even when a winner was flushed
  flushAtFirstTerminal: one Bool, // Mutant knob: flush as soon as an accepted terminal is seen
  resumeAtOrigin: one Bool,    // Mutant knob: a failed attempt without winner resumes at its own origin
  resumeInsideSpan: one Bool   // Mutant knob: a failed attempt without winner resumes at next[origin], inside its span
}

// --- Static well-formedness facts ---

fact FrameWellFormed {
  no f: Frame | f in f.^parent
  all f: Frame | f.openPos.sym = Open
  // At most one Frame per Open position (every Open pushes once left-to-right)
  all p: Pos | p.sym = Open implies (one f: Frame | f.openPos = p)
  all f1, f2: Frame | f1.openPos = f2.openPos implies f1 = f2
}

fact GroundTruthBlockStack {
  no posOrd/first.trueFrameBefore
  all p: Pos - posOrd/last |
    posOrd/next[p].trueFrameBefore = p.trueFrameAfter
  all p: Pos | {
    p.sym = Open implies (
      one f: Frame |
        f.openPos = p and
        f.parent = p.trueFrameBefore and
        p.trueFrameAfter = f
    ) else p.sym = Close implies (
      some p.trueFrameBefore implies p.trueFrameAfter = p.trueFrameBefore.parent
      else no p.trueFrameAfter
    ) else (
      p.trueFrameAfter = p.trueFrameBefore
    )
  }
}

fact TrieWellFormed {
  let root = stateOrd/first | {
    root.termFree = False
    root.termStartOnly = False
    all s: State - root | one p: State, k: Sym |
      p->k->s in edge and stateOrd/lt[p, s]
    all s: State, k: Sym, t: State |
      s->k->t in edge implies stateOrd/lt[s, t]
    all s: State - root |
      (some s.edge) or s.termFree = True or s.termStartOnly = True
  }
}

// A span covers at least one further token and holds no block delimiter
// (the engine does not block-track the tokens a span consumes).
// A span exists only where a first element can start (a root edge for the token).
fact SpanWellFormed {
  all p0: Pos | some p0.spanEnd implies (posOrd/lt[p0, p0.spanEnd] and some stateOrd/first.edge[p0.sym])
  all p0, q: Pos | (some p0.spanEnd and posOrd/gt[q, p0] and posOrd/lte[q, p0.spanEnd]) implies q.sym not in Open + Close
}

// Last token of the first element of an attempt starting at `p0`.
fun firstConsumedEnd[p0: Pos]: one Pos {
  (some p0.spanEnd) implies p0.spanEnd else p0
}

// True when `q` is one of the tokens a span starting at `p0` consumed after `p0`.
pred insideSpan[p0: Pos, q: Pos] {
  some p0.spanEnd and posOrd/gt[q, p0] and posOrd/lte[q, p0.spanEnd]
}

pred acceptsAt[s: State, orig: Pos] {
  s.termFree = True or (s.termStartOnly = True and orig.atLineStart = True)
}

pred isTerminal[s: State] {
  s.termFree = True or s.termStartOnly = True
}

// The trie reaches `s` from an attempt starting at `p0`, the last consumed
// token being `pEnd` (at most three elements; the first may be a span).
pred trieMatch[p0: Pos, s: State, pEnd: Pos] {
  let root = stateOrd/first, e0 = firstConsumedEnd[p0] |
  (some root.edge[p0.sym] and s = root.edge[p0.sym] and pEnd = e0)
  or
  (some p1: posOrd/next[e0], s1: root.edge[p0.sym] |
    s1 != none and s = s1.edge[p1.sym] and pEnd = p1)
  or
  (some p1: posOrd/next[e0], p2: posOrd/next[p1], s1: root.edge[p0.sym], s2: s1.edge[p1.sym] |
    s1 != none and s2 != none and s = s2.edge[p2.sym] and pEnd = p2)
}

pred validMatchStartsAt[p0: Pos] {
  some s: State, pEnd: Pos |
    trieMatch[p0, s, pEnd] and acceptsAt[s, p0]
}

// --- Static expectation (the replay reads it) ---
// Source: docs/architecture-engine.md "Engine" (attempts and rewind: the
// origin chain by the resume rule, each origin keeping its longest accepted end).

pred acceptedEnd[p0: Pos, pEnd: Pos] {
  some s: State | trieMatch[p0, s, pEnd] and acceptsAt[s, p0]
}

pred longestAcceptedEnd[p0: Pos, pEnd: Pos] {
  acceptedEnd[p0, pEnd]
  no p2: Pos | acceptedEnd[p0, p2] and posOrd/gt[p2, pEnd]
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: resume
// after the winner's end, else after the first element's last consumed token;
// the winner is the longest accepted end in this confidence-free model).
pred resume[p0: Pos, p1: Pos] {
  (some pEnd: Pos | longestAcceptedEnd[p0, pEnd] and p1 = posOrd/next[pEnd])
  or
  ((no pEnd: Pos | acceptedEnd[p0, pEnd]) and p1 = posOrd/next[firstConsumedEnd[p0]])
}

fact StaticExpectationDef {
  all p0: Pos | p0.staticBestEnd = { pEnd: Pos | longestAcceptedEnd[p0, pEnd] }
  all p0: Pos | p0.staticResume = { p1: Pos | resume[p0, p1] }
}

pred expectedStart[p0: Pos] {
  p0 in posOrd/first.*staticResume
  some p0.staticBestEnd
}

pred expectedPair[p0: Pos, pEnd: Pos] {
  expectedStart[p0]
  pEnd = p0.staticBestEnd
}

// --- Mutable Engine Cursor State (Alloy 6 temporal) ---

one sig Engine {
  var cursor: lone Pos,          // current token index; empty = EOF
  var curState: one State,       // current trie state
  var origin: lone Pos,          // match start token index when curState != root
  var bestEnd: lone Pos,         // committed end token of best buffered candidate in region
  var blockFrame: lone Frame,    // engine's current block stack top frame
  var maxBlockPos: lone Pos,     // highest token index seen by block_stack (for HWM mode)
  var emittedStarts: set Pos,
  var emittedEnd: Pos -> lone Pos,
  var emittedBlock: Pos -> lone Pos,
  var pastOrigins: set Pos       // origins of earlier steps (history only, read by laws)
}

pred init {
  Engine.cursor = posOrd/first
  Engine.curState = stateOrd/first
  no Engine.origin
  no Engine.bestEnd
  no Engine.blockFrame
  no Engine.maxBlockPos
  no Engine.emittedStarts
  no Engine.emittedEnd
  no Engine.emittedBlock
  no Engine.pastOrigins
}

// History: the origin of every attempt is remembered, including a one-token
// attempt that ends at its own first step (it never holds `origin`).
fact PastOriginsHistory {
  always Engine.pastOrigins' = Engine.pastOrigins + Engine.origin +
    { p: Engine.cursor | Engine.curState = stateOrd/first and some stateOrd/first.edge[p.sym] }
}

// Where a failed attempt that began at `o` resumes when no winner was flushed.
fun noWinnerResume[o: Pos]: lone Pos {
  Config.resumeAtOrigin = True implies o
  else (Config.resumeInsideSpan = True implies posOrd/next[o] else posOrd/next[firstConsumedEnd[o]])
}

// Where a failed attempt that began at `o` resumes under rewind.
fun rewindResume[o: Pos]: lone Pos {
  (some Engine.bestEnd and Config.useCommittedSkip = False) implies posOrd/next[Engine.bestEnd] else noWinnerResume[o]
}

// Because cursor never jumps forward over an unvisited token, advancing HWM to `p`
// matches `p.trueFrameAfter`. (Note: in the engine, block tracking runs BEFORE
// the automaton step on token p, so at terminal buffering, blockFrame is already p.trueFrameAfter!)
pred advanceHwm[p: Pos] {
  (no Engine.maxBlockPos or posOrd/gt[p, Engine.maxBlockPos]) implies (
    Engine.maxBlockPos' = p and Engine.blockFrame' = p.trueFrameAfter
  ) else (
    Engine.maxBlockPos' = Engine.maxBlockPos and Engine.blockFrame' = Engine.blockFrame
  )
}

pred recordFlush[orig: Pos, bEnd: Pos, blk: lone Frame] {
  Engine.emittedStarts' = Engine.emittedStarts + orig
  Engine.emittedEnd' = Engine.emittedEnd + (orig -> bEnd)
  // Origin-synced mode records the frame after the buffering token (ground truth).
  // HWM mode records the engine's tracked frame (mutant can diverge across rewinds).
  Engine.emittedBlock' = Engine.emittedBlock + (orig -> (Config.useHighWaterBlock = True implies blk.openPos else bEnd.trueFrameAfter.openPos))
}

pred keepEmitted {
  Engine.emittedStarts' = Engine.emittedStarts
  Engine.emittedEnd' = Engine.emittedEnd
  Engine.emittedBlock' = Engine.emittedBlock
}

pred stepToken {
  some p: Engine.cursor |
  let root = stateOrd/first,
      nextState = Engine.curState.edge[p.sym],
      // A first element consumes its span; any other element one token.
      e = (Engine.curState = root implies firstConsumedEnd[p] else p) | {
    // Case 1: Transition succeeds
    some nextState implies {
      let curOrigin = (Engine.curState = root implies p else Engine.origin),
          acc = acceptsAt[nextState, curOrigin],
          term = isTerminal[nextState],
          abortOnReject = (term and not acc and (Config.usePrefixContinue = False or no nextState.edge)),
          prematureFlush = (acc and term and Config.flushAtFirstTerminal = True) | {
        (abortOnReject or prematureFlush) implies {
          (prematureFlush implies
            recordFlush[curOrigin, e, Engine.blockFrame]
          else
            (some Engine.bestEnd implies
              recordFlush[Engine.origin, Engine.bestEnd, Engine.blockFrame]
            else keepEmitted))
          Engine.curState' = root
          no Engine.origin'
          no Engine.bestEnd'
          let resume = (prematureFlush implies posOrd/next[e]
            else (Config.useRewind = True implies rewindResume[curOrigin] else posOrd/next[e])) | {
            Engine.cursor' = resume
            Config.useHighWaterBlock = True implies advanceHwm[p]
            else (
              Engine.maxBlockPos' = Engine.maxBlockPos and
              (some resume implies Engine.blockFrame' = resume.trueFrameBefore else no Engine.blockFrame')
            )
          }
        } else {
          keepEmitted
          Engine.curState' = nextState
          Engine.origin' = curOrigin
          Engine.bestEnd' = (acc implies e else Engine.bestEnd)
          Engine.cursor' = posOrd/next[e]
          Config.useHighWaterBlock = True implies advanceHwm[p]
          else (
            Engine.maxBlockPos' = Engine.maxBlockPos and
            Engine.blockFrame' = e.trueFrameAfter
          )
        }
      }
    } else {
      // Case 2: Mismatch (no outgoing transition for p.sym)
      Engine.curState = root implies {
        keepEmitted
        Engine.curState' = root
        no Engine.origin'
        no Engine.bestEnd'
        Engine.cursor' = posOrd/next[p]
        Config.useHighWaterBlock = True implies advanceHwm[p]
        else (
          Engine.maxBlockPos' = Engine.maxBlockPos and
          (some posOrd/next[p] implies Engine.blockFrame' = posOrd/next[p].trueFrameBefore else no Engine.blockFrame')
        )
      } else {
        (some Engine.bestEnd implies
          recordFlush[Engine.origin, Engine.bestEnd, Engine.blockFrame]
        else keepEmitted)
        let resume = (Config.useRewind = True implies rewindResume[Engine.origin] else p) | {
          Engine.curState' = root
          no Engine.origin'
          no Engine.bestEnd'
          Engine.cursor' = resume
          Config.useHighWaterBlock = True implies advanceHwm[p]
          else (
            Engine.maxBlockPos' = Engine.maxBlockPos and
            (some resume implies Engine.blockFrame' = resume.trueFrameBefore else no Engine.blockFrame')
          )
        }
      }
    }
  }
}

// End-of-stream handling when cursor reaches EOF while curState != root
pred eofStep {
  no Engine.cursor
  Engine.curState != stateOrd/first
  (some Engine.bestEnd implies
    recordFlush[Engine.origin, Engine.bestEnd, Engine.blockFrame]
  else keepEmitted)
  let resume = (Config.useEofRewind = True implies rewindResume[Engine.origin] else none) | {
    Engine.curState' = stateOrd/first
    no Engine.origin'
    no Engine.bestEnd'
    Engine.cursor' = resume
    Config.useHighWaterBlock = True implies (
      Engine.maxBlockPos' = Engine.maxBlockPos and
      Engine.blockFrame' = Engine.blockFrame
    ) else (
      Engine.maxBlockPos' = Engine.maxBlockPos and
      (some resume implies Engine.blockFrame' = resume.trueFrameBefore else no Engine.blockFrame')
    )
  }
}

pred stutter {
  no Engine.cursor
  Engine.curState = stateOrd/first
  no Engine.bestEnd
  Engine.cursor' = Engine.cursor
  Engine.curState' = Engine.curState
  Engine.origin' = Engine.origin
  Engine.bestEnd' = Engine.bestEnd
  Engine.blockFrame' = Engine.blockFrame
  Engine.maxBlockPos' = Engine.maxBlockPos
  keepEmitted
}

fact Traces {
  init
  always (stepToken or eofStep or stutter)
}

pred finished {
  no Engine.cursor and Engine.curState = stateOrd/first and no Engine.bestEnd
}

// The fixed engine: every recovery on, every Mutant knob off, origin-synced stack.
pred fixedEngine {
  Config.usePrefixContinue = True
  Config.useRewind = True
  Config.useEofRewind = True
  Config.useHighWaterBlock = False
  noMutantKnob
}

pred noMutantKnob {
  Config.useCommittedSkip = False
  Config.flushAtFirstTerminal = False
  Config.resumeAtOrigin = False
  Config.resumeInsideSpan = False
}

// Fixed engine with the Mutant knob `knob` turned on (callers keep the other knobs off).
pred fixedEngineExcept[knob: Bool] {
  Config.usePrefixContinue = True
  Config.useRewind = True
  Config.useEofRewind = True
  Config.useHighWaterBlock = False
  knob = True
}

// --- Laws of the fixed engine ---

pred emittedDisjoint {
  always (all disj s1, s2: Engine.emittedStarts |
    posOrd/lt[Engine.emittedEnd[s1], s2] or posOrd/lt[Engine.emittedEnd[s2], s1])
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: emitted full matches never overlap).
assert EmittedMatchesAreDisjoint {
  fixedEngine implies emittedDisjoint
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: resuming after the first element although a winner was flushed would start inside the winner).
assert MutantResumeAtOriginPlusOneOverlaps {
  (fixedEngineExcept[Config.useCommittedSkip] and Config.flushAtFirstTerminal = False and
   Config.resumeAtOrigin = False and Config.resumeInsideSpan = False) implies emittedDisjoint
}

pred originsIncrease {
  always ((Engine.curState = stateOrd/first and some Engine.origin') implies
    all o: Engine.pastOrigins | posOrd/lt[o, Engine.origin'])
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: each attempt's origin is strictly after every earlier origin, so there are at most N attempts).
assert OriginsStrictlyIncrease {
  fixedEngine implies originsIncrease
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: a failed attempt resuming at its own origin repeats that origin).
assert MutantResumeAtOriginRepeatsOrigin {
  (fixedEngineExcept[Config.resumeAtOrigin] and Config.useCommittedSkip = False and
   Config.flushAtFirstTerminal = False and Config.resumeInsideSpan = False) implies originsIncrease
}

pred longestWins {
  always (all s: Engine.emittedStarts | some e: Pos | Engine.emittedEnd[s] = e and longestAcceptedEnd[s, e])
}

// Source: docs/architecture-engine.md "Engine" (no-premature-flush invariant: the flushed end is the longest accepted end of its origin).
assert LongestAcceptedMatchWins {
  fixedEngine implies longestWins
}

// Source: docs/architecture-engine.md "Engine" (no-premature-flush invariant: flushing at the first accepted terminal drops the longer match).
assert MutantFlushAtFirstTerminal {
  (fixedEngineExcept[Config.flushAtFirstTerminal] and Config.useCommittedSkip = False and
   Config.resumeAtOrigin = False and Config.resumeInsideSpan = False) implies longestWins
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: the finished trace emits exactly the static origin chain filtered by accepted ends).
assert TraceMatchesStaticExpectation {
  fixedEngine implies
  always (finished implies
    (all s: Engine.emittedStarts | expectedPair[s, Engine.emittedEnd[s]]) and
    (all s: Pos | expectedStart[s] implies s in Engine.emittedStarts))
}

// Source: docs/architecture-engine.md "Engine" (rejected terminals: a static expectation that ignores the start-only rejection expects a match the engine correctly rejects).
assert MutantExpectedIgnoresRejection {
  fixedEngine implies
  always (finished implies
    (all s: Pos | (s in posOrd/first.*staticResume and (some pEnd: Pos, st: State | trieMatch[s, st, pEnd] and isTerminal[st])) implies s in Engine.emittedStarts))
}

pred spanTokensNeverStart {
  always (all o, q: Engine.pastOrigins | not insideSpan[o, q])
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: tokens a span capture consumed as the first element never start an attempt).
assert SpanFirstElementResume {
  fixedEngine implies spanTokensNeverStart
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: resuming at the token after the origin lands inside the first element's span).
assert MutantResumeInsideSpan {
  (fixedEngineExcept[Config.resumeInsideSpan] and Config.useCommittedSkip = False and
   Config.flushAtFirstTerminal = False and Config.resumeAtOrigin = False) implies spanTokensNeverStart
}

// Every valid start is covered by an emitted match, or lies inside the span
// of an earlier attempt's first element (such tokens never start a match).
pred completeAtEnd {
  always (finished implies
    all p0: Pos |
      validMatchStartsAt[p0] implies
      ((some s: Engine.emittedStarts | posOrd/lte[s, p0] and posOrd/gte[Engine.emittedEnd[s], p0]) or
       (some o: Engine.pastOrigins | insideSpan[o, p0])))
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind, rejected
// terminals: a match starting inside a failed attempt or behind a rejected
// shorter terminal is found).
assert CompletenessWithAllFixes {
  fixedEngine implies completeAtEnd
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: the run ends, because origins strictly increase).
assert AlwaysTerminates {
  (Config.useRewind = True and Config.useEofRewind = True and noMutantKnob) implies eventually finished
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: a failed attempt resuming at its own origin retries it forever).
assert MutantResumeAtOriginLoops {
  (Config.useRewind = True and Config.useEofRewind = True and Config.resumeAtOrigin = True and
   Config.useCommittedSkip = False and Config.flushAtFirstTerminal = False and Config.resumeInsideSpan = False) implies eventually finished
}

// Source: docs/architecture-engine.md "Engine" (block marks: a high-water-mark stack, which never pushes a block twice, records the wrong block after a rewind).
assert MutantHwmBlockStackSound {
  (Config.useRewind = True and Config.useHighWaterBlock = True and noMutantKnob) implies
  always (all s: Engine.emittedStarts | some e: Pos | Engine.emittedEnd[s] = e and Engine.emittedBlock[s] = e.trueFrameAfter.openPos)
}

// Source: docs/architecture-engine.md "Engine" (block marks: block_start is the frame after the buffering token; a rewind restores the stack to the frame before the resume token).
assert OriginSyncedBlockStackSound {
  (Config.useRewind = True and Config.useHighWaterBlock = False and noMutantKnob) implies
  always (all s: Engine.emittedStarts | some e: Pos | Engine.emittedEnd[s] = e and Engine.emittedBlock[s] = e.trueFrameAfter.openPos)
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: end of input with an open attempt rewinds too; without it a tail match is lost).
// Spans are excluded so the pinned counterexample replays (the replay has no span captures).
assert MutantNoEofRewindDropsTailMatch {
  (Config.usePrefixContinue = True and Config.useRewind = True and Config.useEofRewind = False and
   noMutantKnob and no Pos.spanEnd) implies completeAtEnd
}

// Source: docs/architecture-engine.md "Engine" (rejected terminals: aborting at a rejected terminal that still has transitions drops the longer match).
// Spans are excluded so the pinned counterexample replays (the replay has no span captures).
assert MutantCurrentPrefixRejectDropsLonger {
  (Config.usePrefixContinue = False and Config.useRewind = True and Config.useEofRewind = True and
   noMutantKnob and no Pos.spanEnd) implies completeAtEnd
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: without the rewind a match starting inside a failed attempt is lost).
assert MutantCurrentNoRewindDropsOverlap {
  (Config.usePrefixContinue = True and Config.useRewind = False and Config.useEofRewind = False and
   noMutantKnob) implies completeAtEnd
}

// --- Witnesses ---

// Source: docs/architecture-engine.md "Engine" (rejected terminals: a start-only terminal rejected mid-line keeps the longer match that shares its prefix).
pred witnessPositionRejectionKeepsLonger {
  fixedEngine
  no Pos.spanEnd
  some p0: Pos | p0.atLineStart = False and
    (some s: State | trieMatch[p0, s, p0] and s.termStartOnly = True and not acceptsAt[s, p0]) and
    validMatchStartsAt[p0]
  eventually finished
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: the rewind finds a match starting inside a failed longer attempt).
pred witnessRewindFindsInnerMatch {
  fixedEngine
  no Pos.spanEnd
  some disj p0, p1: Pos | posOrd/lt[p0, p1] and validMatchStartsAt[p1] and
    (some s: State, pEnd: Pos | trieMatch[p0, s, pEnd] and not acceptsAt[s, p0] and posOrd/lt[p1, pEnd])
  eventually (finished and some s: Engine.emittedStarts | posOrd/gt[s, posOrd/first])
}

// Source: docs/architecture-engine.md "Engine" (block marks: a concrete trace where a high-water-mark stack records the wrong enclosing block).
pred witnessHwmCorruptsBlockStack {
  Config.usePrefixContinue = True
  Config.useRewind = True
  Config.useEofRewind = True
  Config.useHighWaterBlock = True
  noMutantKnob
  eventually (some s: Engine.emittedStarts | Engine.emittedBlock[s] != s.trueFrameBefore.openPos)
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: a concrete trace where mismatch rewind without end-of-input rewind drops a tail match).
pred witnessEofRewindNeeded {
  Config.usePrefixContinue = True
  Config.useRewind = True
  Config.useEofRewind = False
  Config.useHighWaterBlock = False
  noMutantKnob
  eventually (finished and some p0: Pos |
    validMatchStartsAt[p0] and
    no s: Engine.emittedStarts | posOrd/lte[s, p0] and posOrd/gte[Engine.emittedEnd[s], p0])
}

// Source: docs/architecture-engine.md "Engine" (attempts and rewind: a span first element fails and the next attempt starts after the span).
pred witnessSpanSkipped {
  fixedEngine
  some o: Pos | some o.spanEnd and eventually (o in Engine.pastOrigins and some Engine.cursor and posOrd/gt[Engine.cursor, o.spanEnd] and no Engine.emittedStarts)
}

// Bounds: 4 Pos, 4 State, 4 Frame, 12 steps for every command. UNSAT is
// exhaustive only inside them; `trieMatch` looks at most three tokens ahead,
// so 4 Pos is the largest scope in which the static expectation is complete.
check CompletenessWithAllFixes for 4 Pos, 4 State, 4 Frame, 12 steps
check AlwaysTerminates for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantResumeAtOriginLoops for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantHwmBlockStackSound for 4 Pos, 4 State, 4 Frame, 12 steps
check OriginSyncedBlockStackSound for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantNoEofRewindDropsTailMatch for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantCurrentPrefixRejectDropsLonger for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantCurrentNoRewindDropsOverlap for 4 Pos, 4 State, 4 Frame, 12 steps
check EmittedMatchesAreDisjoint for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantResumeAtOriginPlusOneOverlaps for 4 Pos, 4 State, 4 Frame, 12 steps
check OriginsStrictlyIncrease for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantResumeAtOriginRepeatsOrigin for 4 Pos, 4 State, 4 Frame, 12 steps
check LongestAcceptedMatchWins for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantFlushAtFirstTerminal for 4 Pos, 4 State, 4 Frame, 12 steps
check TraceMatchesStaticExpectation for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantExpectedIgnoresRejection for 4 Pos, 4 State, 4 Frame, 12 steps
check SpanFirstElementResume for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantResumeInsideSpan for 4 Pos, 4 State, 4 Frame, 12 steps
run witnessHwmCorruptsBlockStack for 4 Pos, 4 State, 4 Frame, 12 steps
run witnessEofRewindNeeded for 4 Pos, 4 State, 4 Frame, 12 steps
run witnessPositionRejectionKeepsLonger for 4 Pos, 4 State, 4 Frame, 12 steps
run witnessRewindFindsInnerMatch for 4 Pos, 4 State, 4 Frame, 12 steps
run witnessSpanSkipped for 4 Pos, 4 State, 4 Frame, 12 steps
