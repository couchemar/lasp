/// Mirrors: src/regions/outcome.zig classify / eligible / hintedScore.
/// Omits: evidence extraction, f32 rounding, --evidence records for blank lines.
///
/// Arithmetic follows OD6-A: coverage and margin are compared by
/// cross-multiplication, and scores use a fixed 1000 * log2(1 + k) table, so
/// values near an exact f32 boundary may differ from the Zig code.

module classify {
  type Cand = { credit: int, denom: int, observable: bool, k: int }
  type Outcome = Explained(int) | Ambiguous(Set[int]) | Unknown | Prose

  pure val cands: List[Cand] = [
    { credit: 30, denom: 40, observable: true, k: 3 },
    { credit: 0, denom: 40, observable: true, k: 0 },
    { credit: 10, denom: 40, observable: true, k: 1 },
    { credit: 8, denom: 0, observable: true, k: 2 },
    { credit: 12, denom: 40, observable: false, k: 2 },
  ]
  pure val content = 40
  pure val minCov = 20 // percent
  pure val margin = 15 // percent
  pure val proseWin = 50 // percent

  // -1 means no label; otherwise an index into cands (an Option[int] in integers).
  var labeled: int
  var proseBytes: int
  // The model's own answer for the current state, recorded for trace replay.
  var expected: Outcome

  pure def logK(k: int): int =
    if (k <= 0) 0 else if (k == 1) 1000 else if (k == 2) 1585 else if (k == 3) 2000 else 2322

  pure def scoreNum(c: Cand): int = c.credit * logK(c.k)
  pure def scoreDen(c: Cand): int = if (c.denom == 0) 1 else c.denom

  pure def covAtLeast(c: Cand): bool = c.denom > 0 and c.credit * 100 >= minCov * c.denom

  pure def eligible(c: Cand): bool =
    c.observable and covAtLeast(c) and c.credit > 0 and c.k >= 1

  pure def scoreAtLeast(a: Cand, b: Cand): bool =
    scoreNum(a) * scoreDen(b) >= scoreNum(b) * scoreDen(a)

  pure def withinMargin(c: Cand, best: Cand): bool =
    scoreNum(c) * scoreDen(best) * 100 >= scoreNum(best) * scoreDen(c) * (100 - margin)

  // Constant range so Apalache can expand it (cands has five elements).
  pure def allIdx: Set[int] = 0.to(4)

  pure def eligibleIdx: Set[int] = allIdx.filter(i => eligible(cands[i]))

  pure def bestIdx: int = eligibleIdx.fold(-1, (best, i) =>
    if (best == -1 or scoreAtLeast(cands[i], cands[best])) i else best
  )

  pure def winnerIdx: Set[int] =
    if (bestIdx == -1) Set() else eligibleIdx.filter(i => withinMargin(cands[i], cands[bestIdx]))

  // Mutant: `score >= 0` instead of `score > 0` in eligibility.
  pure def eligibleMutant(c: Cand): bool = c.observable and scoreNum(c) >= 0
  pure def eligibleIdxMutant: Set[int] = allIdx.filter(i => eligibleMutant(cands[i]))

  pure def proseWinsAt(l: int, p: int): bool = content > 0 and p * 100 >= proseWin * content

  pure def proseWins: bool = proseWinsAt(labeled, proseBytes)

  pure def labeledUnobservableAt(l: int): bool = l >= 0 and not (cands[l].observable)

  pure def labeledUnobservable: bool = labeledUnobservableAt(labeled)

  pure def outcomeAt(l: int, p: int): Outcome =
    if (proseWinsAt(l, p)) Prose
    else if (labeledUnobservableAt(l)) Unknown
    else if (winnerIdx.size() == 0) Unknown
    else if (winnerIdx.size() == 1) Explained(winnerIdx.fold(-1, (_acc, i) => i))
    else Ambiguous(winnerIdx)

  pure def outcome: Outcome = outcomeAt(labeled, proseBytes)

  // Mutant: candidates (and the label rule) before prose.
  pure def outcomeProseLast: Outcome =
    if (labeledUnobservable) Unknown
    else if (winnerIdx.size() == 0) (if (proseWins) Prose else Unknown)
    else if (winnerIdx.size() == 1) Explained(winnerIdx.fold(-1, (_acc, i) => i))
    else Ambiguous(winnerIdx)

  // --- Invariants (Requirement 2.5) ---
  val eligibleIsObservable = eligibleIdx.forall(i => cands[i].observable)
  val eligibleHasMinCov = eligibleIdx.forall(i => covAtLeast(cands[i]))
  val eligibleHasPositiveScore = eligibleIdx.forall(i => scoreNum(cands[i]) > 0)
  val mutantViolatesPositiveScore = eligibleIdxMutant.forall(i => scoreNum(cands[i]) > 0)
  val positiveScoreNeedsCreditAndClass = allIdx.forall(i =>
    (scoreNum(cands[i]) > 0) == (cands[i].credit > 0 and cands[i].k >= 1))
  val emptyWinnersIffNoEligible = (winnerIdx.size() == 0) == (eligibleIdx.size() == 0)
  val proseComesFirst = proseWins implies outcome == Prose
  val unobservableLabelIsUnknown = (labeledUnobservable and not (proseWins)) implies outcome == Unknown
  val mutantProseLastViolates = proseWins implies outcomeProseLast == Prose

  action init = all {
    labeled' = 4,
    proseBytes' = 40,
    expected' = outcomeAt(4, 40),
  }

  action pickNone = all { labeled' = -1, proseBytes' = 0, expected' = outcomeAt(-1, 0) }
  action pickLabeled0 = all { labeled' = 0, proseBytes' = 0, expected' = outcomeAt(0, 0) }
  action pickLabeled3 = all { labeled' = 3, proseBytes' = 0, expected' = outcomeAt(3, 0) }
  action pickUnobservable = all { labeled' = 4, proseBytes' = 0, expected' = outcomeAt(4, 0) }
  action pickProse = all { labeled' = 4, proseBytes' = 40, expected' = outcomeAt(4, 40) }

  action step = any {
    pickNone,
    pickLabeled0,
    pickLabeled3,
    pickUnobservable,
    pickProse,
  }
}
