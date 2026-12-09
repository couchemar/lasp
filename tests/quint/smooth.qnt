/// The smoothing rule of the Region layer, written from the requirement
/// clauses.
///
/// Compared with: outcome.smoothSegmented (the Zig replay test decodes
/// `outcomes`, `hysteresis` and `boundaries` from each state and compares the
/// real result with `expected`, then smooths `expected` again and compares
/// with `expectedTwice`).
/// Generates: per step a fresh sequence of 1 to 12 Outcomes over two candidate
/// indices (`Explained(0)`, `Explained(1)`, `Ambiguous({0, 1})`, `Unknown`,
/// `Prose`), a `hysteresis` of 1 to 4 and a strictly increasing boundary list
/// inside 1..len-1 (each gap included or not).
/// Omits: how per-line Outcomes and boundaries are computed, blank-line
/// filling, Region building.
/// Arithmetic: none (run lengths only).
module smooth {
  import regions_common.* from "./regions_common"
  type Run = { o: Outcome, n: int }
  // ---- Reference_Functions ----
  // Maximal runs of equal Outcomes, in order.
  pure def runsOf(xs: List[Outcome]): List[Run] =
    xs.foldl([], (rs, x) =>
      if (rs.length() > 0 and rs[rs.length() - 1].o == x)
        rs.replaceAt(rs.length() - 1, { o: x, n: rs[rs.length() - 1].n + 1 })
      else rs.append({ o: x, n: 1 }))
  // Appends a run, merging it into the last one when the Outcomes are equal.
  pure def pushRun(rs: List[Run], r: Run): List[Run] =
    if (rs.length() > 0 and rs[rs.length() - 1].o == r.o)
      rs.replaceAt(rs.length() - 1, { o: r.o, n: rs[rs.length() - 1].n + r.n })
    else rs.append(r)
  pure def expand(rs: List[Run]): List[Outcome] =
    rs.foldl([], (out, r) => range(0, r.n).foldl(out, (acc, _i) => acc.append(r.o)))
  // Implements region-discovery R5.1: scanning runs in order, a run shorter
  // than `h` takes the Outcome of the previous kept run (after earlier
  // replacements and merges), except the first run; equal neighbours merge.
  pure def smoothSegment(seg: List[Outcome], h: int): List[Outcome] =
    expand(runsOf(seg).foldl([], (kept, r) =>
      if (kept.length() == 0 or r.n >= h) pushRun(kept, r)
      else pushRun(kept, { o: kept[kept.length() - 1].o, n: r.n })))
  // The segments between boundaries: [0, b0), [b0, b1), ..., [bk, len).
  pure def segmentsOf(xs: List[Outcome], bs: List[int]): List[List[Outcome]] = {
    val starts = [0].concat(bs)
    val ends = bs.append(xs.length())
    range(0, starts.length()).foldl([], (segs, j) => segs.append(xs.slice(starts[j], ends[j])))
  }
  pure def concatAll(segs: List[List[Outcome]]): List[Outcome] =
    segs.foldl([], (out, s) => out.concat(s))
  // Implements region-discovery R5.1 per segment, region-hints D9 (a run never
  // absorbs, or is absorbed by, a run across a boundary).
  pure def smoothRuns(xs: List[Outcome], h: int, bs: List[int]): List[Outcome] =
    concatAll(segmentsOf(xs, bs).foldl([], (out, s) => out.append(smoothSegment(s, h))))
  // ---- Mutants (Requirement 5.5; each must be killed, see the notes) ----
  // Mutant prevInput (one-pass merge that does not re-check merged runs): a
  // short run takes the Outcome of the previous run of the input, not of the
  // previous kept run.
  pure def smoothSegmentPrevInput(seg: List[Outcome], h: int): List[Outcome] = {
    val rs = runsOf(seg)
    expand(range(0, rs.length()).foldl([], (kept, j) =>
      if (j == 0 or rs[j].n >= h) pushRun(kept, rs[j])
      else pushRun(kept, { o: rs[j - 1].o, n: rs[j].n })))
  }
  pure def smoothPrevInput(xs: List[Outcome], h: int, bs: List[int]): List[Outcome] =
    concatAll(segmentsOf(xs, bs).foldl([], (out, s) => out.append(smoothSegmentPrevInput(s, h))))
  // Mutant acrossBoundary: smoothing ignores the boundaries.
  pure def smoothAcrossBoundary(xs: List[Outcome], h: int, _bs: List[int]): List[Outcome] =
    smoothSegment(xs, h)
  // Mutant shortAtMost: a run is short when its length is at most `h`.
  pure def smoothSegmentShortAtMost(seg: List[Outcome], h: int): List[Outcome] =
    expand(runsOf(seg).foldl([], (kept, r) =>
      if (kept.length() == 0 or r.n > h) pushRun(kept, r)
      else pushRun(kept, { o: kept[kept.length() - 1].o, n: r.n })))
  pure def smoothShortAtMost(xs: List[Outcome], h: int, bs: List[int]): List[Outcome] =
    concatAll(segmentsOf(xs, bs).foldl([], (out, s) => out.append(smoothSegmentShortAtMost(s, h))))
  // Pilot Mutant noRule (no hysteresis at all): the identity. It satisfies
  // all three laws, so only the oracle comparison kills it (audit row 14,
  // user decision: audit option a).
  pure def smoothNoRule(xs: List[Outcome], _h: int, _bs: List[int]): List[Outcome] = xs
  // Pilot Mutant firstReplaced: the first run of a segment is not exempt; a
  // short first run takes the Outcome of the run after it.
  pure def smoothSegmentFirstReplaced(seg: List[Outcome], h: int): List[Outcome] = {
    val rs = runsOf(seg)
    val rs1 = if (rs.length() > 1 and rs[0].n < h) [{ o: rs[1].o, n: rs[0].n }].concat(rs.slice(1, rs.length())) else rs
    smoothSegment(expand(rs1), h)
  }
  pure def smoothFirstReplaced(xs: List[Outcome], h: int, bs: List[int]): List[Outcome] =
    concatAll(segmentsOf(xs, bs).foldl([], (out, s) => out.append(smoothSegmentFirstReplaced(s, h))))
  // ---- Generator (Requirement 2.2, 2.4) ----
  pure val outcomeGen: Set[Outcome] =
    Set(Explained(0), Explained(1), Ambiguous(Set(0, 1)), Unknown, Prose)
  var outcomes: List[Outcome]
  var hysteresis: int
  var boundaries: List[int]
  var expected: List[Outcome]
  var expectedTwice: List[Outcome]
  // Draws one input constructively inside the domain; `answer` is the
  // Reference_Function (or a Mutant), recorded as `expected` and, applied to
  // its own result, as `expectedTwice`.
  action drawInput(answer: (List[Outcome], int, List[int]) => List[Outcome]): bool = {
    nondet len = 1.to(maxOutcomes).oneOf()
    nondet o0 = outcomeGen.oneOf()
    nondet o1 = outcomeGen.oneOf()
    nondet o2 = outcomeGen.oneOf()
    nondet o3 = outcomeGen.oneOf()
    nondet o4 = outcomeGen.oneOf()
    nondet o5 = outcomeGen.oneOf()
    nondet o6 = outcomeGen.oneOf()
    nondet o7 = outcomeGen.oneOf()
    nondet o8 = outcomeGen.oneOf()
    nondet o9 = outcomeGen.oneOf()
    nondet o10 = outcomeGen.oneOf()
    nondet o11 = outcomeGen.oneOf()
    nondet h = 1.to(4).oneOf()
    nondet gaps = 1.to(len - 1).powerset().oneOf()
    val xs = [o0, o1, o2, o3, o4, o5, o6, o7, o8, o9, o10, o11].slice(0, len)
    val bs = range(1, len).foldl([], (acc, b) => if (gaps.contains(b)) acc.append(b) else acc)
    val once = answer(xs, h, bs)
    all {
      outcomes' = xs,
      hysteresis' = h,
      boundaries' = bs,
      expected' = once,
      expectedTwice' = answer(once, h, bs),
    }
  }
  action init = drawInput(smoothRuns)
  action pickInput = drawInput(smoothRuns)
  action step = pickInput
  // Steps that record a Mutant's answers; the law named in the notes must be
  // violated, or (noRule, firstReplaced) traces generated with them must fail
  // the Zig replay.
  action pickInputPrevInput = drawInput(smoothPrevInput)
  action stepPrevInput = pickInputPrevInput
  action pickInputAcrossBoundary = drawInput(smoothAcrossBoundary)
  action stepAcrossBoundary = pickInputAcrossBoundary
  action pickInputShortAtMost = drawInput(smoothShortAtMost)
  action stepShortAtMost = pickInputShortAtMost
  action pickInputNoRule = drawInput(smoothNoRule)
  action stepNoRule = pickInputNoRule
  action pickInputFirstReplaced = drawInput(smoothFirstReplaced)
  action stepFirstReplaced = pickInputFirstReplaced
  // ---- Properties ----
  // The generator stays inside the domain.
  // Source: quint-oracle Requirement 2.2 and 2.4 (1 to 12 Outcomes,
  // hysteresis 1 to 4, boundaries strictly increasing inside the sequence)
  val check_generatedWellFormed = all {
    hysteresisWellFormed(hysteresis),
    boundariesWellFormed(outcomes.length(), boundaries),
    outcomes.indices().forall(j => outcomeGen.contains(outcomes[j])),
  }
  // Smoothing the smoothed sequence changes nothing.
  // Source: region-discovery R5.1 (after smoothing every run after the first
  // is at least `hysteresis` lines long); quint-oracle Requirement 5.2
  val check_smoothIdempotent = expectedTwice == expected
  // The segment [start, end) holding line i, from the boundaries alone.
  def segStart(i: int): int = boundaries.foldl(0, (s, b) => if (b <= i) b else s)
  def segEnd(i: int): int = boundaries.foldl(outcomes.length(), (e, b) => if (b > i and b < e) b else e)
  // Every smoothed line carries an Outcome that occurs in the input inside its
  // own segment.
  // Source: region-hints D9 and R3.2 (no run is absorbed across a boundary);
  // quint-oracle Requirement 5.3
  val check_smoothNoLeakage = all {
    expected.length() == outcomes.length(),
    expected.indices().forall(i =>
      segStart(i).to(segEnd(i) - 1).exists(j => outcomes[j] == expected[i])),
  }
  // Hysteresis 1 leaves every sequence unchanged.
  // Source: region-discovery R5.1 (every run is at least 1 line long, so no
  // run is short); quint-oracle Requirement 5.4
  val check_hysteresisOneIdentity = hysteresis == 1 implies expected == outcomes
}
