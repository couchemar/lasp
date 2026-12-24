// Alloy 6 model of LASP's pairing law in nested-word terms: an opener token is
// a call, a closer a return, a closer with no opener of its pair a pending
// return, an unclosed instance a pending call. It covers pairs with several
// opener texts and one closer, the anchor (same-text) law, the start rule, the
// scope query and the pairing identity (owner pair plus nest set, never the
// separator). The model states the law over atoms; it cites no code path.
//
// What is modeled: a small ordered token stream (texts and trivia), a registry
// of pairs (Nested: 1 to 3 opener texts and one closer; Anchor: one anchor
// text), one Spec (owner pair, nest set, scope pair, separator), one forward
// stack pass with a snapshot per position, the anchor instances, and the
// derived relations owner, closes, pendingCall, pendingReturn, content,
// separators, item count, start rule and scope. Two stacks exist only for
// checks that need them: SpecAlt repeats the stack pass under a second
// separator (the pairing identity law), and the scope-stack Mutant keeps a
// block-only stack (the shared-closer scope bug).
//
// What is not modeled: the tokenizer (a position's text is an atom, not
// bytes), terminator extents (they have no pair), and string spans. A pair has
// at most 3 opener texts; the bounds state that.
//
// Source-line rule: every `assert` and every `run`-invoked `pred` carries a
// `// Source:` comment within three lines above it citing a docs section or a
// docs/backlog.md entry, never a code path and never a private spec path.
// Mutant rule: a Mutant is one changed rule behind a flag whose check produces
// a counterexample to the law it names; a Witness is a `run` that exhibits a
// named shape. A command turns on at most one flag (`1 Flag`) or none (`0 Flag`).
// Bounds: every command states its scope, and its `seq` bound equals its Pos
// bound, so a stack can hold every position (a shorter sequence bound would
// silently drop a push).

module lasp/pairing

open util/ordering[Pos] as posOrd

// ---- vocabulary -------------------------------------------------------------

// Texts are atoms, so several openers of one pair and an anchor are told apart
// without modeling bytes.
abstract sig Text {}
one sig T1, T2, T3, T4, T5 extends Text {}

sig Trivia {}

abstract sig Shape {}
one sig Nested, Anchor extends Shape {}

sig Pair {
  shape: one Shape,
  openers: set Text,
  closer: lone Text,
  anchor: lone Text
}

one sig Spec {
  owner: one Pair,
  nest: set Pair,
  // The pair the block question designates.
  scope: lone Pair,
  // The count's separator: a question parameter.
  sep: lone Text
}

// The same question under a second separator: it differs from Spec in the
// separator only, and carries its own stack pass.
lone sig SpecAlt {
  altSep: lone Text,
  altStk: Pos -> Int -> Pos
}

sig Pos {
  text: lone Text,
  trivia: lone Trivia,
  // Stack of opener positions after processing this token, bottom to top.
  stk: seq Pos,
}

// ---- rule variants ----------------------------------------------------------

// A Mutant check turns exactly one flag on (`1 Flag`); a law or Witness turns
// none on (`0 Flag`).
abstract sig Flag {}

// A matching closer pops only the top entry.
lone sig BadSinglePop extends Flag {}
// A closer with no entry of its pair pops the top entry.
lone sig BadStrayPops extends Flag {}
// Each opener text is its own pair identity: a pair's closer is attached to one
// of its opener texts (the bound text), so it closes only entries pushed by that
// text and treats entries of the pair's other opener texts as foreign.
lone sig BadOpenerTextIsPair extends Flag { bound: set Text }
// An anchor text pushes.
lone sig BadAnchorPushes extends Flag {}
// The separator pops the top entry.
lone sig BadSeparatorPops extends Flag {}
// A closer closes the bottom-most entry of its pair and leaves the entries above it.
lone sig BadFifoPairs extends Flag {}
// A separator inside a nested instance is credited to the owner.
lone sig BadNestFlat extends Flag {}
// A closer is credited to the instance it ends.
lone sig BadCloserIsContent extends Flag {}
// The start instance ignores the opener the match's last token ends on.
lone sig BadStartAfterTail extends Flag {}
// The scope at an opener is the instance below it.
lone sig BadScopeIgnoresOwnLast extends Flag {}
// The scope stack tracks one opener text of the scope pair, and a closer of the
// scope pair pops its top whatever opened the entry it closes.
lone sig BadScopeOuterPops extends Flag { tracked: set Text, sstk: Pos -> Int -> Pos }

// ---- registry facts ---------------------------------------------------------

fun pairTexts[p: Pair]: set Text { p.openers + p.closer + p.anchor }

fact RegistryWellFormed {
  // No text belongs to two pairs.
  all disj p, q: Pair | no pairTexts[p] & pairTexts[q]
  // An opener never equals its pair's closer.
  all p: Pair | no p.openers & p.closer
  // Shape rules.
  all p: Pair | {
    p.shape = Nested implies (some p.openers and #p.openers <= 3 and one p.closer and no p.anchor)
    p.shape = Anchor implies (no p.openers and no p.closer and one p.anchor)
  }
  // The owner is never in its own nest set.
  Spec.owner not in Spec.nest
  // An anchor pair is never in a nest set.
  all p: Pair | p.shape = Anchor implies p not in Spec.nest
  // A separator is never a structural text.
  all p: Pair | Spec.sep not in pairTexts[p]
  all a: SpecAlt, p: Pair | a.altSep not in pairTexts[p]
  // The block question's designated pair is tracked by the pairing.
  some Spec.scope implies Spec.scope in pairSet[]
}

fact PositionsWellFormed {
  // A position has a text or is trivia, never both.
  all p: Pos | not ((some p.text) iff (some p.trivia))
}

fact FlagChoices {
  // The bound text is one opener text of each pair that has openers.
  all b: BadOpenerTextIsPair | {
    b.bound in Pair.openers
    all pr: Pair | some pr.openers implies one (b.bound & pr.openers)
  }
  // The scope stack tracks one opener text of the scope pair.
  all b: BadScopeOuterPops | some Spec.scope and one b.tracked and b.tracked in Spec.scope.openers
}

// ---- stack helpers ----------------------------------------------------------

fun pairSet[]: set Pair { Spec.owner + Spec.nest }

fun stackBeforeK[k: Pos -> Int -> Pos, p: Pos]: seq Pos {
  (p = posOrd/first) => (p.k - p.k) else (posOrd/prev[p]).k
}

fun stackBefore[p: Pos]: seq Pos { stackBeforeK[stk, p] }

fun topOf[s: seq Pos]: lone Pos { (no s) => none else s[lastIdx[s]] }

// The pair of a position's text, if any.
fun pairOf[p: Pos]: lone Pair { { pr: Pair | some p.text and p.text in pairTexts[pr] } }

// A stack entry that a closer of pair pr can close under the rule in force.
pred matchesPair[e: Pos, pr: Pair] {
  pairOf[e] = pr
  some BadOpenerTextIsPair implies e.text in BadOpenerTextIsPair.bound
}

pred onStack[s: seq Pos, pr: Pair] {
  some i: s.inds | matchesPair[s[i], pr]
}

// Index of the nearest (topmost) entry of pr that the rule in force can close.
pred isNearestOpen[s: seq Pos, i: Int, pr: Pair] {
  i in s.inds and matchesPair[s[i], pr] and no j: s.inds | j > i and matchesPair[s[j], pr]
}

// The specification of "nearest": the topmost entry of the pair, whichever
// opener text pushed it.
pred isNearestOfPair[s: seq Pos, i: Int, pr: Pair] {
  i in s.inds and pairOf[s[i]] = pr and no j: s.inds | j > i and pairOf[s[j]] = pr
}

// Index of the bottom-most entry of pr.
fun lowestIdx[s: seq Pos, pr: Pair]: lone Int {
  { i: s.inds | matchesPair[s[i], pr] and no j: s.inds | j < i and matchesPair[s[j], pr] }
}

// Stack after popping down to and including the nearest open of pr.
fun popTo[s: seq Pos, pr: Pair]: seq Pos {
  { k: Int, v: Pos | some i: s.inds | isNearestOpen[s, i, pr] and k in s.inds and k < i and s[k] = v }
}

// Stack without the entry at index i; the entries above it move down.
fun removeAt[s: seq Pos, i: Int]: seq Pos {
  { k: Int, v: Pos | (k in s.inds and k < i and s[k] = v) or (k in s.inds and k >= i and some n: s.inds | n = plus[k, 1] and s[n] = v) }
}

fun dropTop[s: seq Pos]: seq Pos { (no s) => s else s.butlast }

// ---- the token roles --------------------------------------------------------

pred isOpenerOf[p: Pos, pr: Pair] { some p.text and p.text in pr.openers and pr in pairSet[] }
pred isCloserOf[p: Pos, pr: Pair] { some p.text and p.text = pr.closer and pr in pairSet[] }

pred isPush[p: Pos] { some pr: pairSet[] | isOpenerOf[p, pr] }
pred isStrayIn[sb: seq Pos, p: Pos] { some pr: pairSet[] | isCloserOf[p, pr] and not onStack[sb, pr] }
pred isRecoverIn[sb: seq Pos, p: Pos] { some pr: pairSet[] | isCloserOf[p, pr] and onStack[sb, pr] }
pred isStray[p: Pos] { isStrayIn[stackBefore[p], p] }
pred isRecover[p: Pos] { isRecoverIn[stackBefore[p], p] }

pred isAnchorOcc[p: Pos] { some pr: Pair | pr.shape = Anchor and some p.text and p.text = pr.anchor }
pred isTriviaPos[p: Pos] { some p.trivia }
pred isSepOf[p: Pos, sp: lone Text] { some p.text and p.text = sp }
pred isSep[p: Pos] { isSepOf[p, Spec.sep] }

fun pairOfCloser[p: Pos]: lone Pair { { pr: pairSet[] | isCloserOf[p, pr] } }

// ---- the stack step ---------------------------------------------------------

// The pair set is the owner plus the nest set. An opener of it pushes. A closer
// whose pair has an entry on the stack pops down to and including the topmost
// entry of that pair. A closer with no entry of its pair leaves the stack
// unchanged (pending return). Trivia and other texts leave it unchanged. At end
// of input the entries left are pending calls. The separator is a parameter of
// the step, so the same rule runs under two separators.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
fun stepAt[sb: seq Pos, p: Pos, sp: lone Text]: seq Pos {
  isPush[p] => sb.add[p]
  else isRecoverIn[sb, p] => recoverStep[sb, pairOfCloser[p]]
  else (some BadAnchorPushes and isAnchorOcc[p]) => sb.add[p]
  else (some BadSeparatorPops and isSepOf[p, sp]) => dropTop[sb]
  else (some BadStrayPops and isStrayIn[sb, p]) => dropTop[sb]
  else sb
}

// The recovery step, with the Mutant rule variants.
fun recoverStep[s: seq Pos, pr: Pair]: seq Pos {
  (some BadSinglePop) => dropTop[s]
  else (some BadFifoPairs) => removeAt[s, lowestIdx[s, pr]]
  else popTo[s, pr]
}

fact StackStep {
  all p: Pos | p.stk = stepAt[stackBefore[p], p, Spec.sep]
}

fact StackStepAlt {
  all a: SpecAlt, p: Pos | p.(a.altStk) = stepAt[stackBeforeK[a.altStk, p], p, a.altSep]
}

// Every stack entry is an opener position of the pair set (the Mutant rules
// may break this on purpose).
fact StackWellFormed {
  no Flag implies all p: Pos | all i: p.stk.inds | isPush[p.stk[i]]
}

// ---- the scope stack of the shared-closer Mutant ---------------------------

fact ScopeStackStep {
  all b: BadScopeOuterPops, p: Pos | {
    let sb = ((p = posOrd/first) => (p.(b.sstk) - p.(b.sstk)) else (posOrd/prev[p]).(b.sstk)) |
      p.(b.sstk) = (
        (some p.text and p.text in b.tracked) => sb.add[p]
        else (some p.text and p.text = Spec.scope.closer) => dropTop[sb]
        else sb)
  }
}

// ---- anchor instances (derived without the stack) --------------------------

// The next occurrence of the same anchor text after `o`.
fun anchorNext[o: Pos]: lone Pos {
  { c: Pos | some pr: Pair | pr.shape = Anchor and o.text = pr.anchor and c.text = pr.anchor
      and posOrd/lt[o, c]
      and no m: Pos | m.text = pr.anchor and posOrd/lt[o, m] and posOrd/lt[m, c] }
}

// The occurrence of occurrence k closes at occurrence k+1; the last is unclosed.
fun anchorClose[o: Pos]: lone Pos { anchorNext[o] }

// ---- derived relations -----------------------------------------------------

// The owner opener position of token p (the stack top at the moment of
// attribution). Opener: top before push. Closer that matches: top after pop.
// Stray closer: none. Other: top before.
fun topOfPopped[sb: seq Pos, p: Pos]: lone Pos {
  { x: Pos | some pr: pairSet[] | isCloserOf[p, pr] and onStack[sb, pr] and topOf[popTo[sb, pr]] = x }
}

// The entry a closer closes: the nearest entry of its pair.
fun nearestClosed[sb: seq Pos, p: Pos]: lone Pos {
  { x: Pos | some pr: pairSet[], i: sb.inds | isCloserOf[p, pr] and isNearestOpen[sb, i, pr] and sb[i] = x }
}

// The topmost own-pair entry: the owner a flat attribution would pick.
fun topOwnOf[s: seq Pos]: lone Pos {
  { e: Pos | some i: s.inds | s[i] = e and pairOf[e] = Spec.owner and no j: s.inds | j > i and pairOf[s[j]] = Spec.owner }
}

fun ownerK[k: Pos -> Int -> Pos, p: Pos]: lone Pos {
  let sb = stackBeforeK[k, p] | {
    isPush[p] => topOf[sb]
    else isRecoverIn[sb, p] => ((some BadCloserIsContent) => nearestClosed[sb, p] else topOfPopped[sb, p])
    else isStrayIn[sb, p] => none
    else (some BadNestFlat) => topOwnOf[sb]
    else topOf[sb]
  }
}

fun owner[p: Pos]: lone Pos { ownerK[stk, p] }

// Own-pair opener positions.
fun ownOpens[]: set Pos { { p: Pos | isPush[p] and pairOf[p] = Spec.owner } }

// The entries a closer removes from the stack: those in the stack before it and
// not after it.
fun poppedByK[k: Pos -> Int -> Pos, c: Pos]: set Pos {
  { o: Pos | o in elems[stackBeforeK[k, c]] and not o in elems[c.k] }
}

// A closer closes an opener of its own pair when that opener is the lowest
// entry it pops.
pred closesK[k: Pos -> Int -> Pos, c: Pos, o: Pos] {
  some pairOf[o]
  some c.text and c.text = pairOf[o].closer
  pairOf[o] in pairSet[]
  o in poppedByK[k, c]
  no x: poppedByK[k, c] | posOrd/lt[x, o]
}

pred closes[c: Pos, o: Pos] { closesK[stk, c, o] and o in ownOpens[] }

fun poppedBy[c: Pos]: set Pos { poppedByK[stk, c] }

fun closeOf[opener: Pos]: lone Pos { { c: Pos | closes[c, opener] } }

pred isClosed[opener: Pos] { some closeOf[opener] }

// An own opener with no closer is a pending call (unclosed instance).
fun pendingCallK[k: Pos -> Int -> Pos]: set Pos { { o: ownOpens[] | no c: Pos | closesK[k, c, o] } }

fun pendingCall[]: set Pos { pendingCallK[stk] }

// A closer with no entry of its pair is a pending return (stray).
fun pendingReturn[]: set Pos { { c: Pos | isStray[c] } }

// The first position after o at which o is no longer on the stack.
fun leavesAt[o: Pos]: lone Pos {
  { q: Pos | posOrd/gt[q, o] and not o in elems[q.stk]
      and no m: Pos | posOrd/gt[m, o] and posOrd/lt[m, q] and not o in elems[m.stk] }
}

// The end of an instance's extent: its closer, or the last position when unclosed.
fun extentEnd[o: Pos]: Pos { (some closeOf[o]) => closeOf[o] else posOrd/last }

// Depth-1 content of an own-pair instance: its owner is that opener and it is
// neither trivia nor a separator.
pred contentOf[p: Pos, opener: Pos] {
  owner[p] = opener
  opener in ownOpens[]
  not isTriviaPos[p]
  not isSep[p]
}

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

// The count questions with the separator as a parameter.
fun sepCountOf[opener: Pos, s: lone Text]: Int { # { p: Pos | owner[p] = opener and some p.text and p.text = s } }
fun itemCountOf[opener: Pos, s: lone Text]: Int { (no hasContent[opener]) implies 0 else plus[sepCountOf[opener, s], 1] }

// ---- start rule -------------------------------------------------------------

pred atOrAfter[p: Pos, from: Pos] { p = from or posOrd/lt[from, p] }

fun firstOwnOpenFrom[from: Pos]: lone Pos {
  { p: ownOpens[] | atOrAfter[p, from] and no q: ownOpens[] | atOrAfter[q, from] and posOrd/lt[q, p] }
}

// The start instance is the one the match's last token opens, else the first
// owner opener at or after the search point.
fun startAt[matchLast: Pos, searchFrom: Pos]: lone Pos {
  (isPush[matchLast] and pairOf[matchLast] = Spec.owner and no BadStartAfterTail) => matchLast else firstOwnOpenFrom[searchFrom]
}

// ---- scope query ------------------------------------------------------------

// The topmost entry of the scope pair on a stack. The scope pair is in the pair
// set, so the main stack filtered to scope entries is the block question's own
// stack over the scope pair with an empty nest set.
fun scopeAtIn[s: seq Pos]: lone Pos {
  { e: Pos | some i: s.inds | s[i] = e and pairOf[e] = Spec.scope
      and no j: s.inds | j > i and pairOf[s[j]] = Spec.scope }
}

// The scope at a position under the rule in force.
fun scopeAt[p: Pos]: lone Pos {
  (some BadScopeIgnoresOwnLast) => scopeAtIn[stackBefore[p]]
  else (some BadScopeOuterPops) => topOf[p.(BadScopeOuterPops.sstk)]
  else scopeAtIn[p.stk]
}

// Instances of the scope pair that enclose p, by extent: opened at or before p
// and still open at p (the instance leaves the stack at its closer, which no
// longer encloses itself).
fun enclosing[p: Pos]: set Pos {
  { o: Pos | isPush[o] and pairOf[o] = Spec.scope and atOrAfter[p, o]
      and (no leavesAt[o] or posOrd/lt[p, leavesAt[o]]) }
}

fun latestEnclosing[p: Pos]: lone Pos { { o: enclosing[p] | no x: enclosing[p] | posOrd/gt[x, o] } }

// ---------------------------------------------------------------------------
// Laws (each as a predicate, so a Mutant can assert the same body)
// ---------------------------------------------------------------------------

pred nestLaw[] {
  all disj a, b: ownOpens[] | (isClosed[a] and isClosed[b]) implies (
    (posOrd/lt[closeOf[a], b] or closeOf[a] = b)
    or (posOrd/lt[closeOf[b], a] or closeOf[b] = a)
    or (posOrd/lt[b, a] and posOrd/lt[closeOf[a], closeOf[b]])
    or (posOrd/lt[a, b] and posOrd/lt[closeOf[b], closeOf[a]])
  )
}

pred strayLaw[] {
  all p: Pos | isStray[p] implies (p.stk = stackBefore[p] and no o: ownOpens[] | closes[p, o])
}

pred recoveryLaw[] {
  all p: Pos | isRecover[p] implies
    (all o: ownOpens[] | closes[p, o] iff some i: stackBefore[p].inds | stackBefore[p][i] = o and isNearestOfPair[stackBefore[p], i, pairOf[p]])
}

// The extent of an instance is its opener to its closer, or to the last
// position when it has no closer. Content lies inside the extent and never
// includes the closer. An own opener still on the stack at the last position is
// a pending call and stayed on the stack at every position from its opener on.
pred extentLaw[] {
  all o: ownOpens[], p: Pos | contentOf[p, o] implies (
    posOrd/gt[p, o] and posOrd/lte[p, extentEnd[o]] and (some closeOf[o] implies posOrd/lt[p, closeOf[o]])
  )
  all o: ownOpens[] & elems[posOrd/last.stk] | o in pendingCall[] and
    (all p: Pos | atOrAfter[p, o] implies o in elems[p.stk])
}

// An opener of a nest-set pair at depth 1 is content of the owner's instance
// and lies inside its extent. A separator credited to an owner instance is not
// inside a nested instance: every nest-set instance opened between the owner
// opener and the separator has already left the stack.
pred contentLaw[] {
  all p: Pos, x: ownOpens[] | (isPush[p] and pairOf[p] in Spec.nest and owner[p] = x) implies (
    contentOf[p, x] and posOrd/gt[p, x] and (some closeOf[x] implies posOrd/lt[p, closeOf[x]])
  )
  all p: Pos, o: ownOpens[] | sepOf[p, o] implies (
    all n: Pos | (isPush[n] and pairOf[n] in Spec.nest and posOrd/gt[n, o] and posOrd/lt[n, p]) implies
      (some leavesAt[n] and posOrd/lt[leavesAt[n], p])
  )
}

// An anchor text never changes the stack. Of two occurrences of one anchor
// text, the earlier instance is closed at or before the later occurrence (the
// instances chain and overlap only at endpoints), and the later instance never
// lies inside the earlier one (they never nest).
pred anchorLaw[] {
  all p: Pos | isAnchorOcc[p] implies p.stk = stackBefore[p]
  all a, b: Pos | (isAnchorOcc[a] and isAnchorOcc[b] and a.text = b.text and posOrd/lt[a, b]) implies {
    some anchorClose[a] and posOrd/lte[anchorClose[a], b]
    not (some anchorClose[b] and posOrd/lt[anchorClose[b], anchorClose[a]])
  }
}

pred startLaw[] {
  all tail, from: Pos | {
    some startAt[tail, from] implies startAt[tail, from] in ownOpens[]
    (isPush[tail] and pairOf[tail] = Spec.owner) implies (startAt[tail, from] = tail and topOf[tail.stk] = tail)
    not (isPush[tail] and pairOf[tail] = Spec.owner) implies
      (all q: ownOpens[] | atOrAfter[q, from] implies (some startAt[tail, from] and atOrAfter[q, startAt[tail, from]]))
    some startAt[tail, from] and not (isPush[tail] and pairOf[tail] = Spec.owner) implies atOrAfter[startAt[tail, from], from]
  }
}

// The pairing under a second separator is the same pairing: stack snapshots,
// closes, owner and pending calls are equal. Only sepOf and itemCount read the
// separator.
pred sepLaw[] {
  all a: SpecAlt | {
    all p: Pos | p.stk = p.(a.altStk)
    all c, o: Pos | closesK[stk, c, o] iff closesK[a.altStk, c, o]
    all p: Pos | ownerK[stk, p] = ownerK[a.altStk, p]
    pendingCallK[stk] = pendingCallK[a.altStk]
  }
}

pred scopeLaw[] {
  all p: Pos | scopeAt[p] = latestEnclosing[p]
}

pred scopeOwnLaw[] {
  all p: Pos | (some p.text and some Spec.scope and p.text in Spec.scope.openers) implies scopeAt[p] = p
}

// Two closed nested-pair instances are disjoint or one contains the other.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert InstancesNestOrDisjoint { nestLaw[] }
check InstancesNestOrDisjoint for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// A closer with no entry of its pair closes nothing and changes no stack. The
// law restates the stray step; it is meaningful because Mutants flip that step.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert PendingReturnIgnored { strayLaw[] }
check PendingReturnIgnored for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// A closer closes the topmost entry of its own pair, whichever opener text pushed it.
// The law restates the recovery step; it is meaningful because Mutants flip that step.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert RecoveryClosesNearestOfItsPair { recoveryLaw[] }
check RecoveryClosesNearestOfItsPair for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// An instance with no closer runs to the last position, and content never
// includes the instance's closer.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert PendingCallRunsToEnd { extentLaw[] }
check PendingCallRunsToEnd for 7 but 4 Pair, 5 Text, 7 Pos, 5 Int, 7 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// An opener of a nest-set pair is content of the owner's instance, and a
// separator inside a nested instance is not the owner's.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I13
assert NestedPairIsContentOfOwner { contentLaw[] }
check NestedPairIsContentOfOwner for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Anchor instances chain, overlap only at endpoints and never nest, and an
// anchor text never pushes.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I17
assert AnchorInstancesChainAndNeverNest { anchorLaw[] }
check AnchorInstancesChainAndNeverNest for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// The start instance is the one the match's last token opens, else the first
// owner opener at or after the search point.
// Source: docs/grammar-dsl.md "Count tables" (start rule), invariant I26
assert StartRuleOwnerOpenAtTail { startLaw[] }
check StartRuleOwnerOpenAtTail for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// The separator is a question parameter, not part of the pairing.
// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I25
assert PairingIgnoresSeparator { sepLaw[] }
check PairingIgnoresSeparator for 5 but 3 Pair, 5 Text, 5 Pos, 4 Int, 5 seq, 2 Trivia, 0 Flag, exactly 1 SpecAlt

// The scope at a position is the latest-opened instance of the scope pair that
// encloses it.
// Source: docs/grammar-semantic-model.md section 2.2 "Block", invariant I27
assert ScopeIsInnermostEnclosing { scopeLaw[] }
check ScopeIsInnermostEnclosing for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// An opener of the scope pair is its own scope.
// Source: docs/grammar-semantic-model.md section 2.2 "Block", invariant I27
assert ScopeCountsOwnLastToken { scopeOwnLaw[] }
check ScopeCountsOwnLastToken for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// ---------------------------------------------------------------------------
// Mutants (each should produce a counterexample)
// ---------------------------------------------------------------------------

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert MutantSinglePop { recoveryLaw[] }
check MutantSinglePop for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadSinglePop, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert MutantStrayPops { strayLaw[] }
check MutantStrayPops for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadStrayPops, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert MutantOpenerTextIsPair { recoveryLaw[] }
check MutantOpenerTextIsPair for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadOpenerTextIsPair, 0 SpecAlt

// The shape today's index can replay: every pair of the pair set has one opener
// text, and the count has a separator.
pred singleOpenerShape[] {
  all pr: pairSet[] | one pr.openers
  some Spec.sep
}

// The shared-closer scope shape: the scope pair has openers T1 and T2 and closer
// T3, the stream starts T1 T2 T3, and the block stack tracks T1 only.
pred scopeSharedCloserShape[] {
  some disj p0, p1, p2: Pos, pr: Pair {
    Spec.scope = pr
    pr.openers = T1 + T2 and pr.closer = T3
    p0.text = T1 and p1.text = T2 and p2.text = T3
    posOrd/first = p0 and posOrd/next[p0] = p1 and posOrd/next[p1] = p2
    BadScopeOuterPops.tracked = T1
  }
}

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert MutantFifoPairs { singleOpenerShape[] implies nestLaw[] }
check MutantFifoPairs for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadFifoPairs, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
assert MutantCloserIsContent { extentLaw[] }
check MutantCloserIsContent for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadCloserIsContent, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I17
assert MutantAnchorPushes { anchorLaw[] }
check MutantAnchorPushes for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadAnchorPushes, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I25
assert MutantSeparatorPops { sepLaw[] }
check MutantSeparatorPops for 6 but 3 Pair, 5 Text, 6 Pos, 4 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadSeparatorPops, exactly 1 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I13
assert MutantNestFlat { contentLaw[] }
check MutantNestFlat for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadNestFlat, 0 SpecAlt

// Source: docs/grammar-dsl.md "Count tables" (start rule), invariant I26
assert MutantStartAfterTail { startLaw[] }
check MutantStartAfterTail for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadStartAfterTail, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Block", invariant I27
assert MutantScopeIgnoresOwnLast { scopeOwnLaw[] }
check MutantScopeIgnoresOwnLast for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadScopeIgnoresOwnLast, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Block", invariant I27
assert MutantScopeOuterPops { scopeSharedCloserShape[] implies scopeLaw[] }
check MutantScopeOuterPops for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 1 Flag, exactly 1 BadScopeOuterPops, 0 SpecAlt

// ---------------------------------------------------------------------------
// Witnesses
// ---------------------------------------------------------------------------

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
pred witnessSharedCloser {
  some disj p0, p1, p2, p3: Pos, pr: Pair {
    Spec.owner = pr
    pr.openers = T1 + T2 and pr.closer = T3
    p0.text = T1 and p1.text = T2 and p2.text = T3 and p3.text = T3
    posOrd/first = p0 and posOrd/next[p0] = p1 and posOrd/next[p1] = p2 and posOrd/next[p2] = p3
    closes[p2, p1]
    closes[p3, p0]
  }
}
run witnessSharedCloser for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I17
pred witnessAnchorOverlap {
  some disj p0, p1, p2: Pos, pr: Pair {
    Spec.owner = pr and pr.shape = Anchor and pr.anchor = T1
    p0.text = T1 and p1.text = T1 and p2.text = T1
    posOrd/first = p0 and posOrd/next[p0] = p1 and posOrd/next[p1] = p2
    anchorClose[p0] = p1
    anchorClose[p1] = p2
    no anchorClose[p2]
  }
}
run witnessAnchorOverlap for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
pred witnessRecoveryLeavesPendingCall {
  some disj p0, p1, p2: Pos, nested: Pair {
    p0.text in Spec.owner.openers
    p1.text in nested.openers and nested in Spec.nest
    p2.text = Spec.owner.closer
    posOrd/first = p0 and posOrd/next[p0] = p1 and posOrd/next[p1] = p2
    closes[p2, p0]
    p1 in poppedBy[p2]
  }
}
run witnessRecoveryLeavesPendingCall for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I14
pred witnessPendingReturn {
  some disj p0, p1, p2: Pos, nested: Pair {
    nested in Spec.nest
    p0.text in Spec.owner.openers
    p1.text = nested.closer
    p2.text = Spec.owner.closer
    posOrd/first = p0 and posOrd/next[p0] = p1 and posOrd/next[p1] = p2
    isStray[p1]
    closes[p2, p0]
  }
}
run witnessPendingReturn for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I13
pred witnessNestedHidesSeparator {
  some disj p0, p1, p2, p3, p4: Pos, nested: Pair {
    nested in Spec.nest
    p0.text in Spec.owner.openers
    p1.text in nested.openers
    p2.text = Spec.sep
    p3.text = nested.closer
    p4.text = Spec.owner.closer
    posOrd/first = p0 and posOrd/next[p0] = p1 and posOrd/next[p1] = p2 and posOrd/next[p2] = p3 and posOrd/next[p3] = p4
    closes[p4, p0]
    sepCount[p0] = 0
    some hasContent[p0]
  }
}
run witnessNestedHidesSeparator for 5 but 2 Pair, 5 Text, 5 Pos, 5 Int, 5 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Block", invariant I27
pred witnessScopeOwnLast {
  some p0: Pos, pr: Pair {
    Spec.scope = pr
    p0.text in pr.openers
    scopeAt[p0] = p0
  }
}
run witnessScopeOwnLast for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Block", invariant I27
pred witnessScopeSharedCloser {
  some disj p0, p1, p2, p3: Pos, pr: Pair {
    Spec.scope = pr
    pr.openers = T1 + T2 and pr.closer = T3
    p0.text = T1 and p1.text = T2 and p2.text = T3
    posOrd/first = p0 and posOrd/next[p0] = p1 and posOrd/next[p1] = p2 and posOrd/next[p2] = p3
    scopeAt[p2] = p0
    scopeAt[p3] = p0
  }
}
run witnessScopeSharedCloser for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 0 Flag, 0 SpecAlt

// Source: docs/grammar-semantic-model.md section 2.2 "Pairing and pair instance", invariant I25
pred witnessSameInstancesTwoSeparators {
  some a: SpecAlt, o: ownOpens[] {
    some Spec.sep and some a.altSep and Spec.sep != a.altSep
    all p: Pos | p.stk = p.(a.altStk)
    some hasContent[o]
    sepCountOf[o, Spec.sep] != sepCountOf[o, a.altSep]
    itemCountOf[o, Spec.sep] != itemCountOf[o, a.altSep]
  }
}
run witnessSameInstancesTwoSeparators for 6 but 3 Pair, 5 Text, 6 Pos, 5 Int, 6 seq, 2 Trivia, 0 Flag, exactly 1 SpecAlt
