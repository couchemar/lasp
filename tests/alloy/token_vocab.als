// Alloy 6 model of the token-vocabulary resolution: a Preset extended or
// replaced by a Declared section (new kinds, in-place overrides, removals),
// fragment merging with late binding, the implicit K3 keyword kind, and the
// cross-kind winner rule (`first` / `longest`).
//
// A match is abstracted to the fragment names it references plus, for a
// fragment, an opaque body; expression matching is not modeled here.

module lasp/token_vocab

abstract sig Bool {}
one sig True, False extends Bool {}

sig Name {}
sig Body {}

abstract sig Class { cname: one Name }
one sig SymbolClass extends Class {}
one sig KeywordClass extends Class {}

sig Fragment {
  fname: one Name,
  fbody: one Body,
  frefs: set Name
}

sig Kind {
  kname: one Name,
  writtenClass: lone Class,
  finiteLit: one Bool,
  kuses: set Name
}

sig Preset {
  pkinds: seq Kind,
  pfrags: set Fragment
}

sig Declared {
  pref: one Preset,
  extendsIt: one Bool,
  removes: set Name,
  dkinds: seq Kind,
  dfrags: set Fragment,
  implicitKw: one Bool
}

abstract sig Origin {}
one sig DeclaredOrigin, InheritedOrigin extends Origin {}

sig RKind {
  rsrc: one Kind,
  rclass: one Class,
  origin: one Origin,
  pos: one Int
}

sig Resolved {
  rbase: lone Preset,
  rdecl: one Declared,
  rkinds: set RKind,
  rfrags: set Fragment,
  implicit: lone RKind
}

sig Candidate {
  ck: one RKind,
  clen: one Int
}

abstract sig Rule {}
one sig First, Longest extends Rule {}

// ============================================================================
// Well-formedness of the inputs (tables as written)
// ============================================================================

fact ClassNamesUnique {
  all c1, c2: Class | c1.cname = c2.cname implies c1 = c2
  all c: Class | c != SymbolClass and c != KeywordClass implies some c.cname
}

fact KindNamesUnique {
  all p: Preset | all k1, k2: p.pkinds.elems |
    k1.kname = k2.kname implies k1 = k2
  all d: Declared | all k1, k2: d.dkinds.elems |
    k1.kname = k2.kname implies k1 = k2
}

fact FragmentNamesUnique {
  all p: Preset | all f1, f2: p.pfrags |
    f1.fname = f2.fname implies f1 = f2
  all d: Declared | all f1, f2: d.dfrags |
    f1.fname = f2.fname implies f1 = f2
}

fact TablesDisjoint {
  all p: Preset, d: Declared |
    p.pkinds.elems & d.dkinds.elems = none and
    p.pfrags & d.dfrags = none
}

fact ImplicitNameFree {
  all d: Declared | d.implicitKw = True implies
    all k: d.pref.pkinds.elems + d.dkinds.elems |
      k.kname != KeywordClass.cname
}

fact RKindSrcsUnique {
  all r: Resolved | all a, b: r.rkinds |
    a != b implies a.rsrc != b.rsrc
}

fact ImplicitSrcOutsideTables {
  all r: Resolved | some r.implicit implies
    r.implicit.rsrc not in
      (r.rdecl.pref.pkinds.elems + r.rdecl.dkinds.elems) and
    no r.implicit.rsrc.writtenClass and
    r.implicit.rsrc.kname = KeywordClass.cname
}

// ============================================================================
// Class derivation (OP-1) and conflicts
// ============================================================================

fun namedClass[k: Kind]: lone Class { k.kname.~cname }

fun derivedClass[k: Kind]: one Class {
  some namedClass[k] => namedClass[k] else SymbolClass
}

fun classOf[k: Kind]: one Class {
  some k.writtenClass => k.writtenClass else derivedClass[k]
}

pred conflicts[k: Kind] {
  some k.writtenClass and some namedClass[k] and
    k.writtenClass != namedClass[k]
}

// ============================================================================
// Resolution sets
// ============================================================================

fun baseKinds[r: Resolved]: set Kind {
  some r.rbase => r.rbase.pkinds.elems else none
}

fun remainingBase[r: Resolved]: set Kind {
  ({ k: Kind | k in baseKinds[r] and k.kname not in r.rdecl.removes })
}

fun ovrKinds[r: Resolved]: set Kind {
  ({ k: Kind | k in r.rdecl.dkinds.elems and
    k.kname in remainingBase[r].kname })
}

fun newKinds[r: Resolved]: set Kind {
  r.rdecl.dkinds.elems - ovrKinds[r]
}

fun inheritedKinds[r: Resolved]: set Kind {
  ({ k: Kind | k in remainingBase[r] and
    k.kname not in r.rdecl.dkinds.elems.kname })
}

fun rkOf[r: Resolved, k: Kind]: lone RKind {
  ({ rk: RKind | rk in r.rkinds and rk.rsrc = k })
}

fun rkOfName[r: Resolved, n: Name]: lone RKind {
  ({ rk: RKind | rk in r.rkinds and rk != r.implicit and rk.rsrc.kname = n })
}

fun posOfName[r: Resolved, n: Name]: lone Int {
  let s = { rk: RKind | rk in r.rkinds and rk != r.implicit and rk.rsrc.kname = n } |
  s.pos
}

fun baseSeqPos[r: Resolved, k: Kind]: Int {
  some r.rbase => r.rbase.pkinds.idxOf[k] else -1
}

// ============================================================================
// The resolution relation (D4 steps, one clause per step group)
// ============================================================================

pred PlacedKinds[r: Resolved] {
  ({ rk: RKind | rk in r.rkinds and rk != r.implicit }).rsrc =
    inheritedKinds[r] + r.rdecl.dkinds.elems
  all rk: r.rkinds - r.implicit |
    rk.rsrc in r.rdecl.dkinds.elems implies rk.origin = DeclaredOrigin
  all rk: r.rkinds - r.implicit |
    rk.rsrc in inheritedKinds[r] implies rk.origin = InheritedOrigin
}

pred MergedFrags[r: Resolved] {
  r.rfrags =
    { f: Fragment | f in baseKindsFrag[r] and
        no g: r.rdecl.dfrags | g.fname = f.fname } + r.rdecl.dfrags
}

fun baseKindsFrag[r: Resolved]: set Fragment {
  some r.rbase => r.rbase.pfrags else none
}

pred OrderedOk[r: Resolved] {
  all rk: r.rkinds | rk.pos >= 0
  all a, b: r.rkinds | a != b implies a.pos != b.pos
  // new kinds before base kinds
  all a: newKinds[r], b: remainingBase[r] |
    some rkOf[r, a] and some rkOfName[r, b.kname] implies
      rkOf[r, a].pos < rkOfName[r, b.kname].pos

  // new kinds keep written order among themselves
  all a, b: newKinds[r] |
    r.rdecl.dkinds.idxOf[a] < r.rdecl.dkinds.idxOf[b] implies
      rkOf[r, a].pos < rkOf[r, b].pos
  // surviving base kinds keep Preset order, overrides included (by name)
  all x, y: remainingBase[r] |
    some r.rbase and r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] implies
      posOfName[r, x.kname] < posOfName[r, y.kname]
}

pred ImplicitOk[r: Resolved] {
  (r.rdecl.implicitKw = True) <=> (some r.implicit)
  some r.implicit implies {
    r.implicit.origin = DeclaredOrigin
    all rk: r.rkinds - r.implicit | r.implicit.pos < rk.pos
  }
}

pred ClassedOk[r: Resolved] {
  all rk: r.rkinds - r.implicit | rk.rclass = classOf[rk.rsrc]
  some r.implicit implies r.implicit.rclass = KeywordClass
}

pred BaseLink[r: Resolved] {
  (r.rdecl.extendsIt = True) <=> (some r.rbase)
  some r.rbase implies r.rbase = r.rdecl.pref
}

// Source: token-vocabulary requirements 6.1, 6.5, 15.6 (resolution steps D4)
pred Resolves[r: Resolved] {
  BaseLink[r]
  PlacedKinds[r]
  MergedFrags[r]
  OrderedOk[r]
  ImplicitOk[r]
  ClassedOk[r]
}

// ============================================================================
// Fragment reachability over the merged table (by name)
// ============================================================================

fun mergedRel[r: Resolved]: Name -> Name {
  ({ a, b: Name | some f: r.rfrags | f.fname = a and b in f.frefs })
}

fun reachesNames[r: Resolved, rk: RKind]: set Name {
  rk.rsrc.kuses + rk.rsrc.kuses.^(mergedRel[r])
}

fun mergedBody[r: Resolved, n: Name]: lone Body {
  ({ f: Fragment | f in r.rfrags and f.fname = n }).fbody
}

pred MergedAcyclic[r: Resolved] {
  all f: r.rfrags | f.fname not in f.fname.^(mergedRel[r])
}

pred SourceAcyclic[fs: set Fragment] {
  let rel = { a, b: Name | some f: fs | f.fname = a and b in f.frefs } |
  all f: fs | f.fname not in f.fname.^rel
}

// ============================================================================
// Resolution success conditions
// ============================================================================

pred NoConflicts[r: Resolved] {
  no rk: r.rkinds - r.implicit | conflicts[rk.rsrc]
}

pred NoNameCollisions[r: Resolved] {
  all f: r.rfrags |
    f.fname not in r.rkinds.rsrc.kname + Class.cname
}

pred AllRefsExist[r: Resolved] {
  all rk: r.rkinds - r.implicit |
    reachesNames[r, rk] in r.rfrags.fname
}

pred OkRes[r: Resolved] {
  NoConflicts[r]
  NoNameCollisions[r]
  AllRefsExist[r]
  MergedAcyclic[r]
}

pred Good[r: Resolved] { Resolves[r] and OkRes[r] }

// ============================================================================
// Laws L1-L6, L10-L14 over a resolved vocabulary
// ============================================================================

// Source: token-vocabulary requirement 6.4
pred LawL1[r: Resolved] {
  all a, b: r.rkinds |
    a.rsrc.kname = b.rsrc.kname implies a = b
}

// Source: token-vocabulary requirement 6.2
pred LawL2[r: Resolved] {
  no r.rbase implies {
    all rk: r.rkinds | rk.origin = DeclaredOrigin
    all rk: r.rkinds | rk.rsrc not in r.rdecl.pref.pkinds.elems
    r.rfrags = r.rdecl.dfrags
  }
}

// Source: token-vocabulary requirement 6.1 and decision OD-extend
pred LawL3[r: Resolved] {
  all rk: r.rkinds - r.implicit |
    rk.rsrc in ovrKinds[r] implies rk.origin = DeclaredOrigin
  all x, y: remainingBase[r] |
    some r.rbase and r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] implies
      posOfName[r, x.kname] < posOfName[r, y.kname]
}

// Source: token-vocabulary requirement 6.1
pred LawL4[r: Resolved] {
  all n: r.rdecl.removes - r.rdecl.dkinds.elems.kname |
    no rk: r.rkinds - r.implicit | rk.rsrc.kname = n
  all k: remainingBase[r] | some rkOfName[r, k.kname]
  all x, y: remainingBase[r] |
    some r.rbase and r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] implies
      posOfName[r, x.kname] < posOfName[r, y.kname]
}

// Source: token-vocabulary requirement 6.5
pred LawL5[r: Resolved] {
  all rk: r.rkinds | rk.pos >= 0
  all a, b: r.rkinds | a != b implies a.pos != b.pos
  all a: newKinds[r] | all b: remainingBase[r] |
    rkOf[r, a].pos < rkOfName[r, b.kname].pos
  all a, b: newKinds[r] |
    r.rdecl.dkinds.idxOf[a] < r.rdecl.dkinds.idxOf[b] implies
      rkOf[r, a].pos < rkOf[r, b].pos
  all x, y: inheritedKinds[r] |
    some r.rbase and r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] implies
      posOfName[r, x.kname] < posOfName[r, y.kname]
}

// Source: token-vocabulary requirement 7.2 and decision OP-1
pred LawL6[r: Resolved] {
  all rk: r.rkinds - r.implicit |
    some namedClass[rk.rsrc] implies
      rk.rclass = namedClass[rk.rsrc]
}

// Source: token-vocabulary requirement 15.6
pred LawL10[r: Resolved] {
  all f: baseKindsFrag[r] |
    ((some g: r.rdecl.dfrags | g.fname = f.fname) implies
      f not in r.rfrags) and
    ((no g: r.rdecl.dfrags | g.fname = f.fname) implies
      f in r.rfrags)
  all g: r.rdecl.dfrags | g in r.rfrags
}

// Source: token-vocabulary requirement 15.6
pred LawL11[r: Resolved] {
  all rk: r.rkinds - r.implicit, n: reachesNames[r, rk] |
    some f: r.rfrags | f.fname = n
  all rk: r.rkinds - r.implicit, n: reachesNames[r, rk],
      g: r.rdecl.dfrags |
    g.fname = n implies mergedBody[r, n] = g.fbody
}

// Source: token-vocabulary requirement 15.2
pred LawL12[r: Resolved] { MergedAcyclic[r] }

// Source: token-vocabulary requirement 15.5
pred LawL13[r: Resolved] { NoNameCollisions[r] }

// Source: token-vocabulary requirement 6.5 and decision K3
pred LawL14[r: Resolved] {
  some r.implicit implies
    all rk: r.rkinds - r.implicit | r.implicit.pos < rk.pos
}

// ============================================================================
// Winner rule over a position's candidate set
// ============================================================================

pred WinsFirst[cs: set Candidate, w: Candidate] {
  w in cs
  no c: cs | c.ck.pos < w.ck.pos
}

pred WinsLongest[cs: set Candidate, w: Candidate] {
  w in cs
  no c: cs |
    c.clen > w.clen or
    (c.clen = w.clen and c.ck.pos < w.ck.pos)
}

pred LongestProp[cs: set Candidate, w: Candidate] {
  no c: cs |
    c.clen > w.clen or
    (c.clen = w.clen and c.ck.pos < w.ck.pos)
}

pred FirstProp[cs: set Candidate, w: Candidate] {
  no c: cs | c.ck.pos < w.ck.pos
}
// Source: token-vocabulary requirement 4.2
assert L7_ExactlyOneWinner {
  all r: Resolved, cs: set Candidate |
    (Good[r] and some cs and cs.ck in r.rkinds and
     all a, b: cs | a.ck = b.ck implies a = b) implies {
    (some w: cs | WinsFirst[cs, w]) and
    (one w: cs | WinsFirst[cs, w]) and
    (some w: cs | WinsLongest[cs, w]) and
    (one w: cs | WinsLongest[cs, w])
  }
}
check L7_ExactlyOneWinner for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 4.2
assert L8_WinnerProperties {
  all cs: set Candidate, w: Candidate |
    (WinsFirst[cs, w] implies FirstProp[cs, w]) and
    (WinsLongest[cs, w] implies LongestProp[cs, w])
}
check L8_WinnerProperties for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 2 and requirement 4.2
assert L9_EqualLengthsAgree {
  all r: Resolved, cs: set Candidate |
    (Good[r] and cs.ck in r.rkinds and
     (all a, b: cs | a.clen = b.clen) and
     (all a, b: cs | a.ck = b.ck implies a = b)) implies
      all w1, w2: Candidate |
        (WinsFirst[cs, w1] and WinsLongest[cs, w2]) implies w1 = w2
}
check L9_EqualLengthsAgree for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.4
assert L1_UniqueNames {
  all r: Resolved | Good[r] implies LawL1[r]
}
check L1_UniqueNames for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.2
assert L2_ReplaceHasNoInherited {
  all r: Resolved | Good[r] implies LawL2[r]
}
check L2_ReplaceHasNoInherited for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.1 and decision OD-extend
assert L3_OverrideKeepsPosition {
  all r: Resolved | Good[r] implies LawL3[r]
}
check L3_OverrideKeepsPosition for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.1
assert L4_RemovalAndBaseOrder {
  all r: Resolved | Good[r] implies LawL4[r]
}
check L4_RemovalAndBaseOrder for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.5
assert L5_DeterminedOrder {
  all r: Resolved | Good[r] implies LawL5[r]
}
check L5_DeterminedOrder for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 7.2 and decision OP-1
assert L6_ClassNamedKindClass {
  all r: Resolved | Good[r] implies LawL6[r]
}
check L6_ClassNamedKindClass for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.6
assert L10_MergedFragmentTable {
  all r: Resolved | Good[r] implies LawL10[r]
}
check L10_MergedFragmentTable for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.6
assert L11_LateBinding {
  all r: Resolved | Good[r] implies LawL11[r]
}
check L11_LateBinding for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.2
assert L12_MergedAcyclic {
  all r: Resolved | Good[r] implies LawL12[r]
}
check L12_MergedAcyclic for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.5
assert L13_NoFragmentNameCollision {
  all r: Resolved | Good[r] implies LawL13[r]
}
check L13_NoFragmentNameCollision for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.5 and decision K3
assert L14_ImplicitKeywordFirst {
  all r: Resolved | Good[r] implies LawL14[r]
}
check L14_ImplicitKeywordFirst for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body


// ============================================================================
// Mutants: each swaps one resolution/winner rule and re-asserts the same law
// ============================================================================

// Mutant resolution helpers ------------------------------------------------

fun remainingBasePref[r: Resolved]: set Kind {
  ({ k: Kind | k in r.rdecl.pref.pkinds.elems and k.kname not in r.rdecl.removes })
}

fun inheritedPref[r: Resolved]: set Kind {
  ({ k: Kind | k in remainingBasePref[r] and
    k.kname not in r.rdecl.dkinds.elems.kname })
}

pred PlacedKindsNoRemove[r: Resolved] {
  ({ rk: RKind | rk in r.rkinds and rk != r.implicit }).rsrc =
    { k: Kind | k in baseKinds[r] and
        k.kname not in r.rdecl.dkinds.elems.kname } + r.rdecl.dkinds.elems
  all rk: r.rkinds - r.implicit |
    rk.rsrc in r.rdecl.dkinds.elems implies rk.origin = DeclaredOrigin
  all rk: r.rkinds - r.implicit |
    rk.rsrc in baseKinds[r] and rk.rsrc not in r.rdecl.dkinds.elems implies
      rk.origin = InheritedOrigin
}

pred PlacedKindsReplaceKeeps[r: Resolved] {
  ({ rk: RKind | rk in r.rkinds and rk != r.implicit }).rsrc =
    inheritedPref[r] + r.rdecl.dkinds.elems
  all rk: r.rkinds - r.implicit |
    rk.rsrc in r.rdecl.dkinds.elems implies rk.origin = DeclaredOrigin
  all rk: r.rkinds - r.implicit |
    rk.rsrc in inheritedPref[r] implies rk.origin = InheritedOrigin
}

pred OrderedOverrideAppends[r: Resolved] {
  all rk: r.rkinds | rk.pos >= 0
  all a, b: r.rkinds | a != b implies a.pos != b.pos
  all a: newKinds[r] | all b: remainingBase[r] |
    rkOf[r, a].pos < rkOfName[r, b.kname].pos
  all a, b: newKinds[r] |
    r.rdecl.dkinds.idxOf[a] < r.rdecl.dkinds.idxOf[b] implies
      rkOf[r, a].pos < rkOf[r, b].pos
  all x, y: inheritedKinds[r] |
    some r.rbase and r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] implies
      rkOf[r, x].pos < rkOf[r, y].pos
  // mutant: overrides go after every inherited kind
  all o: ovrKinds[r] | all h: inheritedKinds[r] |
    rkOf[r, h].pos < rkOf[r, o].pos
}

pred ImplicitLast[r: Resolved] {
  (r.rdecl.implicitKw = True) <=> (some r.implicit)
  some r.implicit implies {
    r.implicit.origin = DeclaredOrigin
    all rk: r.rkinds - r.implicit | rk.pos < r.implicit.pos
  }
}

pred OkResConflictAccepted[r: Resolved] {
  NoNameCollisions[r]
  AllRefsExist[r]
  MergedAcyclic[r]
}

pred OkResCollisionAccepted[r: Resolved] {
  NoConflicts[r]
  AllRefsExist[r]
  MergedAcyclic[r]
}

pred OkResCyclePerSource[r: Resolved] {
  NoConflicts[r]
  NoNameCollisions[r]
  AllRefsExist[r]
  SourceAcyclic[r.rdecl.pref.pfrags]
  SourceAcyclic[r.rdecl.dfrags]
}

fun earlyBody[r: Resolved, rk: RKind, n: Name]: lone Body {
  let presetBody = { f: Fragment | f in r.rdecl.pref.pfrags and f.fname = n }.fbody |
  let merged = mergedBody[r, n] |
  (rk.origin = InheritedOrigin and some presetBody) => presetBody else merged
}

pred WinsShortest[cs: set Candidate, w: Candidate] {
  w in cs
  no c: cs |
    c.clen < w.clen or
    (c.clen = w.clen and c.ck.pos < w.ck.pos)
}

pred WinsTieLater[cs: set Candidate, w: Candidate] {
  w in cs
  no c: cs |
    c.clen > w.clen or
    (c.clen = w.clen and c.ck.pos > w.ck.pos)
}

// Mutants for L1, L5, L7, L9 and L10 ---------------------------------------

// An override keeps the Preset kind it overrides, so a name appears twice.
pred PlacedKindsOverrideKeepsBase[r: Resolved] {
  ({ rk: RKind | rk in r.rkinds and rk != r.implicit }).rsrc =
    remainingBase[r] + r.rdecl.dkinds.elems
  all rk: r.rkinds - r.implicit |
    rk.rsrc in r.rdecl.dkinds.elems implies rk.origin = DeclaredOrigin
  all rk: r.rkinds - r.implicit |
    rk.rsrc in remainingBase[r] implies rk.origin = InheritedOrigin
}

// Declared new kinds are placed after the surviving Preset kinds.
pred OrderedNewAfterBase[r: Resolved] {
  all rk: r.rkinds | rk.pos >= 0
  all a, b: r.rkinds | a != b implies a.pos != b.pos
  all a: newKinds[r] | all b: remainingBase[r] |
    rkOf[r, a].pos > rkOfName[r, b.kname].pos
  all a, b: newKinds[r] |
    r.rdecl.dkinds.idxOf[a] < r.rdecl.dkinds.idxOf[b] implies
      rkOf[r, a].pos < rkOf[r, b].pos
  all x, y: inheritedKinds[r] |
    some r.rbase and r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] implies
      posOfName[r, x.kname] < posOfName[r, y.kname]
}

// The merged fragment table keeps the Preset fragment of a shared name.
pred MergedFragsKeepsPreset[r: Resolved] {
  r.rfrags =
    baseKindsFrag[r] +
    { g: Fragment | g in r.rdecl.dfrags and
        no f: baseKindsFrag[r] | f.fname = g.fname }
}

// A tie on the longest length leaves every tied candidate a winner.
pred WinsLongestAllTies[cs: set Candidate, w: Candidate] {
  w in cs
  no c: cs | c.clen > w.clen
}

// Mutant checks (each must find a counterexample to the same law) ----------

// Source: token-vocabulary requirement 6.4
assert MutantOverrideKeepsBaseBreaksL1 {
  all r: Resolved |
    (BaseLink[r] and PlacedKindsOverrideKeepsBase[r] and MergedFrags[r] and
     OrderedOk[r] and ImplicitOk[r] and ClassedOk[r] and OkRes[r])
      implies LawL1[r]
}
check MutantOverrideKeepsBaseBreaksL1 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.5
assert MutantNewAfterBaseBreaksL5 {
  all r: Resolved |
    (BaseLink[r] and PlacedKinds[r] and MergedFrags[r] and
     OrderedNewAfterBase[r] and ImplicitOk[r] and ClassedOk[r] and OkRes[r])
      implies LawL5[r]
}
check MutantNewAfterBaseBreaksL5 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 4.2
assert MutantTiesAllWinBreaksL7 {
  all r: Resolved, cs: set Candidate |
    (Good[r] and some cs and cs.ck in r.rkinds and
     all a, b: cs | a.ck = b.ck implies a = b) implies
    one w: cs | WinsLongestAllTies[cs, w]
}
check MutantTiesAllWinBreaksL7 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 2 and requirement 4.2
assert MutantTieLaterBreaksL9 {
  all r: Resolved, cs: set Candidate |
    (Good[r] and cs.ck in r.rkinds and
     (all a, b: cs | a.clen = b.clen) and
     (all a, b: cs | a.ck = b.ck implies a = b)) implies
      all w1, w2: Candidate |
        (WinsFirst[cs, w1] and WinsTieLater[cs, w2]) implies w1 = w2
}
check MutantTieLaterBreaksL9 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.6
assert MutantKeepsPresetFragmentBreaksL10 {
  all r: Resolved |
    (BaseLink[r] and PlacedKinds[r] and MergedFragsKeepsPreset[r] and
     OrderedOk[r] and ImplicitOk[r] and ClassedOk[r] and OkRes[r])
      implies LawL10[r]
}
check MutantKeepsPresetFragmentBreaksL10 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body


// Source: token-vocabulary requirement 6.1
assert MutantIgnoresRemoveBreaksL4 {
  all r: Resolved |
    (BaseLink[r] and PlacedKindsNoRemove[r] and MergedFrags[r] and
     OrderedOk[r] and ImplicitOk[r] and ClassedOk[r] and OkRes[r])
      implies LawL4[r]
}
check MutantIgnoresRemoveBreaksL4 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.1 and decision OD-extend
assert MutantOverrideAppendsBreaksL3 {
  all r: Resolved |
    (BaseLink[r] and PlacedKinds[r] and MergedFrags[r] and
     OrderedOverrideAppends[r] and ImplicitOk[r] and ClassedOk[r] and OkRes[r])
      implies LawL3[r]
}
check MutantOverrideAppendsBreaksL3 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.2
assert MutantReplaceKeepsInheritedBreaksL2 {
  all r: Resolved |
    (BaseLink[r] and PlacedKindsReplaceKeeps[r] and MergedFrags[r] and
     OrderedOk[r] and ImplicitOk[r] and ClassedOk[r] and OkRes[r])
      implies LawL2[r]
}
check MutantReplaceKeepsInheritedBreaksL2 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 4.2
assert MutantShortestBreaksL8 {
  all cs: set Candidate, w: Candidate |
    WinsShortest[cs, w] implies LongestProp[cs, w]
}
check MutantShortestBreaksL8 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 4.2
assert MutantTieLaterBreaksL8 {
  all cs: set Candidate, w: Candidate |
    WinsTieLater[cs, w] implies LongestProp[cs, w]
}
check MutantTieLaterBreaksL8 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 7.2 and decision OP-1
assert MutantClassConflictBreaksL6 {
  all r: Resolved |
    (Resolves[r] and OkResConflictAccepted[r]) implies LawL6[r]
}
check MutantClassConflictBreaksL6 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.6
assert MutantEarlyBindingBreaksL11 {
  all r: Resolved | Good[r] implies
    all rk: r.rkinds - r.implicit, n: reachesNames[r, rk] |
      some g: r.rdecl.dfrags |
        g.fname = n implies earlyBody[r, rk, n] = g.fbody
}
check MutantEarlyBindingBreaksL11 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.2
assert MutantCyclePerSourceBreaksL12 {
  all r: Resolved |
    (Resolves[r] and OkResCyclePerSource[r]) implies LawL12[r]
}
check MutantCyclePerSourceBreaksL12 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.5
assert MutantCollisionAcceptedBreaksL13 {
  all r: Resolved |
    (Resolves[r] and OkResCollisionAccepted[r]) implies LawL13[r]
}
check MutantCollisionAcceptedBreaksL13 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.5 and decision K3
assert MutantImplicitLastBreaksL14 {
  all r: Resolved |
    (BaseLink[r] and PlacedKinds[r] and MergedFrags[r] and
     OrderedOk[r] and ImplicitLast[r] and ClassedOk[r] and OkRes[r])
      implies LawL14[r]
}
check MutantImplicitLastBreaksL14 for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body


// ============================================================================
// Witnesses (each asks whether the situation can arise; all must be SAT)
// ============================================================================

// Source: token-vocabulary requirement 4.2
pred witnessLongestOnly {
  some r: Resolved | Good[r] and
  some a, b: Candidate |
    a != b and a.ck != b.ck and a.ck.pos < b.ck.pos and a.clen < b.clen and
    WinsLongest[a + b, b] and WinsFirst[a + b, a] and
    not WinsLongest[a + b, a]
}
run witnessLongestOnly for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.1 and decision OD-extend
pred witnessOverrideKeepsPosition {
  some r: Resolved | Good[r] and some r.rbase and
  some x: r.rbase.pkinds.elems |
    x.kname in ovrKinds[r].kname and
    some y: r.rbase.pkinds.elems |
      r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] and
      posOfName[r, x.kname] < posOfName[r, y.kname] and
      rkOfName[r, x.kname].origin = DeclaredOrigin
}
run witnessOverrideKeepsPosition for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.1
pred witnessRemovalExposesLater {
  some r: Resolved | Good[r] and some r.rbase and
  some x, y: r.rbase.pkinds.elems |
    r.rbase.pkinds.idxOf[x] < r.rbase.pkinds.idxOf[y] and
    x.kname in r.rdecl.removes and
    (no rk: r.rkinds | rk.rsrc.kname = x.kname) and
    some rkOfName[r, y.kname]
}
run witnessRemovalExposesLater for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 6.5 and decision K3
pred witnessImplicitKeywordFirst {
  some r: Resolved | Good[r] and some r.implicit and
  some cImp, cOther: Candidate |
    cImp.ck = r.implicit and cImp.clen = 1 and
    cOther.ck != r.implicit and cOther.clen > cImp.clen and
    WinsFirst[cImp + cOther, cImp] and
    WinsLongest[cImp + cOther, cOther]
}
run witnessImplicitKeywordFirst for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.6
pred witnessFragmentOverrideThroughFragment {
  some r: Resolved | Good[r] and some r.rbase and
  some cf, df: Fragment, kd: Kind |
    cf in r.rdecl.pref.pfrags and cf.frefs = df.fname and
    df in r.rdecl.pref.pfrags and
    kd in r.rdecl.pref.pkinds.elems and kd.kuses = cf.fname and
    some od: r.rdecl.dfrags |
      od.fname = df.fname and od.fbody != df.fbody and
      mergedBody[r, df.fname] = od.fbody and
      df.fname in reachesNames[r, rkOf[r, kd]]
}
run witnessFragmentOverrideThroughFragment for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body

// Source: token-vocabulary requirement 15.2
pred witnessMergeOnlyCycle {
  some r: Resolved | Resolves[r] and
  SourceAcyclic[r.rdecl.pref.pfrags] and
  SourceAcyclic[r.rdecl.dfrags] and
  some f: r.rfrags | f.fname in f.fname.^(mergedRel[r])
}
run witnessMergeOnlyCycle for 8 Name, 4 Class, 6 Kind, 6 Fragment, 1 Preset, 1 Declared, 7 RKind, 1 Resolved, 3 Candidate, 3 Body
