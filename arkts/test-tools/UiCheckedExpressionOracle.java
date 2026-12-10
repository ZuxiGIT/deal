package deal.ui;

import deal.amend.*;
import deal.ast.*;
import deal.checker.TypeChecker;
import deal.identity.CanonicalModuleIdentity;
import deal.types.Type;
import java.nio.file.*;
import java.util.*;

/** Observe the actual supplied-source fragment's checked operand and selected field. */
public final class UiCheckedExpressionOracle {
    private static String type(Type t) {
        return switch (t) {
            case Type.Func f -> "fn(" + String.join(",", f.paramTypes().stream().map(UiCheckedExpressionOracle::type).toList())
                + ")->" + type(f.returnType()) + ":" + f.isAsync();
            case Type.Nullable n -> "nullish(" + type(n.inner()) + "," + n.admitsNull() + "," + n.admitsUndefined() + ")";
            case Type.Array a -> "array(" + type(a.element()) + "," + a.readonly() + ")";
            case Type.Class c -> "class(" + c.name() + "," + c.providerModule() + "," + c.identity().className() + ","
                + switch (c.identity().moduleIdentity()) {
                    case CanonicalModuleIdentity.ProjectModule p -> p.projectIdentity().configuredRootText()
                        + "," + p.projectIdentity().normalizedRootPath() + "," + p.projectIdentity().relativeModuleComponents();
                    case CanonicalModuleIdentity.BuiltinModule ignored -> "builtin";
                    case CanonicalModuleIdentity.ExternalModule e -> "external:" + e.rawImportSpecifier();
                } + ")";
            default -> TypeChecker.typeName(t);
        };
    }

    private static boolean failed(SourceSnapshot checked) {
        if (checked.diagnostics().stream().noneMatch(d -> d.severity().equals("error"))) return false;
        checked.diagnostics().forEach(d -> System.out.println("D|" + d.code() + "|" + d.facts().reason()));
        return true;
    }

    public static void main(String[] args) throws Exception {
        String module = args[0];
        String expression = Files.readString(Path.of(args[1]));
        int count = Integer.parseInt(args[2]);
        var sources = new TreeMap<String,String>();
        for (int i = 3 + 2*count; i < args.length; i += 2) {
            sources.put(args[i], Files.readString(Path.of(args[i+1])));
        }
        var base = SourceAnalysis.check(sources, UiCheckedSource.CLOSED);
        if (failed(base)) return;
        var variables = new TreeMap<String,Type>();
        for (int i = 0; i < count; i++) {
            var annotation = SourceAnalysis.checkFragment(new FragmentInput("scope", args[4+2*i],
                FragmentKind.TYPE, Optional.empty()), new FragmentContext(base,module,Map.of(),Map.of()));
            if (failed(annotation.snapshot())) return;
            Object node = annotation.snapshot().node(annotation.root().orElseThrow());
            variables.put(args[3+2*i], Objects.requireNonNull(annotation.snapshot().modules().get(module)
                .checks().selections().annotations().get(node)));
        }
        var fragment = SourceAnalysis.checkFragment(new FragmentInput("expression", expression,
            FragmentKind.EXPRESSION, Optional.empty()), new FragmentContext(base,module,variables,Map.of()));
        if (failed(fragment.snapshot())) return;
        @SuppressWarnings("unchecked") var root = (NodeRef<ExpressionNode>) fragment.root().orElseThrow();
        Object node = fragment.snapshot().node(root);
        Object member = node instanceof MemberAccessExpr
            ? fragment.snapshot().modules().get(module).checks().selections().members().get(node) : null;
        String optional = member instanceof ClassField field ? Boolean.toString(field.optional()) : "null";
        System.out.println("TYPE|" + type(fragment.snapshot().type(root)) + "|" + optional);
    }
}
