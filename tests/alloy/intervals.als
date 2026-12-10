// Alloy 6 model of LASP interval topology:
//   Part 1: `enclosing` ordering, unclosed extents, and the forward-only extent
//           stack planned for the `not_within` constraint.
//   Part 2: region hints (`HostEvent`, `SpanHint`, innermost span, `Region` labels)
//           and Candidate / equivalence-class construction.
//
// Source-line rule: every assert and run pred carries a `// Source:` comment citing
// a requirement, steering doc, or TODO entry, never a code path or line number.
//
// Mutant rule: a Mutant swaps one modeled rule (a relation or a rule argument) for a
// wrong one and re-asserts the SAME property. It must produce a counterexample.

module lasp/intervals

open util/ordering[Idx] as idxOrd

abstract sig Bool {}
one sig True, False extends Bool {}

sig Idx {}

// Position of an Idx as an Int (number of Idx atoms before it).
fun idxPos[i: Idx]: Int {
  #idxOrd/prevs[i]
}

fun spanLen[a: Idx, b: Idx]: Int {
  minus[idxPos[b], idxPos[a]]
}

// ============================================================================
// Part 1: StructuralEvent regions, `innerThan` ordering, forward-only stack
// ============================================================================

sig Event {
  start: one Idx,
  end: one Idx,
  regionEnd: one Idx,
  unclosed: one Bool
} {
  idxOrd/lte[start, end]
  idxOrd/lte[end, regionEnd]
  unclosed = True implies regionEnd = idxOrd/last
}

fun regLen[e: Event]: Int {
  spanLen[e.start, e.regionEnd]
}

// A line `l` lies in the region of `e` (regionEnd is exclusive).
pred covers[e: Event, l: Idx] {
  idxOrd/lte[e.start, l]
  idxOrd/lt[l, e.regionEnd]
}

// `innerThan`: the strictly shorter region is inner; equal lengths: the later start is inner.
fun innerReal: Event -> Event {
  { a, b: Event | regLen[a] < regLen[b] or (regLen[a] = regLen[b] and idxOrd/gt[a.start, b.start]) }
}

// Mutant relations: one rule each changed.
fun innerNonStrict: Event -> Event {
  { a, b: Event | regLen[a] < regLen[b] or (regLen[a] = regLen[b] and idxOrd/gte[a.start, b.start]) }
}
fun innerLongerWins: Event -> Event {
  { a, b: Event | regLen[a] > regLen[b] or (regLen[a] = regLen[b] and idxOrd/gt[a.start, b.start]) }
}
fun innerNoTiebreak: Event -> Event {
  { a, b: Event | regLen[a] < regLen[b] }
}

pred incomparable[r: Event -> Event, a, b: Event] {
  a -> b not in r
  b -> a not in r
}

// Strict weak order: irreflexive, asymmetric, transitive, incomparability transitive.
pred strictWeakOrder[r: Event -> Event] {
  all a: Event | a -> a not in r
  all a, b: Event | a -> b in r implies b -> a not in r
  all a, b, c: Event | (a -> b in r and b -> c in r) implies a -> c in r
  all a, b, c: Event | (incomparable[r, a, b] and incomparable[r, b, c]) implies incomparable[r, a, c]
}

// A region properly inside another is inner (innermost selection picks the nested one).
pred properContainmentIsInner[r: Event -> Event] {
  all a, b: Event |
    (idxOrd/lte[b.start, a.start] and idxOrd/lte[a.regionEnd, b.regionEnd] and
     (a.start != b.start or a.regionEnd != b.regionEnd))
    implies a -> b in r
}

// Two regions that differ in start or length are ordered: innermost selection is
// unambiguous unless the regions coincide.
pred distinctRegionsOrdered[r: Event -> Event] {
  all a, b: Event |
    (a.start != b.start or regLen[a] != regLen[b]) implies not incomparable[r, a, b]
}

// Source: .kiro/specs/alloy-models/requirements.md Requirement 3, criterion 1 (strict-weak-order properties)
assert EnclosingInnerThanStrictWeakOrder {
  strictWeakOrder[innerReal]
}

// Mutant: a non-strict comparison makes every event inner than itself.
// Source: .kiro/specs/alloy-models/requirements.md Requirement 3, criterion 1
assert MutantInnerThanNonStrictBreaksOrder {
  strictWeakOrder[innerNonStrict]
}

// Source: .kiro/specs/alloy-models/design.md section "intervals.als" Part 1 (strictly shorter wins)
assert EnclosingProperContainmentIsInner {
  properContainmentIsInner[innerReal]
}

// Mutant: longer region wins.
// Source: .kiro/specs/alloy-models/design.md section "intervals.als" Part 1 (strictly shorter wins)
assert MutantInnerThanLongerWinsBreaksContainment {
  properContainmentIsInner[innerLongerWins]
}

// Source: .kiro/specs/alloy-models/design.md section "intervals.als" Part 1 (tiebroken by larger start)
assert EnclosingTiebreakOrdersDistinctRegions {
  distinctRegionsOrdered[innerReal]
}

// Mutant: no tiebreak on equal length.
// Source: .kiro/specs/alloy-models/design.md section "intervals.als" Part 1 (tiebroken by larger start)
assert MutantInnerThanNoTiebreakLeavesTies {
  distinctRegionsOrdered[innerNoTiebreak]
}

// Witness (D6): a closed event `c` contains line `l`, an unclosed event `u` starts inside
// `c`, crosses out of it and runs to EOF, and `u` is still the innermost event at `l`.
// Source: .kiro/steering/TODO.md "`enclosing` and unclosed events (D6)"
pred witnessUnclosedMasksClosed {
  some c, u: Event, l: Idx | {
    c.unclosed = False
    u.unclosed = True
    covers[c, l]
    covers[u, l]
    idxOrd/lt[u.start, c.regionEnd]
    idxOrd/lt[c.start, u.start]
    idxOrd/lt[c.regionEnd, u.regionEnd]
    u -> c in innerReal
    no e: Event | e != u and e != c and covers[e, l]
  }
}

// ---- Forward-only LIFO extent stack for the planned `not_within` constraint ----
// One stack per constrained pattern type. Events are pushed in start order; a
// candidate at line `t` asks whether it lies inside any pushed extent.
// `pre[t]` is the stack before the check at `t`, `post[t]` after expired entries
// were popped from the top.
one sig ExtentStack {
  pre: Idx -> Event,
  post: Idx -> Event
}

fun startingAt[t: Idx]: set Event {
  { e: Event | e.start = t }
}

pred expired[e: Event, t: Idx] {
  idxOrd/lte[e.regionEnd, t]
}

// The extent of a match is pushed after the check at its start line.
pred stackPushes[pre, post: Idx -> Event] {
  no pre[idxOrd/first]
  all t: Idx - idxOrd/first | pre[t] = post[idxOrd/prev[t]] + startingAt[idxOrd/prev[t]]
}

// Pop from the top while the top extent has ended.
pred lazyPop[pre, post: Idx -> Event] {
  all t: Idx | post[t] = pre[t] -
    { e: pre[t] | all f: pre[t] | idxOrd/gte[f.start, e.start] implies expired[f, t] }
}

// Mutant pop rule: pop only the top entry, once.
pred singlePop[pre, post: Idx -> Event] {
  all t: Idx | post[t] = pre[t] -
    { e: pre[t] | (no f: pre[t] | idxOrd/gt[f.start, e.start]) and expired[e, t] }
}

// One start per region: matches have distinct start lines.
pred distinctStarts {
  all disj a, b: Event | a.start != b.start
}

// Ground truth: some extent that started before `t` still covers `t`.
pred insideSomeExtent[t: Idx] {
  some f: Event | idxOrd/lt[f.start, t] and idxOrd/lt[t, f.regionEnd]
}

pred stackAgrees {
  all t: Idx | some ExtentStack.post[t] iff insideSomeExtent[t]
}

// Crossing and unclosed extents are allowed events here (no restriction on `Event`).
// Source: .kiro/steering/TODO.md "Containment constraint: not inside another construct's extent"
assert ForwardStackHandlesCrossingAndUnclosed {
  (stackPushes[ExtentStack.pre, ExtentStack.post] and lazyPop[ExtentStack.pre, ExtentStack.post] and distinctStarts)
  implies stackAgrees
}

// Mutant: popping only one expired entry leaves a stale extent that reports containment.
// Source: .kiro/steering/TODO.md "Containment constraint: not inside another construct's extent"
assert MutantSinglePopStackReportsStaleExtent {
  (stackPushes[ExtentStack.pre, ExtentStack.post] and singlePop[ExtentStack.pre, ExtentStack.post] and distinctStarts)
  implies stackAgrees
}

// Witness: one instance with a crossing pair and an unclosed extent where the stack
// answers every line correctly.
// Source: .kiro/steering/TODO.md "Containment constraint: not inside another construct's extent"
pred witnessStackCorrectWithCrossingAndUnclosed {
  stackPushes[ExtentStack.pre, ExtentStack.post]
  lazyPop[ExtentStack.pre, ExtentStack.post]
  distinctStarts
  stackAgrees
  some e1, e2, u: Event | {
    idxOrd/lt[e1.start, e2.start]
    idxOrd/lt[e2.start, e1.regionEnd]
    idxOrd/lt[e1.regionEnd, e2.regionEnd]
    u.unclosed = True
    u != e1
    u != e2
  }
}

// ============================================================================
// Part 2a: Candidates and equivalence classes
// ============================================================================

sig Language {}
sig PatternShape {}

sig Grammar {
  lang: lone Language,
  proseRole: one Bool
}

sig Pattern {
  shape: one PatternShape,
  grammar: one Grammar
}

sig Candidate {
  members: some Grammar
}

fun nonProse: set Grammar {
  { g: Grammar | g.proseRole = False }
}

fun proseGrammars: set Grammar {
  { g: Grammar | g.proseRole = True }
}

// Candidate key: the shared Language, or the grammar itself when it has none.
fun keyByLanguage: Grammar -> (Language + Grammar) {
  { g: Grammar, k: Language + Grammar | (some g.lang and k = g.lang) or (no g.lang and k = g) }
}

// Mutant key: ignore the Language association.
fun keyByIdentity: Grammar -> (Language + Grammar) {
  { g: Grammar, k: Language + Grammar | k = g }
}

fun candPatterns[c: Candidate]: set Pattern {
  { p: Pattern | p.grammar in c.members }
}

// `buildCandidates`: the eligible grammars are partitioned into Candidates by key.
pred buildCandidates[elig: set Grammar, key: Grammar -> (Language + Grammar)] {
  all g: elig | one c: Candidate | g in c.members
  all c: Candidate | c.members in elig
  all c: Candidate, g, h: c.members | g.key = h.key
  all g, h: elig | g.key = h.key implies (all c: Candidate | g in c.members iff h in c.members)
}

// Source: .kiro/specs/region-discovery/requirements.md Requirement 3, criterion 2 (prose grammar is never a Candidate)
assert NoProseGrammarInCandidate {
  buildCandidates[nonProse, keyByLanguage] implies no (Candidate.members & proseGrammars)
}

// Mutant: every grammar is eligible, prose included.
// Source: .kiro/specs/region-discovery/requirements.md Requirement 3, criterion 2
assert MutantProseGrammarEligibleForCandidate {
  buildCandidates[Grammar, keyByLanguage] implies no (Candidate.members & proseGrammars)
}

// Source: .kiro/specs/region-discovery/requirements.md decision D3 (a Language is shared by grammars; an unassociated grammar is its own candidate)
assert LanguageSharedAndUnassociatedSingleton {
  buildCandidates[nonProse, keyByLanguage] implies {
    all g, h: nonProse | (some g.lang and g.lang = h.lang) implies (some c: Candidate | g + h in c.members)
    all g: nonProse | no g.lang implies (all c: Candidate | g in c.members implies c.members = g)
  }
}

// Mutant: candidates ignore the Language association.
// Source: .kiro/specs/region-discovery/requirements.md decision D3
assert MutantCandidatesIgnoreLanguage {
  buildCandidates[nonProse, keyByIdentity] implies {
    all g, h: nonProse | (some g.lang and g.lang = h.lang) implies (some c: Candidate | g + h in c.members)
    all g: nonProse | no g.lang implies (all c: Candidate | g in c.members implies c.members = g)
  }
}

sig EquivClass {
  owner: one Candidate,
  cmembers: some Pattern
}

fun sameShape: Pattern -> Pattern {
  { p, q: Pattern | p.shape = q.shape }
}

// Mutant equivalence: shape equality inside one grammar only.
fun sameShapeSameGrammar: Pattern -> Pattern {
  { p, q: Pattern | p.shape = q.shape and p.grammar = q.grammar }
}

// `assignClasses`: patterns of a Candidate are grouped by the equivalence relation.
pred assignClasses[same: Pattern -> Pattern] {
  all ec: EquivClass | ec.cmembers in candPatterns[ec.owner] and (all p, q: ec.cmembers | p -> q in same)
  all c: Candidate, p: candPatterns[c] | one ec: EquivClass | ec.owner = c and p in ec.cmembers
  all disj ec1, ec2: EquivClass | ec1.owner = ec2.owner implies
    (no p: ec1.cmembers, q: ec2.cmembers | p -> q in same)
}

// Diversity counts each class once (so classes of a Candidate equal its distinct shapes),
// and identical patterns of different grammars of one Candidate share a class.
pred classesPartitionByShape {
  all c: Candidate | #{ ec: EquivClass | ec.owner = c } = #candPatterns[c].shape
  all c: Candidate, p, q: candPatterns[c] | p.shape = q.shape implies
    (some ec: EquivClass | ec.owner = c and p + q in ec.cmembers)
}

// Source: .kiro/specs/region-discovery/requirements.md decision D4 and Requirement 4, criterion 4 (each class counts once)
assert AssignClassesPartitionsPatternsByShape {
  (buildCandidates[nonProse, keyByLanguage] and assignClasses[sameShape]) implies classesPartitionByShape
}

// Mutant: equivalence limited to one grammar, so identical patterns of two grammars split.
// Source: .kiro/specs/region-discovery/requirements.md decision D4
assert MutantAssignClassesSplitsAcrossGrammars {
  (buildCandidates[nonProse, keyByLanguage] and assignClasses[sameShapeSameGrammar]) implies classesPartitionByShape
}

// ============================================================================
// Part 2b: HostEvent, SpanHint, innermost span, Region labels
// ============================================================================

sig Label {}

// A host event's interior as full lines [hFirst, hEnd); empty when hEnd <= hFirst.
sig HostEvent {
  hFirst: one Idx,
  hEnd: one Idx,
  hUnclosed: one Bool,
  hLabel: lone Label
}

sig SpanHint {
  host: one HostEvent,
  spOrder: one Idx
}

sig Region {
  rFirst: one Idx,
  rEnd: one Idx,
  rLabel: lone Label
} {
  idxOrd/lt[rFirst, rEnd]
}

one sig HintConfig {
  boundaryHints: one Bool,
  boundaries: set Idx
}

fun spFirst[s: SpanHint]: Idx { s.host.hFirst }
fun spEnd[s: SpanHint]: Idx { s.host.hEnd }
fun spLen[s: SpanHint]: Int { spanLen[spFirst[s], spEnd[s]] }

pred spanCovers[s: SpanHint, l: Idx] {
  idxOrd/lte[spFirst[s], l]
  idxOrd/lt[l, spEnd[s]]
}

// `s` lies strictly inside `o` (contained and not equal).
pred spanNestedInside[s, o: SpanHint] {
  idxOrd/lte[spFirst[o], spFirst[s]]
  idxOrd/lte[spEnd[s], spEnd[o]]
  spFirst[s] != spFirst[o] or spEnd[s] != spEnd[o]
}

// Winner relations for the innermost span. Real: strictly shorter wins, earlier wins ties.
fun beatsReal: SpanHint -> SpanHint {
  { a, b: SpanHint | spLen[a] < spLen[b] or (spLen[a] = spLen[b] and idxOrd/lt[a.spOrder, b.spOrder]) }
}
fun beatsLongerWins: SpanHint -> SpanHint {
  { a, b: SpanHint | spLen[a] > spLen[b] or (spLen[a] = spLen[b] and idxOrd/lt[a.spOrder, b.spOrder]) }
}
fun beatsNoTiebreak: SpanHint -> SpanHint {
  { a, b: SpanHint | spLen[a] < spLen[b] }
}

// `innermostSpans` at line `l`: the span covering `l` that beats every other covering span.
fun innermostAt[l: Idx, beats: SpanHint -> SpanHint]: set SpanHint {
  { s: SpanHint | spanCovers[s, l] and
    (all o: SpanHint | (o != s and spanCovers[o, l]) implies s -> o in beats) }
}

pred distinctSpanOrders {
  all disj s1, s2: SpanHint | s1.spOrder != s2.spOrder
}

// Source: .kiro/specs/alloy-models/requirements.md Requirement 3, criterion 3 (innermost span: strictly shorter wins, earlier wins ties)
assert InnermostSpanUniqueWinner {
  distinctSpanOrders implies
    (all l: Idx | (some s: SpanHint | spanCovers[s, l]) implies one innermostAt[l, beatsReal])
}

// Mutant: no tie-break, so equal-length covering spans have no winner.
// Source: .kiro/specs/alloy-models/requirements.md Requirement 3, criterion 3
assert MutantInnermostNoTiebreakHasNoWinner {
  distinctSpanOrders implies
    (all l: Idx | (some s: SpanHint | spanCovers[s, l]) implies one innermostAt[l, beatsNoTiebreak])
}

// Source: .kiro/specs/region-hints/requirements.md decision D7 (for class hints the innermost span wins) and Requirement 4, criterion 5
assert InnermostSpanNeverOuterOfNested {
  distinctSpanOrders implies
    (all l: Idx, inner, outer: SpanHint |
      (spanCovers[inner, l] and spanNestedInside[inner, outer]) implies outer not in innermostAt[l, beatsReal])
}

// Mutant: longer span wins.
// Source: .kiro/specs/region-hints/requirements.md decision D7 and Requirement 4, criterion 5
assert MutantInnermostLongerWinsPicksOuter {
  distinctSpanOrders implies
    (all l: Idx, inner, outer: SpanHint |
      (spanCovers[inner, l] and spanNestedInside[inner, outer]) implies outer not in innermostAt[l, beatsLongerWins])
}

// `fromHostEvents`: a host event with an interior of at least one full line, and closed, yields one span.
pred fromHostEvents[requireClosed: Bool] {
  all h: HostEvent | (idxOrd/lt[h.hFirst, h.hEnd] and (requireClosed = False or h.hUnclosed = False))
    iff (one s: SpanHint | s.host = h)
  all disj s1, s2: SpanHint | s1.host != s2.host
}

// Boundaries are the span edges when `boundary_hints` is 1, and none otherwise.
pred boundaryRule {
  HintConfig.boundaryHints = True implies HintConfig.boundaries = (SpanHint.host.hFirst + SpanHint.host.hEnd)
  HintConfig.boundaryHints = False implies no HintConfig.boundaries
}

// Regions tile every line (the last Idx is the exclusive sentinel) and never straddle a boundary.
pred regionPartition {
  all l: Idx - idxOrd/last | one r: Region | idxOrd/lte[r.rFirst, l] and idxOrd/lt[l, r.rEnd]
  all r: Region, b: HintConfig.boundaries | not (idxOrd/lt[r.rFirst, b] and idxOrd/lt[b, r.rEnd])
}

// Label rule: a Region carries the label of the innermost span at its first line,
// when `boundary_hints` is 1 and the Region ends inside that span. `gate` and `endCheck`
// switch the two conditions (True = enforced).
pred labelRule[beats: SpanHint -> SpanHint, gate, endCheck: Bool] {
  all r: Region | {
    (some s: innermostAt[r.rFirst, beats] |
       (gate = False or HintConfig.boundaryHints = True) and
       (endCheck = False or idxOrd/lte[r.rEnd, spEnd[s]]))
    implies r.rLabel = innermostAt[r.rFirst, beats].host.hLabel
    else no r.rLabel
  }
}

pred hintTopology[beats: SpanHint -> SpanHint, gate, endCheck, requireClosed: Bool] {
  distinctSpanOrders
  fromHostEvents[requireClosed]
  boundaryRule
  regionPartition
  labelRule[beats, gate, endCheck]
}

// A labeled Region lies in the innermost span of its first line, which comes from a
// closed host event, with `boundary_hints` 1 and the Region ending inside the span.
pred labelProvenance {
  all r: Region | some r.rLabel implies (
    HintConfig.boundaryHints = True and
    some s: SpanHint | {
      s.host.hUnclosed = False
      spanCovers[s, r.rFirst]
      no o: SpanHint | spanCovers[o, r.rFirst] and spanNestedInside[o, s]
      r.rLabel = s.host.hLabel
      idxOrd/lte[r.rEnd, spEnd[s]]
    })
}

// Source: .kiro/specs/region-hints/requirements.md Requirement 5, criterion 1 (labels only inside the innermost span of the first line) and Requirement 3, criterion 5
assert RegionLabelInclusion {
  hintTopology[beatsReal, True, True, True] implies labelProvenance
}

// Mutant: the label ignores `boundary_hints`.
// Source: .kiro/specs/region-hints/requirements.md Requirement 3, criterion 5 (no labels while boundary_hints is 0)
assert MutantLabelIgnoresBoundaryHintsFlag {
  hintTopology[beatsReal, False, True, True] implies labelProvenance
}

// Mutant: the label comes from the outermost span of the first line.
// Source: .kiro/specs/region-hints/requirements.md Requirement 5, criterion 1 (innermost span of the first line)
assert MutantLabelFromOutermostSpan {
  hintTopology[beatsLongerWins, True, True, True] implies labelProvenance
}

// Mutant: spans are built from unclosed host events too.
// Source: .kiro/specs/region-hints/requirements.md Requirement 1, criterion 6 (an unclosed extent has no Interior)
assert MutantLabelFromUnclosedHost {
  hintTopology[beatsReal, True, True, False] implies labelProvenance
}

// The Region end check (`r.end_line <= sp.end`) is implied by the boundary rule: the
// label rule without it still never labels a Region that spills out of the span.
// Source: .kiro/specs/region-hints/requirements.md Requirement 3, criterion 2 (Regions split at the edges of every span)
assert RegionEndCheckImpliedByBoundaries {
  hintTopology[beatsReal, True, False, True] implies
    (all r: Region | some r.rLabel implies
      (some s: SpanHint | spanCovers[s, r.rFirst] and r.rLabel = s.host.hLabel and idxOrd/lte[r.rEnd, spEnd[s]]))
}

// Witness: nested spans with different labels; the Region at the inner span's first
// line takes the inner label.
// Source: .kiro/specs/region-hints/requirements.md decision D7 and Requirement 5, criterion 1
pred witnessNestedSpansSelectInner {
  hintTopology[beatsReal, True, True, True]
  HintConfig.boundaryHints = True
  some outer, inner: SpanHint, r: Region | {
    spanNestedInside[inner, outer]
    spanCovers[outer, inner.host.hFirst]
    some inner.host.hLabel
    some outer.host.hLabel
    inner.host.hLabel != outer.host.hLabel
    r.rFirst = inner.host.hFirst
    r.rLabel = inner.host.hLabel
  }
}

check EnclosingInnerThanStrictWeakOrder for 3 but 4 Event, 5 Idx, 5 Int
check MutantInnerThanNonStrictBreaksOrder for 3 but 3 Event, 4 Idx, 5 Int
check EnclosingProperContainmentIsInner for 3 but 3 Event, 5 Idx, 5 Int
check MutantInnerThanLongerWinsBreaksContainment for 3 but 2 Event, 4 Idx, 5 Int
check EnclosingTiebreakOrdersDistinctRegions for 3 but 3 Event, 5 Idx, 5 Int
check MutantInnerThanNoTiebreakLeavesTies for 3 but 2 Event, 4 Idx, 5 Int
run witnessUnclosedMasksClosed for 3 but 3 Event, 5 Idx, 5 Int
check ForwardStackHandlesCrossingAndUnclosed for 3 but 4 Event, 6 Idx, 5 Int
check MutantSinglePopStackReportsStaleExtent for 3 but 2 Event, 5 Idx, 5 Int
run witnessStackCorrectWithCrossingAndUnclosed for 3 but 3 Event, 6 Idx, 5 Int
check NoProseGrammarInCandidate for 4 but 3 Language, 3 PatternShape, 0 HostEvent, 0 SpanHint, 0 Region, 0 Label
check MutantProseGrammarEligibleForCandidate for 4 but 3 Language, 3 PatternShape, 0 HostEvent, 0 SpanHint, 0 Region, 0 Label
check LanguageSharedAndUnassociatedSingleton for 4 but 3 Language, 3 PatternShape, 0 HostEvent, 0 SpanHint, 0 Region, 0 Label
check MutantCandidatesIgnoreLanguage for 4 but 3 Language, 3 PatternShape, 0 HostEvent, 0 SpanHint, 0 Region, 0 Label
check AssignClassesPartitionsPatternsByShape for 4 but 3 Language, 3 PatternShape, 4 EquivClass, 0 HostEvent, 0 SpanHint, 0 Region, 0 Label
check MutantAssignClassesSplitsAcrossGrammars for 4 but 3 Language, 3 PatternShape, 4 EquivClass, 0 HostEvent, 0 SpanHint, 0 Region, 0 Label
check InnermostSpanUniqueWinner for 3 but 4 Idx, 3 SpanHint, 3 HostEvent, 5 Int
check MutantInnermostNoTiebreakHasNoWinner for 3 but 4 Idx, 3 SpanHint, 3 HostEvent, 5 Int
check InnermostSpanNeverOuterOfNested for 3 but 5 Idx, 3 SpanHint, 3 HostEvent, 5 Int
check MutantInnermostLongerWinsPicksOuter for 3 but 5 Idx, 2 SpanHint, 2 HostEvent, 5 Int
check RegionLabelInclusion for 3 but 5 Idx, 3 SpanHint, 3 HostEvent, 3 Region, 2 Label, 5 Int
check MutantLabelIgnoresBoundaryHintsFlag for 3 but 5 Idx, 2 SpanHint, 2 HostEvent, 3 Region, 2 Label, 5 Int
check MutantLabelFromOutermostSpan for 3 but 5 Idx, 2 SpanHint, 2 HostEvent, 3 Region, 2 Label, 5 Int
check MutantLabelFromUnclosedHost for 3 but 5 Idx, 2 SpanHint, 2 HostEvent, 3 Region, 2 Label, 5 Int
check RegionEndCheckImpliedByBoundaries for 3 but 5 Idx, 3 SpanHint, 3 HostEvent, 3 Region, 2 Label, 5 Int
run witnessNestedSpansSelectInner for 3 but 5 Idx, 2 SpanHint, 2 HostEvent, 3 Region, 2 Label, 5 Int
