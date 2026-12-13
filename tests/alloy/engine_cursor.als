// Alloy 6 model of LASP's automaton engine cursor, shared-prefix position
// rejection, rewind on failed match (including EOF rewind), and block-stack
// tracking across rewinds.
//
// Purpose: test open engine designs in docs/backlog.md before editing
// the engine:
//   1. Position rejection at a shared prefix ("position = start" terminal mid-line).
//   2. Overlapping starts after a failed match OR partial match hitting EOF
//      (max(s+1, committed_end+1) rewind).
//   3. Block-stack soundness across rewinds (TODO's high-water mark vs.
//      origin-synced stack).
//
// Source-line rule: every assert and run has a `// Source:` comment citing a backlog
// entry, docs rule, or testing property, never a Zig line number.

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
  trueFrameAfter: lone Frame
}

// Small deterministic prefix-trie automaton (Root = stateOrd/first).
sig State {
  edge: Sym -> lone State,
  termFree: one Bool,      // terminal pattern without position="start"
  termStartOnly: one Bool  // terminal pattern with position="start"
}

one sig Config {
  usePrefixContinue: one Bool, // True = keep matching if outgoing transitions exist
  useRewind: one Bool,         // True = rewind to next[origin] or next[bestEnd] on mismatch
  useEofRewind: one Bool,      // True = also rewind from speculative match on EOF
  useHighWaterBlock: one Bool  // True = TODO's high-water-mark; False = origin-synced stack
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

pred acceptsAt[s: State, orig: Pos] {
  s.termFree = True or (s.termStartOnly = True and orig.atLineStart = True)
}

pred isTerminal[s: State] {
  s.termFree = True or s.termStartOnly = True
}

pred trieMatch[p0: Pos, s: State, pEnd: Pos] {
  let root = stateOrd/first |
  (some root.edge[p0.sym] and s = root.edge[p0.sym] and pEnd = p0)
  or
  (some p1: posOrd/next[p0], s1: root.edge[p0.sym] |
    s1 != none and s = s1.edge[p1.sym] and pEnd = p1)
  or
  (some p1: posOrd/next[p0], p2: posOrd/next[p1], s1: root.edge[p0.sym], s2: s1.edge[p1.sym] |
    s1 != none and s2 != none and s = s2.edge[p2.sym] and pEnd = p2)
}

pred validMatchStartsAt[p0: Pos] {
  some s: State, pEnd: Pos |
    trieMatch[p0, s, pEnd] and acceptsAt[s, p0]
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
  var emittedBlock: Pos -> lone Pos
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
  Engine.emittedBlock' = Engine.emittedBlock + (orig -> blk.openPos)
}

pred keepEmitted {
  Engine.emittedStarts' = Engine.emittedStarts
  Engine.emittedEnd' = Engine.emittedEnd
  Engine.emittedBlock' = Engine.emittedBlock
}

pred stepToken {
  some p: Engine.cursor |
  let root = stateOrd/first,
      nextState = Engine.curState.edge[p.sym] | {
    // Case 1: Transition succeeds
    some nextState implies {
      let curOrigin = (Engine.curState = root implies p else Engine.origin),
          acc = acceptsAt[nextState, curOrigin],
          term = isTerminal[nextState],
          abortOnReject = (term and not acc and (Config.usePrefixContinue = False or no nextState.edge)) | {
        abortOnReject implies {
          (some Engine.bestEnd implies
            recordFlush[Engine.origin, Engine.bestEnd, Engine.blockFrame]
          else keepEmitted)
          Engine.curState' = root
          no Engine.origin'
          no Engine.bestEnd'
          let resume = (Config.useRewind = True implies (some Engine.bestEnd implies posOrd/next[Engine.bestEnd] else posOrd/next[curOrigin]) else posOrd/next[p]) | {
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
          Engine.bestEnd' = (acc implies p else Engine.bestEnd)
          Engine.cursor' = posOrd/next[p]
          Config.useHighWaterBlock = True implies advanceHwm[p]
          else (
            Engine.maxBlockPos' = Engine.maxBlockPos and
            Engine.blockFrame' = curOrigin.trueFrameBefore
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
        let resume = (Config.useRewind = True implies (some Engine.bestEnd implies posOrd/next[Engine.bestEnd] else posOrd/next[Engine.origin]) else p) | {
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
  let resume = (Config.useEofRewind = True implies
    (some Engine.bestEnd implies posOrd/next[Engine.bestEnd] else posOrd/next[Engine.origin])
    else none) | {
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

// --- Assertions & Witnesses ---

// Source: docs/backlog.md "A `position` rejection at a shared prefix ends the longer match"
// and "Overlapping starts after a failed match" (requiring EOF rewind as well).
assert CompletenessWithAllFixes {
  (Config.usePrefixContinue = True and Config.useRewind = True and Config.useEofRewind = True) implies
  always (finished implies
    all p0: Pos |
      validMatchStartsAt[p0] implies
      (some s: Engine.emittedStarts | posOrd/lte[s, p0] and posOrd/gte[Engine.emittedEnd[s], p0])
  )
}

// Source: docs/backlog.md "Overlapping starts after a failed match" (termination with both mismatch & EOF rewind)
assert AlwaysTerminates {
  (Config.useRewind = True and Config.useEofRewind = True) implies eventually finished
}

// Mutant 0: docs/backlog.md's proposed high-water-mark BlockStack is unsound across rewinds
// Source: docs/backlog.md "needs ... a block-stack high-water mark so blocks are not pushed twice"
assert MutantHwmBlockStackSound {
  (Config.useRewind = True and Config.useHighWaterBlock = True) implies
  always (all s: Engine.emittedStarts | Engine.emittedBlock[s] = s.trueFrameBefore.openPos)
}

// Source: docs/backlog.md "block-stack high-water mark" alternative (origin-synced stack)
assert OriginSyncedBlockStackSound {
  (Config.useRewind = True and Config.useHighWaterBlock = False) implies
  always (all s: Engine.emittedStarts | Engine.emittedBlock[s] = s.trueFrameBefore.openPos)
}

// Mutant 1: no EOF rewind even with mismatch rewind enabled
// Source: docs/backlog.md "Overlapping starts after a failed match"
assert MutantNoEofRewindDropsTailMatch {
  (Config.usePrefixContinue = True and Config.useRewind = True and Config.useEofRewind = False) implies
  always (finished implies
    all p0: Pos |
      validMatchStartsAt[p0] implies
      (some s: Engine.emittedStarts | posOrd/lte[s, p0] and posOrd/gte[Engine.emittedEnd[s], p0])
  )
}

// Mutant 2: current abort-on-rejected-prefix bug
// Source: docs/backlog.md "A `position` rejection at a shared prefix ends the longer match"
assert MutantCurrentPrefixRejectDropsLonger {
  (Config.usePrefixContinue = False and Config.useRewind = True and Config.useEofRewind = True) implies
  always (finished implies
    all p0: Pos |
      validMatchStartsAt[p0] implies
      (some s: Engine.emittedStarts | posOrd/lte[s, p0] and posOrd/gte[Engine.emittedEnd[s], p0])
  )
}

// Mutant 3: current no-rewind bug
// Source: docs/backlog.md "Overlapping starts after a failed match"
assert MutantCurrentNoRewindDropsOverlap {
  (Config.usePrefixContinue = True and Config.useRewind = False and Config.useEofRewind = False) implies
  always (finished implies
    all p0: Pos |
      validMatchStartsAt[p0] implies
      (some s: Engine.emittedStarts | posOrd/lte[s, p0] and posOrd/gte[Engine.emittedEnd[s], p0])
  )
}

// Witness: concrete trace where HWM block stack records the wrong enclosing block.
// Source: docs/backlog.md "Overlapping starts after a failed match"
pred witnessHwmCorruptsBlockStack {
  Config.usePrefixContinue = True
  Config.useRewind = True
  Config.useEofRewind = True
  Config.useHighWaterBlock = True
  eventually (some s: Engine.emittedStarts | Engine.emittedBlock[s] != s.trueFrameBefore.openPos)
}

// Witness: show a concrete trace where mismatch rewind without EOF rewind drops a tail match.
// Source: docs/backlog.md "Overlapping starts after a failed match"
pred witnessEofRewindNeeded {
  Config.usePrefixContinue = True
  Config.useRewind = True
  Config.useEofRewind = False
  Config.useHighWaterBlock = False
  eventually (finished and some p0: Pos |
    validMatchStartsAt[p0] and
    no s: Engine.emittedStarts | posOrd/lte[s, p0] and posOrd/gte[Engine.emittedEnd[s], p0])
}

check CompletenessWithAllFixes for 4 Pos, 4 State, 4 Frame, 12 steps
check AlwaysTerminates for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantHwmBlockStackSound for 4 Pos, 4 State, 4 Frame, 12 steps
check OriginSyncedBlockStackSound for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantNoEofRewindDropsTailMatch for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantCurrentPrefixRejectDropsLonger for 4 Pos, 4 State, 4 Frame, 12 steps
check MutantCurrentNoRewindDropsOverlap for 4 Pos, 4 State, 4 Frame, 12 steps
run witnessHwmCorruptsBlockStack for 4 Pos, 4 State, 4 Frame, 12 steps
run witnessEofRewindNeeded for 4 Pos, 4 State, 4 Frame, 12 steps
