package deal.ui;

import deal.amend.*;
import deal.checker.TypeChecker;
import deal.identity.CanonicalModuleIdentity;
import deal.types.Type;
import java.nio.file.*;
import java.util.*;

/** Observe actual checked annotation results, without resolving or rewriting types in the adapter. */
public final class UiCheckedAnnotationOracle {
    private static String type(Type t) {
        return switch (t) {
            case Type.Func f -> "fn(" + String.join(",", f.paramTypes().stream().map(UiCheckedAnnotationOracle::type).toList())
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

    public static void main(String[] args) throws Exception {
        String module = args[0];
        String annotation = Files.readString(Path.of(args[1]));
        var imports = new LinkedHashMap<String,String>();
        int count = Integer.parseInt(args[2]);
        for (int i = 0; i < count; i++) imports.put(args[3 + 2*i], args[4 + 2*i]);
        var sources = new TreeMap<String,String>();
        for (int i = 3 + 2*count; i < args.length; i += 2) {
            sources.put(args[i], Files.readString(Path.of(args[i+1])));
        }
        var base = SourceAnalysis.check(sources, UiCheckedSource.CLOSED);
        if (base.diagnostics().stream().anyMatch(d -> d.severity().equals("error"))) {
            base.diagnostics().forEach(d -> System.out.println("D|" + d.code() + "|" + d.facts().reason()));
            return;
        }
        if (!imports.isEmpty()) {
            var result = UiCheckedSource.annotation(base, Path.of(module), imports, annotation);
            if (result.type() == Type.Error.INSTANCE) {
                System.out.println("REJECT|" + result.missingExport());
            } else {
                System.out.println("TYPE|" + type(result.type()));
            }
            return;
        }
        var fragment = SourceAnalysis.checkFragment(new FragmentInput("annotation", annotation,
            FragmentKind.TYPE, Optional.empty()), new FragmentContext(base, module, Map.of(), Map.of()));
        if (fragment.snapshot().diagnostics().stream().anyMatch(d -> d.severity().equals("error"))) {
            fragment.snapshot().diagnostics().forEach(d -> System.out.println("D|" + d.code() + "|" + d.facts().reason()));
            return;
        }
        var node = fragment.snapshot().node(fragment.root().orElseThrow());
        Type result = Objects.requireNonNull(fragment.snapshot().modules().get(module).checks().selections().annotations().get(node));
        System.out.println("TYPE|" + type(result));
    }
}
