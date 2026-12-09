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
  pure def winnersOf(i: Input, el: Set[int]): Set[int] =
    el.filter(w => el.forall(j => withinMargin(i.cands[w], hintWeight(i, w), i.cands[j], hintWeight(i, j), i.margin, i.den)))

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

  // ---- Generator (Requirement 2.1, 2.7) ----

  // Every candidate of the exact domain: denom a power of two, credit in
  // 0..denom, k in {0, 1, 3, 7}.
  pure val candGen: Set[Cand] =
    denomValues.map(d => 0.to(d).map(c => kValues.map(k =>
      Set(true, false).map(o => { credit: c, denom: d, observable: o, k: k })).flatten()).flatten()).flatten()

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
    nondet classHint = 0.to(maxClassHint).oneOf()
    val i: Input = {
      cands: [c0, c1, c2, c3, c4].slice(0, n),
      content: content,
      prose: prose,
      labeled: labeled,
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

  // ---- Mutant agreement checks (expected to be violated) ----
  // A Mutant that agrees with the Reference_Function on every generated input
  // could not be killed by the oracle comparison.
  val mutant_eligibleScoreNonNegAgrees = classifyEligibleScoreNonNeg(input) == classify(input)
  val mutant_proseLastAgrees = classifyProseLast(input) == classify(input)
}
