package deal.arkts.test;

import deal.codegen.Backend;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import java.nio.file.Path;
import java.util.*;

/** Read-only projection of public frozen IR, compiled outside the reference classes. */
public final class DependencyFactoryIrOracle {
    private static Map<String,String> externalDeclarations(Path entry) {
        var root = entry.getParent().getParent();
        var result = new LinkedHashMap<String,String>();
        if (java.nio.file.Files.exists(root.resolve("host/host.d.deal")))
            result.put("host", root.resolve("host/host.d.deal").toString());
        if (java.nio.file.Files.exists(root.resolve("host/nested.d.deal")))
            result.put("nested", root.resolve("host/nested.d.deal").toString());
        else if (java.nio.file.Files.exists(root.resolve("host/alias.d.deal")))
            result.put("nested", root.resolve("host/physical.d.deal").toString());
        return result;
    }
    public static void main(String[] args) throws Exception {
        Path entry = Path.of(args[0]);
        var invocation = CompilerProfileProvider.resolve(ReleaseConfiguration.CURRENT_RELEASE_STATE,
            ReleaseConfiguration.releaseCapabilityRegistry());
        var compiler = new CompilationOrchestrator(entry, Path.of(args[1]), false, false, false, false,
            Backend.JS, externalDeclarations(entry), List.of(entry.getParent()), null, invocation);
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
        if (args.length > 2) {
            var registries = new LinkedHashMap<ModuleId,ClassFactoryRegistry>();
            var tables = new LinkedHashMap<ModuleId,StructuredBodyTable>();
            var sources = new LinkedHashMap<ModuleId,deal.codegen.js.JsSourceFile>();
            var owner = project.modules().keySet().stream().filter(m -> m.path().equals("provider")).findFirst().orElseThrow();
            var other = project.entryModule();
            for (var unit : project.modules().values()) {
                registries.put(unit.moduleId(), unit.classFactories());
                tables.put(unit.moduleId(), unit.bodyTable());
                var source = compiler.checkedProject().input().modules().stream()
                    .filter(m -> m.moduleId().equals(unit.moduleId())).findFirst().orElseThrow();
                sources.put(unit.moduleId(), new deal.codegen.js.JsSourceFile(source.sourceId(), source.sourceId()));
            }
            var ref = registries.get(owner).factories().keySet().iterator().next();
            if (args[2].equals("missing")) registries.put(owner, new ClassFactoryRegistry(Map.of()));
            else registries.put(other, new ClassFactoryRegistry(Map.of(ref, new OpId(other, 99999))));
            var namespaces = NamespaceRegistrations.assemble(new ArrayList<>(project.modules().values()));
            var input = new deal.codegen.js.JsEmissionInput(project, tables, registries, project.classSeeds(),
                namespaces.registrations(), new deal.codegen.js.RuntimeDeclarationSurface(Map.of()), sources, true);
            try {
                deal.codegen.js.JsSemanticEmitter.emitProductionProject(input);
                throw new AssertionError("defective factory ownership emitted");
            } catch (deal.codegen.SharedEmissionFailure failure) { System.out.println(failure.getMessage()); }
            return;
        }
        for (var unit : project.modules().values()) {
            for (var factory : unit.classFactories().factories().entrySet()) {
                System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
                    CanonicalJson.e("module", CanonicalJson.str(unit.moduleId().path())),
                    CanonicalJson.e("factory", CanonicalJson.intValue(Math.toIntExact(factory.getKey().id()))),
                    CanonicalJson.e("opId", ContractSnapshotCanonicalizer.semanticIdJson(factory.getValue())))));
            }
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
