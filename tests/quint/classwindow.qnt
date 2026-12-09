/// Mirrors: src/regions/window.zig ClassWindow.advance / present.
/// Omits: evidence extraction, f32 rounding, per-line records for blank lines.
///
/// The window keeps `added`/`removed` cursors over a sorted entry list and
/// counts each Equivalence_Class once. It is correct only while `lo` and `hi`
/// never decrease (documented at ClassWindow.advance); the
/// `advanceBackwards` Mutant drops the `hi` precondition and must violate the
/// invariant, which brute-force recounts the classes in [lo, hi).

module classwindow {
  type Entry = { line: int, cls: int }

  pure val entries: List[Entry] = [
    { line: 1, cls: 0 },
    { line: 2, cls: 1 },
    { line: 4, cls: 0 },
    { line: 5, cls: 2 },
  ]

  var lo: int
  var hi: int
  var added: int
  var removed: int
  var present: int

  // Brute force: classes with at least one start line in [lo, hi).
  pure def brute(lo: int, hi: int): int =
    entries.foldl(Set(), (acc, e) =>
      if (e.line >= lo and e.line < hi) acc.union(Set(e.cls)) else acc
    ).size()

  pure def countBefore(h: int): int =
    entries.foldl(0, (acc, e) => if (e.line < h) acc + 1 else acc)

  pure def classesIn(es: List[Entry]): Set[int] =
    es.foldl(Set(), (acc, e) => acc.union(Set(e.cls)))

  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def imin(a: int, b: int): int = if (a < b) a else b

  def nextAdded(hi2: int): int = imax(added, countBefore(hi2))

  def nextRemoved(lo2: int, hi2: int): int = imin(imax(removed, countBefore(lo2)), nextAdded(hi2))

  action init = all {
    lo' = 0,
    hi' = 0,
    added' = 0,
    removed' = 0,
    present' = 0,
  }

  action advance(lo2: int, hi2: int): bool = all {
    lo2 >= lo,
    hi2 >= hi,
    lo' = lo2,
    hi' = hi2,
    added' = nextAdded(hi2),
    removed' = nextRemoved(lo2, hi2),
    present' = classesIn(entries.slice(nextRemoved(lo2, hi2), nextAdded(hi2))).size(),
  }

  // Mutant: no `hi2 >= hi` precondition.
  action advanceBackwards(lo2: int, hi2: int): bool = all {
    lo2 >= lo,
    lo' = lo2,
    hi' = hi2,
    added' = nextAdded(hi2),
    removed' = nextRemoved(lo2, hi2),
    present' = classesIn(entries.slice(nextRemoved(lo2, hi2), nextAdded(hi2))).size(),
  }

  action step = any {
    nondet lo2 = oneOf(0.to(6))
    nondet hi2 = oneOf(0.to(6))
    advance(lo2, hi2),
  }

  action stepBackwards = any {
    nondet lo2 = oneOf(0.to(6))
    nondet hi2 = oneOf(0.to(6))
    advanceBackwards(lo2, hi2),
  }

  val presentMatches = present == brute(lo, hi)
}
