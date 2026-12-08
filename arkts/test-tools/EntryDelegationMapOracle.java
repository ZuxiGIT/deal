package deal.arkts.test;

import deal.codegen.Backend;
import deal.codegen.SharedEmissionFailure;
import deal.codegen.js.*;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import java.nio.file.Path;
import java.util.*;

/** Test-only defective-input adapter; invokes the unmodified frozen public emitter. */
public final class EntryDelegationMapOracle {
    public static void main(String[] args) throws Exception {
        var entry = Path.of(args[0]);
        var invocation = CompilerProfileProvider.resolve(ReleaseConfiguration.CURRENT_RELEASE_STATE,
            ReleaseConfiguration.releaseCapabilityRegistry());
        var compiler = new CompilationOrchestrator(entry, Path.of(args[1]), false, false, false, false,
            Backend.JS, Map.of(), List.of(entry.getParent()), null, invocation);
        var output = System.out;
        boolean compiled;
        try {
            System.setOut(System.err);
            compiled = compiler.compile();
        } finally { System.setOut(output); }
        if (!compiled) throw new AssertionError(compiler.diagnostics());
        var original = compiler.producedProject();
        var modules = new LinkedHashMap<>(original.modules());
        var unit = modules.get(original.entryModule());
        var entryOp = unit.ops().stream().filter(op -> op.kind() == SemanticOpKind.ENTRY_INVOKE).findFirst().orElseThrow();
        var ops = new ArrayList<SemanticOp>();
        for (var op : unit.ops()) {
            if (args[2].equals("missing") && op.kind() == SemanticOpKind.CALL
                    && entryOp.opId().equals(op.origin().parentOpId())) continue;
            if (args[2].equals("reference") && op.opId().equals(entryOp.opId())) continue;
            if (args[2].equals("owner") && op.opId().equals(entryOp.opId())) {
                var payload = new KindPayload.EntryInvokePayload(new ModuleId("provider"),
                    ((KindPayload.EntryInvokePayload) op.payload()).mainFunction());
                var contract = new OperationContractSnapshot(op.contract().version(), op.kind(), op.resultType(),
                    op.operandTypes(), op.contract().selector(), payload, op.failurePolicy(),
                    op.contract().referencedSemanticIds(), op.contract().canonicalDigest());
                op = new SemanticOp(op.opId(), op.kind(), op.origin(), op.result(), op.resultType(),
                    op.operands(), op.operandTypes(), payload, op.failurePolicy(), contract);
            }
            ops.add(op);
        }
        var table = unit.bodyTable();
        if (args[2].equals("missing")) {
            var present = new HashSet<OpId>();
            for (var op : ops) present.add(op.opId());
            var blockOps = new LinkedHashMap<BlockId,List<OpId>>();
            var opBlocks = new LinkedHashMap<OpId,BlockId>();
            table.blockOps().forEach((block, members) -> blockOps.put(block,
                members.stream().filter(present::contains).toList()));
            table.opBlocks().forEach((op, block) -> { if (present.contains(op)) opBlocks.put(op, block); });
            table = new StructuredBodyTable(blockOps, opBlocks);
        }
        modules.put(unit.moduleId(), new LoweredModuleUnit(unit.formatVersion(), unit.semanticProfile(), unit.moduleId(),
            unit.interfaceHash(), unit.loweringContextHash(), unit.requiredCapabilities(), unit.constructCoverage(),
            unit.classLayouts(), unit.functions(), unit.moduleInit(), unit.exportPlan(), unit.functionBindings(), ops,
            table, unit.classFactories(), unit.classBindingFacts()));
        var project = new ExecutableLoweredProject(original.semanticProfile(), original.interfaceIndex(), modules,
            original.entryModule(), original.classSeeds());
        var registries = new LinkedHashMap<ModuleId,ClassFactoryRegistry>();
        var tables = new LinkedHashMap<ModuleId,StructuredBodyTable>();
        var sources = new LinkedHashMap<ModuleId,JsSourceFile>();
        for (var member : project.modules().values()) {
            registries.put(member.moduleId(), member.classFactories());
            tables.put(member.moduleId(), member.bodyTable());
            var source = compiler.checkedProject().input().modules().stream()
                .filter(m -> m.moduleId().equals(member.moduleId())).findFirst().orElseThrow();
            sources.put(member.moduleId(), new JsSourceFile(source.sourceId(), source.sourceId()));
        }
        var namespaces = NamespaceRegistrations.assemble(new ArrayList<>(project.modules().values()));
        var input = new JsEmissionInput(project, tables, registries, project.classSeeds(), namespaces.registrations(),
            new RuntimeDeclarationSurface(Map.of()), sources, true);
        try {
            JsSemanticEmitter.emitProductionProject(input);
            throw new AssertionError("defective entry delegation emitted");
        } catch (IllegalStateException failure) {
            System.out.println(failure.getMessage());
        }
    }
}
