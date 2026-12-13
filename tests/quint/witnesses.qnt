/// Witnesses of the winner rule: questions answered with a concrete example.
///
/// A Witness is not a Property. `witness_<name>` is false exactly in the states
/// that answer its question, so `quint run --invariant witness_<name>` reports
/// a violation and the last state of the trace is the example. A run that finds
/// nothing proves nothing (tests/quint/README.md).
///
/// Compared with: nothing. These traces are never written to tests/quint/traces
/// and the Zig replay does not read them; the answers come from classify.qnt's
/// Reference_Function, which the replay compares with the real code.
/// Generates: per step a fresh `input` (as classify.qnt: 1 to 5 candidates,
/// content and prose bytes, an optional label, min_cov, margin, prose_win), its
/// answer `expected`, and two variants of it: `inputB`, one unit edit of one
/// field (`edit` names it), and `inputC`, the same input with `min_cov` raised
/// (or kept). `expectedB` and `expectedC` are their answers. Every edit clamps
/// at the domain bound, so a step is always enabled and an edit at its bound
/// leaves the input unchanged (it never answers a question).
/// Omits: what classify.qnt omits (evidence extraction, f32 rounding,
/// blank-line filling) and the class-hint factor (classHint stays 0 here: the
/// questions are about the rule without hints).
/// Numeric limits: the OD1 domains of regions_common.
module witnesses {
  import regions_common.* from "./regions_common"
  import classify.classify from "./classify"
  import classify.candGen from "./classify"
  import classify.maxContent from "./classify"
  import relations.winnerSet from "./relations"

  var input: Input
  var expected: Outcome
  var edit: str
  var inputB: Input
  var expectedB: Outcome
  var inputC: Input
  var expectedC: Outcome

  pure def isAmbiguous(o: Outcome): bool = match o {
    | Explained(_w) => false
    | Ambiguous(_s) => true
    | Unknown => false
    | Prose => false
  }
  pure def isExplained(o: Outcome): bool = match o {
    | Explained(_w) => true
    | Ambiguous(_s) => false
    | Unknown => false
    | Prose => false
  }

  // ---- Unit edits of witness (b): one field of one candidate or parameter ----
  pure def nextK(k: int): int = if (k == 0) 1 else if (k == 1) 3 else 7
  pure def editCand(i: Input, j: int, c: Cand): Input =
    { ...i, cands: i.cands.replaceAt(j, c) }
  // `which`: 0 credit + 1, 1 k to the next value, 2 observable flipped (all of
  // candidate `j`), 3 margin - 1/8, 4 min_cov + 1/8. Each stops at its bound.
  pure def editName(which: int): str =
    if (which == 0) "creditPlusOne"
    else if (which == 1) "kNext"
    else if (which == 2) "flipObservable"
    else if (which == 3) "marginMinusEighth"
    else "minCovPlusEighth"
  pure def applyEdit(i: Input, which: int, j: int): Input = {
    val c = i.cands[j]
    if (which == 0) editCand(i, j, { ...c, credit: if (c.credit < c.denom) c.credit + 1 else c.credit })
    else if (which == 1) editCand(i, j, { ...c, k: nextK(c.k) })
    else if (which == 2) editCand(i, j, { ...c, observable: not (c.observable) })
    else if (which == 3) { ...i, margin: if (i.margin > 0) i.margin - 1 else i.margin }
    else { ...i, minCov: if (i.minCov < i.den) i.minCov + 1 else i.minCov }
  }

  // ---- Generator (as classify.qnt drawInput; two variants of the input) ----
  action draw: bool = {
    nondet n = 1.to(maxCands).oneOf()
    nondet c0 = candGen.oneOf()
    nondet c1 = candGen.oneOf()
    nondet c2 = candGen.oneOf()
    nondet c3 = candGen.oneOf()
    nondet c4 = candGen.oneOf()
    nondet content = 0.to(maxContent).oneOf()
    nondet proseBytes = 0.to(content).oneOf()
    // One draw in three keeps the prose bytes (as classify.qnt).
    nondet proseKept = 0.to(2).oneOf()
    nondet labeled = (-1).to(n - 1).oneOf()
    nondet minCov = 0.to(paramDen).oneOf()
    nondet margin = 0.to(paramDen).oneOf()
    nondet proseWin = 0.to(paramDen).oneOf()
    nondet which = 0.to(4).oneOf()
    nondet jraw = 0.to(maxCands - 1).oneOf()
    nondet raisedMinCov = minCov.to(paramDen).oneOf()
    val i: Input = {
      cands: [c0, c1, c2, c3, c4].slice(0, n),
      content: content,
      prose: if (proseKept == 0) proseBytes else 0,
      labeled: labeled,
      minCov: minCov,
      margin: margin,
      proseWin: proseWin,
      classHint: 0,
      den: paramDen,
    }
    val b = applyEdit(i, which, jraw % n)
    val c = { ...i, minCov: raisedMinCov }
    all {
      input' = i,
      expected' = classify(i),
      edit' = editName(which),
      inputB' = b,
      expectedB' = classify(b),
      inputC' = c,
      expectedC' = classify(c),
    }
  }
  action init = draw
  action step = draw

  // ---- Witnesses (each is false only in a state that answers its question) ----
  // Question: Can a candidate cover at least 5/8 of a line, pass min_cov, and
  // the line still be unknown? Only min_cov up to 5/8 and no label are drawn
  // into the condition, so the cause is the candidate's score (expected
  // example: observable, k = 0, so score 0 and not eligible).
  // Source: region-discovery R4.2; docs/backlog.md "HTML type labels and markup coverage"
  val witness_fiveEighthsUnknown =
    not (
      expected == Unknown
      and input.labeled == -1
      and input.minCov * 8 <= 5 * input.den
      and input.cands.indices().exists(j =>
        input.cands[j].observable and input.cands[j].credit * 8 >= 5 * input.cands[j].denom)
    )
  // Question: What is the smallest change (one unit edit of one field) that
  // turns an ambiguous line into an explained one?
  // Source: quint-oracle Requirement 7.2 (b); region-discovery R4.3, R4.4
  val witness_ambiguousToExplainedByOneEdit =
    not (isAmbiguous(expected) and isExplained(expectedB))
  // Question: Can raising min_cov make a candidate that was not a winner become
  // one? (If yes, "raising min_cov only removes winners" is false.)
  // Source: quint-oracle design "Winner-rule laws" (rejected candidate "raising
  // min_cov never adds a winner"); region-discovery R4.2, R4.3, R4.4
  val witness_minCovAddsWinner =
    not (winnerSet(expectedC).exclude(winnerSet(expected)).size() > 0)
}
