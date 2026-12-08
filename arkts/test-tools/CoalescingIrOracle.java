package deal.arkts.test;

import deal.codegen.Backend;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import java.nio.file.Path;
import java.util.*;

/** Read-only projection of frozen public IR facts; never adjusts reference results. */
public final class CoalescingIrOracle {
    public static void main(String[] args) throws Exception {
        Path entry = Path.of(args[0]);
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
        var project = compiler.producedProject();
        var facts = new SemanticIrValidator.ComparisonFacts(project.interfaceIndex().interfaceIndexDigest(),
            project.semanticProfile(), invocation.capabilityRegistryHash());
        if (SemanticIrValidator.validate(project, facts).isPresent()) throw new AssertionError("IR admission");
        for (var unit : project.modules().values()) {
            var owners = new HashSet<OpId>();
            for (var op : unit.ops()) {
                if (op.payload() instanceof KindPayload.UnaryPayload p && p.selector() == UnarySelector.NON_NULLISH)
                    owners.add(op.origin().parentOpId());
            }
            for (var op : unit.ops()) {
                boolean nullish = op.payload() instanceof KindPayload.UnaryPayload p
                    && (p.selector() == UnarySelector.IS_NULLISH || p.selector() == UnarySelector.NON_NULLISH);
                if (!nullish && !owners.contains(op.opId())) continue;
                var origin = op.origin();
                var span = origin.span();
                var block = unit.bodyTable().opBlocks().get(op.opId());
                var operands = op.operands().stream().map(ContractSnapshotCanonicalizer::semanticIdJson).toList();
                System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
                    CanonicalJson.e("opId", ContractSnapshotCanonicalizer.semanticIdJson(op.opId())),
                    CanonicalJson.e("result", ContractSnapshotCanonicalizer.semanticIdJson((ValueId)op.result())),
                    CanonicalJson.e("operands", new CanonicalJson.Arr(operands)),
                    CanonicalJson.e("contract", ContractSnapshotCanonicalizer.toJson(op.contract())),
                    CanonicalJson.e("parent", origin.parentOpId() == null ? CanonicalJson.nullValue()
                        : ContractSnapshotCanonicalizer.semanticIdJson(origin.parentOpId())),
                    CanonicalJson.e("block", ContractSnapshotCanonicalizer.semanticIdJson(block)),
                    CanonicalJson.e("blockIndex", CanonicalJson.intValue(unit.bodyTable().blockOps().get(block).indexOf(op.opId()))),
                    CanonicalJson.e("sourceId", CanonicalJson.str(origin.sourceId())),
                    CanonicalJson.e("span", CanonicalJson.arr(CanonicalJson.intValue(span.startLine()),
                        CanonicalJson.intValue(span.startColumn()), CanonicalJson.intValue(span.endLine()),
                        CanonicalJson.intValue(span.endColumn()), CanonicalJson.intValue(span.startScalarOffset()),
                        CanonicalJson.intValue(span.endScalarOffset()))))));
            }
        }
    }
}
