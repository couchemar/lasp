/// The sliding class count of a Window, written from the requirement clauses.
///
/// Compared with: window.ClassWindow.advance (the Zig replay test groups the
/// state's `entries` into ClassStarts, builds one real ClassWindow per trace,
/// calls `advance(lo, hi)` once per state and compares the result with
/// `present`).
/// Generates: per trace, in `init`, 0 to 12 entries `(line, cls)` sorted by
/// line (a start line plus non-decreasing gaps of 0 to 2) with classes 0..3;
/// per step a random non-decreasing move `(lo2, hi2)` with `lo <= lo2 <= hi2`
/// and `hi <= hi2` (quint-oracle OD7-A), never decreasing.
/// Omits: evidence extraction, f32 rounding, per-line records for blank lines.
///
/// The window keeps `added`/`removed` cursors over the sorted entry list and
/// counts each Equivalence_Class once. It is correct only while `lo` and `hi`
/// never decrease (region-discovery R8.1). The Mutant `advanceBackwards` drops
/// the `hi` precondition and must violate the Property, which recounts the
/// classes in [lo, hi) from scratch.
module classwindow {
  import regions_common.* from "./regions_common"
  var entries: List[Entry]
  var lo: int
  var hi: int
  var added: int
  var removed: int
  var present: int
  // ---- Reference_Functions ----
  // Implements region-discovery R2.4 (each class counts once per span): the
  // number of distinct classes with a start line in [lo, hi), recounted from
  // scratch.
  pure def bruteClasses(es: List[Entry], lo: int, hi: int): int =
    es.foldl(Set(), (acc, e) =>
      if (e.line >= lo and e.line < hi) acc.union(Set(e.cls)) else acc
    ).size()
  // Incremental update: entries with a line below `h`, and the classes of a
  // slice of the sorted entry list.
  pure def countBefore(es: List[Entry], h: int): int =
    es.foldl(0, (acc, e) => if (e.line < h) acc + 1 else acc)
  pure def classesIn(es: List[Entry]): Set[int] =
    es.foldl(Set(), (acc, e) => acc.union(Set(e.cls)))
  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def imin(a: int, b: int): int = if (a < b) a else b
  def nextAdded(hi2: int): int = imax(added, countBefore(entries, hi2))
  def nextRemoved(lo2: int, hi2: int): int =
    imin(imax(removed, countBefore(entries, lo2)), nextAdded(hi2))
  // ---- Generator ----
  // One line of headroom past the last start line, so windows can cover all.
  def top: int = if (entries.length() == 0) 2 else entries[entries.length() - 1].line + 2
  action init = {
    nondet n = 0.to(maxEntries).oneOf()
    nondet g0 = 0.to(2).oneOf()
    nondet g1 = 0.to(2).oneOf()
    nondet g2 = 0.to(2).oneOf()
    nondet g3 = 0.to(2).oneOf()
    nondet g4 = 0.to(2).oneOf()
    nondet g5 = 0.to(2).oneOf()
    nondet g6 = 0.to(2).oneOf()
    nondet g7 = 0.to(2).oneOf()
    nondet g8 = 0.to(2).oneOf()
    nondet g9 = 0.to(2).oneOf()
    nondet g10 = 0.to(2).oneOf()
    nondet g11 = 0.to(2).oneOf()
    nondet c0 = 0.to(3).oneOf()
    nondet c1 = 0.to(3).oneOf()
    nondet c2 = 0.to(3).oneOf()
    nondet c3 = 0.to(3).oneOf()
    nondet c4 = 0.to(3).oneOf()
    nondet c5 = 0.to(3).oneOf()
    nondet c6 = 0.to(3).oneOf()
    nondet c7 = 0.to(3).oneOf()
    nondet c8 = 0.to(3).oneOf()
    nondet c9 = 0.to(3).oneOf()
    nondet c10 = 0.to(3).oneOf()
    nondet c11 = 0.to(3).oneOf()
    val gaps = [g0, g1, g2, g3, g4, g5, g6, g7, g8, g9, g10, g11]
    val cs = [c0, c1, c2, c3, c4, c5, c6, c7, c8, c9, c10, c11]
    val lines = range(0, maxEntries).foldl([], (acc, i) =>
      acc.append((if (i == 0) 0 else acc[i - 1]) + gaps[i]))
    all {
      entries' = range(0, maxEntries).foldl([], (acc, i) =>
        if (i < n) acc.append({ line: lines[i], cls: cs[i] }) else acc),
      lo' = 0,
      hi' = 0,
      added' = 0,
      removed' = 0,
      present' = 0,
    }
  }
  action advance(lo2: int, hi2: int): bool = all {
    lo2 >= lo,
    hi2 >= hi,
    lo' = lo2,
    hi' = hi2,
    entries' = entries,
    added' = nextAdded(hi2),
    removed' = nextRemoved(lo2, hi2),
    present' = classesIn(entries.slice(nextRemoved(lo2, hi2), nextAdded(hi2))).size(),
  }
  // Mutant: no `hi2 >= hi` precondition.
  action advanceBackwards(lo2: int, hi2: int): bool = all {
    lo2 >= lo,
    lo' = lo2,
    hi' = hi2,
    entries' = entries,
    added' = nextAdded(hi2),
    removed' = nextRemoved(lo2, hi2),
    present' = classesIn(entries.slice(nextRemoved(lo2, hi2), nextAdded(hi2))).size(),
  }
  // A random non-decreasing move: hi2 in hi..top (or stays), lo2 in lo..hi2.
  action step = {
    nondet hi2 = hi.to(imax(hi, imin(hi + 4, top))).oneOf()
    nondet lo2 = lo.to(imin(hi2, lo + 4)).oneOf()
    advance(lo2, hi2)
  }
  // The Mutant's move: hi2 anywhere in 0..top, so it can go back.
  action stepBackwards = {
    nondet hi2 = 0.to(top).oneOf()
    nondet lo2 = lo.to(lo + 2).oneOf()
    advanceBackwards(lo2, hi2)
  }
  // ---- Properties ----
  // The generator stays inside the domain.
  // Source: quint-oracle Requirement 2.3 and 2.4 (0 to 12 entries sorted by
  // line, classes 0..3); region-discovery R8.1 (lo <= hi)
  val check_generatedWellFormed = entriesWellFormed(entries) and 0 <= lo and lo <= hi
  // The incremental count equals a recount.
  // Source: region-discovery R2.4 (each class counts once per span);
  // quint-oracle Requirement 6.1
  val check_presentIsClassCount = present == bruteClasses(entries, lo, hi)
}
