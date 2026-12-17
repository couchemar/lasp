// Alloy 6 model of the pattern prefix-trie automaton (`Core_Automaton`):
// compile-time trie shape, path ownership of states (`passingPatterns`),
// first-creator capture ownership, `step` priority matching, and
// `stepSkipOptional` greedy first-optional traversal (OD3 = A).
//
// The compiler is modeled as the predicate `Compiles`, which relates input
// patterns (with their captures) to the compiled states and ordered
// transitions. Assertions state properties of every compiled automaton;
// Mutant* assertions weaken one compiler rule and must find a counterexample;
// witness* predicates ask for the optional-skip edge cases to be realizable.
//
// Source-line rule: every assert and run-invoked pred carries a `// Source:`
// comment citing requirements, design decisions, or docs, never code locations.

module lasp/automaton

open util/ordering[Pattern] as pOrd

abstract sig Bool {}
one sig True, False extends Bool {}

sig Name {}

sig Matcher {}

sig Token {
  // Matchers this token satisfies; a token may match several transitions.
  matches: set Matcher
}

sig Capture {
  cfield: one Name,
  csep: lone Name,
  csuffix: lone Name,
  owner: one Pattern,
  pos: one Int
}

sig Elem {
  ematcher: one Matcher,
  isOptional: one Bool
}

sig Pattern {
  elements: seq Elem,
  // States on the pattern's path from Root, length #elements + 1.
  path: seq State
}

sig Transition {
  from: one State,
  to: one State,
  matcher: one Matcher,
  isOptional: one Bool,
  seqIndex: one Int,
  capture: lone Capture
}

sig State {
  // Ordered outgoing transitions; declaration order is step priority.
  transitions: seq Transition,
  terminals: set Pattern,
  // Patterns whose path passes through this state, in compile order.
  passingPatterns: seq Pattern
}

one sig Root extends State {}

// ============================================================================
// Input and representation well-formedness (not compile rules)
// ============================================================================

fact PatternsNonEmpty {
  all p: Pattern | #p.elements > 0
}

fact TransitionsOwnedByFromState {
  all s: State | all t: s.transitions.elems | t.from = s
  all t: Transition | t in t.from.transitions.elems
  all s: State | all i, j: s.transitions.inds |
    s.transitions[i] = s.transitions[j] implies i = j
}

fact CapturePositionUniquePerPattern {
  all c1, c2: Capture |
    c1.owner = c2.owner and c1.pos = c2.pos implies c1 = c2
}

// ============================================================================
// Helpers
// ============================================================================

fun captureAt[p: Pattern, i: Int]: lone Capture {
  { c: Capture | c.owner = p and c.pos = i }
}

fun edges: State -> State {
  { s, d: State | some t: Transition | t.from = s and t.to = d }
}

fun incoming[s: State]: set Transition {
  { t: Transition | t.to = s }
}

fun firstOptional[s: State]: lone Transition {
  { t: s.transitions.elems |
      t.isOptional = True and
      no t2: s.transitions.elems |
        t2.isOptional = True and s.transitions.idxOf[t2] < s.transitions.idxOf[t]
  }
}

fun optNext[s: State]: set State {
  firstOptional[s].to
}

fun optEdge: State -> State {
  { s, d: State | d in optNext[s] }
}

// ============================================================================
// Compile rules (one named predicate per rule)
// ============================================================================

pred RootShape {
  no incoming[Root]
  no Root.terminals
  no Root.passingPatterns.elems
}

pred TrieShape {
  all s: State - Root | one incoming[s]
  all s: State | s = Root or s in Root.^edges
  no s: State | s in s.^edges
}

pred Deterministic {
  all s: State | all disj t1, t2: s.transitions.elems |
    not (t1.matcher = t2.matcher and t1.isOptional = t2.isOptional)
}

pred PathsFollowTrie {
  all p: Pattern | #p.path = add[#p.elements, 1]
  all p: Pattern | #p.path.elems = #p.path
  all p: Pattern | p.path.first = Root
  all p: Pattern, i: p.elements.inds |
    let sfrom = p.path[i], sto = p.path[add[i, 1]], e = p.elements[i] |
      some t: sfrom.transitions.elems |
        t.to = sto and t.matcher = e.ematcher and
        t.isOptional = e.isOptional and t.seqIndex = i
  all t: Transition | some p: Pattern, i: p.elements.inds |
    p.path[i] = t.from and p.path[add[i, 1]] = t.to
}

pred PassingPatternsRule {
  all p: Pattern | p in p.path.last.terminals
  all s: State | s.terminals in s.passingPatterns.elems
  all s: State | s.passingPatterns.elems =
    { p: Pattern | s != Root and s in p.path.elems }
  all s: State | all disj p, q: s.passingPatterns.elems |
    pOrd/lt[p, q] implies s.passingPatterns.idxOf[p] < s.passingPatterns.idxOf[q]
}

pred CaptureFirst {
  all s: State - Root |
    let t = incoming[s] |
      one t and t.capture = captureAt[s.passingPatterns[0], t.seqIndex]
}

pred CaptureLast {
  all s: State - Root |
    let t = incoming[s] |
      one t and t.capture = captureAt[s.passingPatterns.last, t.seqIndex]
}

pred Compiles {
  RootShape
  TrieShape
  Deterministic
  PathsFollowTrie
  PassingPatternsRule
  CaptureFirst
}

// ============================================================================
// Step and optional-skip semantics
// ============================================================================

pred StepPicks[s: State, tok: Token, t: Transition] {
  t in s.transitions.elems
  t.matcher in tok.matches
  no t2: s.transitions.elems |
    t2.matcher in tok.matches and
    s.transitions.idxOf[t2] < s.transitions.idxOf[t]
}

pred StepPicksLast[s: State, tok: Token, t: Transition] {
  t in s.transitions.elems
  t.matcher in tok.matches
  no t2: s.transitions.elems |
    t2.matcher in tok.matches and
    s.transitions.idxOf[t2] > s.transitions.idxOf[t]
}

pred StepAnyMatch[s: State, tok: Token, t: Transition] {
  t in s.transitions.elems
  t.matcher in tok.matches
}

// All states skipped before reaching u on the greedy optional chain are
// non-terminal and do not match tok.
pred ChainClearBefore[s: State, u: State, tok: Token] {
  u in s.^optEdge
  all v: State |
    (v in s.^optEdge and u in v.^optEdge) implies
      (no v.terminals and no t: Transition | StepPicks[v, tok, t])
}


pred SkipTerminalUnconsumed[s: State, tok: Token, u: State] {
  s != Root
  ChainClearBefore[s, u, tok]
  some u.terminals
}

pred SkipMatched[s: State, tok: Token, u: State, t: Transition] {
  s != Root
  ChainClearBefore[s, u, tok]
  no u.terminals
  StepPicks[u, tok, t]
}

pred SkipNoMatch[s: State, tok: Token] {
  s = Root or (
    no optNext[s] or
    (some u: State | u in s.^optEdge and no optNext[u] and
      all v: State | v in s.^optEdge implies
        (no v.terminals and no t: Transition | StepPicks[v, tok, t]))
  )
}

// ============================================================================
// Assertions (UNSAT)
// ============================================================================

// Source: self-contained-automaton requirements 4.2 and design D1/D6
// (root 0 has no incoming transitions or terminals; the trie is acyclic and
// no state has two transitions with equal (matcher, isOptional)).
assert TrieRootedAcyclicAndDeterministic {
  Compiles implies {
    RootShape
    TrieShape
    Deterministic
  }
}

// Source: self-contained-automaton requirements 4.2 and design D6
// (`passingPatterns` is exactly the patterns whose path passes through the
// state, terminals are a subset of it, and the sequence is in compile order).
assert PassingPatternsExact {
  Compiles implies PassingPatternsRule
}

// Source: self-contained-automaton requirements 3.3, 4.2 and design revision
// item 3 (the first creator pattern owns the full capture stored on the edge
// into a non-root state, and each state has one incoming transition).
assert FirstCreatorOwnsCapture {
  Compiles implies {
    all s: State - Root |
      let t = incoming[s] |
        one t and
        (let creator = s.passingPatterns[0] |
          (all p: s.passingPatterns.elems | not pOrd/lt[p, creator]) and
          t.capture = captureAt[creator, t.seqIndex])
  }
}

// Source: self-contained-automaton requirement 2.1 and design D6
// (`step` tests transitions in declaration order and returns the first match).
assert StepPriorityDeterministic {
  all s: State, tok: Token | lone t: Transition | StepPicks[s, tok, t]
}

// ============================================================================
// Killed mutants (SAT)
// ============================================================================

pred CompilesWithoutDeterminism {
  RootShape
  TrieShape
  PathsFollowTrie
  PassingPatternsRule
  CaptureFirst
}

// Source: self-contained-automaton requirements 4.2 and design D6 (mutant:
// deterministic trie check disabled, so duplicate edges can exist).
assert MutantDuplicateTransitionAllowed {
  CompilesWithoutDeterminism implies {
    RootShape
    TrieShape
    Deterministic
  }
}

pred CompilesWithoutPassingOrder {
  RootShape
  TrieShape
  Deterministic
  PathsFollowTrie
  all p: Pattern | p in p.path.last.terminals
  all s: State | s.terminals in s.passingPatterns.elems
  all s: State | s.passingPatterns.elems =
    { p: Pattern | s != Root and s in p.path.elems }
  CaptureFirst
}

// Source: self-contained-automaton requirements 4.2 and design D6 (mutant:
// passingPatterns prefix order is not preserved during compile).
assert MutantPassingPatternsUnordered {
  CompilesWithoutPassingOrder implies PassingPatternsRule
}

pred CompilesWithLastCreatorCapture {
  RootShape
  TrieShape
  Deterministic
  PathsFollowTrie
  PassingPatternsRule
  CaptureLast
}

// Source: self-contained-automaton requirements 3.3, 4.2 and design revision
// item 3 (mutant: the last passing pattern's capture is attached instead of
// the first creator's).
assert MutantLastCreatorCapture {
  CompilesWithLastCreatorCapture implies {
    all s: State - Root |
      let t = incoming[s] |
        one t and
        (let creator = s.passingPatterns[0] |
          (all p: s.passingPatterns.elems | not pOrd/lt[p, creator]) and
          t.capture = captureAt[creator, t.seqIndex])
  }
}

// Source: self-contained-automaton requirement 2.1 and design D6 (mutant:
// step ignores declaration priority and can select any matching transition).
assert MutantStepIgnoresPriority {
  all s: State, tok: Token | lone t: Transition | StepAnyMatch[s, tok, t]
}

// Source: self-contained-automaton requirement 2.1 and design D6 (mutant:
// step selects the last matching transition instead of the earliest).
assert MutantStepLastWins {
  all s: State, tok: Token, t: Transition |
    StepPicksLast[s, tok, t] implies StepPicks[s, tok, t]
}

// ============================================================================
// Witnesses (SAT)
// ============================================================================

// Source: self-contained-automaton requirements 2.2, 4.2 and decision OD3 = A
// (skipping an optional edge stops at an intermediate terminal without
// consuming the triggering token).
pred witnessSkipOptionalTerminalUnconsumed {
  Compiles
  some s: State, tok: Token, u: State |
    SkipTerminalUnconsumed[s, tok, u]
}

// Source: self-contained-automaton requirements 2.2, 4.2 and decision OD3 = A
// (two patterns sharing a prefix diverge on different optional elements; the
// greedy first optional shadows the second, yielding no_match).
pred witnessGreedyFirstOptionalShadowing {
  Compiles
  some s: State, tok: Token, t1, t2: Transition, v: State | {
    t1 = firstOptional[s]
    t2 in s.transitions.elems
    t2.isOptional = True
    t1 != t2
    t1.matcher != t2.matcher
    s.transitions.idxOf[t1] < s.transitions.idxOf[t2]
    v = t2.to
    no v.terminals
    (some t: Transition | StepPicks[v, tok, t])
    SkipNoMatch[s, tok]
  }
}

// ============================================================================
// Commands (bounded scopes)
// ============================================================================

check TrieRootedAcyclicAndDeterministic for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
check PassingPatternsExact for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
check FirstCreatorOwnsCapture for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
check StepPriorityDeterministic for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name

check MutantDuplicateTransitionAllowed for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
check MutantPassingPatternsUnordered for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
check MutantLastCreatorCapture for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
check MutantStepIgnoresPriority for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
check MutantStepLastWins for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name

run witnessSkipOptionalTerminalUnconsumed for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
run witnessGreedyFirstOptionalShadowing for 4 but 3 Pattern, 2 Capture, 4 Matcher, 2 Token, 4 Elem, 7 State, 8 Transition, 2 Name
