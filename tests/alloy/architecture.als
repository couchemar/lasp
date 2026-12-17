// Module layering policy of LASP.
//
// The policy is a set of predicates over an import relation `imp: Module -> Module`
// (an edge a -> b means "a imports b"). Layers are subsets of Module, so a module can be
// in several (a regions test file is in Regions and in TestModule).
//
// Two uses:
//   1. This file is self-contained: assertions about the policy itself and Mutants
//      (tools/alloy_check.sh), over arbitrary graphs.
//   2. tools/alloy_arch_check.sh generates `live_arch.als`: it `open`s this file, declares one
//      `one sig` atom per source module, pins the layer sets and the live import edges as
//      constants (the constant-relation shape keeps the translation small), and records the
//      `bad*` edge set of every rule in one Report instance; an empty set passes the rule.
//
// Scope of the rules: each rule names the layer by directory. A layer rule applies to every
// module in the directory, test modules included. Test modules are the files the docs in docs/
// call test-only: `*_test.zig`, `*_test_helpers.zig`, `test_support.zig`, `feature.zig`.
// Not modeled: imports of non-module targets (`std`, `build_options`), test blocks versus
// production code inside one file (the extractor sees every `@import`), re-exports.
abstract sig Module {}
sig AutomatonCore, Evidence, Regions, Output, Cli, GrammarAny, QueryTypes, TestModule, MainRoot in Module {}
sig GrammarTypes, GrammarLoader in GrammarAny {}

// Each rule is stated as the set of edges that break it (`bad*`), so the live check can name the
// offending edges, and as a predicate "no such edge".
// Rule 1. Evidence imports no CLI module.
fun badEvidenceNoCli[imp: Module -> Module]: Module -> Module { imp & (Evidence -> Cli) }
pred EvidenceNoCli[imp: Module -> Module] { no badEvidenceNoCli[imp] }
// Rule 2. Regions imports no grammar module and no CLI module (two named invariants).
fun badRegionsNoGrammar[imp: Module -> Module]: Module -> Module { imp & (Regions -> GrammarAny) }
pred RegionsNoGrammar[imp: Module -> Module] { no badRegionsNoGrammar[imp] }
fun badRegionsNoCli[imp: Module -> Module]: Module -> Module { imp & (Regions -> Cli) }
pred RegionsNoCli[imp: Module -> Module] { no badRegionsNoCli[imp] }
// Rule 3. Output imports no grammar loader.
fun badOutputNoLoader[imp: Module -> Module]: Module -> Module { imp & (Output -> GrammarLoader) }
pred OutputNoLoader[imp: Module -> Module] { no badOutputNoLoader[imp] }
// Rule 4. Only the test root (main) imports a test module from non-test code.
fun badProductionNoTest[imp: Module -> Module]: Module -> Module {
  imp & ((Module - TestModule - MainRoot) -> TestModule)
}
pred ProductionNoTest[imp: Module -> Module] { no badProductionNoTest[imp] }
// Rule 5. The shared types modules import no other module of the tree.
fun badTypesDependencyFree[imp: Module -> Module]: Module -> Module {
  imp & ((GrammarTypes + QueryTypes) -> Module)
}
pred TypesDependencyFree[imp: Module -> Module] { no badTypesDependencyFree[imp] }
// Rule 6. The import graph is acyclic: an edge a -> b lies on a cycle when b reaches a.
fun badAcyclic[imp: Module -> Module]: Module -> Module { imp & ~(*imp) }
pred Acyclic[imp: Module -> Module] { no badAcyclic[imp] }
// Rule 7. The automaton core imports no other module of the tree (std-only).
fun badAutomatonDependencyFree[imp: Module -> Module]: Module -> Module {
  imp & (AutomatonCore -> Module)
}
pred AutomatonDependencyFree[imp: Module -> Module] { no badAutomatonDependencyFree[imp] }
pred Layering[imp: Module -> Module] {
  EvidenceNoCli[imp] and RegionsNoGrammar[imp] and RegionsNoCli[imp] and OutputNoLoader[imp]
  and ProductionNoTest[imp] and TypesDependencyFree[imp] and Acyclic[imp] and AutomatonDependencyFree[imp]
}

// Mutated policies: each drops exactly one rule (or widens the exception).
pred LayeringWithoutEvidenceRule[imp: Module -> Module] {
  RegionsNoGrammar[imp] and RegionsNoCli[imp] and OutputNoLoader[imp]
  and ProductionNoTest[imp] and TypesDependencyFree[imp] and Acyclic[imp] and AutomatonDependencyFree[imp]
}
pred LayeringWithoutRegionsGrammarRule[imp: Module -> Module] {
  EvidenceNoCli[imp] and RegionsNoCli[imp] and OutputNoLoader[imp]
  and ProductionNoTest[imp] and TypesDependencyFree[imp] and Acyclic[imp] and AutomatonDependencyFree[imp]
}
pred LayeringWithoutOutputRule[imp: Module -> Module] {
  EvidenceNoCli[imp] and RegionsNoGrammar[imp] and RegionsNoCli[imp]
  and ProductionNoTest[imp] and TypesDependencyFree[imp] and Acyclic[imp] and AutomatonDependencyFree[imp]
}
pred LayeringTestExceptionForEveryone[imp: Module -> Module] {
  EvidenceNoCli[imp] and RegionsNoGrammar[imp] and RegionsNoCli[imp] and OutputNoLoader[imp]
  and TypesDependencyFree[imp] and Acyclic[imp] and AutomatonDependencyFree[imp]
}
pred LayeringTypesMayImport[imp: Module -> Module] {
  EvidenceNoCli[imp] and RegionsNoGrammar[imp] and RegionsNoCli[imp] and OutputNoLoader[imp]
  and ProductionNoTest[imp] and Acyclic[imp] and AutomatonDependencyFree[imp]
}
pred LayeringWithoutAcyclicity[imp: Module -> Module] {
  EvidenceNoCli[imp] and RegionsNoGrammar[imp] and RegionsNoCli[imp] and OutputNoLoader[imp]
  and ProductionNoTest[imp] and TypesDependencyFree[imp] and AutomatonDependencyFree[imp]
}
pred LayeringWithoutAutomatonRule[imp: Module -> Module] {
  EvidenceNoCli[imp] and RegionsNoGrammar[imp] and RegionsNoCli[imp] and OutputNoLoader[imp]
  and ProductionNoTest[imp] and TypesDependencyFree[imp] and Acyclic[imp]
}

// Source: architecture.md "Module map" (the evidence directory imports no cli directory) and
// architecture-cli.md calibrate bullet (evidence never imports cli).
assert PolicyForbidsEvidenceToCli {
  all imp: Module -> Module | Layering[imp] => no imp & (Evidence -> Cli)
}
// Source: architecture-cli.md regions_cmd bullet (regions "imports no grammar file or CLI module").
assert PolicyForbidsRegionsToGrammarAndCli {
  all imp: Module -> Module | Layering[imp] => no imp & (Regions -> (GrammarAny + Cli))
}
// Source: architecture-cli.md Output section ("so output imports no loader").
assert PolicyForbidsOutputToLoader {
  all imp: Module -> Module | Layering[imp] => no imp & (Output -> GrammarLoader)
}
// Source: architecture.md "Module map" and testing.md "Where tests live" (a _test_helpers module is never
// imported by the production module it serves). Sole exception, user decision 2026-12-10: main, the single
// test root, whose test block must register every new *_test.zig (testing.md; AGENTS.md "Conventions").
assert PolicyAllowsOnlyMainToImportTests {
  all imp: Module -> Module | Layering[imp] => (all p, t: Module | (t in TestModule and p not in TestModule and p -> t in imp) => p in MainRoot)
}
// Source: architecture-engine.md "Grammar loader" (types.zig holds shared types "with no dependencies")
// and architecture.md invariant 6 (dependency-free modules such as grammar/types.zig and query/types.zig).
assert PolicyMakesTypesModulesSinks {
  all imp: Module -> Module | Layering[imp] => no (GrammarTypes + QueryTypes).^imp
}
// Source: architecture.md invariant 6 ("The module import graph is acyclic").
assert PolicyForbidsMutualImports {
  all imp: Module -> Module | Layering[imp] => no m, n: Module | m != n and m -> n in imp and n -> m in imp
}
// Source: self-contained-automaton requirements 1.1, 4.1 and design D1/D6
// (Core_Automaton is a std-only module with zero internal module imports).
assert PolicyMakesAutomatonCoreSink {
  all imp: Module -> Module | Layering[imp] => no imp & (AutomatonCore -> Module)
}

// Source: architecture.md "Module map" (evidence imports no cli). Dropping the rule lets an
// evidence -> cli edge through the policy: the kill of the evidence assertion.
assert MutantLayerViolation {
  all imp: Module -> Module | LayeringWithoutEvidenceRule[imp] => no imp & (Evidence -> Cli)
}
// Source: architecture-cli.md regions_cmd bullet (regions imports no grammar file).
assert MutantRegionsGrammarViolation {
  all imp: Module -> Module | LayeringWithoutRegionsGrammarRule[imp] => no imp & (Regions -> GrammarAny)
}
// Source: architecture-cli.md Output section (output imports no loader).
assert MutantOutputLoaderViolation {
  all imp: Module -> Module | LayeringWithoutOutputRule[imp] => no imp & (Output -> GrammarLoader)
}
// Source: architecture.md "Module map" (production never imports test helpers); the exception is main only.
assert MutantTestExceptionForEveryone {
  all imp: Module -> Module | LayeringTestExceptionForEveryone[imp] => (all p, t: Module | (t in TestModule and p not in TestModule and p -> t in imp) => p in MainRoot)
}
// Source: architecture-engine.md "Grammar loader" (types.zig has no dependencies).
assert MutantTypesImportViolation {
  all imp: Module -> Module | LayeringTypesMayImport[imp] => no (GrammarTypes + QueryTypes).imp
}
// Source: architecture.md invariant 6 (acyclic import graph).
assert MutantCycleViolation {
  all imp: Module -> Module | LayeringWithoutAcyclicity[imp] => no m: Module | m in m.^imp
}
// Source: self-contained-automaton requirements 1.1, 4.1 and design D6
// (dropping the automaton dependency-free rule lets AutomatonCore import other modules).
assert MutantAutomatonCoreImportViolation {
  all imp: Module -> Module | LayeringWithoutAutomatonRule[imp] => no imp & (AutomatonCore -> Module)
}

// Source: architecture.md "Module map" and invariant 6. The policy is satisfiable and not vacuous:
// a legal graph has an edge from every layer's importer side (cli -> evidence, cli -> regions,
// cli -> output, main -> test, test -> production).
pred witnessLegalGraphUsesEveryLayer {
  some imp: Module -> Module {
    Layering[imp]
    some imp & (Cli -> Evidence)
    some imp & (Cli -> Regions)
    some imp & (Cli -> Output)
    some imp & (MainRoot -> TestModule)
    some imp & (TestModule -> (Module - TestModule))
    some imp & (Output -> GrammarTypes)
  }
}
run witnessLegalGraphUsesEveryLayer for 8 Module

// Source: architecture-cli.md calibrate bullet and architecture.md "Module map" state the evidence
// rule as a direct import ("imports no" cli). A transitive path through another module is
// allowed by the stated rule; this witness shows the policy does not close it.
pred witnessEvidenceReachesCliThroughAnotherModule {
  some imp: Module -> Module {
    Layering[imp]
    some e: Evidence, c: Cli | e -> c in ^imp
  }
}
run witnessEvidenceReachesCliThroughAnotherModule for 8 Module

check PolicyForbidsEvidenceToCli for 6 Module
check PolicyForbidsRegionsToGrammarAndCli for 6 Module
check PolicyForbidsOutputToLoader for 6 Module
check PolicyAllowsOnlyMainToImportTests for 6 Module
check PolicyMakesTypesModulesSinks for 6 Module
check PolicyForbidsMutualImports for 6 Module
check PolicyMakesAutomatonCoreSink for 6 Module
check MutantLayerViolation for 6 Module
check MutantRegionsGrammarViolation for 6 Module
check MutantOutputLoaderViolation for 6 Module
check MutantTestExceptionForEveryone for 6 Module
check MutantTypesImportViolation for 6 Module
check MutantCycleViolation for 6 Module
check MutantAutomatonCoreImportViolation for 6 Module
