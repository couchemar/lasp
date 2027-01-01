/// The confidence floor and partial rule of the engine, written from the
/// requirement clauses.
///
/// Compared with: the engine's partial rule, derived floor and floor decision
/// (src/parser/floor_replay_test.zig rebuilds a Pattern, its weights and a
/// match state from each trace state and compares the real
/// scoring.isAdmissible, the floor the engine applies (scoring.floorOf over
/// the post-load derived floor) and the engine's floor gate with the model's
/// recorded expAdmissible, expFloor and expBuffered). Selection is checked by
/// the laws only.
/// Generates: per step one pattern of 1 to 8 elements drawn from the 16 element
/// forms (Keyword | Ident | Sym | Wild, literal, optional), a prior of 0..10
/// tenths, weights wk, wi, ws, wr in 0..4, one prefix match state (required
/// positions up to a prefix length, optional positions either matched or
/// skipped, each matched position Exact or Relaxed), and an explicit floor
/// either absent or a value of 0..10 tenths.
/// Omits: tokenization, the automaton, captures, constraints, count/extent, the
/// noise penalty, type names and pattern order other than the grammar index,
/// and the f32 rounding of real weights (the replay uses weights and ratios
/// where the model and f32 are exact).
/// Arithmetic: exact integers. A confidence or floor is a Rat { num, den }
/// with den > 0 and not reduced; ratios are compared by cross-multiplication.
/// Weights are non-negative integers; the cap is 3/10; prior and explicit floor
/// are multiples of 1/10 in 0..1. The rational helpers are local:
/// regions_common is not imported because its helpers and OD1 domains are
/// region-specific (coverage, log2(1 + k), margin, prose).
/// Naming: the Reference_Function `select` is written `selectWinner` because
/// `select` is a Quint built-in name (QNT101).
module floor {
  // ---- Types ----

  // Element class. Wild is the weight-zero class (engine .any/comment kinds).
  type Cls = Keyword | Ident | Sym | Wild
  type Quality = Exact | Relaxed
  type Elem = { cls: Cls, literal: bool, optional: bool }
  type Rat = { num: int, den: int }
  type Weights = { wk: int, wi: int, ws: int, wr: int }
  type Pattern = { seq: List[Elem], prior: Rat }

  // A match state: the matched sequence positions, and the subset matched at
  // Relaxed quality (the other matched positions are Exact). The generator
  // draws matched positions as a prefix set with optional positions skipped or
  // matched; `matched` may be empty (the empty prefix).
  type State = { matched: Set[int], relaxed: Set[int] }

  // The grammar floor: absent (derive per pattern) or explicit.
  type Explicit = NoExplicit | WithExplicit(Rat)

  // One region candidate passed to selection.
  type Candidate = {
    patternIndex: int,
    partial: bool,
    conf: Rat,
    length: int,
  }
  type Choice = NoWinner | Winner(Candidate)

  // A c_min result: no admissible prefix, or the exact-quality cost.
  type MaybeRat = NoAdmissiblePrefix | SomeRat(Rat)

  // ---- Domain limits and exact arithmetic ----

  pure val maxLen: int = 8
  pure val maxWeight: int = 4
  pure val priorDen: int = 10
  pure val cap: Rat = { num: 3, den: 10 }

  pure def ratMul(a: Rat, b: Rat): Rat = { num: a.num * b.num, den: a.den * b.den }
  pure def ratCompare(a: Rat, b: Rat): int =
    if (a.num * b.den < b.num * a.den) -1
    else if (a.num * b.den > b.num * a.den) 1
    else 0
  pure def ratLe(a: Rat, b: Rat): bool = a.num * b.den <= b.num * a.den
  pure def ratGe(a: Rat, b: Rat): bool = a.num * b.den >= b.num * a.den
  pure def ratMin(a: Rat, b: Rat): Rat = if (ratLe(a, b)) a else b

  // ---- Reference_Functions ----

  // Weight of one element at Exact quality. Wild contributes zero.
  pure def elemWeight(e: Elem, w: Weights): int =
    match e.cls {
      | Keyword => w.wk
      | Ident => w.wi
      | Sym => w.ws
      | Wild => 0
    }

  // Sum of the exact-quality weights of the whole sequence (max_score).
  pure def maxScore(p: Pattern, w: Weights): int =
    p.seq.foldl(0, (acc, e) => acc + elemWeight(e, w))

  // Engine admissibility (bufferPartialCandidates): at least two required
  // (non-optional) matched positions and a literal word among the matched
  // positions. Optional positions do not count toward the required two, but a
  // matched optional literal still counts as a literal word.
  pure def requiredMatchedCount(p: Pattern, positions: Set[int]): int =
    positions.fold(0, (n, i) =>
      if (i >= 0 and i < p.seq.length() and not (p.seq[i].optional)) n + 1 else n)
  pure def hasLiteralMatched(p: Pattern, positions: Set[int]): bool =
    positions.filter(i => i >= 0 and i < p.seq.length() and p.seq[i].literal).size() > 0
  pure def admissible(p: Pattern, positions: Set[int]): bool =
    requiredMatchedCount(p, positions) >= 2 and hasLiteralMatched(p, positions)

  // Per-position quality: Relaxed for a position in `relaxed`, else Exact.
  pure def qualityOf(state: State, i: int): Quality =
    if (state.relaxed.contains(i)) Relaxed else Exact

  // True when every required element of p is matched. A state with all
  // required elements matched is a full match; otherwise it is a proper prefix.
  pure def allRequiredMatched(p: Pattern, positions: Set[int]): bool =
    p.seq.indices().forall(i => p.seq[i].optional or positions.contains(i))

  // The evidence ratio before prior: matched weight / max_score, capped at 1,
  // and 0 when max_score is 0. A Relaxed matched position contributes wr; an
  // Exact one contributes its class weight.
  pure def evidence(p: Pattern, w: Weights, state: State): Rat = {
    val max = maxScore(p, w)
    if (max == 0) { num: 0, den: 1 }
    else {
      val matched = state.matched.fold(0, (sum, i) =>
        sum + (if (state.relaxed.contains(i)) w.wr else elemWeight(p.seq[i], w)))
      val capped = if (matched > max) max else matched
      { num: capped, den: max }
    }
  }

  // Confidence = evidence ratio times the pattern's prior, capped at 1.
  pure def conf(p: Pattern, w: Weights, state: State): Rat = {
    val scaled = ratMul(evidence(p, w, state), p.prior)
    if (ratCompare(scaled, { num: 1, den: 1 }) > 0) { num: 1, den: 1 } else scaled
  }

  // Cheapest admissible prefix at exact quality, before prior.
  // Minimum evidence ratio over all reachable admissible exact prefix states
  // (positions 0..k-1, required present, optional matched or skipped). This
  // includes optional elements: an optional literal may satisfy admissibility
  // (design C2 text said "required positions only"; the Finding in task 1.3
  // showed that misses optional literals, so the model uses the reachable
  // prefix-state minimum, which is the safe floor basis). Undefined when no
  // reachable prefix state is admissible.
  pure def cmin(p: Pattern, w: Weights): MaybeRat = {
    val max = maxScore(p, w)
    val ratios = 0.to(p.seq.length()).fold(Set(), (acc, k) =>
      acc.union(exactPrefixStates(p, k)
        .filter(s => admissible(p, s.matched))
        .map(s => {
          val matched = s.matched.fold(0, (sum, j) => sum + elemWeight(p.seq[j], w))
          val capped = if (matched > max) max else matched
          if (max == 0) { num: 0, den: 1 } else { num: capped, den: max }
        })))
    if (ratios.size() == 0) NoAdmissiblePrefix
    else SomeRat(ratios.fold({ num: 1, den: 1 }, (best, r) => ratMin(best, r)))
  }

  // Derived floor: min(cap, c_min * prior); the cap when c_min is undefined.
  pure def derivedFloor(p: Pattern, w: Weights): Rat =
    match cmin(p, w) {
      | NoAdmissiblePrefix => cap
      | SomeRat(c) => ratMin(cap, ratMul(c, p.prior))
    }

  // Explicit wins; otherwise the derived floor.
  pure def floorOf(p: Pattern, w: Weights, explicit: Explicit): Rat =
    match explicit {
      | NoExplicit => derivedFloor(p, w)
      | WithExplicit(v) => v
    }

  // A candidate is buffered when its confidence reaches the floor, and a
  // proper prefix is additionally admissible (the two conditions the engine
  // applies to a partial candidate). A full match needs only the floor.
  pure def bufferedAtFloor(p: Pattern, w: Weights, f: Rat, state: State): bool =
    ratGe(conf(p, w, state), f)
      and (allRequiredMatched(p, state.matched) or admissible(p, state.matched))
  pure def buffered(p: Pattern, w: Weights, explicit: Explicit, state: State): bool =
    bufferedAtFloor(p, w, floorOf(p, w, explicit), state)

  // Exact-quality match state matching exactly `positions`.
  pure def exactState(positions: Set[int]): State = { matched: positions, relaxed: Set() }

  // Exact-quality prefix states of prefix length k: every required position
  // below k is matched, every optional position below k is matched or skipped.
  pure def exactPrefixStates(p: Pattern, k: int): Set[State] = {
    val positions = 0.to(k - 1)
    val optionalPositions = positions.filter(i => p.seq[i].optional)
    optionalPositions.powerset().map(skip =>
      exactState(positions.filter(i => not (skip.contains(i)))))
  }

  // A proper prefix (not all required elements matched) that is buffered is a
  // partial candidate; a buffered state with all required elements matched is
  // a full candidate.
  pure def isPartial(p: Pattern, w: Weights, explicit: Explicit, state: State): bool =
    not (allRequiredMatched(p, state.matched)) and buffered(p, w, explicit, state)

  // The floor of the pattern at index i in a pattern list. The Reference
  // Function depends only on the pattern; the list wrapper is what makes
  // floor locality checkable (a Mutant may depend on the list).
  pure def floorInList(ps: List[Pattern], i: int, w: Weights): Rat =
    derivedFloor(ps[i], w)

  // Selection order: full before partial, highest confidence, longest, lowest
  // grammar index (patternIndex).
  pure def beats(a: Candidate, b: Candidate): bool =
    if (a.partial != b.partial) not (a.partial)
    else if (ratCompare(a.conf, b.conf) != 0) ratCompare(a.conf, b.conf) > 0
    else if (a.length != b.length) a.length > b.length
    else a.patternIndex < b.patternIndex
  // Named selectWinner because `select` is a Quint built-in name.
  pure def selectWinner(candidates: List[Candidate]): Choice =
    if (candidates.length() == 0) NoWinner
    else Winner(candidates.slice(1, candidates.length()).foldl(
      candidates[0], (best, c) => if (beats(c, best)) c else best))

  // ---- Generator (Requirement 5.5, design "Modeling") ----

  pure val clsGen: Set[Cls] = Set(Keyword, Ident, Sym, Wild)
  pure val elemGen: Set[Elem] =
    clsGen.map(c =>
      Set(false, true).map(lit =>
        Set(false, true).map(opt => { cls: c, literal: lit, optional: opt })).flatten()).flatten()

  var pattern: Pattern
  var other: Pattern
  var weights: Weights
  var state: State
  var explicit: Explicit
  // The model's answers for the drawn inputs, recorded in every state so the
  // Zig replay compares the real code with them (not with a local copy):
  // admissibility of `state.matched`, the floor in force (explicit or derived)
  // and the buffered decision of `state`.
  var expAdmissible: bool
  var expFloor: Rat
  var expBuffered: bool

  // Records the model's answers for one drawn input.
  action record(p: Pattern, q: Pattern, w: Weights, s: State, e: Explicit): bool = all {
    pattern' = p,
    other' = q,
    weights' = w,
    state' = s,
    explicit' = e,
    expAdmissible' = admissible(p, s.matched),
    expFloor' = floorOf(p, w, e),
    expBuffered' = buffered(p, w, e, s),
  }

  // Draws one pattern, weight record, prefix match state and explicit floor.
  action draw: bool = {
    nondet n = 1.to(maxLen).oneOf()
    nondet e0 = elemGen.oneOf()
    nondet e1 = elemGen.oneOf()
    nondet e2 = elemGen.oneOf()
    nondet e3 = elemGen.oneOf()
    nondet e4 = elemGen.oneOf()
    nondet e5 = elemGen.oneOf()
    nondet e6 = elemGen.oneOf()
    nondet e7 = elemGen.oneOf()
    nondet m = 1.to(maxLen).oneOf()
    nondet o0 = elemGen.oneOf()
    nondet o1 = elemGen.oneOf()
    nondet o2 = elemGen.oneOf()
    nondet o3 = elemGen.oneOf()
    nondet o4 = elemGen.oneOf()
    nondet o5 = elemGen.oneOf()
    nondet o6 = elemGen.oneOf()
    nondet o7 = elemGen.oneOf()
    nondet priorNum = 0.to(priorDen).oneOf()
    nondet otherPriorNum = 0.to(priorDen).oneOf()
    nondet wk = 0.to(maxWeight).oneOf()
    nondet wi = 0.to(maxWeight).oneOf()
    nondet ws = 0.to(maxWeight).oneOf()
    nondet wr = 0.to(maxWeight).oneOf()
    // Prefix length 0..n; optional positions below k may be skipped; matched
    // positions get an arbitrary Exact/Relaxed split.
    nondet k = 0.to(n).oneOf()
    nondet skipMask = 0.to(n - 1).powerset().oneOf()
    nondet relaxedMask = 0.to(n - 1).powerset().oneOf()
    nondet explicitChoice = 0.to(1).oneOf()
    nondet explicitNum = 0.to(priorDen).oneOf()
    val p: Pattern = {
      seq: [e0, e1, e2, e3, e4, e5, e6, e7].slice(0, n),
      prior: { num: priorNum, den: priorDen },
    }
    val q: Pattern = {
      seq: [o0, o1, o2, o3, o4, o5, o6, o7].slice(0, m),
      prior: { num: otherPriorNum, den: priorDen },
    }
    val w: Weights = { wk: wk, wi: wi, ws: ws, wr: wr }
    val matched = 0.to(k - 1).filter(i =>
      not (p.seq[i].optional and skipMask.contains(i)))
    val relaxed = matched.filter(i => relaxedMask.contains(i))
    val s: State = { matched: matched, relaxed: relaxed }
    val e: Explicit =
      if (explicitChoice == 0) NoExplicit
      else WithExplicit({ num: explicitNum, den: priorDen })
    record(p, q, w, s, e)
  }

  // Fixed P1 shape: seven literal required elements, two matched (witness helper).
  action drawP1: bool = {
    val e: Elem = { cls: Keyword, literal: true, optional: false }
    nondet priorNum = 0.to(priorDen).oneOf()
    nondet wk = 0.to(maxWeight).oneOf()
    nondet wi = 0.to(maxWeight).oneOf()
    nondet ws = 0.to(maxWeight).oneOf()
    nondet wr = 0.to(maxWeight).oneOf()
    val p: Pattern = { seq: [e, e, e, e, e, e, e], prior: { num: priorNum, den: priorDen } }
    val q: Pattern = { seq: [e, e, e], prior: { num: priorNum, den: priorDen } }
    val w: Weights = { wk: wk, wi: wi, ws: ws, wr: wr }
    val s: State = { matched: Set(0, 1), relaxed: Set() }
    record(p, q, w, s, NoExplicit)
  }

  action init = draw
  action step = any { draw, drawP1 }

  // ---- Laws (task 1.2) ----

  // The derived floor never exceeds the cap.
  // Source: requirements.md Requirement 2.5 and decision D1 (floor capped at 0.3)
  val check_floorBelowCap = ratLe(derivedFloor(pattern, weights), cap)

  // The derived floor depends only on the pattern and weights, not on other
  // patterns in the grammar and not on the pattern's position in the list.
  // Source: requirements.md Requirement 2.2 (floor depends only on pattern sequence and weights)
  val check_floorLocal =
    floorInList([pattern], 0, weights) == derivedFloor(pattern, weights)
      and floorInList([other, pattern], 1, weights) == derivedFloor(pattern, weights)
      and floorInList([pattern, other], 0, weights) == derivedFloor(pattern, weights)

  // At exact quality, a full match scores at least as high as any proper
  // prefix (monotonic weights: adding matched positions cannot lower evidence).
  // Source: requirements.md Requirement 5.2 (a full match at full quality scores at least as high as any partial of its pattern)
  val check_fullAtLeastPartial = {
    val full = exactState(pattern.seq.indices())
    0.to(pattern.seq.length()).forall(k =>
      exactPrefixStates(pattern, k).forall(s =>
        ratLe(conf(pattern, weights, s), conf(pattern, weights, full))))
  }

  // A prefix that is not admissible is never a partial candidate, whatever the
  // floor (explicit or derived) and whatever the confidence.
  // Source: requirements.md Requirement 5.2 and P4 (a non-admissible prefix is never a partial)
  val check_nonAdmissibleNeverPartial =
    not (admissible(pattern, state.matched)) implies not (isPartial(pattern, weights, explicit, state))

  // ---- Laws (task 1.3) ----

  // At exact quality, every admissible prefix meets the derived floor, at every
  // prior. A pattern with no admissible prefix has the cap as its floor.
  // Source: requirements.md Requirement 2.1 and 3.4 (admissible partial at full match quality is never dropped by the derived floor, at every prior)
  val check_admissibleNeverDropped = {
    val c = cmin(pattern, weights)
    val capWhenNoAdmissible = (c == NoAdmissiblePrefix) implies derivedFloor(pattern, weights) == cap
    val everyPrior = 0.to(priorDen).forall(priorNum => {
      val pr: Rat = { num: priorNum, den: priorDen }
      val f = match c { | NoAdmissiblePrefix => cap | SomeRat(cv) => ratMin(cap, ratMul(cv, pr)) }
      val p = { ...pattern, prior: pr }
      0.to(p.seq.length()).forall(k =>
        exactPrefixStates(p, k).forall(s =>
          admissible(p, s.matched) implies
            ratGe(conf(p, weights, s), f)))
    })
    capWhenNoAdmissible and everyPrior
  }

  // When the grammar states an explicit floor, it wins over the derived one.
  // Source: requirements.md Requirement 3.3 and ADR-0007 decision 1 (explicit min_confidence wins over derived floor)
  val check_explicitWins =
    match explicit {
      | NoExplicit => true
      | WithExplicit(v) => floorOf(pattern, weights, explicit) == v
    }

  // Raising the floor only removes candidates; it never adds one and never
  // reorders survivors (if the lower-floor winner survives the higher floor, it
  // remains the winner).
  // Source: requirements.md Requirement 3.5 (floor only adds or removes candidates, never reorders survivors)
  val check_floorOnlyFilters = {
    val sA = state
    val sB = exactState(other.seq.indices())
    val cA: Candidate = { patternIndex: 0, partial: not (allRequiredMatched(pattern, sA.matched)),
      conf: conf(pattern, weights, sA), length: sA.matched.size() }
    val cB: Candidate = { patternIndex: 1, partial: not (allRequiredMatched(other, sB.matched)),
      conf: conf(other, weights, sB), length: sB.matched.size() }
    0.to(priorDen).forall(n1 =>
      0.to(priorDen).forall(n2 => {
        val f1: Rat = { num: n1, den: priorDen }
        val f2: Rat = { num: n2, den: priorDen }
        val in1A = bufferedAtFloor(pattern, weights, f1, sA)
        val in1B = bufferedAtFloor(other, weights, f1, sB)
        val in2A = bufferedAtFloor(pattern, weights, f2, sA)
        val in2B = bufferedAtFloor(other, weights, f2, sB)
        val l1 = [cA, cB].select(c => if (c.patternIndex == 0) in1A else in1B)
        val l2 = [cA, cB].select(c => if (c.patternIndex == 0) in2A else in2B)
        ratLe(f1, f2) implies (
          (in2A implies in1A) and (in2B implies in1B)
          and match selectWinner(l1) {
            | NoWinner => true
            | Winner(w) => (if (w.patternIndex == 0) in2A else in2B) implies selectWinner(l2) == Winner(w)
          }
        )
      }))
  }

  // A candidate buffered under the literal cap is buffered under the derived
  // floor (the derived floor never rises above the cap).
  // Source: requirements.md Requirement 2.5 and 2.6 (derived floor never rises above the cap; no regression)
  val check_noRegression =
    bufferedAtFloor(pattern, weights, cap, state) implies buffered(pattern, weights, NoExplicit, state)

  // ---- Mutants (task 1.4) ----
  // Each mutant property is expected to be VIOLATED by quint_check (the mutant
  // breaks a law). The property names a law-shaped claim that the mutant makes
  // false.

  pure def derivedFloorCapOnly(_p: Pattern, _w: Weights): Rat = cap

  pure def derivedFloorF2(p: Pattern, w: Weights): Rat =
    match cmin(p, w) {
      | NoAdmissiblePrefix => cap
      | SomeRat(c) => ratMul(c, p.prior)
    }

  pure def cmax(p: Pattern, w: Weights): MaybeRat = {
    val max = maxScore(p, w)
    val ratios = 0.to(p.seq.length()).fold(Set(), (acc, k) =>
      acc.union(exactPrefixStates(p, k)
        .filter(s => admissible(p, s.matched))
        .map(s => {
          val matched = s.matched.fold(0, (sum, j) => sum + elemWeight(p.seq[j], w))
          val cappedM = if (matched > max) max else matched
          if (max == 0) { num: 0, den: 1 } else { num: cappedM, den: max }
        })))
    if (ratios.size() == 0) NoAdmissiblePrefix
    else SomeRat(ratios.fold({ num: 0, den: 1 }, (best, r) => if (ratLe(best, r)) r else best))
  }

  pure def derivedFloorLongest(p: Pattern, w: Weights): Rat =
    match cmax(p, w) {
      | NoAdmissiblePrefix => cap
      | SomeRat(c) => ratMin(cap, ratMul(c, p.prior))
    }

  pure def derivedFloorNoPrior(p: Pattern, w: Weights): Rat =
    match cmin(p, w) {
      | NoAdmissiblePrefix => cap
      | SomeRat(c) => ratMin(cap, c)
    }

  pure def admissibleGe3(p: Pattern, positions: Set[int]): bool =
    requiredMatchedCount(p, positions) >= 3 and hasLiteralMatched(p, positions)

  pure def admissibleGe1(p: Pattern, positions: Set[int]): bool =
    requiredMatchedCount(p, positions) >= 1 and hasLiteralMatched(p, positions)

  pure def bufferedStrict(p: Pattern, w: Weights, explicit: Explicit, state: State): bool =
    (ratCompare(conf(p, w, state), floorOf(p, w, explicit)) > 0)
      and (allRequiredMatched(p, state.matched) or admissible(p, state.matched))

  pure def floorInListCount(ps: List[Pattern], i: int, w: Weights): Rat =
    if (ps.length() > 1) cap else derivedFloor(ps[i], w)

  // Mutant: floor is the cap only (ignores c_min/prior). Violates law 1.
  // Source: requirements.md Requirement 2.1 (derived floor must not drop an admissible partial)
  val mutant_capOnlyNeverDrops =
    0.to(priorDen).forall(priorNum => {
      val p = { ...pattern, prior: { num: priorNum, den: priorDen } }
      0.to(p.seq.length()).forall(k =>
        exactPrefixStates(p, k).forall(s =>
          admissible(p, s.matched) implies
            ratGe(conf(p, weights, s), derivedFloorCapOnly(p, weights))))
    })

  // Mutant: floor is c_min*prior with no cap (rule F2). Violates law 8.
  // Source: requirements.md Requirement 2.5 and 2.6 (no regression above the cap)
  val mutant_f2NoRegression =
    bufferedAtFloor(pattern, weights, cap, state) implies
      bufferedAtFloor(pattern, weights, derivedFloorF2(pattern, weights), state)

  // Mutant: c_min taken from the longest/highest-evidence admissible prefix.
  // Violates law 1 for shorter admissible prefixes.
  // Source: requirements.md Requirement 2.1 (cheapest admissible prefix sets the floor)
  val mutant_longestPrefixNeverDrops = {
    val c = cmax(pattern, weights)
    0.to(priorDen).forall(priorNum => {
      val pr: Rat = { num: priorNum, den: priorDen }
      val f = match c { | NoAdmissiblePrefix => cap | SomeRat(cv) => ratMin(cap, ratMul(cv, pr)) }
      val p = { ...pattern, prior: pr }
      0.to(p.seq.length()).forall(k =>
        exactPrefixStates(p, k).forall(s =>
          admissible(p, s.matched) implies ratGe(conf(p, weights, s), f)))
    })
  }

  // Mutant: floor ignores prior. Violates law 1 when prior < 1.
  // Source: requirements.md Requirement 2.1 and OD-S1-1 (floor includes prior)
  val mutant_noPriorNeverDrops = {
    val c = cmin(pattern, weights)
    val f = match c { | NoAdmissiblePrefix => cap | SomeRat(cv) => ratMin(cap, cv) }
    0.to(priorDen).forall(priorNum => {
      val p = { ...pattern, prior: { num: priorNum, den: priorDen } }
      0.to(p.seq.length()).forall(k =>
        exactPrefixStates(p, k).forall(s =>
          admissible(p, s.matched) implies ratGe(conf(p, weights, s), f)))
    })
  }

  // Mutant: admissibility requires >= 3 required elements. Violates law 1 (a
  // real admissible 2-element prefix can be missed / floor misderived).
  // Source: requirements.md Requirement 5.2 and P4 (admissibility is two required elements and a literal word)
  val mutant_admissibleGe3NeverDrops = {
    val max = maxScore(pattern, weights)
    val ratios = 0.to(pattern.seq.length()).fold(Set(), (acc, k) =>
      acc.union(exactPrefixStates(pattern, k)
        .filter(s => admissibleGe3(pattern, s.matched))
        .map(s => {
          val matched = s.matched.fold(0, (sum, j) => sum + elemWeight(pattern.seq[j], weights))
          val cappedM = if (matched > max) max else matched
          if (max == 0) { num: 0, den: 1 } else { num: cappedM, den: max }
        })))
    val c = if (ratios.size() == 0) NoAdmissiblePrefix
      else SomeRat(ratios.fold({ num: 1, den: 1 }, (best, r) => ratMin(best, r)))
    0.to(priorDen).forall(priorNum => {
      val pr: Rat = { num: priorNum, den: priorDen }
      val floorGe3 = match c { | NoAdmissiblePrefix => cap | SomeRat(cv) => ratMin(cap, ratMul(cv, pr)) }
      val p = { ...pattern, prior: pr }
      0.to(p.seq.length()).forall(k =>
        exactPrefixStates(p, k).forall(s =>
          admissible(p, s.matched) implies ratGe(conf(p, weights, s), floorGe3)))
    })
  }

  // Mutant: admissibility requires >= 1 required element. Violates law 7.
  // Source: requirements.md Requirement 5.2 and P4 (a non-admissible prefix is never a partial)
  val mutant_admissibleGe1NeverPartial =
    not (admissible(pattern, state.matched)) implies
      not (not (allRequiredMatched(pattern, state.matched))
        and ratGe(conf(pattern, weights, state), floorOf(pattern, weights, explicit))
        and (allRequiredMatched(pattern, state.matched) or admissibleGe1(pattern, state.matched)))

  // Mutant: strict `>` instead of `>=` at the floor. Violates law 1 at equality.
  // Source: requirements.md Requirement 3.4 (confidence exactly at the floor passes)
  val mutant_strictFloorNeverDrops = {
    val c = cmin(pattern, weights)
    0.to(priorDen).forall(priorNum => {
      val pr: Rat = { num: priorNum, den: priorDen }
      val f = match c { | NoAdmissiblePrefix => cap | SomeRat(cv) => ratMin(cap, ratMul(cv, pr)) }
      val p = { ...pattern, prior: pr }
      0.to(p.seq.length()).forall(k =>
        exactPrefixStates(p, k).forall(s =>
          admissible(p, s.matched) implies ratCompare(conf(p, weights, s), f) > 0))
    })
  }

  // Mutant: floor depends on pattern count. Violates law 3.
  // Source: requirements.md Requirement 2.2 (floor does not depend on other patterns)
  val mutant_countDependentFloorLocal =
    floorInListCount([pattern], 0, weights) == derivedFloor(pattern, weights)
      and floorInListCount([other, pattern], 1, weights) == derivedFloor(pattern, weights)
      and floorInListCount([pattern, other], 0, weights) == derivedFloor(pattern, weights)

  // ---- Witnesses (task 1.4) ----

  // Can a long all-literal pattern be admissible at two matched elements yet be
  // dropped by the cap-only floor (the P1 repro: seven literals, two matched)?
  // Source: requirements.md P1 (seven-literal pattern partial dropped below the literal 0.3 floor)
  val witness_longPatternDropped = not (
    pattern.seq.length() == 7
      and pattern.seq.indices().forall(i => pattern.seq[i].literal and not (pattern.seq[i].optional))
      and state.matched.size() == 2
      and admissible(pattern, state.matched)
      and not (bufferedAtFloor(pattern, weights, cap, state))
  )

  // Can lowering the floor (derived, below cap) admit a partial that wins
  // because no full candidate exists under the cap?
  // Source: requirements.md Requirement 2.1 and 3.5 (derived floor admits an admissible partial; floor only filters)
  val witness_floorFlipsWinner = not (
    {
      val sA = state
      val cA: Candidate = { patternIndex: 0, partial: not (allRequiredMatched(pattern, sA.matched)),
        conf: conf(pattern, weights, sA), length: sA.matched.size() }
      val sB = exactState(other.seq.indices())
      val cB: Candidate = { patternIndex: 1, partial: false,
        conf: conf(other, weights, sB), length: sB.matched.size() }
      val inCapA = bufferedAtFloor(pattern, weights, cap, sA)
      val inDerA = buffered(pattern, weights, NoExplicit, sA)
      val inCapB = bufferedAtFloor(other, weights, cap, sB)
      val inDerB = buffered(other, weights, NoExplicit, sB)
      cA.partial and inDerA and not (inCapA)
        and not (inCapB)
        and selectWinner([cA, cB].select(c => if (c.patternIndex == 0) inDerA else inDerB)) == Winner(cA)
        and selectWinner([cA, cB].select(c => if (c.patternIndex == 0) inCapA else inCapB)) == NoWinner
    }
  )
}
