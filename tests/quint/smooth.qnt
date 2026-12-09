/// Mirrors: src/regions/outcome.zig smoothOne / smoothSegmented.
/// Omits: evidence extraction, f32 rounding, the Outcome payloads (abstract
/// ints 0/1 stand for any Outcome), and the exact boundary-splitting code
/// (the segments are given directly).
///
/// Arithmetic: none (run lengths only).

module smooth {
  type Run = { o: int, n: int }

  // Two segments, as if a boundary fell at line 3.
  pure val segments: List[List[int]] = [[0, 1, 0], [1, 1, 0, 0]]
  pure val hys = 2

  pure def runsOf(xs: List[int]): List[Run] = {
    val st = xs.foldl(
      { done: [], curO: 0, curN: 0 },
      (s, x) =>
        if (s.curN == 0) { done: s.done, curO: x, curN: 1 }
        else if (s.curO == x) { done: s.done, curO: x, curN: s.curN + 1 }
        else { done: s.done.append({ o: s.curO, n: s.curN }), curO: x, curN: 1 }
    )
    st.done.append({ o: st.curO, n: st.curN })
  }

  // A non-first run shorter than hys is replaced by the preceding kept outcome.
  pure def smoothRuns(rs: List[Run]): List[Run] = {
    val st = rs.foldl(
      { started: false, done: [], curO: 0, curN: 0 },
      (s, r) =>
        if (s.started == false) { started: true, done: s.done, curO: r.o, curN: r.n }
        else if (s.curO == r.o) { started: true, done: s.done, curO: s.curO, curN: s.curN + r.n }
        else if (r.n >= hys) { started: true, done: s.done.append({ o: s.curO, n: s.curN }), curO: r.o, curN: r.n }
        else { started: true, done: s.done, curO: s.curO, curN: s.curN + r.n }
    )
    st.done.append({ o: st.curO, n: st.curN })
  }

  // Mutant: no hysteresis at all.
  pure def smoothNoRule(rs: List[Run]): List[Run] = rs

  /// Within a segment, every run except the first has length at least hys.
  pure def runsLongEnough(rs: List[Run]): bool =
    rs.foldl(
      { first: true, ok: true },
      (s, r) =>
        if (s.first) { first: false, ok: s.ok }
        else { first: false, ok: s.ok and r.n >= hys }
    ).ok

  val realOk = segments.foldl(true, (ok, seg) => ok and runsLongEnough(smoothRuns(runsOf(seg))))
  val mutantViolates = segments.foldl(true, (ok, seg) => ok and runsLongEnough(smoothNoRule(runsOf(seg))))

  var segIdx: int
  var expected: List[Run]

  action init = all { segIdx' = 0, expected' = smoothRuns(runsOf(segments[0])) }
  action pick0 = all { segIdx' = 0, expected' = smoothRuns(runsOf(segments[0])) }
  action pick1 = all { segIdx' = 1, expected' = smoothRuns(runsOf(segments[1])) }
  action step = any { pick0, pick1 }
}
