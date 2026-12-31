// Alloy 6 model of LASP's balanced-region scan: the stack pass over a token
// stream that pairs brackets once per distinct spec, the owner/content
// attribution rule, the start rule, recovery for mismatched closers, and the
// item count. The real code is `src/parser/scan_index.zig` (buildBalanced,
// BalancedIndex.region, Region.items) and `src/parser/tokenizer.zig`
// (isTrivia); the model names those concepts but no code path or private spec path.
//
// What is modeled: a small ordered token stream (opener/closer of up to three
// distinct-text pairs, separator, word, trivia), one Spec (own pair + nest set),
// one forward stack pass with a stack snapshot per position (seq of opener
// positions), the owner rule, start rule, recovery, stray closers, and item
// count. The stack snapshot per position makes the pass state explicit at every
// step (like the reference's per-token walk) so the owner/close relations are
// derived from local step facts rather than from an opaque whole-trace oracle.
//
// What is not modeled: the tokenizer, `[blocks]`, same-text pairs. The model
// covers the distinct-text stack pass; the anchored same-text rule
// (open == close: first occurrence opens, next closes, no nesting) is covered
// by unit tests and the property test, not by this model. Terminator extents
// have no pair and are not modeled.
//
// Source-line rule: every `assert` and every `run`-invoked `pred` carries a
// `// Source:` comment within three lines above it citing a docs section or a
// docs/backlog.md entry, never a code path and never a private spec path or
// decision code.
// Mutant rule: a Mutant is one weakened rule whose check produces a
// counterexample; a Witness is a `run` that exhibits a named shape.

module lasp/balanced

open util/ordering[Pos] as posOrd

abstract sig Pair {}
one sig P1, P2, P3 extends Pair {}

abstract sig Role {}
one sig ROpen, RClose, RSep, RWord, RTrivia extends Role {}

one sig Spec {
  own: one Pair,
  nest: set Pair
}

sig Pos {
  role: one Role,
  pair: lone Pair,
  // Stack of opener positions after processing this token, bottom to top.
  stk: seq Pos
}

fact TokenWellFormed {
  all p: Pos | (p.role in ROpen + RClose) iff (some p.pair)
}

fun pairSet[]: set Pair { Spec.own + Spec.nest }

// Rule variants for the stack Mutants. A Mutant check turns exactly one on; the
// laws and the Witnesses run with both off (scope 0), so they see the real rule.
lone sig BadSinglePop {}
lone sig BadStrayPops {}

pred isOpener[p: Pos, pr: Pair] { p.role = ROpen and p.pair = pr }
pred isCloser[p: Pos, pr: Pair] { p.role = RClose and p.pair = pr }

fun stackBefore[p: Pos]: seq Pos {
  (p = posOrd/first) => (p.stk - p.stk) else (posOrd/prev[p]).stk
}

fun topOf[s: seq Pos]: lone Pos {
  (no s) => none else s[lastIdx[s]]
}

fun topPair[s: seq Pos]: lone Pair {
  (topOf[s]).pair
}

pred onStack[s: seq Pos, pr: Pair] {
  some i: s.inds | s[i].pair = pr
}

// Index of the nearest (topmost) open entry of pair pr in stack s.
pred isNearestOpen[s: seq Pos, i: Int, pr: Pair] {
  i in s.inds and s[i].pair = pr and no j: s.inds | j > i and s[j].pair = pr
}

// Stack after popping down to and including the nearest open of pr (prefix below it).
fun popTo[s: seq Pos, pr: Pair]: seq Pos {
  { k: Int, v: Pos | some i: s.inds | isNearestOpen[s, i, pr] and k in s.inds and k < i and s[k] = v }
}

fun dropTop[s: seq Pos]: seq Pos { (no s) => s else s.butlast }

// The four kinds of step, by token.
pred isStray[p: Pos] { p.role = RClose and p.pair in pairSet[] and not onStack[stackBefore[p], p.pair] }
pred isRecover[p: Pos] { p.role = RClose and p.pair in pairSet[] and onStack[stackBefore[p], p.pair] }
pred isPush[p: Pos] { p.role = ROpen and p.pair in pairSet[] }
pred isPlain[p: Pos] { not (p.role in ROpen + RClose and p.pair in pairSet[]) }

pred isTriviaPos[p: Pos] { p.role = RTrivia }
pred isSep[p: Pos] { p.role = RSep }

// A token is content of the current top when the top is an own-pair instance
// and the token is neither trivia nor a separator.
pred contentForTop[p: Pos, s: seq Pos] {
  some topOf[s] and topPair[s] = Spec.own and not isTriviaPos[p] and not isSep[p]
}

// The forward stack pass (distinct-text pairs), one step per position.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (pair set, recovery, stray closers, owner rule)
fact StackStep {
  all p: Pos | {
    let sb = stackBefore[p] | {
      // Stray closer: pair not on stack -> ignored (BadStrayPops: pops the top).
      isStray[p] implies p.stk = ((some BadStrayPops) => dropTop[sb] else sb)
      // Recovery/match: closer whose pair is on stack pops down to and closes that instance
      // (BadSinglePop: pops only the top, whatever its pair).
      isRecover[p] implies p.stk = ((some BadSinglePop) => dropTop[sb] else popTo[sb, p.pair])
      // Opener of a pair in the set pushes.
      isPush[p] implies p.stk = sb.add[p]
      // Any other token: not an opener/closer of the pair set.
      isPlain[p] implies p.stk = sb
    }
  }
}

// The stack before/after a position are well-formed: only openers of the pair set.
fact StackWellFormed {
  all p: Pos | all i: p.stk.inds | p.stk[i].role = ROpen and p.stk[i].pair in pairSet[]
}

// --- Derived relations ---

// The owner opener position of token p (the stack top at the moment of attribution).
// Opener: top before push. Closer that matches: top after pop. Stray closer / other: top before.
// A stray closer is ignored: it has no owner and is no one's content.
fun owner[p: Pos]: lone Pos {
  let sb = stackBefore[p] | {
    isPush[p] => topOf[sb]
    else isRecover[p] => topOf[popTo[sb, p.pair]]
    else isStray[p] => none
    else topOf[sb]
  }
}

// Own-pair opener positions (instances of the region's own pair).
fun ownOpens[]: set Pos { { p: Pos | p.role = ROpen and p.pair = Spec.own } }

// The entries a closer removes from the stack: those in the stack before it and not after it.
fun poppedBy[c: Pos]: set Pos { { o: Pos | o in elems[stackBefore[c]] and not o in elems[c.stk] } }

// A closer closes an own opener when that opener is the lowest entry it pops.
// Derived from the stack snapshots, so a wrong step shows up here.
pred closes[closer: Pos, opener: Pos] {
  closer.role = RClose
  closer.pair in pairSet[]
  opener in ownOpens[]
  opener in poppedBy[closer]
  no o: poppedBy[closer] | posOrd/lt[o, opener]
}

fun closeOf[opener: Pos]: lone Pos {
  { c: Pos | closes[c, opener] }
}

pred isClosed[opener: Pos] { some closeOf[opener] }

// A token is depth-1 content of an own-pair region when its owner is that
// opener and it is neither trivia nor a separator.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (owner rule)
pred contentOf[p: Pos, opener: Pos] {
  owner[p] = opener
  opener in ownOpens[]
  not isTriviaPos[p]
  not isSep[p]
}

// Separators attributed to an own-pair region at depth 1.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (owner rule)
pred sepOf[p: Pos, opener: Pos] {
  owner[p] = opener
  opener in ownOpens[]
  isSep[p]
}

fun sepCount[opener: Pos]: Int { # { p: Pos | sepOf[p, opener] } }
fun hasContent[opener: Pos]: set Pos { { p: Pos | contentOf[p, opener] } }

fun itemCount[opener: Pos]: Int {
  (no hasContent[opener]) implies 0 else plus[sepCount[opener], 1]
}

pred atOrAfter[p: Pos, from: Pos] { p = from or posOrd/lt[from, p] }

fun firstOwnOpenFrom[from: Pos]: lone Pos {
  { p: ownOpens[] | atOrAfter[p, from] and no q: ownOpens[] | atOrAfter[q, from] and posOrd/lt[q, p] }
}

// --- Start rule ---
// The start rule: if the match-last token is an own open, start at it; else
// the first own open at or after search_from.
// Source: docs/grammar-dsl.md "Count tables" (start rule)
fun startAt[matchLast: Pos, searchFrom: Pos]: lone Pos {
  (matchLast.role = ROpen and matchLast.pair = Spec.own) => matchLast else firstOwnOpenFrom[searchFrom]
}

// Plain depth-counter close for one own pair only (reference for "today preserved").
// Scans forward from opener; counts only own open/close tokens.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (one-pair behavior preserved)
pred depthClose[opener: Pos, closer: Pos] {
  opener in ownOpens[]
  closer.role = RClose and closer.pair = Spec.own
  posOrd/lt[opener, closer]
  let between = { p: Pos | posOrd/lt[opener, p] and posOrd/lt[p, closer] } |
    #(between & { p: Pos | p.role = ROpen and p.pair = Spec.own }) = #(between & { p: Pos | p.role = RClose and p.pair = Spec.own })
    and no c: Pos | c in between and c.role = RClose and c.pair = Spec.own and
      #( { p: Pos | posOrd/lt[opener, p] and posOrd/lt[p, c] and p.role = ROpen and p.pair = Spec.own } ) =
      #( { p: Pos | posOrd/lt[opener, p] and posOrd/lt[p, c] and p.role = RClose and p.pair = Spec.own } )
}

pred noOwnNested[] {
  no o: ownOpens[] | some owner[o] and owner[o].pair = Spec.own
}

// ---------------------------------------------------------------------------
// Laws
// ---------------------------------------------------------------------------

// Regions of one pair set nest or are disjoint.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (pairing/owner rule)
assert RegionsNestOrDisjoint {
  all disj a, b: ownOpens[] | {
    (isClosed[a] and isClosed[b]) implies (
      // disjoint: a closes before b opens or b closes before a opens
      (posOrd/lt[closeOf[a], b] or closeOf[a] = b)
      or (posOrd/lt[closeOf[b], a] or closeOf[b] = a)
      // nested: a inside b
      or (posOrd/lt[b, a] and posOrd/lt[closeOf[a], closeOf[b]])
      // nested: b inside a
      or (posOrd/lt[a, b] and posOrd/lt[closeOf[b], closeOf[a]])
    )
  }
}
check RegionsNestOrDisjoint for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Each token has at most one owner.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (owner rule)
assert OwnerUnique {
  all p: Pos | lone owner[p]
}
check OwnerUnique for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Separator and content attribution matches the owner rule.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (owner rule)
assert AttributionMatchesOwner {
  all p: Pos, o: ownOpens[] | {
    sepOf[p, o] iff (owner[p] = o and isSep[p])
    contentOf[p, o] iff (owner[p] = o and not isTriviaPos[p] and not isSep[p])
  }
}
check AttributionMatchesOwner for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Start rule picks the table's own open at tail when there is one, else the first after it.
// Source: docs/grammar-dsl.md "Count tables" (start rule)
assert StartRuleOwnOpenAtTail {
  all tail, searchFrom: Pos | {
    (tail.role = ROpen and tail.pair = Spec.own) implies startAt[tail, searchFrom] = tail
    not (tail.role = ROpen and tail.pair = Spec.own) implies startAt[tail, searchFrom] = firstOwnOpenFrom[searchFrom]
  }
}
check StartRuleOwnOpenAtTail for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Trivia is never content.
// Source: docs/grammar-dsl.md "Count tables" (trivia/items)
assert TriviaNeverContent {
  no p: Pos, o: ownOpens[] | isTriviaPos[p] and contentOf[p, o]
}
check TriviaNeverContent for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// With nest none and no own pair nested in itself, the close equals a plain depth-counter definition.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (one-pair behavior preserved)
assert OwnPairOnlyEqualsDepthCounter {
  (no Spec.nest and noOwnNested[]) implies
    (all o: ownOpens[] | {
      (some c: Pos | depthClose[o, c]) implies closeOf[o] = { c: Pos | depthClose[o, c] }
      (no c: Pos | depthClose[o, c]) implies no closeOf[o]
    })
}
check OwnPairOnlyEqualsDepthCounter for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// The recovery and stray-closer laws are predicates so a Mutant can assert the same body.
pred strayLaw[] {
  all p: Pos | isStray[p] implies no o: ownOpens[] | closes[p, o]
}

pred recoveryLaw[] {
  all p: Pos | isRecover[p] implies
    (all o: ownOpens[] | closes[p, o] iff some i: stackBefore[p].inds | stackBefore[p][i] = o and isNearestOpen[stackBefore[p], i, p.pair])
}

// A stray closer pairs with nothing.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (recovery/stray closers)
assert StrayCloserPairsNothing {
  strayLaw[]
}
check StrayCloserPairsNothing for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Recovery closes the nearest open of its pair.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (recovery/stray closers)
assert RecoveryClosesNearestOpen {
  recoveryLaw[]
}
check RecoveryClosesNearestOpen for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Opens above a recovered close stay unclosed.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (recovery/stray closers)
assert UnclosedAboveRecoveryStayUnclosed {
  all p: Pos | (p.role = RClose and p.pair in pairSet[] and onStack[stackBefore[p], p.pair]) implies
    (all i, j: stackBefore[p].inds | (isNearestOpen[stackBefore[p], j, p.pair] and i > j and stackBefore[p][i].pair = Spec.own) implies
      no closeOf[stackBefore[p][i]])
}
check UnclosedAboveRecoveryStayUnclosed for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Item count is 0 iff no content.
// Source: docs/grammar-dsl.md "Count tables" (trivia/items)
assert ItemsZeroIffNoContent {
  all o: ownOpens[] | (no hasContent[o] implies itemCount[o] = 0) and (itemCount[o] = 0 implies no hasContent[o])
}
check ItemsZeroIffNoContent for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// ---------------------------------------------------------------------------
// Mutants (each should produce a counterexample)
// ---------------------------------------------------------------------------

// Mutant: single pop instead of recovery. The step rule is a changed copy (BadSinglePop:
// a matching closer pops only the stack top); the recovery law is asserted over it.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (recovery/stray closers)
assert MutantSinglePopNoRecovery {
  recoveryLaw[]
}
check MutantSinglePopNoRecovery for 7 but 3 Pair, 7 Pos, 5 Int, exactly 1 BadSinglePop, 0 BadStrayPops

// Mutant: a stray closer pops the stack top (BadStrayPops); the stray-closer law is asserted over it.
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (recovery/stray closers)
assert MutantStrayCloserPops {
  strayLaw[]
}
check MutantStrayCloserPops for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, exactly 1 BadStrayPops

// Outcome of a start: the facts a count or extent reads from the region it starts.
pred sameOutcome[a: lone Pos, b: lone Pos] {
  (some a iff some b)
  all x: a, y: b | {
    closeOf[x] = closeOf[y]
    sepCount[x] = sepCount[y]
    (some hasContent[x]) iff (some hasContent[y])
  }
}

// Mutant: the own open at the match's last token is ignored (the search starts after it).
fun badStartAt[matchLast: Pos, searchFrom: Pos]: lone Pos { firstOwnOpenFrom[searchFrom] }
// Source: docs/grammar-dsl.md "Count tables" (start rule)
assert MutantStartAfterTail {
  all tail, searchFrom: Pos | sameOutcome[badStartAt[tail, searchFrom], startAt[tail, searchFrom]]
}
// Own scope: the counterexample needs two positions; the laws above keep the larger shared scope.
check MutantStartAfterTail for 4 but 3 Pair, 4 Pos, 4 Int, 0 BadSinglePop, 0 BadStrayPops

// Mutant: trivia counted as content.
pred badContentOf[p: Pos, opener: Pos] {
  owner[p] = opener
  opener in ownOpens[]
  not isSep[p]
}

// Source: docs/grammar-dsl.md "Count tables" (trivia/items)
assert MutantTriviaIsContent {
  all o: ownOpens[] | (some { p: Pos | badContentOf[p, o] }) iff (some hasContent[o])
}
check MutantTriviaIsContent for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Mutant: nested pairs not nested (a separator inside a nested pair is attributed to the
// closed outer own region too).
// Source: docs/grammar-dsl.md "Bracket pairs and regions" (pair set/nest)
assert MutantNestedPairsFlat {
  all o: ownOpens[] | no p: Pos | isSep[p] and (some n: Pos |
      n.role = ROpen and n.pair in Spec.nest and n.pair != Spec.own and owner[p] = n and
      posOrd/lt[o, n] and posOrd/lt[n, p] and (some c: Pos | closes[c, o] and posOrd/lt[p, c]))
}
check MutantNestedPairsFlat for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Mutant: a nested opener not counted as content.
pred badContentNoNestedOpen[p: Pos, opener: Pos] {
  owner[p] = opener
  opener in ownOpens[]
  not isTriviaPos[p]
  not isSep[p]
  not (p.role = ROpen and p.pair in pairSet[])
}

// Source: docs/grammar-dsl.md "Bracket pairs and regions" (owner rule)
assert MutantNestedOpenNotContent {
  all o: ownOpens[] | (some { p: Pos | badContentNoNestedOpen[p, o] }) iff (some hasContent[o])
}
check MutantNestedOpenNotContent for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// ---------------------------------------------------------------------------
// Witnesses
// ---------------------------------------------------------------------------

// Source: docs/grammar-dsl.md "Bracket pairs and regions" (pair set/nest)
pred witnessNestedSquareHidesSeparator {
  some disj p0, p1, p2, p3, p4: Pos | {
    posOrd/first = p0
    p0.role = ROpen and p0.pair = Spec.own
    p1.role = ROpen and p1.pair != Spec.own and p1.pair in pairSet[]
    p2.role = RSep
    p3.role = RClose and p3.pair = p1.pair
    p4.role = RClose and p4.pair = Spec.own
    posOrd/next[p0] = p1 and posOrd/next[p1] = p2 and posOrd/next[p2] = p3 and posOrd/next[p3] = p4
    sepCount[p0] = 0
    some hasContent[p0]
    closes[p4, p0]
  }
}
run witnessNestedSquareHidesSeparator for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Source: docs/grammar-dsl.md "Bracket pairs and regions" (recovery/stray closers)
pred witnessStrayCloser {
  some disj p0, p1, p2: Pos | {
    posOrd/first = p0
    p0.role = ROpen and p0.pair = Spec.own
    p1.role = RClose and p1.pair != Spec.own and not onStack[stackBefore[p1], p1.pair]
    p2.role = RClose and p2.pair = Spec.own
    posOrd/next[p0] = p1 and posOrd/next[p1] = p2
    closes[p2, p0]
  }
}
run witnessStrayCloser for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Source: docs/grammar-dsl.md "Bracket pairs and regions" (recovery/stray closers)
pred witnessRecovery {
  some disj p0, p1, p2: Pos | {
    posOrd/first = p0
    p0.role = ROpen and p0.pair = Spec.own
    p1.role = ROpen and p1.pair != Spec.own and p1.pair in pairSet[]
    p2.role = RClose and p2.pair = Spec.own
    posOrd/next[p0] = p1 and posOrd/next[p1] = p2
    closes[p2, p0]
    no closeOf[p1]
  }
}
run witnessRecovery for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Source: docs/grammar-dsl.md "Count tables" (trivia/items)
pred witnessTriviaOnly {
  some disj p0, p1, p2: Pos | {
    posOrd/first = p0
    p0.role = ROpen and p0.pair = Spec.own
    p1.role = RTrivia
    p2.role = RClose and p2.pair = Spec.own
    posOrd/next[p0] = p1 and posOrd/next[p1] = p2
    no hasContent[p0]
    itemCount[p0] = 0
  }
}
run witnessTriviaOnly for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Source: docs/grammar-dsl.md "Count tables" (start rule)
pred witnessTailOnOwnOpen {
  some tail, searchFrom: Pos | {
    tail.role = ROpen and tail.pair = Spec.own
    searchFrom != tail
    startAt[tail, searchFrom] = tail
  }
}
run witnessTailOnOwnOpen for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops

// Source: docs/grammar-dsl.md "Bracket pairs and regions" (owner rule)
pred witnessOwnPairNestedInOwn {
  some disj p0, p1, p2, p3: Pos | {
    posOrd/first = p0
    p0.role = ROpen and p0.pair = Spec.own
    p1.role = ROpen and p1.pair = Spec.own
    p2.role = RClose and p2.pair = Spec.own
    p3.role = RClose and p3.pair = Spec.own
    posOrd/next[p0] = p1 and posOrd/next[p1] = p2 and posOrd/next[p2] = p3
    closes[p2, p1]
    closes[p3, p0]
    contentOf[p1, p0]
    contentOf[p2, p0]
    itemCount[p0] = 1
  }
}
run witnessOwnPairNestedInOwn for 7 but 3 Pair, 7 Pos, 5 Int, 0 BadSinglePop, 0 BadStrayPops
