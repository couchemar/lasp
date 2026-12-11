// Alloy 6 model of LASP's CLI flag tables: which flags each command accepts,
// the conflicts, forbidden slots and rejected flags that turn a flag set into
// a usage error, the order in which those checks run, and which accepted flags
// the command's help text leaves out.
//
// The tables (FlagSpecs, Conflict, ForbidSpec, RejectFlag, HelpDoc, HelpExempt)
// are constant relations written out row by row, so the solver gets them as
// fixed values and only searches over invocations (`Inv`).
//
// Two ideas are modeled:
//  - Error precedence. Each usage error comes from one kind of check (Chk*).
//    Every check kind runs in one phase (P*), and the phases are totally ordered.
//    The documented order (help before everything, the flag scan before
//    conflicts, conflicts before forbids) is stated once as `docBefore`. The
//    implemented mapping from check kind to phase is `implPhase`; a Mutant
//    replaces it with a wrong mapping and the same property must fail.
//  - Help coverage. Help lists every accepted flag except the forbidden ones
//    and the ones on the exempt list. The exempt list is the visible set of
//    known help gaps.
//  - No ignored flags. Every invocation runs in one context (`Ctx`: JSON
//    output, line output, token output, each with or without a grammar). A flag
//    a command accepts in a context must change the output there (`EffectCtx`);
//    otherwise some check refuses it in that context: a reject row, a forbid, a
//    conflict, or a context check (`ContextReject`, which runs after the target
//    is read and the grammars are loaded).
//
// Limits: the flag scan reports the first offending argument, so an
// unrecognized flag and a rejected flag tie inside the scan phase; argument
// order breaks that tie, and this model does not track argument order. Value
// flags (`-g`, `--field`, ...) are reduced to the slot they set; missing values,
// the `--format` template check and the global `--jsonl`/`--field` prescan are
// not modeled. The `--version` row every command shares is left out. The
// single-file `query` and `enclosing` commands refuse every invocation without
// a grammar as a whole (`<command> command requires --grammar/-g flag`), and
// the directory-only runtime errors of `query` (`-g`, `--names-only`) are not
// modeled: `CxRaw` for `query` stands for a directory target with no grammar.
//
// Source-line rule: every assert and run pred carries a `// Source:` comment
// citing the steering docs, TODO.md, a spec clause or a feature scenario,
// never a code path or line number.
module lasp/cli_flags
open util/ordering[Phase] as phases
enum Command { CParse, CParseDir, CQuery, CEnclosing, CCalibrate, CRegions }
enum Flag { FGrammar, FGrammarDir, FNode, FNamesOnly, FJsonl, FField, FFormat, FAlternatives, FResemble, FProvenance, FTokens, FAll, FOutput, FWeights, FParam, FEvidence }
// The boolean slot a flag sets while arguments are scanned.
enum Slot { SNamesOnly, SJsonl, SAlternatives, SResemble, SListAll, SHasField, SHasFormat, SHasGrammarFile, SHasGrammarDir, SProvenance, STokens, SEvidence }
// KReject: the flag is a known spelling that the command refuses outright.
enum Kind { KValue, KBool, KReject }
enum Err {
  JsonlWithNamesOnly, FieldAndFormatConflict, FieldOrFormatWithNamesOnly, FieldOrFormatWithJsonl,
  GrammarAndGrammarDir, ProvenanceWithLineOutput, TokensWithNamesOnly, TokensWithField,
  TokensWithFormat, TokensWithAlternatives, TokensWithResemble, TokensWithProvenance,
  NamesOnlyOnParseDir, TokensOnParseDir, AlternativesOnQuery, ResembleOnQuery,
  GrammarOnParseDir, AlternativesWithLineOutput, ResembleWithLineOutput
}
// The context an invocation runs in. Line output is split by the flag that asks for it.
// CxRaw / CxRawTokens: no grammar applies (no `-g`/`--grammar-dir` and no default match).
enum Ctx { CxJson, CxNames, CxField, CxFormat, CxTokens, CxRaw, CxRawTokens }
// PContext: checks that need the loaded target and grammars, so they run after every argument check.
enum Phase { PHelp, PPositional, PScan, PConflict, PForbid, PContext }
enum CheckKind { ChkHelp, ChkPositional, ChkUnrecognized, ChkReject, ChkConflict, ChkForbid, ChkContext }
abstract sig Bool {}
one sig True, False extends Bool {}
// One command-line invocation, reduced to the facts the checks read: the
// command, the known flags given, and whether an unknown flag, a help flag or
// a missing positional is present.
sig Inv {
  cmd: one Command,
  given: set Flag,
  bogus: one Bool,
  help: one Bool,
  missingPos: one Bool,
  hasGrammar: one Bool
}
fact GivenFlagsAreKnownSpellings {
  all i: Inv | i.given in i.cmd.FlagSpecs.Kind
}
// An explicit grammar flag means a grammar applies.
fact ExplicitGrammarFlagMeansGrammar {
  all i: Inv | some (i.given & (FGrammar + FGrammarDir)) implies i.hasGrammar = True
}
// The context of an invocation: token output wins, then the line-output flag, else JSON.
fun ctxOf[i: Inv]: Ctx {
  (i.hasGrammar = True)
    => ((FTokens in i.given) => CxTokens
        else ((FNamesOnly in i.given) => CxNames
          else ((FField in i.given) => CxField
            else ((FFormat in i.given) => CxFormat else CxJson))))
    else ((FTokens in i.given) => CxRawTokens else CxRaw)
}
// Ctx -> Slot: the output slot a context stands for; a flag whose slot conflicts with it is refused there.
fun ctxSlot: Ctx -> Slot {
  CxNames->SNamesOnly + CxField->SHasField + CxFormat->SHasFormat + (CxTokens + CxRawTokens)->STokens
}
fun lineCtx: set Ctx { CxNames + CxField + CxFormat }
fun setsSlot: Flag -> Slot {
  FGrammar->SHasGrammarFile + FGrammarDir->SHasGrammarDir + FNamesOnly->SNamesOnly +
  FJsonl->SJsonl + FField->SHasField + FFormat->SHasFormat + FAlternatives->SAlternatives +
  FResemble->SResemble + FProvenance->SProvenance + FTokens->STokens + FAll->SListAll +
  FEvidence->SEvidence
}
// ---- the flag-spec tables ----
// `parse_flag_specs`: `parse` and `parse-dir` share one table.
fun parseFlagSpecs: Flag -> Kind {
  FGrammar->KValue + FGrammarDir->KValue + FNode->KValue + FNamesOnly->KBool + FJsonl->KBool +
  FField->KValue + FFormat->KValue + FAlternatives->KBool + FResemble->KBool +
  FProvenance->KBool + FTokens->KBool
}
// `parse-dir` reads its grammars from `--grammar-dir` only, so `-g` is a reject row there.
fun parseDirFlagSpecs: Flag -> Kind {
  (parseFlagSpecs - (FGrammar->KValue)) + (FGrammar->KReject)
}
fun queryFlagSpecs: Flag -> Kind {
  FGrammar->KValue + FNamesOnly->KBool + FJsonl->KBool + FField->KValue + FFormat->KValue +
  FNode->KValue + FGrammarDir->KValue + FAlternatives->KReject + FResemble->KReject +
  FProvenance->KBool
}
fun enclosingFlagSpecs: Flag -> Kind {
  FGrammar->KValue + FGrammarDir->KValue + FNode->KValue + FAll->KBool + FNamesOnly->KBool +
  FJsonl->KBool + FField->KValue + FFormat->KValue + FAlternatives->KReject +
  FResemble->KReject + FProvenance->KBool
}
// Command -> Flag -> Kind: every flag row of every command.
fun FlagSpecs: Command -> Flag -> Kind {
  CParse->parseFlagSpecs + CParseDir->parseDirFlagSpecs + CQuery->queryFlagSpecs +
  CEnclosing->enclosingFlagSpecs +
  CCalibrate->(FGrammarDir->KValue + FOutput->KValue) +
  CRegions->(FGrammarDir->KValue + FWeights->KValue + FParam->KValue + FJsonl->KBool + FEvidence->KBool)
}
fun baseConf: Slot -> Slot -> Err {
  SNamesOnly->SJsonl->JsonlWithNamesOnly + SHasField->SHasFormat->FieldAndFormatConflict +
  SNamesOnly->SHasField->FieldOrFormatWithNamesOnly + SNamesOnly->SHasFormat->FieldOrFormatWithNamesOnly +
  SJsonl->SHasField->FieldOrFormatWithJsonl + SJsonl->SHasFormat->FieldOrFormatWithJsonl
}
fun provConf: Slot -> Slot -> Err {
  SProvenance->SNamesOnly->ProvenanceWithLineOutput + SProvenance->SHasField->ProvenanceWithLineOutput +
  SProvenance->SHasFormat->ProvenanceWithLineOutput
}
fun grammarConf: Slot -> Slot -> Err {
  SHasGrammarFile->SHasGrammarDir->GrammarAndGrammarDir
}
fun tokensConf: Slot -> Slot -> Err {
  STokens->SNamesOnly->TokensWithNamesOnly + STokens->SHasField->TokensWithField +
  STokens->SHasFormat->TokensWithFormat + STokens->SAlternatives->TokensWithAlternatives +
  STokens->SResemble->TokensWithResemble + STokens->SProvenance->TokensWithProvenance
}
// `--alternatives` and `--resemble` add data to JSON events; line output prints none of it.
fun annotationConf: Slot -> Slot -> Err {
  SAlternatives->SNamesOnly->AlternativesWithLineOutput + SAlternatives->SHasField->AlternativesWithLineOutput +
  SAlternatives->SHasFormat->AlternativesWithLineOutput +
  SResemble->SNamesOnly->ResembleWithLineOutput + SResemble->SHasField->ResembleWithLineOutput +
  SResemble->SHasFormat->ResembleWithLineOutput
}
// Command -> Slot -> Slot -> Err: two slots that may not both be set.
fun Conflict: Command -> Slot -> Slot -> Err {
  CParse->(baseConf + grammarConf + provConf + tokensConf + annotationConf) +
  CParseDir->(baseConf + provConf + annotationConf) +
  (CQuery + CEnclosing)->(baseConf + grammarConf + provConf)
}
// Command -> Slot -> Err: a slot the command does not accept; checked after the conflicts.
fun ForbidSpec: Command -> Slot -> Err {
  CParseDir->(SNamesOnly->NamesOnlyOnParseDir + STokens->TokensOnParseDir)
}
// Command -> Flag -> Err: a flag spelling the command rejects during the scan.
fun RejectFlag: Command -> Flag -> Err {
  (CQuery + CEnclosing)->(FAlternatives->AlternativesOnQuery + FResemble->ResembleOnQuery) +
  CParseDir->(FGrammar->GrammarOnParseDir)
}
// Command -> Flag: the flags each command's help text names (usage line and flag list).
fun HelpDoc: Command -> Flag {
  CParse->(FGrammar + FGrammarDir + FNode + FNamesOnly + FJsonl + FField + FFormat + FResemble + FProvenance + FTokens) +
  CParseDir->(FGrammarDir + FAlternatives + FResemble + FJsonl + FField + FFormat + FProvenance) +
  CQuery->(FGrammar + FGrammarDir + FNamesOnly + FJsonl + FField + FFormat + FProvenance) +
  CEnclosing->(FGrammar + FGrammarDir + FNode + FAll + FNamesOnly + FJsonl + FField + FFormat + FProvenance) +
  CCalibrate->(FGrammarDir + FOutput) +
  CRegions->(FGrammarDir + FWeights + FParam + FJsonl + FEvidence)
}
// Command -> Flag: accepted flags a command's help deliberately leaves out (help_exempt).
fun HelpExempt: Command -> Flag {
  CParse->FAlternatives +
  CParseDir->FNode +
  CQuery->FNode
}
// The exempt flags that the full reference (AGENT_USAGE.md) documents for that command.
fun ReferenceDocOfExempt: Command -> Flag {
  CParse->FAlternatives + CParseDir->FNode + CQuery->FNode
}
// Command -> Flag -> Ctx: a flag a command refuses in a context after the target is read and
// the grammars are loaded (the context is only known then).
fun ContextReject: Command -> Flag -> Ctx {
  CParse->((FNode + FNamesOnly + FAlternatives + FResemble + FProvenance + FField + FFormat)->CxRaw) +
  CParseDir->((FNode + FAlternatives + FResemble + FProvenance + FField + FFormat)->CxRaw) +
  CQuery->((FNode + FNamesOnly + FProvenance + FField + FFormat)->CxRaw)
}
// ---- no ignored flags ----
// Command -> Ctx: the contexts a command can run in.
fun ReachableCtx: Command -> Ctx {
  CParse->Ctx + CParseDir->(CxJson + lineCtx + CxRaw) + CQuery->(CxJson + lineCtx + CxRaw) +
  CEnclosing->(CxJson + lineCtx) + (CCalibrate + CRegions)->CxJson
}
// Flag -> Ctx: contexts a flag cannot occur in (a line flag is not in JSON output, `--tokens`
// is always token output, an explicit grammar flag means a grammar applies).
fun impossibleCtx: Flag -> Ctx {
  (FNamesOnly + FField + FFormat)->CxJson + FTokens->(CxJson + lineCtx + CxRaw) +
  (FGrammar + FGrammarDir)->(CxRaw + CxRawTokens)
}
// Command -> Flag -> Ctx: where accepting the flag changes the output.
fun EffectCtx: Command -> Flag -> Ctx {
  CParse->((FGrammar + FGrammarDir)->(CxJson + lineCtx + CxTokens) +
    FNode->(CxJson + lineCtx + CxTokens + CxRawTokens) +
    FNamesOnly->CxNames + FField->CxField + FFormat->CxFormat +
    FJsonl->(CxJson + CxTokens + CxRaw + CxRawTokens) +
    (FAlternatives + FResemble + FProvenance)->CxJson +
    FTokens->(CxTokens + CxRawTokens)) +
  CParseDir->((FGrammarDir + FNode)->(CxJson + lineCtx) +
    FField->CxField + FFormat->CxFormat + FNamesOnly->CxNames +
    FJsonl->(CxJson + CxRaw) + (FAlternatives + FResemble + FProvenance)->CxJson) +
  CQuery->((FGrammar + FGrammarDir + FNode)->(CxJson + lineCtx) +
    FNamesOnly->CxNames + FField->CxField + FFormat->CxFormat +
    FJsonl->(CxJson + CxRaw) + FProvenance->CxJson) +
  CEnclosing->((FGrammar + FGrammarDir + FNode + FAll)->(CxJson + lineCtx) +
    FNamesOnly->CxNames + FField->CxField + FFormat->CxFormat +
    (FJsonl + FProvenance)->CxJson) +
  CCalibrate->((FGrammarDir + FOutput)->CxJson) +
  CRegions->((FGrammarDir + FWeights + FParam + FJsonl + FEvidence)->CxJson)
}
// Command -> Flag -> Ctx: the contexts in which the command accepts the flag and nothing refuses it.
fun acceptedIn[specs: Command -> Flag -> Kind, cr: Command -> Flag -> Ctx,
               conf: Command -> Slot -> Slot -> Err]: Command -> Flag -> Ctx {
  { c: Command, f: Flag, x: Ctx |
      x in c.ReachableCtx and x not in f.impossibleCtx and
      some (c.specs[f] - KReject) and no (f.setsSlot & c.ForbidSpec.Err) and
      x not in c.cr[f] and
      no s: x.ctxSlot | some c.conf[f.setsSlot][s] or some c.conf[s][f.setsSlot]
  }
}
pred noIgnoredFlags[specs: Command -> Flag -> Kind, cr: Command -> Flag -> Ctx,
                    conf: Command -> Slot -> Slot -> Err] {
  acceptedIn[specs, cr, conf] in EffectCtx
}
// ---- error precedence ----
// Slots the scan has set: only accepted (non-rejected) flags set a slot.
fun enabled[i: Inv]: set Slot {
  { f: i.given | some (i.cmd.FlagSpecs[f] - KReject) }.setsSlot
}
// The check kinds that find a usage error in this invocation.
fun firing[i: Inv]: set CheckKind {
  { k: CheckKind |
      (k = ChkHelp and i.help = True) or
      (k = ChkPositional and i.missingPos = True) or
      (k = ChkUnrecognized and i.bogus = True) or
      (k = ChkReject and some (i.given & i.cmd.RejectFlag.Err)) or
      (k = ChkConflict and (some a, b: enabled[i] | some i.cmd.Conflict[a][b])) or
      (k = ChkForbid and some (enabled[i] & i.cmd.ForbidSpec.Err)) or
      (k = ChkContext and (some f: i.given | ctxOf[i] in i.cmd.ContextReject[f]))
  }
}
// The error comes from the firing check whose phase runs first.
fun reportedChecks[i: Inv, ph: CheckKind -> Phase]: set CheckKind {
  { k: firing[i] | no k2: firing[i] | phases/lt[ph[k2], ph[k]] }
}
// The phase in which each check kind runs.
fun implPhase: CheckKind -> Phase {
  ChkHelp->PHelp + ChkPositional->PPositional + ChkUnrecognized->PScan + ChkReject->PScan +
  ChkConflict->PConflict + ChkForbid->PForbid + ChkContext->PContext
}
// The documented order: help before every other check; the flag scan (unrecognized
// and rejected flags, which tie) before conflicts; conflicts before forbids.
fun docBefore: CheckKind -> CheckKind {
  ChkHelp->(CheckKind - ChkHelp) + (ChkUnrecognized + ChkReject)->(ChkConflict + ChkForbid) +
  ChkConflict->ChkForbid + (ChkUnrecognized + ChkReject + ChkConflict + ChkForbid)->ChkContext
}
// When two checks fire and one is documented to run first, the later one is never reported.
pred precedenceFollowsDocs[ph: CheckKind -> Phase] {
  all i: Inv, k1, k2: CheckKind |
    (k1->k2 in docBefore and k1 in firing[i]) implies k2 not in reportedChecks[i, ph]
}
// One reported check, except the scan tie between unrecognized and rejected flags.
pred errorIsDeterministic[ph: CheckKind -> Phase] {
  all i: Inv |
    lone reportedChecks[i, ph] or reportedChecks[i, ph] = ChkUnrecognized + ChkReject
}
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (reject fires during the scan; forbids run after the scan and after conflicts); AGENT_USAGE.md "Help" (help takes precedence over other flags)
assert DocumentedErrorPrecedence {
  precedenceFollowsDocs[implPhase]
}
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (merging the two changes error precedence, so each check kind keeps its own phase)
assert ErrorPhasesAreDisjoint {
  errorIsDeterministic[implPhase]
}
// Mutant: forbids are checked before conflicts.
// Source: tests/features/cli-errors.feature "parse-dir with jsonl and names-only reports the mutual-exclusion error"
assert MutantForbidsBeforeConflicts {
  precedenceFollowsDocs[implPhase ++ (ChkConflict->PForbid) ++ (ChkForbid->PConflict)]
}
// Mutant: a rejected flag is checked in the forbid phase, after conflicts.
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (reject fires during the scan)
assert MutantRejectCheckedAfterConflicts {
  precedenceFollowsDocs[implPhase ++ (ChkReject->PForbid)]
}
// Mutant: help is checked in the scan phase instead of first.
// Source: tests/features/help-version.feature "help wins over missing file and grammar"
assert MutantHelpAfterPositionals {
  precedenceFollowsDocs[implPhase ++ (ChkHelp->PScan)]
}
// Mutant: forbids and conflicts share one phase (the two merged).
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (merging changes error precedence)
assert MutantConflictsAndForbidsMerged {
  errorIsDeterministic[implPhase ++ (ChkForbid->PConflict)]
}
// Mutant: forbids become reject rows, checked during the scan (the merge the rule warns
// about): `parse-dir d --names-only --bogus` then reports two errors at once.
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (`--names-only --bogus` must give UnrecognizedFlag)
assert MutantForbidsCheckedDuringScan {
  errorIsDeterministic[implPhase ++ (ChkForbid->PScan)]
}
// Mutant: rejected flags are checked with the forbids. Since `parse-dir` has both a reject row
// (`-g`) and forbids (`--names-only`, `--tokens`), `parse-dir d -g x --names-only` then reports
// two errors at once.
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (the two must stay separate)
assert MutantRejectAndForbidMerged {
  errorIsDeterministic[implPhase ++ (ChkReject->PForbid)]
}
// ---- the tables ----
// Each error belongs to exactly one kind of check, so the phase of an error is never ambiguous.
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (two kinds of "not allowed here" stay separate)
assert ErrorsBelongToOneCheckKind {
  no (Command.Conflict[Slot][Slot] & Command.ForbidSpec[Slot])
  no (Command.Conflict[Slot][Slot] & Command.RejectFlag[Flag])
  no (Command.ForbidSpec[Slot] & Command.RejectFlag[Flag])
}
// A forbid or conflict is reachable only when the command accepts flags that set its
// slots; a flag the command does not accept is an unrecognized flag instead.
pred forbidsAndConflictsLive[specs: Command -> Flag -> Kind] {
  all c: Command, s: c.ForbidSpec.Err | some f: Flag | some (c.specs[f] - KReject) and f.setsSlot = s
  all c: Command, a, b: Slot | some c.Conflict[a][b] implies
    (all s: a + b | some f: Flag | some (c.specs[f] - KReject) and f.setsSlot = s)
}
// Source: tests/features/cli-errors.feature "tokens on parse-dir is rejected" and "tokens on query is an unrecognized flag" (a forbidden flag is accepted by the command, an absent flag is unrecognized)
assert ForbidsAndConflictsAreReachable {
  forbidsAndConflictsLive[FlagSpecs]
}
// Mutant: `parse-dir` stops accepting `--tokens`; its forbid can never fire.
// Source: tests/features/cli-errors.feature "tokens on parse-dir is rejected"
assert MutantForbidSlotNotAccepted {
  forbidsAndConflictsLive[FlagSpecs - (CParseDir->FTokens->KBool)]
}
// Every reject row names a flag that `parse` accepts: the parse-only annotations on `query` and
// `enclosing`, and the grammar file flag on `parse-dir`.
// Source: .kiro/steering/architecture-cli.md Output section (`--alternatives` and `--resemble` are parse-only, rejected on `query`, reused by `enclosing`); user decision 2026-12-11 (`parse-dir -g` is an error, use --grammar-dir)
assert RejectedFlagsAreParseOnlyAnnotations {
  all c: Command, f: Flag | some c.RejectFlag[f] implies
    (c in CQuery + CEnclosing + CParseDir and c.FlagSpecs[f] = KReject and some (CParse.FlagSpecs[f] - KReject))
  all c: Command, f: Flag | c.FlagSpecs[f] = KReject implies some c.RejectFlag[f]
}
// ---- help coverage ----
fun acceptedFlags: Command -> Flag {
  { c: Command, f: Flag | some (c.FlagSpecs[f] - KReject) }
}
fun forbiddenFlags: Command -> Flag {
  { c: Command, f: Flag | some (f.setsSlot & c.ForbidSpec.Err) }
}
// The rule: help names every accepted flag except forbidden and exempt ones.
fun helpRule[ex: Command -> Flag]: Command -> Flag {
  acceptedFlags - forbiddenFlags - ex
}
// Accepted, non-forbidden flags that help does not name.
fun helpGap: Command -> Flag {
  acceptedFlags - forbiddenFlags - HelpDoc
}
// Accepted flags named neither in help nor in the full reference.
fun neverDocumented: Command -> Flag {
  helpGap - ReferenceDocOfExempt
}
// Source: .kiro/steering/architecture-cli.md (every spelling of every documented flag occurs in the command's help; rejected, forbidden and exempt ones are skipped)
assert HelpDocMatchesRule {
  HelpDoc = helpRule[HelpExempt]
}
// Mutant: an exempt entry is dropped without adding the flag to help.
// Source: .kiro/steering/TODO.md "Per-command help omits accepted flags (from table-driven-flags, D8-B)"
assert MutantExemptEntryDroppedWithoutHelp {
  HelpDoc = helpRule[HelpExempt - (CParseDir->FNode)]
}
// Every exempt entry names a flag the command accepts, so no entry is stale.
// Source: .kiro/steering/architecture-cli.md (each `help_exempt` entry is a visible, known help gap)
assert ExemptEntriesAreAcceptedFlags {
  HelpExempt in (acceptedFlags - forbiddenFlags)
}
// Mutant: a stale entry names a flag the command rejects.
// Source: .kiro/steering/architecture-cli.md (each `help_exempt` entry is a visible, known help gap)
assert MutantExemptEntryForRejectedFlag {
  (HelpExempt + (CQuery->FAlternatives)) in (acceptedFlags - forbiddenFlags)
}
// Every exempt flag is really absent from help, so the exempt list is exactly the gap.
// Source: .kiro/steering/TODO.md "Per-command help omits accepted flags (from table-driven-flags, D8-B)"
assert ExemptEntriesAreRealHelpGaps {
  no (HelpDoc & HelpExempt)
  helpGap = HelpExempt
}
// ---- witnesses ----
// Source: tests/features/cli-errors.feature "parse-dir with jsonl and names-only reports the mutual-exclusion error"
pred witnessParseDirNamesOnlyJsonlReportsConflict {
  some i: Inv | {
    i.cmd = CParseDir
    i.given = FNamesOnly + FJsonl
    i.help = False
    i.missingPos = False
    i.bogus = False
    ChkForbid in firing[i]
    reportedChecks[i, implPhase] = ChkConflict
  }
}
// Source: .kiro/steering/architecture-cli.md ForbidSpec and FlagKind.reject rule (`--names-only --bogus` must give UnrecognizedFlag)
pred witnessParseDirNamesOnlyBogusReportsUnrecognized {
  some i: Inv | {
    i.cmd = CParseDir
    i.given = FNamesOnly
    i.help = False
    i.missingPos = False
    i.bogus = True
    ChkForbid in firing[i]
    reportedChecks[i, implPhase] = ChkUnrecognized
  }
}
// Source: .kiro/steering/TODO.md "Per-command help omits accepted flags (from table-driven-flags, D8-B)" (`parse` accepts `--alternatives` and its help names it nowhere)
pred witnessParseAlternativesNotInHelp {
  (CParse -> FAlternatives) in helpGap
}
// Source: .kiro/steering/TODO.md "Per-command help omits accepted flags (from table-driven-flags, D8-B)" (`parse-dir` accepts `-n` through the shared flag table, absent from help; `--alternatives` and `--resemble` are documented since the parse-dir help gap was closed)
pred witnessParseDirNodeNotInHelp {
  (CParseDir -> FNode) in helpGap
}
// Source: .kiro/steering/TODO.md "Per-command help omits accepted flags (from table-driven-flags, D8-B)" (`query` accepts `-n` for directory mode, absent from help)
pred witnessQueryNodeNotInHelp {
  (CQuery -> FNode) in helpGap
}
// Every flag `parse-dir` accepts is named in its help or in the reference: `--alternatives` and `--resemble` are documented, and the one remaining help gap (`-n`) is documented in the reference.
// Source: tests/features/help-version.feature "parse-dir --help documents --alternatives and --resemble, not -g"
assert ParseDirFlagsAllDocumented {
  no f: Flag | CParseDir->f in neverDocumented
}
// ---- no flag is accepted without an effect ----
// No flag is accepted without an effect in any command context: where a flag changes nothing, a
// reject row, a forbid, a conflict or a context check refuses it with a usage error.
// Source: user decision 2026-12-11 (ignored flags become descriptive usage errors, option b, general); .kiro/steering/TODO.md "Per-command help omits accepted flags (from table-driven-flags, D8-B)"
assert NoFlagAcceptedWithoutEffect {
  noIgnoredFlags[FlagSpecs, ContextReject, Conflict]
}
// Mutant: `parse-dir` accepts `-g` again (it reads only `--grammar-dir`, so `-g` is ignored).
// Source: user decision 2026-12-11 (ignored flags become descriptive usage errors, option b, general)
assert MutantParseDirGrammarFileAcceptedAgain {
  noIgnoredFlags[(FlagSpecs - (CParseDir->FGrammar->KReject)) + (CParseDir->FGrammar->KValue), ContextReject, Conflict]
}
// Mutant: `parse --names-only` without a grammar is no longer refused (it prints raw tokens).
// Source: tests/features/parse.feature "names-only without a grammar is a usage error"
assert MutantNamesOnlyWithoutGrammarAllowed {
  noIgnoredFlags[FlagSpecs, ContextReject - (CParse->FNamesOnly->CxRaw), Conflict]
}
// Mutant: `parse --names-only --alternatives` is no longer a conflict (alternatives are not printed).
// Source: user decision 2026-12-11 (ignored flags become descriptive usage errors, option b, general)
assert MutantAlternativesWithLineOutputAllowed {
  noIgnoredFlags[FlagSpecs, ContextReject, Conflict - (CParse->SAlternatives->SNamesOnly->AlternativesWithLineOutput)]
}
// Mutant: the context check runs during the flag scan, before the target is read.
// Source: tests/features/error-order.feature "parse with several default matches and a missing source reports the source before the names-only fatal"
assert MutantContextCheckedDuringScan {
  precedenceFollowsDocs[implPhase ++ (ChkContext->PScan)]
}
// Source: tests/features/parse.feature "names-only without a grammar is a usage error"
pred witnessParseNamesOnlyWithoutGrammarReportsContext {
  some i: Inv | {
    i.cmd = CParse
    i.given = FNamesOnly
    i.help = False
    i.missingPos = False
    i.bogus = False
    i.hasGrammar = False
    reportedChecks[i, implPhase] = ChkContext
  }
}
// Source: tests/features/parse-dir.feature "parse-dir -g with names-only reports the -g rejection"
pred witnessParseDirGrammarFileReportsRejectBeforeForbid {
  some i: Inv | {
    i.cmd = CParseDir
    i.given = FGrammar + FNamesOnly
    i.help = False
    i.missingPos = False
    i.bogus = False
    ChkForbid in firing[i]
    reportedChecks[i, implPhase] = ChkReject
  }
}
check NoFlagAcceptedWithoutEffect for 1 Inv
check MutantParseDirGrammarFileAcceptedAgain for 1 Inv
check MutantNamesOnlyWithoutGrammarAllowed for 1 Inv
check MutantAlternativesWithLineOutputAllowed for 1 Inv
check MutantContextCheckedDuringScan for 3 Inv
run witnessParseNamesOnlyWithoutGrammarReportsContext for 1 Inv
run witnessParseDirGrammarFileReportsRejectBeforeForbid for 1 Inv
check DocumentedErrorPrecedence for 3 Inv
check ErrorPhasesAreDisjoint for 3 Inv
check MutantForbidsBeforeConflicts for 3 Inv
check MutantRejectCheckedAfterConflicts for 3 Inv
check MutantHelpAfterPositionals for 3 Inv
check MutantConflictsAndForbidsMerged for 3 Inv
check MutantForbidsCheckedDuringScan for 3 Inv
check MutantRejectAndForbidMerged for 3 Inv
check ErrorsBelongToOneCheckKind for 1 Inv
check ForbidsAndConflictsAreReachable for 1 Inv
check MutantForbidSlotNotAccepted for 1 Inv
check RejectedFlagsAreParseOnlyAnnotations for 1 Inv
check HelpDocMatchesRule for 1 Inv
check MutantExemptEntryDroppedWithoutHelp for 1 Inv
check ExemptEntriesAreAcceptedFlags for 1 Inv
check MutantExemptEntryForRejectedFlag for 1 Inv
check ExemptEntriesAreRealHelpGaps for 1 Inv
run witnessParseDirNamesOnlyJsonlReportsConflict for 1 Inv
run witnessParseDirNamesOnlyBogusReportsUnrecognized for 1 Inv
run witnessParseAlternativesNotInHelp for 1 Inv
run witnessParseDirNodeNotInHelp for 1 Inv
run witnessQueryNodeNotInHelp for 1 Inv
check ParseDirFlagsAllDocumented for 1 Inv
