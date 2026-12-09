/// Shared types, exact arithmetic and well-formedness helpers of the region
/// models (classify, relations, smooth, classwindow, witnesses).
///
/// Compared with: nothing directly. The models that import this module are
/// compared with outcome.classify, outcome.smoothSegmented and
/// window.ClassWindow.advance by the Zig replay test.
/// Generates: nothing. The importing models draw their inputs from the
/// domains named here.
/// Omits: evidence extraction, f32 rounding, blank-line handling.
///
/// Numeric representation (OD1): inputs are exactly representable.
///   k             in {0, 1, 3, 7}, so log2(1 + k) is 0, 1, 2, 3 exactly;
///   denom         a power of two (1, 2, 4, 8, 16);
///   credit        an integer in 0..denom;
///   content, prose integers;
///   min_cov, margin, prose_win, class_hint: integers `num` over the
///                 denominator `den` (8), so multiples of 1/8.
/// Integer and f32 computations then agree on every decision, and ties are
/// exact. Other k values and non-dyadic parameters (the default margin 0.15)
/// are outside this model.
module regions_common {
  // A Candidate seen from one Window: credited bytes, Content_Bytes of the
  // Window, observability, and k (the class count of region-discovery R2.4,
  // taken as given, not derived from classes).
  type Cand = { credit: int, denom: int, observable: bool, k: int }

  // One input of the winner rule. `labeled` is -1 for none, else an index into
  // `cands`. Parameters are numerators over `den`; `classHint` is drawn in
  // 0..maxClassHint and scales only the labeled candidate's score (hintWeight).
  type Input = {
    cands: List[Cand],
    content: int,
    prose: int,
    labeled: int,
    minCov: int,
    margin: int,
    proseWin: int,
    classHint: int,
    den: int,
  }

  // Outcome of a line (region-discovery R4.3 to R4.5, R3.4). The Ambiguous
  // payload is a set of candidate indices.
  type Outcome = Explained(int) | Ambiguous(Set[int]) | Unknown | Prose

  // A ClassWindow entry: the line an event starts on and its class.
  type Entry = { line: int, cls: int }

  // ---- Domains (OD1) ----
  pure val kValues: Set[int] = Set(0, 1, 3, 7)
  pure val denomValues: Set[int] = Set(1, 2, 4, 8, 16)
  pure val paramDen: int = 8
  // class_hint is a multiple of 1/8 in 0..10, the types.Params range (80/8).
  pure val maxClassHint: int = 80
  pure val maxCands: int = 5
  pure val maxOutcomes: int = 12
  pure val maxEntries: int = 12

  // ---- Exact arithmetic (design D15) ----

  // log2(1 + k) for k in kValues. Source: region-discovery R2.4.
  pure val logTable: int -> int = Map(0 -> 0, 1 -> 1, 3 -> 2, 7 -> 3)
  pure def logK(k: int): int = logTable.get(k)

  // coverage = credit / denom (region-discovery R4.1). Coverage at least
  // `num / den`, cross-multiplied: credit * den >= num * denom.
  pure def covAtLeast(c: Cand, num: int, den: int): bool =
    c.credit * den >= num * c.denom

  // score = coverage * log2(1 + k) = credit * logK / denom (R4.1). Compare the
  // scores of a and b without division: sa >= sb  <=>  ca*La*db >= cb*Lb*da.
  pure def scoreAtLeast(a: Cand, b: Cand): bool =
    a.credit * logK(a.k) * b.denom >= b.credit * logK(b.k) * a.denom

  // score > 0 exactly when credit > 0 and logK > 0 (R4.2).
  pure def scorePositive(c: Cand): bool = c.credit * logK(c.k) > 0

  // score_c >= best * (1 - margin/den), cross-multiplied (R4.3, R4.4):
  // cc*Lc*db*den >= cb*Lb*dc*(den - margin).
  // With the class hint, score_c = credit * logK * wc / (denom * den), where wc
  // is `hintWeight` of the candidate; the inequality is cross-multiplied again:
  // cc*Lc*wc*db*den >= cb*Lb*wb*dc*(den - margin).
  pure def withinMargin(c: Cand, wc: int, best: Cand, wb: int, margin: int, den: int): bool =
    c.credit * logK(c.k) * wc * best.denom * den
      >= best.credit * logK(best.k) * wb * c.denom * (den - margin)
  // The score factor of candidate j over `den`: (1 + class_hint) * den for the
  // labeled candidate, den for the others. Only the score is scaled; coverage
  // and eligibility use the unscaled values.
  // Source: region-hints R4.1 and R4.2 (multiply the labeled candidate's score
  // by 1 + class_hint; the hint never changes coverage or eligibility).
  pure def hintWeight(i: Input, j: int): int =
    if (i.labeled == j) i.den + i.classHint else i.den

  // prose >= prose_win * content, cross-multiplied; false for an empty window
  // (R3.4).
  pure def proseAtLeast(content: int, prose: int, num: int, den: int): bool =
    content > 0 and prose * den >= num * content

  // ---- Well-formedness helpers (Requirement 2.4) ----

  // Source: region-discovery R2.7 (coverage never exceeds 1: credit <= denom);
  // quint-oracle OD1 (denom a power of two, k in {0, 1, 3, 7}).
  pure def candWellFormed(c: Cand): bool =
    c.credit >= 0 and c.credit <= c.denom and denomValues.contains(c.denom) and kValues.contains(c.k)

  // Source: quint-oracle OD1 (parameters are multiples of 1/8 in 0..1).
  pure def paramWellFormed(num: int, den: int): bool =
    den == paramDen and num >= 0 and num <= den

  // Source: quint-oracle Requirement 2.1 (1 to 5 candidates); region-discovery
  // R3.3 (prose bytes are part of the Content_Bytes, so prose <= content);
  // quint-oracle OD1 (class_hint a multiple of 1/8 in 0..10); the labeled index
  // is -1 or inside the list.
  pure def inputWellFormed(i: Input): bool =
    i.cands.length() >= 1 and i.cands.length() <= maxCands
    and i.cands.indices().forall(j => candWellFormed(i.cands[j]))
    and i.content >= 0 and i.prose >= 0 and i.prose <= i.content
    and i.labeled >= -1 and i.labeled < i.cands.length()
    and paramWellFormed(i.minCov, i.den)
    and paramWellFormed(i.margin, i.den)
    and paramWellFormed(i.proseWin, i.den)
    and i.classHint >= 0 and i.classHint <= maxClassHint

  // Source: region-discovery R5.1 (hysteresis is an integer at least 1);
  // quint-oracle Requirement 2.2 (1 to 4).
  pure def hysteresisWellFormed(h: int): bool = h >= 1 and h <= 4

  // Source: quint-oracle Requirement 2.2 (1 to 12 Outcomes); boundaries strictly
  // increasing and strictly inside the sequence, each in 1..len-1
  // (region-discovery R5.1: a boundary separates two lines).
  pure def boundariesWellFormed(len: int, bs: List[int]): bool =
    len >= 1 and len <= maxOutcomes
    and bs.indices().forall(j => bs[j] >= 1 and bs[j] <= len - 1)
    and bs.indices().forall(j => j == 0 or bs[j - 1] < bs[j])

  // Source: quint-oracle Requirement 2.3 (0 to 12 entries sorted by line);
  // region-discovery R2.4 (classes are drawn from a small set, here 0..3).
  pure def entriesWellFormed(es: List[Entry]): bool =
    es.length() <= maxEntries
    and es.indices().forall(j => es[j].line >= 0 and es[j].cls >= 0 and es[j].cls <= 3)
    and es.indices().forall(j => j == 0 or es[j - 1].line <= es[j].line)

  // Source: region-discovery R8.1 (Window bounds never decrease from line to
  // line); lo <= hi.
  pure def moveWellFormed(lo: int, hi: int, lo2: int, hi2: int): bool =
    lo2 >= lo and hi2 >= hi and lo2 <= hi2
}
