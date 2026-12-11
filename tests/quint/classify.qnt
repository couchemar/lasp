/// The winner rule of one Window, written from the requirement clauses.
///
/// Compared with: outcome.classify (the Zig replay test rebuilds every input
/// from the trace and compares the real Outcome with `expected`).
/// Generates: per step a fresh `input`: 1 to 5 candidates (credit, denom,
/// observable, k), content and prose bytes, an optional labeled candidate, and
/// the parameters min_cov, margin, prose_win; `expected` is the model's answer.
/// Omits: evidence extraction (credit, denom, observability and k are taken as
/// given), f32 rounding, blank-line filling, the derivation of `labeled` from
/// hinted spans (it is drawn). The class hint is modeled: classHint is drawn
/// as a multiple of 1/8 in 0..10 and scales only the labeled candidate's score
/// (hintWeight in regions_common).
/// Numeric limits (OD1, see regions_common): k in {0, 1, 3, 7}, denom a power
/// of two up to 16, credit in 0..denom, content in 0..16, parameters
/// multiples of 1/8 in 0..1. Every decision is then exact in integers and in
/// f32, ties included. Other k values and non-dyadic parameters are not
/// exercised.
module classify {
  import regions_common.* from "./regions_common"

  // ---- Reference_Functions ----

  // Implements region-discovery R4.2: eligible when observable, coverage at
  // least min_cov, and score greater than 0.
  pure def eligible(i: Input, j: int): bool =
    i.cands[j].observable
      and covAtLeast(i.cands[j], i.minCov, i.den)
      and scorePositive(i.cands[j])

  pure def eligibleSet(i: Input): Set[int] =
    i.cands.indices().filter(j => eligible(i, j))

  // Implements region-discovery R4.3, R4.4 and D6 (relative margin): the
  // eligible candidates whose score is at least best * (1 - margin). "At least
  // best * (1 - margin)" is "at least s * (1 - margin) for every eligible s",
  // because best is the largest eligible score.
  // `winnersWith` takes the weight function so the class-hint Mutants below can
  // swap it; `winnersOf` is the Reference_Function (hintWeight).
  pure def winnersWith(i: Input, el: Set[int], wt: (Input, int) => int): Set[int] =
    el.filter(w => el.forall(j => withinMargin(i.cands[w], wt(i, w), i.cands[j], wt(i, j), i.margin, i.den)))
  pure def winnersOf(i: Input, el: Set[int]): Set[int] = winnersWith(i, el, hintWeight)

  pure def winners(i: Input): Set[int] = winnersOf(i, eligibleSet(i))

  // Implements region-discovery R4.3 (exactly one winner: explained), R4.4
  // (two or more: ambiguous), R4.5 (none: unknown).
  pure def outcomeOf(ws: Set[int]): Outcome =
    if (ws.size() == 0) Unknown
    else if (ws.size() == 1) Explained(ws.fold(-1, (_acc, w) => w))
    else Ambiguous(ws)

  // Implements region-discovery R3.4 (prose share at least prose_win gives
  // prose), region-hints R4.3 (an unobservable labeled candidate gives
  // unknown, unless the line is prose), then the winner rule.
  pure def classify(i: Input): Outcome =
    if (proseAtLeast(i.content, i.prose, i.proseWin, i.den)) Prose
    else if (i.labeled >= 0 and not (i.cands[i.labeled].observable)) Unknown
    else outcomeOf(winners(i))

  // ---- Mutants (each must be killed; see implementation-notes task 3.3) ----

  // Mutant eligibleScoreNonNeg: eligibility with score >= 0 instead of > 0.
  pure def eligibleSetScoreNonNeg(i: Input): Set[int] =
    i.cands.indices().filter(j =>
      i.cands[j].observable and covAtLeast(i.cands[j], i.minCov, i.den))

  pure def classifyEligibleScoreNonNeg(i: Input): Outcome =
    if (proseAtLeast(i.content, i.prose, i.proseWin, i.den)) Prose
    else if (i.labeled >= 0 and not (i.cands[i.labeled].observable)) Unknown
    else outcomeOf(winnersOf(i, eligibleSetScoreNonNeg(i)))

  // Mutant proseLast: the label rule and the candidates before prose; prose
  // only when no candidate wins.
  pure def classifyProseLast(i: Input): Outcome =
    if (i.labeled >= 0 and not (i.cands[i.labeled].observable)) Unknown
    else if (winners(i).size() > 0) outcomeOf(winners(i))
    else if (proseAtLeast(i.content, i.prose, i.proseWin, i.den)) Prose
    else Unknown

  // Class-hint Mutants, each a wrong weight or eligibility rule that one of the
  // three class-hint laws below must reject.
  // Mutant hintFactorDoubled: factor 1 + 2 * class_hint.
  pure def hintWeightDoubled(i: Input, j: int): int =
    if (i.labeled == j) i.den + 2 * i.classHint else i.den
  // Mutant hintScalesOthers: the hint scales every candidate except the labeled one.
  pure def hintWeightOthers(i: Input, j: int): int =
    if (i.labeled == j) i.den else i.den + i.classHint
  // Mutant hintLiftsCoverage: the labeled candidate's coverage is also scaled by
  // 1 + class_hint before the min_cov test, so the hint changes eligibility.
  pure def eligibleHintCoverage(i: Input, j: int): bool =
    i.cands[j].observable
      and (if (i.labeled == j) i.cands[j].credit * (i.den + i.classHint) >= i.minCov * i.cands[j].denom
           else covAtLeast(i.cands[j], i.minCov, i.den))
      and scorePositive(i.cands[j])
  pure def eligibleSetHintCoverage(i: Input): Set[int] =
    i.cands.indices().filter(j => eligibleHintCoverage(i, j))
  // ---- Class-hint laws as functions of the weight and eligibility rule ----
  // Scaled score numerator of candidate j: credit * log2(1 + k) * weight, that
  // is score * denom * den.
  pure def scoreNum(i: Input, wt: (Input, int) => int, j: int): int =
    i.cands[j].credit * logK(i.cands[j].k) * wt(i, j)
  // The labeled candidate's hinted score is its unhinted score times
  // (1 + class_hint): hinted * den == unhinted * (den + classHint), where the
  // unhinted numerator is the same input with classHint 0.
  pure def hintFactorHolds(i: Input, wt: (Input, int) => int): bool =
    i.labeled < 0
      or not (eligible(i, i.labeled))
      or scoreNum(i, wt, i.labeled) * i.den == scoreNum({ ...i, classHint: 0 }, wt, i.labeled) * (i.den + i.classHint)
  pure def onlyLabeledGainsHolds(i: Input, wt: (Input, int) => int): bool =
    winnersWith(i, eligibleSet(i), wt).forall(w =>
      winnersWith({ ...i, classHint: 0 }, eligibleSet(i), wt).contains(w) or w == i.labeled)
      and (i.labeled >= 0 implies
        (winnersWith({ ...i, classHint: 0 }, eligibleSet(i), wt).contains(i.labeled)
          implies winnersWith(i, eligibleSet(i), wt).contains(i.labeled)))
  pure def noEvidenceHolds(i: Input, el: Input => Set[int]): bool =
    el(i) == el({ ...i, classHint: 0 })
  // ---- Generator (Requirement 2.1, 2.7) ----

  // Every candidate of the exact domain: denom a power of two, credit in
  // 0..denom, k in {0, 1, 3, 7}.
  pure val candGen: Set[Cand] =
    denomValues.map(d => 0.to(d).map(c => kValues.map(k =>
      Set(true, false).map(o => { credit: c, denom: d, observable: o, k: k })).flatten()).flatten()).flatten()

  // Candidates of a hint duel: observable, full coverage, k above 0.
  pure val duelGen: Set[Cand] =
    candGen.filter(c => c.observable and c.credit == c.denom and c.k > 0)
  pure val maxContent: int = 16

  var input: Input
  var expected: Outcome

  // Draws one input constructively inside the domain (prose <= content,
  // labeled in -1..n-1), so the generator never needs a guard to discard;
  // `answer` is the Reference_Function (or a Mutant) recorded as `expected`.
  action drawInput(answer: Input => Outcome): bool = {
    nondet n = 1.to(maxCands).oneOf()
    nondet c0 = candGen.oneOf()
    nondet c1 = candGen.oneOf()
    nondet c2 = candGen.oneOf()
    nondet c3 = candGen.oneOf()
    nondet c4 = candGen.oneOf()
    nondet content = 0.to(maxContent).oneOf()
    nondet proseBytes = 0.to(content).oneOf()
    // One draw in three keeps the prose bytes, so most windows reach the
    // candidate rule instead of stopping at prose.
    nondet proseKept = 0.to(2).oneOf()
    val prose = if (proseKept == 0) proseBytes else 0
    nondet labeled = (-1).to(n - 1).oneOf()
    nondet minCov = 0.to(paramDen).oneOf()
    nondet margin = 0.to(paramDen).oneOf()
    nondet proseWin = 0.to(paramDen).oneOf()
    // Half the draws take a small hint (1/8 to 1), where the labeled
    // candidate's scaled score lands near its competitors and the factor value
    // decides the winner set; the others range over 0..maxClassHint.
    nondet hintSmall = 0.to(1).oneOf()
    nondet hintLow = 1.to(paramDen).oneOf()
    nondet hintAny = 0.to(maxClassHint).oneOf()
    // One draw in two is a hint duel: candidates 0 (labeled) and 1 are
    // observable with full coverage (so both are eligible whatever min_cov is),
    // no prose bytes, and a small hint. The labeled score is then near the
    // competitor's, and the factor value decides the winner set.
    nondet duel = 0.to(1).oneOf()
    nondet d0 = duelGen.oneOf()
    nondet d1 = duelGen.oneOf()
    val isDuel = duel == 0
    val classHint = if (isDuel or hintSmall == 0) hintLow else hintAny
    val i: Input = {
      cands: (if (isDuel) [d0, d1, c2, c3, c4] else [c0, c1, c2, c3, c4]).slice(0, if (isDuel and n < 2) 2 else n),
      content: content,
      prose: if (isDuel) 0 else prose,
      labeled: if (isDuel) 0 else labeled,
      minCov: minCov,
      margin: margin,
      proseWin: proseWin,
      classHint: classHint,
      den: paramDen,
    }
    all { input' = i, expected' = answer(i) }
  }

  action init = drawInput(classify)
  action pickInput = drawInput(classify)
  action step = pickInput

  // Steps that record a Mutant's answer as `expected`; traces generated with
  // them must fail the Zig replay (the oracle comparison kills the Mutant).
  action pickInputEligibleScoreNonNeg = drawInput(classifyEligibleScoreNonNeg)
  action stepEligibleScoreNonNeg = pickInputEligibleScoreNonNeg
  action pickInputProseLast = drawInput(classifyProseLast)
  action stepProseLast = pickInputProseLast

  // ---- Properties ----

  // The generator stays inside the exact domain.
  // Source: quint-oracle Requirement 2.4 and 2.7 (well-formed inputs from the
  // exactly representable domains of Requirement 8.1)
  val check_generatedWellFormed = inputWellFormed(input)
  // The class hint never creates eligibility: the eligible set is the same
  // with classHint 0, and a hinted winner was already eligible without it.
  // Source: region-hints R4.1 and R4.2 (the hint never changes coverage or
  // eligibility)
  val noHintInput = { ...input, classHint: 0 }
  val check_classHintNoEvidence =
    noEvidenceHolds(input, eligibleSet)
      and (expected == Explained(input.labeled) implies eligibleSet(noHintInput).contains(input.labeled))

  // The hint scales only the labeled candidate: a winner that appears only
  // under the hint is the labeled candidate, and raising the hint never
  // loses a labeled winner.
  // Source: region-hints R4.1 and R4.2 (multiply only the labeled candidate's
  // score by 1 + class_hint)
  val check_classHintOnlyLabeledGains = onlyLabeledGainsHolds(input, hintWeight)

  // The factor value: the labeled eligible candidate's hinted score is its
  // unhinted score times (1 + class_hint), exactly, over the OD1 domain.
  // Source: region-hints R4.1 (multiply the labeled candidate's score by
  // 1 + class_hint)
  val check_classHintFactor = hintFactorHolds(input, hintWeight)

  // ---- Mutant agreement checks (expected to be violated) ----
  // A Mutant that agrees with the Reference_Function on every generated input
  // could not be killed by the oracle comparison.
  val mutant_eligibleScoreNonNegAgrees = classifyEligibleScoreNonNeg(input) == classify(input)
  val mutant_proseLastAgrees = classifyProseLast(input) == classify(input)
  // Each class-hint Mutant must violate its law on some generated input.
  val mutant_hintFactorDoubledHolds = hintFactorHolds(input, hintWeightDoubled)
  val mutant_hintScalesOthersHolds = onlyLabeledGainsHolds(input, hintWeightOthers)
  val mutant_hintLiftsCoverageHolds = noEvidenceHolds(input, eligibleSetHintCoverage)
}
