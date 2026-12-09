/// Winner-rule laws over two runs: `inputB` is `inputA` after one named
/// change, and each law relates `expectedA` and `expectedB`.
///
/// Compared with: outcome.classify, on both runs (the Zig replay rebuilds
/// `inputA` and `inputB` from the trace and compares the real Outcomes with
/// `expectedA` and `expectedB`; it holds no copy of a law, quint-oracle D4).
/// The model satisfies each law on every generated pair (tools/quint_check.sh)
/// and the code equals the model on both runs (the replay), so the code
/// satisfies the law on those pairs.
/// Generates: per step a fresh `inputA` (as classify.qnt, but 1 to 4 candidates
/// so one can be appended, and the first one observable with a positive score
/// and credit below denom) and one change: addIrrelevant, boostWinner,
/// addBelowMinCov or raiseMargin, each with its own nondeterministic choices.
/// Omits: what classify.qnt omits (evidence extraction, f32 rounding,
/// blank-line filling; the class hint is drawn and modeled as in classify.qnt).
/// The witness "raising min_cov can add
/// a winner" is in witnesses.qnt (quint-oracle Requirement 7.2).
/// Numeric limits: the OD1 domains of regions_common.
module relations {
  import regions_common.* from "./regions_common"
  import classify.classify from "./classify"
  import classify.eligibleSet from "./classify"
  import classify.winnersOf from "./classify"
  import classify.outcomeOf from "./classify"
  import classify.candGen from "./classify"
  import classify.classifyEligibleScoreNonNeg from "./classify"
  import classify.maxContent from "./classify"
  var inputA: Input
  var inputB: Input
  var change: str
  var expectedA: Outcome
  var expectedB: Outcome
  // The winner set of an Outcome: the winner of Explained, the set of
  // Ambiguous, empty for Unknown and Prose (region-discovery R4.3 to R4.5).
  pure def winnerSet(o: Outcome): Set[int] = match o {
    | Explained(w) => Set(w)
    | Ambiguous(s) => s
    | Unknown => Set()
    | Prose => Set()
  }
  // ---- Change functions ----
  pure def appendCand(i: Input, c: Cand): Input = { ...i, cands: i.cands.append(c) }
  pure def setCredit(i: Input, j: int, credit: int): Input =
    { ...i, cands: i.cands.replaceAt(j, { ...i.cands[j], credit: credit }) }
  pure def setMargin(i: Input, m: int): Input = { ...i, margin: m }
  // The one candidate index where the runs differ (-1 if none): the boosted
  // candidate of boostWinner.
  pure def changedIndex(a: Input, b: Input): int =
    a.cands.indices().fold(-1, (acc, j) => if (a.cands[j] != b.cands[j]) j else acc)
  // ---- Mutants of Requirement 4.6 (each must violate its law) ----
  // Mutant winnersOverAll (irrelevant competitor): best and the winner set
  // computed over all candidates, ineligible ones included.
  pure def classifyWinnersOverAll(i: Input): Outcome =
    if (proseAtLeast(i.content, i.prose, i.proseWin, i.den)) Prose
    else if (i.labeled >= 0 and not (i.cands[i.labeled].observable)) Unknown
    else outcomeOf(winnersOf(i, i.cands.indices()))
  // Mutant staleWinnerScore (more credit): the boosted candidate `w` is
  // compared with the floor using its old credit from `old`, while best uses
  // the new one.
  pure def staleCand(i: Input, old: Input, w: int, x: int): Cand =
    if (x == w) old.cands[w] else i.cands[x]
  pure def classifyStaleWinnerScore(i: Input, old: Input, w: int): Outcome =
    if (proseAtLeast(i.content, i.prose, i.proseWin, i.den)) Prose
    else if (i.labeled >= 0 and not (i.cands[i.labeled].observable)) Unknown
    else {
      val el = eligibleSet(i)
      outcomeOf(el.filter(x => el.forall(j => withinMargin(staleCand(i, old, w, x), hintWeight(i, x), i.cands[j], hintWeight(i, j), i.margin, i.den))))
    }
  // Mutant ignoreMinCov (below min_cov): eligibility without the min_cov test.
  pure def classifyIgnoreMinCov(i: Input): Outcome =
    if (proseAtLeast(i.content, i.prose, i.proseWin, i.den)) Prose
    else if (i.labeled >= 0 and not (i.cands[i.labeled].observable)) Unknown
    else outcomeOf(winnersOf(i, i.cands.indices().filter(j => i.cands[j].observable and scorePositive(i.cands[j]))))
  // Mutant risingFloor (margin monotone): the floor is best * margin, so it
  // rises with margin.
  pure def classifyRisingFloor(i: Input): Outcome =
    if (proseAtLeast(i.content, i.prose, i.proseWin, i.den)) Prose
    else if (i.labeled >= 0 and not (i.cands[i.labeled].observable)) Unknown
    else {
      val el = eligibleSet(i)
      outcomeOf(el.filter(w => el.forall(j => withinMargin(i.cands[w], hintWeight(i, w), i.cands[j], hintWeight(i, j), i.den - i.margin, i.den))))
    }
  // ---- Named actions: one change of `a`, the answer of each run recorded ----
  action record(name: str, a: Input, b: Input, outA: Outcome, outB: Outcome): bool = all {
    inputA' = a, inputB' = b, change' = name, expectedA' = outA, expectedB' = outB,
  }
  // Appends a candidate that covers nothing (credit 0), with any denom, k and
  // observability; it is never the labeled candidate (the label keeps its
  // index).
  action addIrrelevantWith(a: Input, answer: Input => Outcome): bool = {
    nondet d = denomValues.oneOf()
    nondet k = kValues.oneOf()
    nondet o = Set(true, false).oneOf()
    val b = appendCand(a, { credit: 0, denom: d, observable: o, k: k })
    record("addIrrelevant", a, b, answer(a), answer(b))
  }
  action addIrrelevant(a: Input): bool = addIrrelevantWith(a, classify)
  // Raises the credit of a winner of `a` (at most denom). Enabled only when the
  // Outcome of `a` has a winner whose credit is below its denom.
  action boostWinnerWith(a: Input, answerB: (Input, Input, int) => Outcome): bool = {
    // Drawn from the winners; an empty set disables the action.
    nondet w = winnerSet(classify(a)).oneOf()
    nondet delta = 1.to(16).oneOf()
    val c = a.cands[w]
    val b = setCredit(a, w, if (c.credit + delta > c.denom) c.denom else c.credit + delta)
    all {
      winnerSet(classify(a)).contains(w),
      c.credit < c.denom,
      record("boostWinner", a, b, classify(a), answerB(b, a, w)),
    }
  }
  pure def classifyBoosted(b: Input, _old: Input, _w: int): Outcome = classify(b)
  action boostWinner(a: Input): bool = boostWinnerWith(a, classifyBoosted)
  // Appends an observable candidate with coverage below min_cov (any k).
  // Enabled only when such a candidate exists (min_cov above 0).
  action addBelowMinCovWith(a: Input, answer: Input => Outcome): bool = {
    // Drawn below min_cov; an empty set (min_cov 0) disables the action.
    nondet c = candGen.filter(c => not (covAtLeast(c, a.minCov, a.den))).oneOf()
    val b = appendCand(a, { ...c, observable: true })
    all {
      not (covAtLeast(c, a.minCov, a.den)),
      record("addBelowMinCov", a, b, answer(a), answer(b)),
    }
  }
  action addBelowMinCov(a: Input): bool = addBelowMinCovWith(a, classify)
  // Sets margin to any value from the current one up to 1.
  action raiseMarginWith(a: Input, answer: Input => Outcome): bool = {
    nondet m = a.margin.to(a.den).oneOf()
    val b = setMargin(a, m)
    record("raiseMargin", a, b, answer(a), answer(b))
  }
  action raiseMargin(a: Input): bool = raiseMarginWith(a, classify)
  // ---- Generator (as classify.qnt drawInput, at most 4 candidates) ----
  pure val scoringGen: Set[Cand] =
    candGen.filter(c => c.observable and scorePositive(c) and c.credit < c.denom)
  // Draws `inputA` inside the domain and applies `change` to it.
  action drawPair(change: Input => bool): bool = {
    nondet n = 1.to(maxCands - 1).oneOf()
    // The first candidate is observable with a positive score and credit below
    // denom, so most inputs reach the winner rule with a candidate that can win
    // and be boosted (each law is about a winner); the others range over the
    // whole domain.
    nondet c0 = scoringGen.oneOf()
    nondet c1 = candGen.oneOf()
    nondet c2 = candGen.oneOf()
    nondet c3 = candGen.oneOf()
    nondet content = 0.to(maxContent).oneOf()
    nondet proseBytes = 0.to(content).oneOf()
    // One draw in three keeps the prose bytes (as classify.qnt).
    nondet proseKept = 0.to(2).oneOf()
    nondet labeled = (-1).to(n - 1).oneOf()
    nondet minCov = 0.to(paramDen).oneOf()
    nondet margin = 0.to(paramDen).oneOf()
    nondet proseWin = 0.to(paramDen).oneOf()
    nondet classHint = 0.to(maxClassHint).oneOf()
    change({
      cands: [c0, c1, c2, c3].slice(0, n),
      content: content,
      prose: if (proseKept == 0) proseBytes else 0,
      labeled: labeled,
      minCov: minCov,
      margin: margin,
      proseWin: proseWin,
      classHint: classHint,
      den: paramDen,
    })
  }
  // addIrrelevant and raiseMargin are always enabled, so every step is.
  action anyChange(a: Input): bool = any { addIrrelevant(a), boostWinner(a), addBelowMinCov(a), raiseMargin(a) }
  action init = drawPair(anyChange)
  action step = drawPair(anyChange)
  // Steps that record a Mutant's answers for one change (the other changes stay
  // as in `step`, so the step is always enabled). Each must violate its law.
  action changeWinnersOverAll(a: Input): bool = any {
    addIrrelevantWith(a, classifyWinnersOverAll), raiseMargin(a) }
  action changeStaleWinnerScore(a: Input): bool = any {
    boostWinnerWith(a, classifyStaleWinnerScore), raiseMargin(a) }
  action changeIgnoreMinCov(a: Input): bool = any {
    addBelowMinCovWith(a, classifyIgnoreMinCov), raiseMargin(a) }
  action changeRisingFloor(a: Input): bool = any {
    raiseMarginWith(a, classifyRisingFloor), addIrrelevant(a) }
  action stepWinnersOverAll = drawPair(changeWinnersOverAll)
  action stepStaleWinnerScore = drawPair(changeStaleWinnerScore)
  action stepIgnoreMinCov = drawPair(changeIgnoreMinCov)
  action stepRisingFloor = drawPair(changeRisingFloor)
  // classify.qnt's Mutant (eligibility with score >= 0) under addIrrelevant:
  // a zero-credit competitor becomes eligible, so check_irrelevantCompetitor
  // must kill it too (audit row 11 of the notes).
  action changeEligibleScoreNonNeg(a: Input): bool = any {
    addIrrelevantWith(a, classifyEligibleScoreNonNeg), raiseMargin(a) }
  action stepEligibleScoreNonNeg = drawPair(changeEligibleScoreNonNeg)
  // ---- Properties ----
  // The generator and every change stay inside the exact domain.
  // Source: quint-oracle Requirement 2.4 and 2.7
  val check_generatedWellFormed = inputWellFormed(inputA) and inputWellFormed(inputB)
  // Appending a candidate that covers nothing leaves the Outcome unchanged.
  // Source: region-discovery R4.2 and R4.6; user decision (quint-oracle Requirement 4.2)
  val check_irrelevantCompetitor =
    change == "addIrrelevant" implies expectedB == expectedA
  // Raising the credit of a winner keeps Explained(w) explained by w, and keeps
  // w in the winner set of an Ambiguous Outcome.
  // Source: region-discovery R4.1, R4.3, R4.4; user decision (quint-oracle Requirement 4.3)
  val check_moreCreditKeepsWinner =
    change == "boostWinner" implies {
      val w = changedIndex(inputA, inputB)
      (expectedA == Explained(w) implies expectedB == Explained(w))
        and (winnerSet(expectedA).contains(w) implies winnerSet(expectedB).contains(w))
    }
  // Appending an observable candidate below min_cov keeps Explained(w).
  // Source: region-discovery R4.2, R4.3; user decision (quint-oracle Requirement 4.4)
  val check_belowMinCovCompetitor =
    change == "addBelowMinCov" implies match expectedA {
      | Explained(w) => expectedB == Explained(w)
      | Ambiguous(_s) => true
      | Unknown => true
      | Prose => true
    }
  // A larger margin never removes a winner; Unknown and Prose stay unchanged.
  // Source: region-discovery D6, R4.3, R4.4; user decision (quint-oracle Requirement 4.5)
  val check_marginMonotone =
    change == "raiseMargin" implies
      winnerSet(expectedA).subseteq(winnerSet(expectedB))
        and ((expectedA == Unknown or expectedA == Prose) implies expectedB == expectedA)
}
