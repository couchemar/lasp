// Alloy 6 model of LASP's CLI flag tables: which flags each command accepts,
// the conflicts, forbidden slots, required slots and rejected flags that turn a
// flag set into a usage error, the order in which those checks run, and which
// flags a command's help renders.
//
// The tables (FlagSpecs, Conflict, ForbidSpec, Require, RejectFlag)
// are constant relations written out row by row, so the solver gets them as
// fixed values and only searches over invocations (`Inv`).
//
// Three ideas are modeled:
//  - Error precedence. Each usage error comes from one kind of check (Chk*).
//    Every check kind runs in one phase (P*), and the phases are totally ordered.
//    The documented order (an unknown first token before help, help before every
//    other check, the flag scan before conflicts, conflicts before forbids,
//    forbids before requires, requires before context checks) is
//    stated once as `docBefore`. The
//    implemented mapping from check kind to phase is `implPhase`; a Mutant
//    replaces it with a wrong mapping and the same property must fail.
//  - Help rendering. Help and the generated flag tables of the reference are
//    rendered from the flag rows: every accepted flag the command does not
//    forbid is rendered, no rejected or forbidden flag is. There is no
//    hand-written help list to drift from the rows.
//  - No ignored flags. Every invocation runs in one context (`Ctx`: JSON
//    output, line output, token output, each with or without a grammar). A flag
//    a command accepts in a context must change the output there (`EffectCtx`);
//    otherwise some check refuses it in that context: a reject row, a forbid, a
//    conflict, a missing required slot, or a context check (`ContextReject`,
//    which runs after the target is read and the grammars are loaded).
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
// citing docs/, docs/backlog.md, a spec clause or a feature scenario,
// never a code path or line number.
module lasp/cli_flags
open util/ordering[Phase] as phases
enum Command { CParse, CParseDir, CQuery, CEnclosing, CCalibrate, CRegions }
enum Flag { FGrammar, FGrammarDir, FNode, FNamesOnly, FJsonl, FField, FFormat, FAlternatives, FResemble, FProvenance, FTokens, FTokenText, FAll, FOutput, FWeights, FParam, FEvidence }
// The boolean slot a flag sets while arguments are scanned.
enum Slot { SNamesOnly, SJsonl, SAlternatives, SResemble, SListAll, SHasField, SHasFormat, SHasGrammarFile, SHasGrammarDir, SProvenance, STokens, STokenText, SEvidence }
// KReject: the flag is a known spelling that the command refuses outright.
enum Kind { KValue, KBool, KReject }
enum Err {
  JsonlWithNamesOnly, FieldAndFormatConflict, FieldOrFormatWithNamesOnly, FieldOrFormatWithJsonl,
  GrammarAndGrammarDir, ProvenanceWithLineOutput, TokensWithNamesOnly, TokensWithField,
  TokensWithFormat, TokensWithAlternatives, TokensWithResemble, TokensWithProvenance,
  NamesOnlyOnParseDir, TokensOnParseDir, TokenTextWithoutTokens, TokenTextOnParseDir,
  AlternativesOnQuery, ResembleOnQuery,
  GrammarOnParseDir, AlternativesWithLineOutput, ResembleWithLineOutput
}
// The context an invocation runs in. Line output is split by the flag that asks for it.
// CxRaw / CxRawTokens: no grammar applies (no `-g`/`--grammar-dir` and no default match).
enum Ctx { CxJson, CxNames, CxField, CxFormat, CxTokens, CxRaw, CxRawTokens }
// PContext: checks that need the loaded target and grammars, so they run after every argument check.
// PCommand: the first token must be a command, a help flag or a version flag (an unknown
// token or a leading non-command flag is the error); it runs before help.
enum Phase { PCommand, PHelp, PPositional, PScan, PConflict, PForbid, PRequire, PContext }
enum CheckKind { ChkCommand, ChkHelp, ChkPositional, ChkUnrecognized, ChkReject, ChkConflict, ChkForbid, ChkRequire, ChkContext }
abstract sig Bool {}
one sig True, False extends Bool {}
// One command-line invocation, reduced to the facts the checks read: the
// command, the known flags given, and whether an unknown flag, a help flag or
// a missing positional is present. `badCommand` means the first token is neither a
// command nor a help or version flag (a plain unknown word or a leading non-command flag).
sig Inv {
  cmd: one Command,
  given: set Flag,
  badCommand: one Bool,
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
  FResemble->SResemble + FProvenance->SProvenance + FTokens->STokens + FTokenText->STokenText +
  FAll->SListAll + FEvidence->SEvidence
}
// ---- the flag-spec tables ----
// `parse_flag_specs`: `parse` and `parse-dir` share one table.
fun parseFlagSpecs: Flag -> Kind {
  FGrammar->KValue + FGrammarDir->KValue + FNode->KValue + FNamesOnly->KBool + FJsonl->KBool +
  FField->KValue + FFormat->KValue + FAlternatives->KBool + FResemble->KBool +
  FProvenance->KBool + FTokens->KBool + FTokenText->KBool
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
  CParseDir->(SNamesOnly->NamesOnlyOnParseDir + STokens->TokensOnParseDir + STokenText->TokenTextOnParseDir)
}
// Command -> Slot -> Slot -> Err: a slot that is accepted only together with another; checked after forbids.
fun Require: Command -> Slot -> Slot -> Err {
  CParse->(STokenText->STokens->TokenTextWithoutTokens)
}
// Command -> Flag -> Err: a flag spelling the command rejects during the scan.
fun RejectFlag: Command -> Flag -> Err {
  (CQuery + CEnclosing)->(FAlternatives->AlternativesOnQuery + FResemble->ResembleOnQuery) +
  CParseDir->(FGrammar->GrammarOnParseDir)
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
    FTokens->(CxTokens + CxRawTokens) +
    FTokenText->(CxTokens + CxRawTokens)) +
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
      (no s: x.ctxSlot | some c.conf[f.setsSlot][s] or some c.conf[s][f.setsSlot]) and
      (all b: Slot | some c.Require[f.setsSlot][b] implies b in x.ctxSlot)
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
      (k = ChkCommand and i.badCommand = True) or
      (k = ChkHelp and i.help = True) or
      (k = ChkPositional and i.missingPos = True) or
      (k = ChkUnrecognized and i.bogus = True) or
      (k = ChkReject and some (i.given & i.cmd.RejectFlag.Err)) or
      (k = ChkConflict and (some a, b: enabled[i] | some i.cmd.Conflict[a][b])) or
      (k = ChkForbid and some (enabled[i] & i.cmd.ForbidSpec.Err)) or
      (k = ChkRequire and (some a: enabled[i] | some b: Slot | b not in enabled[i] and some i.cmd.Require[a][b])) or
      (k = ChkContext and (some f: i.given | ctxOf[i] in i.cmd.ContextReject[f]))
  }
}
// The error comes from the firing check whose phase runs first.
fun reportedChecks[i: Inv, ph: CheckKind -> Phase]: set CheckKind {
  { k: firing[i] | no k2: firing[i] | phases/lt[ph[k2], ph[k]] }
}
// The phase in which each check kind runs.
fun implPhase: CheckKind -> Phase {
  ChkCommand->PCommand + ChkHelp->PHelp + ChkPositional->PPositional + ChkUnrecognized->PScan + ChkReject->PScan +
  ChkConflict->PConflict + ChkForbid->PForbid + ChkRequire->PRequire + ChkContext->PContext
}
// The documented order: the command-token check first; help before every other check;
// the flag scan (unrecognized and rejected flags, which tie) before conflicts; conflicts
// before forbids; forbids before requires; requires before context checks.
fun docBefore: CheckKind -> CheckKind {
  ChkCommand->(CheckKind - ChkCommand) + ChkHelp->(CheckKind - ChkCommand - ChkHelp) + (ChkUnrecognized + ChkReject)->(ChkConflict + ChkForbid) +
  ChkConflict->ChkForbid + ChkForbid->ChkRequire + (ChkUnrecognized + ChkReject + ChkConflict)->ChkRequire +
  (ChkUnrecognized + ChkReject + ChkConflict + ChkForbid + ChkRequire)->ChkContext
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
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (reject fires during the scan; forbids run after the scan and after conflicts); AGENT_USAGE.md "Help" (help takes precedence over other flags); user decision 2026-12-13 (`lasp <unknown> --help` is a usage error: the command-token check runs before help); tests/features/help-version.feature "an unrecognized command with --help is a usage error"
assert DocumentedErrorPrecedence {
  precedenceFollowsDocs[implPhase]
}
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (merging the two changes error precedence, so each check kind keeps its own phase)
assert ErrorPhasesAreDisjoint {
  errorIsDeterministic[implPhase]
}
// Mutant: forbids are checked before conflicts.
// Source: tests/features/cli-errors.feature "parse-dir with jsonl and names-only reports the mutual-exclusion error"
assert MutantForbidsBeforeConflicts {
  precedenceFollowsDocs[implPhase ++ (ChkConflict->PForbid) ++ (ChkForbid->PConflict)]
}
// Mutant: a rejected flag is checked in the forbid phase, after conflicts.
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (reject fires during the scan)
assert MutantRejectCheckedAfterConflicts {
  precedenceFollowsDocs[implPhase ++ (ChkReject->PForbid)]
}
// Mutant: help is checked in the scan phase instead of first.
// Source: tests/features/help-version.feature "help wins over missing file and grammar"
assert MutantHelpAfterPositionals {
  precedenceFollowsDocs[implPhase ++ (ChkHelp->PScan)]
}
// Mutant: help runs before the command-token check, so `explain --help` prints help.
// Source: user decision 2026-12-13 (`lasp <unknown> --help` is a usage error, not help); tests/features/help-version.feature "an unrecognized command with --help is a usage error"
assert MutantHelpBeforeCommandCheck {
  precedenceFollowsDocs[implPhase ++ (ChkCommand->PPositional)]
}
// Mutant: forbids and conflicts share one phase (the two merged).
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (merging changes error precedence)
assert MutantConflictsAndForbidsMerged {
  errorIsDeterministic[implPhase ++ (ChkForbid->PConflict)]
}
// Mutant: requires are checked in the context phase (merged with context checks).
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (requires run after forbids and before context checks)
assert MutantRequireMergedWithContext {
  precedenceFollowsDocs[implPhase ++ (ChkRequire->PContext)]
}
// Mutant: requires are checked before conflicts.
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (requires run after conflicts and forbids)
assert MutantRequireBeforeConflict {
  precedenceFollowsDocs[implPhase ++ (ChkRequire->PConflict)]
}
// Mutant: forbids become reject rows, checked during the scan (the merge the rule warns
// about): `parse-dir d --names-only --bogus` then reports two errors at once.
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (`--names-only --bogus` must give UnrecognizedFlag)
assert MutantForbidsCheckedDuringScan {
  errorIsDeterministic[implPhase ++ (ChkForbid->PScan)]
}
// Mutant: rejected flags are checked with the forbids. Since `parse-dir` has both a reject row
// (`-g`) and forbids (`--names-only`, `--tokens`), `parse-dir d -g x --names-only` then reports
// two errors at once.
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (the two must stay separate)
assert MutantRejectAndForbidMerged {
  errorIsDeterministic[implPhase ++ (ChkReject->PForbid)]
}
// ---- the tables ----
// Each error belongs to exactly one kind of check, so the phase of an error is never ambiguous.
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (reject, forbids and requires are separate check kinds)
assert ErrorsBelongToOneCheckKind {
  no (Command.Conflict[Slot][Slot] & Command.ForbidSpec[Slot])
  no (Command.Conflict[Slot][Slot] & Command.RejectFlag[Flag])
  no (Command.ForbidSpec[Slot] & Command.RejectFlag[Flag])
  no (Command.Require[Slot][Slot] & Command.Conflict[Slot][Slot])
  no (Command.Require[Slot][Slot] & Command.ForbidSpec[Slot])
  no (Command.Require[Slot][Slot] & Command.RejectFlag[Flag])
}
// A forbid, conflict or require row is reachable only when the command accepts
// flags that set its slots; a flag the command does not accept is an unrecognized flag instead.
pred forbidsAndConflictsLive[specs: Command -> Flag -> Kind] {
  all c: Command, s: c.ForbidSpec.Err | some f: Flag | some (c.specs[f] - KReject) and f.setsSlot = s
  all c: Command, a, b: Slot | some c.Conflict[a][b] implies
    (all s: a + b | some f: Flag | some (c.specs[f] - KReject) and f.setsSlot = s)
  all c: Command, a, b: Slot | some c.Require[a][b] implies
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
// Source: docs/architecture-cli.md Output section (`--alternatives` and `--resemble` are parse-only, rejected on `query`, reused by `enclosing`); user decision 2026-12-11 (`parse-dir -g` is an error, use --grammar-dir)
assert RejectedFlagsAreParseOnlyAnnotations {
  all c: Command, f: Flag | some c.RejectFlag[f] implies
    (c in CQuery + CEnclosing + CParseDir and c.FlagSpecs[f] = KReject and some (CParse.FlagSpecs[f] - KReject))
  all c: Command, f: Flag | c.FlagSpecs[f] = KReject implies some c.RejectFlag[f]
}
// ---- help rendering ----
fun acceptedFlags: Command -> Flag {
  { c: Command, f: Flag | some (c.FlagSpecs[f] - KReject) }
}
fun forbiddenFlags: Command -> Flag {
  { c: Command, f: Flag | some (f.setsSlot & c.ForbidSpec.Err) }
}
// The flags a command's help and generated flag table render: the visibility rule.
// `showReject` also renders reject rows; `applyForbid` drops flags whose slot the command forbids;
// `kinds` are the row kinds rendered.
fun rendered[showReject: Bool, applyForbid: Bool, kinds: set Kind]: Command -> Flag {
  { c: Command, f: Flag |
      some (c.FlagSpecs[f] & (kinds + ((showReject = True) => KReject else none))) and
      ((applyForbid = True) => no (f.setsSlot & c.ForbidSpec.Err) else some Flag)
  }
}
// The rule as implemented: value and boolean rows, forbidden flags dropped, reject rows hidden.
fun renderedRule: Command -> Flag {
  rendered[False, True, KValue + KBool]
}
// Source: generated-help spec requirements Requirement 3 (help lists every Visible_Row of a command: `parse --help` lists `--alternatives` and `--names-only`, `parse-dir --help` and `query --help` list `-n, --node`)
assert HelpNamesEveryAcceptedFlag {
  (acceptedFlags - forbiddenFlags) in renderedRule
}
// Source: generated-help spec requirements Requirement 3 (`parse-dir --help` does not list `-g/--grammar`, `--names-only` or `--tokens`; `query --help` and `enclosing --help` do not list `--alternatives` or `--resemble`); tests/features/help-version.feature "parse-dir --help documents --alternatives and --resemble, not -g"
assert HelpNamesNoRejectedOrForbiddenFlag {
  no (renderedRule & forbiddenFlags)
  no { c: Command, f: Flag | c.FlagSpecs[f] = KReject and f in c.renderedRule }
}
// Mutant: the renderer also shows reject rows.
// Source: generated-help spec requirements Requirement 3 (reject rows are not Visible_Rows)
assert MutantRenderShowsRejectRows {
  no { c: Command, f: Flag | c.FlagSpecs[f] = KReject and (c->f) in rendered[True, True, KValue + KBool] }
}
// Mutant: the renderer ignores forbids.
// Source: generated-help spec requirements Requirement 3 (`parse-dir --help` does not list `--names-only` or `--tokens`)
assert MutantRenderIgnoresForbids {
  no (rendered[False, False, KValue + KBool] & forbiddenFlags)
}
// Mutant: the renderer drops boolean rows.
// Source: generated-help spec requirements Requirement 3 (`parse --help` lists `--alternatives` and `--names-only`)
assert MutantRenderDropsBoolRows {
  (acceptedFlags - forbiddenFlags) in rendered[False, True, KValue]
}
// ---- witnesses ----
// Source: user decision 2026-12-13 (`lasp <unknown> --help` is a usage error); tests/features/help-version.feature "an unrecognized command with --help is a usage error"
pred witnessUnknownCommandWithHelpReportsCommand {
  some i: Inv | {
    i.help = True
    i.badCommand = True
    reportedChecks[i, implPhase] = ChkCommand
  }
}
// Source: tests/features/cli-errors.feature "parse-dir with jsonl and names-only reports the mutual-exclusion error"
pred witnessParseDirNamesOnlyJsonlReportsConflict {
  some i: Inv | {
    i.cmd = CParseDir
    i.given = FNamesOnly + FJsonl
    i.help = False
    i.badCommand = False
    i.missingPos = False
    i.bogus = False
    ChkForbid in firing[i]
    reportedChecks[i, implPhase] = ChkConflict
  }
}
// Source: docs/architecture-cli.md ForbidSpec and FlagKind.reject rule (`--names-only --bogus` must give UnrecognizedFlag)
pred witnessParseDirNamesOnlyBogusReportsUnrecognized {
  some i: Inv | {
    i.cmd = CParseDir
    i.given = FNamesOnly
    i.help = False
    i.badCommand = False
    i.missingPos = False
    i.bogus = True
    ChkForbid in firing[i]
    reportedChecks[i, implPhase] = ChkUnrecognized
  }
}
// Source: generated-help spec requirements Requirement 3 (`parse-dir --help` hides `-g/--grammar`, `--names-only` and `--tokens`, while `parse --help` lists `-g/--grammar`, `--names-only` and `--tokens`)
pred witnessParseDirHidesGrammarAndNamesOnly {
  (CParseDir->FGrammar) not in renderedRule
  (CParseDir->FNamesOnly) not in renderedRule
  (CParseDir->FTokens) not in renderedRule
  (CParse->(FGrammar + FNamesOnly + FTokens)) in renderedRule
}
// Source: generated-help spec requirements Requirement 3 (the three former help gaps: `parse --alternatives`, `-n/--node` on `parse-dir` and `query`, are listed)
pred witnessEveryAcceptedFlagRendered {
  (CParse->FAlternatives + CParseDir->FNode + CQuery->FNode) in renderedRule
}
// ---- no flag is accepted without an effect ----
// No flag is accepted without an effect in any command context: where a flag changes nothing, a
// reject row, a forbid, a conflict or a context check refuses it with a usage error.
// Source: user decision 2026-12-11 (ignored flags become descriptive usage errors, option b, general); docs/backlog.md "Per-command help omits accepted flags (from table-driven-flags, D8-B)"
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
    i.badCommand = False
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
    i.badCommand = False
    i.missingPos = False
    i.bogus = False
    ChkForbid in firing[i]
    reportedChecks[i, implPhase] = ChkReject
  }
}
// Source: AGENT_USAGE.md "Token output under a grammar" (Conflicts bullet: --token-text requires --tokens)
pred witnessParseTokenTextWithoutTokensReportsRequire {
  some i: Inv | {
    i.cmd = CParse
    i.given = FTokenText
    i.help = False
    i.badCommand = False
    i.missingPos = False
    i.bogus = False
    reportedChecks[i, implPhase] = ChkRequire
  }
}
check NoFlagAcceptedWithoutEffect for 1 Inv
check MutantParseDirGrammarFileAcceptedAgain for 1 Inv
check MutantNamesOnlyWithoutGrammarAllowed for 1 Inv
check MutantAlternativesWithLineOutputAllowed for 1 Inv
check MutantContextCheckedDuringScan for 3 Inv
run witnessParseNamesOnlyWithoutGrammarReportsContext for 1 Inv
run witnessParseDirGrammarFileReportsRejectBeforeForbid for 1 Inv
run witnessParseTokenTextWithoutTokensReportsRequire for 1 Inv
check DocumentedErrorPrecedence for 3 Inv
check ErrorPhasesAreDisjoint for 3 Inv
check MutantForbidsBeforeConflicts for 3 Inv
check MutantRejectCheckedAfterConflicts for 3 Inv
check MutantHelpAfterPositionals for 3 Inv
check MutantHelpBeforeCommandCheck for 3 Inv
run witnessUnknownCommandWithHelpReportsCommand for 1 Inv
check MutantConflictsAndForbidsMerged for 3 Inv
check MutantRequireMergedWithContext for 3 Inv
check MutantRequireBeforeConflict for 3 Inv
check MutantForbidsCheckedDuringScan for 3 Inv
check MutantRejectAndForbidMerged for 3 Inv
check ErrorsBelongToOneCheckKind for 1 Inv
check ForbidsAndConflictsAreReachable for 1 Inv
check MutantForbidSlotNotAccepted for 1 Inv
check RejectedFlagsAreParseOnlyAnnotations for 1 Inv
check HelpNamesEveryAcceptedFlag for 1 Inv
check HelpNamesNoRejectedOrForbiddenFlag for 1 Inv
check MutantRenderShowsRejectRows for 1 Inv
check MutantRenderIgnoresForbids for 1 Inv
check MutantRenderDropsBoolRows for 1 Inv
run witnessParseDirNamesOnlyJsonlReportsConflict for 1 Inv
run witnessParseDirNamesOnlyBogusReportsUnrecognized for 1 Inv
run witnessParseDirHidesGrammarAndNamesOnly for 1 Inv
run witnessEveryAcceptedFlagRendered for 1 Inv