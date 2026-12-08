package deal.arkts.test;

import deal.ast.*;
import deal.checker.*;
import deal.codegen.Backend;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import deal.types.Type;
import java.nio.file.Path;
import java.util.*;

/** Read-only public checked facts and raw IR; never writes the frozen compiler. */
public final class AssertionContextOracle {
    private static CanonicalJson.Value id(SemanticId value) {
        return value == null ? CanonicalJson.nullValue() : ContractSnapshotCanonicalizer.semanticIdJson(value);
    }
    private static String coordinate(Object node) {
        try {
            var span = (Span) node.getClass().getMethod("span").invoke(node);
            return node.getClass().getSimpleName() + "@" + span.file() + ":" + span.startScalarOffset() + ":" + span.endScalarOffset();
        } catch (ReflectiveOperationException e) { throw new IllegalStateException(e); }
    }
    private static String type(Type value) {
        if (value instanceof Type.Class c) return "class@" + c.providerModule() + ":" + c.name();
        if (value instanceof Type.Array a) return (a.readonly() ? "readonly-" : "") + "array(" + type(a.element()) + ")";
        if (value instanceof Type.Nullable n) return "nullable(" + type(n.inner()) + "," + n.admitsNull() + "," + n.admitsUndefined() + ")";
        if (value instanceof Type.Func f) return "func(" + String.join(",", f.paramTypes().stream().map(AssertionContextOracle::type).toList()) + ")->" + type(f.returnType()) + ":" + f.isAsync();
        return TypeChecker.typeName(value);
    }
    private static CanonicalJson.Value contract(SemanticOp op) {
        // Native JsonParsePayload canonicalization is a known separate gap. Read every
        // raw contract field instead; do not replace payloads or normalize either IR.
        if (!(op.payload() instanceof KindPayload.JsonParsePayload p)) return CanonicalJson.str(ContractSnapshotCanonicalizer.serializeText(op.contract()));
        var c = op.contract();
        return CanonicalJson.obj(
            CanonicalJson.e("version", CanonicalJson.intValue(c.version())),
            CanonicalJson.e("opKind", CanonicalJson.str(c.opKind().name())),
            CanonicalJson.e("resultType", ContractSnapshotCanonicalizer.resultTypeJson(c.resultType())),
            CanonicalJson.e("operandTypes", new CanonicalJson.Arr(c.operandTypes().stream().map(ContractSnapshotCanonicalizer::descriptorText).map(v -> (CanonicalJson.Value) v).toList())),
            CanonicalJson.e("selector", c.selector() == null ? CanonicalJson.nullValue() : CanonicalJson.str(ContractSnapshotCanonicalizer.selectorName(c.selector()))),
            CanonicalJson.e("payload", CanonicalJson.obj(CanonicalJson.e("jsonString", id(p.jsonString())), CanonicalJson.e("target", CanonicalJson.str(p.target().canonicalSpecText())))),
            CanonicalJson.e("failurePolicy", CanonicalJson.str(c.failurePolicy().name())),
            CanonicalJson.e("referencedSemanticIds", new CanonicalJson.Arr(c.referencedSemanticIds().stream().map(AssertionContextOracle::id).toList())));
    }
    public static void main(String[] args) throws Exception {
        Path entry = Path.of(args[0]);
        var invocation = CompilerProfileProvider.resolve(ReleaseConfiguration.CURRENT_RELEASE_STATE, ReleaseConfiguration.releaseCapabilityRegistry());
        var compiler = new CompilationOrchestrator(entry, Path.of(args[1]), false, false, false, false, Backend.JS,
            Map.of(), List.of(entry.getParent()), null, invocation);
        var output = System.out;
        boolean compiled;
        try { System.setOut(System.err); compiled = compiler.compile(); }
        finally { System.setOut(output); }
        if (!compiled) throw new AssertionError(compiler.diagnostics());
        var modules = compiler.checkedProject().input().modules();
        var declarations = new IdentityHashMap<Symbol,Object>();
        for (var module : modules) if (module.checks() != null) module.checks().selections().declarations().forEach((node, symbol) -> declarations.put(symbol, node));
        var lines = new ArrayList<String>();
        for (var module : modules) {
            var checked = module.checks();
            if (checked == null) continue;
            String prefix = module.moduleId().path() + "|";
            checked.typeMap().forEach((node, value) -> lines.add(prefix + "typeMap|" + coordinate(node) + "|" + type(value)));
            checked.exactClassDeclarations().forEach((node, value) -> lines.add(prefix + "exactClassDeclarations|" + coordinate(node) + "|" + coordinate(Objects.requireNonNull(declarations.get(value)))));
            checked.constructedClassDecls().forEach((node, value) -> lines.add(prefix + "constructedClassDecls|" + coordinate(node) + "|" + coordinate(value)));
            var s = checked.selections();
            s.intrinsics().forEach((node, value) -> lines.add(prefix + "intrinsics|" + coordinate(node) + "|" + value.id()));
            s.types().forEach((node, value) -> lines.add(prefix + "typeTargets|" + coordinate(node) + "|" + coordinate(Objects.requireNonNull(declarations.get(value)))));
            s.annotations().forEach((node, value) -> lines.add(prefix + "resolvedAnnotations|" + coordinate(node) + "|" + type(value)));
        }
        Collections.sort(lines);
        System.out.println(CanonicalJson.serializeText(new CanonicalJson.Arr(lines.stream().map(CanonicalJson::str).map(v -> (CanonicalJson.Value) v).toList())));
        for (var unit : compiler.producedProject().modules().values()) for (var op : unit.ops()) {
            var origin = op.origin(); var span = origin.span(); var block = unit.bodyTable().opBlocks().get(op.opId());
            System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
                CanonicalJson.e("module", CanonicalJson.str(unit.moduleId().path())),
                CanonicalJson.e("opId", id(op.opId())), CanonicalJson.e("result", id((SemanticId) op.result())),
                CanonicalJson.e("operands", new CanonicalJson.Arr(op.operands().stream().map(AssertionContextOracle::id).toList())),
                CanonicalJson.e("contract", contract(op)), CanonicalJson.e("parent", id(origin.parentOpId())),
                CanonicalJson.e("anchor", id(origin.anchorId())), CanonicalJson.e("originKind", CanonicalJson.str(origin.kind().name())),
                CanonicalJson.e("block", id(block)), CanonicalJson.e("blockIndex", block == null ? CanonicalJson.nullValue() : CanonicalJson.intValue(unit.bodyTable().blockOps().get(block).indexOf(op.opId()))),
                CanonicalJson.e("sourceId", CanonicalJson.str(origin.sourceId())),
                CanonicalJson.e("span", CanonicalJson.arr(CanonicalJson.intValue(span.startLine()), CanonicalJson.intValue(span.startColumn()), CanonicalJson.intValue(span.endLine()), CanonicalJson.intValue(span.endColumn()), CanonicalJson.intValue(span.startScalarOffset()), CanonicalJson.intValue(span.endScalarOffset()))))));
        }
    }
}
