package deal.arkts.test;

import deal.codegen.Backend;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import java.nio.file.Path;
import java.util.*;

/** Read-only public IR projection; adapter classes are compiled outside the frozen oracle. */
public final class CallReadBoundaryIrOracle {
    public static void main(String[] args) throws Exception {
        Path entry = Path.of(args[0]);
        var invocation = CompilerProfileProvider.resolve(ReleaseConfiguration.CURRENT_RELEASE_STATE,
            ReleaseConfiguration.releaseCapabilityRegistry());
        Map<String, String> externals = args.length == 3
            ? Map.of("host", entry.getParent().resolve("host.d.deal").toString()) : Map.of();
        var compiler = new CompilationOrchestrator(entry, Path.of(args[1]), false, false, false, false,
            Backend.JS, externals, List.of(entry.getParent()), null, invocation);
        var output = System.out;
        boolean compiled;
        try {
            System.setOut(System.err);
            compiled = compiler.compile();
        } finally { System.setOut(output); }
        if (!compiled) throw new AssertionError(compiler.diagnostics());
        var project = compiler.producedProject();
        var facts = new SemanticIrValidator.ComparisonFacts(project.interfaceIndex().interfaceIndexDigest(),
            project.semanticProfile(), invocation.capabilityRegistryHash());
        if (SemanticIrValidator.validate(project, facts).isPresent()) throw new AssertionError("IR admission");
        for (var unit : project.modules().values()) {
            for (var op : unit.ops()) {
                var origin = op.origin();
                var span = origin.span();
                var block = unit.bodyTable().opBlocks().get(op.opId());
                var operands = op.operands().stream().map(ContractSnapshotCanonicalizer::semanticIdJson).toList();
                System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
                    CanonicalJson.e("module", CanonicalJson.str(unit.moduleId().path())),
                    CanonicalJson.e("opId", ContractSnapshotCanonicalizer.semanticIdJson(op.opId())),
                    CanonicalJson.e("result", op.result() == null ? CanonicalJson.nullValue()
                        : ContractSnapshotCanonicalizer.semanticIdJson((SemanticId) op.result())),
                    CanonicalJson.e("operands", new CanonicalJson.Arr(operands)),
                    CanonicalJson.e("contract", CanonicalJson.str(CanonicalJson.serializeText(
                        ContractSnapshotCanonicalizer.toJson(op.contract())))),
                    CanonicalJson.e("parent", origin.parentOpId() == null ? CanonicalJson.nullValue()
                        : ContractSnapshotCanonicalizer.semanticIdJson(origin.parentOpId())),
                    CanonicalJson.e("block", block == null ? CanonicalJson.nullValue()
                        : ContractSnapshotCanonicalizer.semanticIdJson(block)),
                    CanonicalJson.e("blockIndex", block == null ? CanonicalJson.nullValue()
                        : CanonicalJson.intValue(unit.bodyTable().blockOps().get(block).indexOf(op.opId()))),
                    CanonicalJson.e("sourceId", CanonicalJson.str(origin.sourceId())),
                    CanonicalJson.e("span", CanonicalJson.arr(CanonicalJson.intValue(span.startLine()),
                        CanonicalJson.intValue(span.startColumn()), CanonicalJson.intValue(span.endLine()),
                        CanonicalJson.intValue(span.endColumn()), CanonicalJson.intValue(span.startScalarOffset()),
                        CanonicalJson.intValue(span.endScalarOffset()))))));
            }
        }
    }
}
