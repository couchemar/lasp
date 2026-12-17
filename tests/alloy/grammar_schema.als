// Alloy 6 model of LASP's grammar DSL schema: the grammar loader's validation
// checks, the output keys they protect, `[tokens]` kind classes, and the
// embed/extent cross-field rules.
//
// The loader is modeled as a set of named checks (`Check` atoms). A grammar is
// accepted when every ENABLED check passes. Properties are stated on what an
// accepted grammar guarantees downstream (output keys, interior end), not as a
// restatement of one check. A Mutant disables one check and re-asserts the same
// property; it must produce a counterexample.
//
// Source-line rule: every assert and run pred carries a `// Source:` comment citing
// docs/grammar-dsl.md, docs/backlog.md, or a spec clause, never a code path or line number.

module lasp/grammar_schema

abstract sig Bool {}
one sig True, False extends Bool {}

sig Name {}

one sig ReservedSet {
  // Names the serializer writes itself (type, start, end, line, col, confidence, ...).
  reserved: some Name
}

sig VocabClass {
  clname: one Name
}

sig VocabKind {
  kname: one Name,
  kclass: one VocabClass
}

sig Capture {
  cname: one Name
}

sig CountSpec {
  cfield: one Name
}

// An extent names exactly one mode source: a closing delimiter (balanced),
// a literal terminator, or a captured terminator.
sig ExtentSpec {
  efield: one Name,
  closeDelim: lone Name,
  terminator: lone Name,
  termCapture: lone Capture
}

sig EmbedSpec {
  labelCap: lone Capture
}

// A `[[patterns.leading_comment]]` table: attaches a comment run as a string field.
sig CommentRunSpec {
  crfield: one Name
}
// A named comment kind of `[comments.kinds]`.
sig CommentKind {
  ckname: one Name
}

sig Elem {
  refKindName: lone Name,
  isLiteralWord: one Bool,
  declaredInKeywords: one Bool,
  capture: lone Capture
}

sig Pattern {
  elems: some Elem,
  counts: set CountSpec,
  extent: lone ExtentSpec,
  embed: lone EmbedSpec,
  runs: set CommentRunSpec
}

one sig Grammar {
  vocab: set VocabKind,
  ckinds: set CommentKind,
  patterns: some Pattern
}

abstract sig Check {}
one sig ReservedKeys, DupCaptureNames, DupCountFields, CaptureVsCount, ExtentVsFields,
        EmbedNeedsExtent, EmbedLabelCapture, ExtentModeConflict, TerminatorCaptureConflict,
        ExtentModeMissing, TermCaptureIsCapture, ClassNameConflict, DupCommentRunFields,
        DupCommentKindNames, CommentKindVsTokenKind, CommentKindVsClass extends Check {}

fun capsOf[p: Pattern]: set Capture {
  p.elems.capture
}

fun fname: (Capture + CountSpec + ExtentSpec + CommentRunSpec) -> Name {
  cname + cfield + efield + crfield
}

// The attributes of an event that become output keys.
fun fieldAtoms[p: Pattern]: set (Capture + CountSpec + ExtentSpec + CommentRunSpec) {
  capsOf[p] + p.counts + p.extent + p.runs
}

fun extentSources[e: ExtentSpec]: set univ {
  e.closeDelim + e.terminator + e.termCapture
}

// Where an embed's interior ends: the closing delimiter of the pattern's extent.
fun embedEnd[p: Pattern]: set univ {
  extentSources[p.extent]
}

// A kind named like a Class carries that Class (closes H1 by rejection).
pred noClassNameConflict {
  all vk: Grammar.vocab, c: VocabClass |
    vk.kname = c.clname implies vk.kclass = c
}

// The loader accepts a grammar when every enabled check passes.
pred loaderAccepts[en: set Check] {
  all disj v1, v2: Grammar.vocab | v1.kname != v2.kname
  ClassNameConflict in en implies noClassNameConflict
  ReservedKeys in en implies
    (all p: Grammar.patterns | no (fieldAtoms[p].fname & ReservedSet.reserved))
  DupCaptureNames in en implies
    (all p: Grammar.patterns | all disj c1, c2: capsOf[p] | c1.cname != c2.cname)
  DupCountFields in en implies
    (all p: Grammar.patterns | all disj k1, k2: p.counts | k1.cfield != k2.cfield)
  CaptureVsCount in en implies
    (all p: Grammar.patterns | no (capsOf[p].cname & p.counts.cfield))
  ExtentVsFields in en implies
    (all p: Grammar.patterns | some p.extent implies
      p.extent.efield not in (capsOf[p].cname + p.counts.cfield))
  EmbedNeedsExtent in en implies
    (all p: Grammar.patterns | some p.embed implies some p.extent)
  EmbedLabelCapture in en implies
    (all p: Grammar.patterns | p.embed.labelCap in capsOf[p])
  ExtentModeConflict in en implies
    (all p: Grammar.patterns, e: p.extent |
      not (some e.closeDelim and some e.terminator))
  TerminatorCaptureConflict in en implies
    (all p: Grammar.patterns, e: p.extent |
      not (some e.termCapture and some e.terminator) and
      not (some e.termCapture and some e.closeDelim))
  ExtentModeMissing in en implies
    (all p: Grammar.patterns, e: p.extent | some extentSources[e])
  TermCaptureIsCapture in en implies
    (all p: Grammar.patterns, e: p.extent | e.termCapture in capsOf[p])
  DupCommentRunFields in en implies
    (all p: Grammar.patterns | {
      all disj d1, d2: p.runs | d1.crfield != d2.crfield
      no (p.runs.crfield & (capsOf[p].cname + p.counts.cfield + p.extent.efield))
    })
  DupCommentKindNames in en implies
    (all disj k1, k2: Grammar.ckinds | k1.ckname != k2.ckname)
  CommentKindVsTokenKind in en implies
    no (Grammar.ckinds.ckname & Grammar.vocab.kname)
  CommentKindVsClass in en implies
    no (Grammar.ckinds.ckname & VocabClass.clname)
}
// Comment-kind names are unique, differ from every `[tokens]` kind name and from every Class
// name, so a bare word or `$x:kind` resolves to one kind.
pred commentKindNamesSound {
  all disj k1, k2: Grammar.ckinds | k1.ckname != k2.ckname
  no (Grammar.ckinds.ckname & Grammar.vocab.kname)
  no (Grammar.ckinds.ckname & VocabClass.clname)
}

// Output keys of an event never collide with each other or with a serializer key.
pred outputKeysSound {
  all p: Grammar.patterns | {
    all disj a, b: fieldAtoms[p] | a.fname != b.fname
    no (fieldAtoms[p].fname & ReservedSet.reserved)
  }
}

// Every embed has a defined interior end, so its hint span can be computed.
pred embedHasInteriorEnd {
  all p: Grammar.patterns | some p.embed implies some embedEnd[p]
}

// An extent has exactly one mode source.
pred extentHasOneMode {
  all p: Grammar.patterns, e: p.extent | one extentSources[e]
}

pred termCaptureNamesCapture {
  all p: Grammar.patterns, e: p.extent | e.termCapture in capsOf[p]
}

pred embedLabelNamesCapture {
  all p: Grammar.patterns | p.embed.labelCap in capsOf[p]
}

// Source: docs/grammar-dsl.md "Reserved names" (a capture or count/extent field named like a serializer key is rejected) and alloy-models spec requirements Requirement 4, criterion 1 (key-uniqueness)
assert OutputKeysUniqueAndUnreserved {
  loaderAccepts[Check] implies outputKeysSound
}

// Mutant: the reserved-name check is disabled.
// Source: docs/grammar-dsl.md "Reserved names"
assert MutantNoReservedCheck {
  loaderAccepts[Check - ReservedKeys] implies outputKeysSound
}

// Mutant: an extent field may reuse a capture or count name.
// Source: alloy-models spec requirements Requirement 4, criterion 1 (key-uniqueness)
assert MutantNoExtentFieldCheck {
  loaderAccepts[Check - ExtentVsFields] implies outputKeysSound
}

// Mutant: a capture may reuse a count field name.
// Source: alloy-models spec requirements Requirement 4, criterion 1 (key-uniqueness)
assert MutantNoCaptureCountCheck {
  loaderAccepts[Check - CaptureVsCount] implies outputKeysSound
}

// Mutant: two captures may share a name.
// Source: alloy-models spec requirements Requirement 4, criterion 1 (key-uniqueness)
assert MutantNoDupCaptureCheck {
  loaderAccepts[Check - DupCaptureNames] implies outputKeysSound
}

// Mutant: two count fields may share a name.
// Source: alloy-models spec requirements Requirement 4, criterion 1 (key-uniqueness)
assert MutantNoDupCountCheck {
  loaderAccepts[Check - DupCountFields] implies outputKeysSound
}

// Leading-comment fields are output keys too: unique among a pattern's capture, count, extent and leading-comment fields, and not reserved.
// Source: docs/grammar-dsl.md "Reserved names" and doc-comments spec requirements Requirement 8, criteria 1 and 2 (DuplicateLeadingCommentField, ReservedFieldName for a leading-comment field)
assert CommentRunFieldsUniqueAndUnreserved {
  loaderAccepts[Check] implies
    (all p: Grammar.patterns | {
      all disj a, b: fieldAtoms[p] | some ((a + b) & p.runs) implies a.fname != b.fname
      no (p.runs.crfield & ReservedSet.reserved)
    })
}

// Mutant: the loader accepts a leading-comment field without the duplicate check.
// Source: doc-comments spec requirements Requirement 8, criterion 1 (DuplicateLeadingCommentField)
assert MutantNoDupCommentRunCheck {
  loaderAccepts[Check - DupCommentRunFields] implies outputKeysSound
}

// Source: doc-comments spec requirements Requirement 2, criterion 8 (comment-kind names are unique, not reserved and distinct from `[tokens]` kind names)
assert CommentKindNamesAreUnambiguous {
  loaderAccepts[Check] implies commentKindNamesSound
}

// Mutant: a comment kind may reuse a `[tokens]` kind name.
// Source: doc-comments spec requirements Requirement 2, criterion 8
assert MutantNoCommentKindVsTokenCheck {
  loaderAccepts[Check - CommentKindVsTokenKind] implies commentKindNamesSound
}

// Mutant: two comment kinds may share a name.
// Source: doc-comments spec requirements Requirement 2, criterion 8
assert MutantNoDupCommentKindCheck {
  loaderAccepts[Check - DupCommentKindNames] implies commentKindNamesSound
}

// Source: region-hints spec requirements decision D1 and Requirement 1, criterion 2 (an embed pattern must declare an extent)
assert EmbedHasInteriorEnd {
  loaderAccepts[Check] implies embedHasInteriorEnd
}

// Mutant: an embed without an extent is accepted.
// Source: region-hints spec requirements Requirement 1, criterion 2
assert MutantNoEmbedNeedsExtent {
  loaderAccepts[Check - EmbedNeedsExtent] implies embedHasInteriorEnd
}

// Mutant: an extent with no close, terminator or captured terminator is accepted.
// Source: region-hints spec requirements Requirement 1, criterion 2
assert MutantNoExtentModeMissingCheck {
  loaderAccepts[Check - ExtentModeMissing] implies embedHasInteriorEnd
}

// Source: region-hints spec requirements decision D2 (an extent has exactly one mode: balanced open/close, terminator, or terminator_capture, which is exclusive with the other two) and the extent section of AGENT_USAGE.md and docs/grammar-dsl.md "Extent tables"
assert ExtentHasExactlyOneMode {
  loaderAccepts[Check] implies extentHasOneMode
}

// Mutant: terminator may be combined with open/close.
// Source: AGENT_USAGE.md extent section (terminator mode and balanced mode are separate modes) and region-hints spec requirements decision D2
assert MutantNoExtentModeConflictCheck {
  loaderAccepts[Check - ExtentModeConflict] implies extentHasOneMode
}

// Mutant: terminator_capture may be combined with terminator or open/close.
// Source: region-hints spec requirements decision D2 (terminator_capture is exclusive with terminator and open/close) and AGENT_USAGE.md extent section ("Exclusive with terminator")
assert MutantNoTerminatorCaptureConflictCheck {
  loaderAccepts[Check - TerminatorCaptureConflict] implies extentHasOneMode
}

// Source: region-hints spec requirements Requirement 2, criterion 1 (a terminator_capture name that is not a capture is rejected)
assert TerminatorCaptureNamesPatternCapture {
  loaderAccepts[Check] implies termCaptureNamesCapture
}

// Mutant: terminator_capture may name something that is not a capture of the pattern.
// Source: region-hints spec requirements Requirement 2, criterion 1
assert MutantNoTermCaptureCheck {
  loaderAccepts[Check - TermCaptureIsCapture] implies termCaptureNamesCapture
}

// Source: region-hints spec requirements Requirement 1, criterion 3 (an embed label must name a capture of the pattern)
assert EmbedLabelNamesPatternCapture {
  loaderAccepts[Check] implies embedLabelNamesCapture
}

// Mutant: an embed label may name something that is not a capture of the pattern.
// Source: region-hints spec requirements Requirement 1, criterion 3
assert MutantNoEmbedLabelCheck {
  loaderAccepts[Check - EmbedLabelCapture] implies embedLabelNamesCapture
}

// Source: token-vocabulary requirements Requirement 7 criterion 2 (a kind named like a Class
// with a different Class fails to load; closes backlog H1)
assert ClassNamedKindHasThatClass {
  loaderAccepts[Check] implies noClassNameConflict
}

// Mutant: the class-name conflict check is disabled, so a kind named like a Class
// may carry another Class.
// Source: token-vocabulary requirements Requirement 7 criterion 2
assert MutantNoClassNameCheck {
  loaderAccepts[Check - ClassNameConflict] implies noClassNameConflict
}

// Silent drop of a pattern made only of keyword literals when no `[keywords]` section
// declares them (TODO "Side findings"). Scores in tenths: a relaxed literal scores 1,
// every other element 5 (weight 5 each); a match below the 0.3 floor is dropped
// (10 * score < 3 * weight).
fun elemScore[e: Elem]: Int {
  (e.isLiteralWord = True and e.declaredInKeywords = False) => 1 else 5
}

fun patternScore[p: Pattern]: Int {
  sum e: p.elems | elemScore[e]
}

fun patternWeight[p: Pattern]: Int {
  mul[#p.elems, 5]
}

pred droppedBelowFloor[p: Pattern] {
  mul[patternScore[p], 10] < mul[patternWeight[p], 3]
}

// Source: docs/backlog.md "Side findings (2026-11-27 investigation)" (a pattern of keyword literals with no `[keywords]` section emits nothing)
pred witnessUndeclaredKeywordsDrop {
  loaderAccepts[Check]
  some p: Grammar.patterns | {
    #p.elems = 3
    all e: p.elems | e.isLiteralWord = True and e.declaredInKeywords = False
    droppedBelowFloor[p]
  }
}

check OutputKeysUniqueAndUnreserved for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoReservedCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoExtentFieldCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoCaptureCountCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoDupCaptureCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoDupCountCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check CommentRunFieldsUniqueAndUnreserved for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 2 CommentRunSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoDupCommentRunCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 2 CommentRunSpec, 4 Elem, 2 Pattern, 0 VocabKind
check CommentKindNamesAreUnambiguous for 3 but 4 Name, 2 VocabClass, 2 VocabKind, 2 CommentKind, 1 Capture, 1 CountSpec, 1 ExtentSpec, 1 EmbedSpec, 1 Elem, 1 Pattern
check MutantNoCommentKindVsTokenCheck for 3 but 4 Name, 2 VocabClass, 2 VocabKind, 2 CommentKind, 1 Capture, 1 CountSpec, 1 ExtentSpec, 1 EmbedSpec, 1 Elem, 1 Pattern
check MutantNoDupCommentKindCheck for 3 but 4 Name, 2 VocabClass, 2 VocabKind, 2 CommentKind, 1 Capture, 1 CountSpec, 1 ExtentSpec, 1 EmbedSpec, 1 Elem, 1 Pattern
check EmbedHasInteriorEnd for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoEmbedNeedsExtent for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoExtentModeMissingCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check ExtentHasExactlyOneMode for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoExtentModeConflictCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoTerminatorCaptureConflictCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check TerminatorCaptureNamesPatternCapture for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoTermCaptureCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check EmbedLabelNamesPatternCapture for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check MutantNoEmbedLabelCheck for 3 but 4 Name, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 0 VocabKind
check ClassNamedKindHasThatClass for 3 but 4 Name, 2 VocabClass, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 1 VocabKind
check MutantNoClassNameCheck for 3 but 4 Name, 2 VocabClass, 3 Capture, 2 CountSpec, 2 ExtentSpec, 2 EmbedSpec, 4 Elem, 2 Pattern, 1 VocabKind
run witnessUndeclaredKeywordsDrop for 3 but 3 Name, 0 VocabKind, 1 Capture, 1 CountSpec, 1 ExtentSpec, 1 EmbedSpec, 3 Elem, 1 Pattern, 9 Int
