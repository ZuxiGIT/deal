package deal.arkts.test;

import deal.codegen.Backend;
import deal.codegen.js.*;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import java.nio.file.*;
import java.util.*;

/** Test-only public phase observer and defective-input adapter; never replaces reference results. */
public final class ArtifactHostImportOracle {
    static CanonicalJson.Value id(SemanticId value) {
        return value == null ? CanonicalJson.nullValue() : ContractSnapshotCanonicalizer.semanticIdJson(value);
    }
    static CanonicalJson.Value ids(Collection<? extends SemanticId> values) {
        return CanonicalJson.arr(values.stream().map(ArtifactHostImportOracle::id).toList());
    }
    public static void main(String[] args) throws Exception {
        var entry = Path.of(args[0]);
        var externals = new LinkedHashMap<String,String>();
        for (String name : List.of("host", "nested")) {
            var file = entry.getParent().getParent().resolve("host/" + name + ".d.deal");
            if (Files.exists(file)) externals.put(name, file.toString());
        }
        var invocation = CompilerProfileProvider.resolve(ReleaseConfiguration.CURRENT_RELEASE_STATE,
            ReleaseConfiguration.releaseCapabilityRegistry());
        var compiler = new CompilationOrchestrator(entry, Path.of(args[1]), false, false, false, false,
            Backend.JS, externals, List.of(entry.getParent()), null, invocation);
        var output = System.out;
        boolean compiled;
        try { System.setOut(System.err); compiled = compiler.compile(); }
        finally { System.setOut(output); }
        if (!compiled) throw new AssertionError(compiler.diagnostics());
        var project = compiler.producedProject();
        if (args.length > 2) {
            var modules = new LinkedHashMap<>(project.modules());
            var unit = modules.get(project.entryModule());
            var ops = unit.ops().stream().filter(op -> !(op.kind() == SemanticOpKind.MODULE_IMPORT
                && op.payload() instanceof KindPayload.ModuleImportPayload p
                && p.kind() == ModuleImportKind.HOST)).toList();
            var present = new HashSet<OpId>();
            ops.forEach(op -> present.add(op.opId()));
            var blockOps = new LinkedHashMap<BlockId,List<OpId>>();
            var opBlocks = new LinkedHashMap<OpId,BlockId>();
            unit.bodyTable().blockOps().forEach((block, members) -> blockOps.put(block,
                members.stream().filter(present::contains).toList()));
            unit.bodyTable().opBlocks().forEach((op, block) -> { if (present.contains(op)) opBlocks.put(op, block); });
            var table = new StructuredBodyTable(blockOps, opBlocks);
            modules.put(unit.moduleId(), new LoweredModuleUnit(unit.formatVersion(), unit.semanticProfile(), unit.moduleId(),
                unit.interfaceHash(), unit.loweringContextHash(), unit.requiredCapabilities(), unit.constructCoverage(),
                unit.classLayouts(), unit.functions(), unit.moduleInit(), unit.exportPlan(), unit.functionBindings(), ops,
                table, unit.classFactories(), unit.classBindingFacts()));
            var defective = new ExecutableLoweredProject(project.semanticProfile(), project.interfaceIndex(), modules,
                project.entryModule(), project.classSeeds());
            var registries = new LinkedHashMap<ModuleId,ClassFactoryRegistry>();
            var tables = new LinkedHashMap<ModuleId,StructuredBodyTable>();
            var sources = new LinkedHashMap<ModuleId,JsSourceFile>();
            for (var member : defective.modules().values()) {
                registries.put(member.moduleId(), member.classFactories());
                tables.put(member.moduleId(), member.bodyTable());
                sources.put(member.moduleId(), new JsSourceFile(member.moduleId().path(), member.moduleId().path()));
            }
            // Construct a structural declaration surface from the original public HOST CLASS_NEW facts.
            var declarations = new LinkedHashMap<ModuleId,RuntimeDeclarationSurface.RuntimeDeclarationModule>();
            for (var member : project.modules().values()) for (var op : member.ops()) {
                if (!(op.payload() instanceof KindPayload.ClassNewPayload p)
                    || !p.classId().modulePath().startsWith("$external/")) continue;
                var provider = new ModuleId(p.classId().modulePath().substring("$external/".length()));
                var fields = p.layout().fields().stream().map(f -> new RuntimeDeclarationSurface.RuntimeDeclaredField(
                    f.name(), f.descriptor(), f.required())).toList();
                declarations.put(provider, new RuntimeDeclarationSurface.RuntimeDeclarationModule(
                    RuntimeDeclarationSurface.DeclarationKind.HOST,
                    Map.of(p.classId().name(), new RuntimeDescriptor.Class(p.classId())),
                    Map.of(p.classId().name(), new RuntimeDeclarationSurface.RuntimeDeclaredClass(p.classId(), fields))));
            }
            var namespaces = NamespaceRegistrations.assemble(new ArrayList<>(project.modules().values()));
            var input = new JsEmissionInput(defective, tables, registries, defective.classSeeds(), namespaces.registrations(),
                new RuntimeDeclarationSurface(declarations), sources, true);
            try {
                JsSemanticEmitter.emitProductionProject(input);
                throw new AssertionError("missing artifact HOST import emitted");
            } catch (deal.codegen.SharedEmissionFailure failure) { System.out.println(failure.getMessage()); }
            return;
        }
        var facts = new SemanticIrValidator.ComparisonFacts(project.interfaceIndex().interfaceIndexDigest(),
            project.semanticProfile(), invocation.capabilityRegistryHash());
        if (SemanticIrValidator.validate(project, facts).isPresent()) throw new AssertionError("IR admission");
        for (var unit : project.modules().values()) {
            var ops = new ArrayList<CanonicalJson.Value>();
            for (var op : unit.ops()) {
                var origin = op.origin(); var span = origin.span();
                ops.add(CanonicalJson.obj(
                    CanonicalJson.e("opId", id(op.opId())),
                    CanonicalJson.e("result", op.result() == null ? CanonicalJson.nullValue() : id((SemanticId) op.result())),
                    CanonicalJson.e("operands", ids(op.operands())),
                    CanonicalJson.e("contract", CanonicalJson.str(CanonicalJson.serializeText(ContractSnapshotCanonicalizer.toJson(op.contract())))),
                    CanonicalJson.e("parent", id(origin.parentOpId())), CanonicalJson.e("anchor", id(origin.anchorId())),
                    CanonicalJson.e("originKind", CanonicalJson.str(origin.kind().name())),
                    CanonicalJson.e("block", id(unit.bodyTable().opBlocks().get(op.opId()))),
                    CanonicalJson.e("sourceId", CanonicalJson.str(origin.sourceId())),
                    CanonicalJson.e("span", CanonicalJson.arr(CanonicalJson.intValue(span.startLine()),
                        CanonicalJson.intValue(span.startColumn()), CanonicalJson.intValue(span.endLine()),
                        CanonicalJson.intValue(span.endColumn()), CanonicalJson.intValue(span.startScalarOffset()),
                        CanonicalJson.intValue(span.endScalarOffset())))));
            }
            var functions = new ArrayList<CanonicalJson.Value>();
            for (var fn : unit.functions().values()) functions.add(CanonicalJson.obj(
                CanonicalJson.e("id", id(fn.functionId())), CanonicalJson.e("body", id(fn.body())),
                CanonicalJson.e("descriptor", CanonicalJson.str(fn.descriptor().canonicalSpecText())),
                CanonicalJson.e("name", fn.sourceName() == null ? CanonicalJson.nullValue() : CanonicalJson.str(fn.sourceName())),
                CanonicalJson.e("captures", CanonicalJson.arr(fn.captures().stream()
                    .map(ContractSnapshotCanonicalizer::bindingGenerationJson).toList()))));
            var bindings = new ArrayList<CanonicalJson.Value>();
            for (var b : unit.functionBindings().entrySet()) bindings.add(CanonicalJson.arr(id(b.getKey()), ContractSnapshotCanonicalizer.bindingJson(b.getValue())));
            var blocks = new ArrayList<CanonicalJson.Value>();
            unit.bodyTable().blockOps().forEach((b, members) -> blocks.add(CanonicalJson.arr(id(b), ids(members))));
            var opBlocks = new ArrayList<CanonicalJson.Value>();
            unit.bodyTable().opBlocks().forEach((op, b) -> opBlocks.add(CanonicalJson.arr(id(op), id(b))));
            var factories = new ArrayList<CanonicalJson.Value>();
            unit.classFactories().factories().forEach((f, op) -> factories.add(CanonicalJson.arr(id(f), id(op))));
            System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
                CanonicalJson.e("module", CanonicalJson.str(unit.moduleId().path())),
                CanonicalJson.e("ops", CanonicalJson.arr(ops)), CanonicalJson.e("functions", CanonicalJson.arr(functions)),
                CanonicalJson.e("bindings", CanonicalJson.arr(bindings)), CanonicalJson.e("blocks", CanonicalJson.arr(blocks)),
                CanonicalJson.e("opBlocks", CanonicalJson.arr(opBlocks)), CanonicalJson.e("factories", CanonicalJson.arr(factories)))));
        }
    }
}
