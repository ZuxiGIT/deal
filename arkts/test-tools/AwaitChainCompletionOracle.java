package deal.arkts.test;

import deal.codegen.Backend;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import java.nio.file.Path;
import java.util.*;

/** Test-only, read-only observer of the frozen canonical chain index and IR. */
public final class AwaitChainCompletionOracle {
    private static CanonicalJson.Value id(SemanticId value) {
        return value == null ? CanonicalJson.nullValue() : ContractSnapshotCanonicalizer.semanticIdJson(value);
    }
    private static LoweredModuleUnit withOps(LoweredModuleUnit u, List<SemanticOp> ops) {
        return new LoweredModuleUnit(u.formatVersion(), u.semanticProfile(), u.moduleId(), u.interfaceHash(),
            u.loweringContextHash(), u.requiredCapabilities(), u.constructCoverage(), u.classLayouts(),
            u.functions(), u.moduleInit(), u.exportPlan(), u.functionBindings(), ops, u.bodyTable(),
            u.classFactories(), u.classBindingFacts());
    }
    private static SemanticOp with(SemanticOp op, SemanticValue result, KindPayload payload) {
        var c = op.contract();
        var contract = new OperationContractSnapshot(c.version(), c.opKind(), c.resultType(), c.operandTypes(),
            c.selector(), payload, c.failurePolicy(), c.referencedSemanticIds(), c.canonicalDigest());
        return new SemanticOp(op.opId(), op.kind(), op.origin(), result, op.resultType(), op.operands(),
            op.operandTypes(), payload, op.failurePolicy(), contract);
    }
    private static void closure(String mode, LoweredModuleUnit unit, SemanticOp child, Set<OpId> owned) {
        var ops = ChainOperandCompletion.operandProducersOf(child, unit, owned);
        System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
            CanonicalJson.e("mode", CanonicalJson.str(mode)),
            CanonicalJson.e("module", CanonicalJson.str(unit.moduleId().path())),
            CanonicalJson.e("child", id(child.opId())),
            CanonicalJson.e("closure", new CanonicalJson.Arr(ops.stream().map(op -> id(op.opId())).toList())))));
    }
    public static void main(String[] args) throws Exception {
        Path entry = Path.of(args[0]);
        var invocation = CompilerProfileProvider.resolve(ReleaseConfiguration.CURRENT_RELEASE_STATE,
            ReleaseConfiguration.releaseCapabilityRegistry());
        var compiler = new CompilationOrchestrator(entry, Path.of(args[1]), false, false, false, false,
            Backend.JS, java.nio.file.Files.exists(entry.getParent().resolve("host.d.deal"))
                ? Map.of("host", entry.getParent().resolve("host.d.deal").toString()) : Map.of(),
            List.of(entry.getParent()), null, invocation);
        var output = System.out;
        boolean compiled;
        try { System.setOut(System.err); compiled = compiler.compile(); }
        finally { System.setOut(output); }
        if (!compiled) throw new AssertionError(compiler.diagnostics());
        var project = compiler.producedProject();
        var facts = new SemanticIrValidator.ComparisonFacts(project.interfaceIndex().interfaceIndexDigest(),
            project.semanticProfile(), invocation.capabilityRegistryHash());
        if (SemanticIrValidator.validate(project, facts).isPresent()) throw new AssertionError("IR admission");
        if (args.length > 2) {
            var modules = new LinkedHashMap<>(project.modules());
            for (var unit : project.modules().values()) {
                var ops = unit.ops().stream().filter(op -> !(args[2].equals("missing-start")
                    && op.kind() == SemanticOpKind.ASYNC_START) && !(args[2].equals("missing-completion-boundary")
                    && op.kind() == SemanticOpKind.BOUNDARY
                    && ((KindPayload.BoundaryPayload) op.payload()).kind() == BoundaryKind.ASYNC_COMPLETION)).toList();
                modules.put(unit.moduleId(), withOps(unit, ops));
            }
            var changed = new ExecutableLoweredProject(project.semanticProfile(), project.interfaceIndex(), modules,
                project.entryModule(), project.classSeeds());
            var registries = new LinkedHashMap<ModuleId,ClassFactoryRegistry>();
            var tables = new LinkedHashMap<ModuleId,StructuredBodyTable>();
            var sources = new LinkedHashMap<ModuleId,deal.codegen.js.JsSourceFile>();
            for (var unit : changed.modules().values()) {
                registries.put(unit.moduleId(), unit.classFactories());
                tables.put(unit.moduleId(), unit.bodyTable());
                var source = compiler.checkedProject().input().modules().stream()
                    .filter(m -> m.moduleId().equals(unit.moduleId())).findFirst().orElseThrow();
                sources.put(unit.moduleId(), new deal.codegen.js.JsSourceFile(source.sourceId(), source.sourceId()));
            }
            var namespaces = NamespaceRegistrations.assemble(new ArrayList<>(changed.modules().values()));
            var input = new deal.codegen.js.JsEmissionInput(changed, tables, registries, changed.classSeeds(),
                namespaces.registrations(), new deal.codegen.js.RuntimeDeclarationSurface(Map.of()), sources, true);
            try {
                deal.codegen.js.JsSemanticEmitter.emitProductionProject(input);
                throw new AssertionError("defective await ownership emitted");
            } catch (IllegalStateException failure) { System.out.println(failure.getMessage()); }
            return;
        }
        for (var unit : project.modules().values()) {
            var owned = ChainOperandCompletion.structuralOwners(unit);
            for (var op : unit.ops()) {
                var origin = op.origin(); var span = origin.span();
                var block = unit.bodyTable().opBlocks().get(op.opId());
                System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
                    CanonicalJson.e("module", CanonicalJson.str(unit.moduleId().path())),
                    CanonicalJson.e("opId", id(op.opId())), CanonicalJson.e("result", id((SemanticId) op.result())),
                    CanonicalJson.e("operands", new CanonicalJson.Arr(op.operands().stream().map(AwaitChainCompletionOracle::id).toList())),
                    CanonicalJson.e("contract", CanonicalJson.str(CanonicalJson.serializeText(ContractSnapshotCanonicalizer.toJson(op.contract())))),
                    CanonicalJson.e("parent", id(origin.parentOpId())), CanonicalJson.e("anchor", id(origin.anchorId())),
                    CanonicalJson.e("originKind", CanonicalJson.str(origin.kind().name())),
                    CanonicalJson.e("block", id(block)), CanonicalJson.e("blockIndex", block == null ? CanonicalJson.nullValue()
                        : CanonicalJson.intValue(unit.bodyTable().blockOps().get(block).indexOf(op.opId()))),
                    CanonicalJson.e("sourceId", CanonicalJson.str(origin.sourceId())),
                    CanonicalJson.e("span", CanonicalJson.arr(CanonicalJson.intValue(span.startLine()), CanonicalJson.intValue(span.startColumn()),
                        CanonicalJson.intValue(span.endLine()), CanonicalJson.intValue(span.endColumn()),
                        CanonicalJson.intValue(span.startScalarOffset()), CanonicalJson.intValue(span.endScalarOffset()))))));
                if (!(op.payload() instanceof KindPayload.AwaitPayload await)) continue;
                closure("actual", unit, op, owned);
                var allOwned = new HashSet<>(owned);
                unit.ops().stream().filter(p -> p.kind() == SemanticOpKind.ASYNC_START).forEach(p -> allOwned.add(p.opId()));
                closure("owned-start", unit, op, allOwned);
                var noStart = withOps(unit, unit.ops().stream().filter(p -> p.kind() != SemanticOpKind.ASYNC_START).toList());
                closure("missing-start", noStart, op, owned);
                var alias = new AsyncTokenId.Alias(900000001, new AsyncTokenId.Alias(900000002,
                    await.token(), AsyncLinkKind.ADAPTER_INNER), AsyncLinkKind.ADAPTER_INNER);
                closure("alias-await", unit, with(op, op.result(), new KindPayload.AwaitPayload(alias,
                    await.completionDescriptor(), await.completionBoundaryOpId())), owned);
                closure("missing-token", unit, with(op, op.result(), new KindPayload.AwaitPayload(
                    new AsyncTokenId.Canonical(900000003, AsyncTokenOwner.DEAL_BODY_TASK),
                    await.completionDescriptor(), await.completionBoundaryOpId())), owned);
                var canonicalToken = await.token().canonical();
                closure("different-owner-same-token-id", unit, with(op, op.result(), new KindPayload.AwaitPayload(
                    new AsyncTokenId.Canonical(canonicalToken.tokenId(), canonicalToken.owner() == AsyncTokenOwner.DEAL_BODY_TASK
                        ? AsyncTokenOwner.HOST_OPERATION : AsyncTokenOwner.DEAL_BODY_TASK),
                    await.completionDescriptor(), await.completionBoundaryOpId())), owned);
                var aliases = unit.ops().stream().map(p -> p.kind() == SemanticOpKind.ASYNC_START
                    && p.result() instanceof AsyncTokenId.Canonical token ? with(p,
                    new AsyncTokenId.Alias(900000004, token, AsyncLinkKind.ADAPTER_INNER), p.payload()) : p).toList();
                closure("alias-result-only", withOps(unit, aliases), op, owned);
                for (var other : project.modules().values()) if (other != unit) closure("cross-unit", other, op,
                    ChainOperandCompletion.structuralOwners(other));
            }
        }
    }
}
