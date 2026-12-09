package deal.ui;

import deal.amend.SourceAnalysis;
import deal.ast.*;
import deal.checker.Symbol;
import deal.checker.TypeChecker;
import deal.identity.CanonicalModuleIdentity;
import deal.types.Type;
import java.nio.file.*;
import java.util.*;

/** Test-only projection from the actual JVM source-check producer used by UI. */
public final class UiCheckedSourceOracle {
    private static String type(Type t) {
        return switch (t) {
            case Type.Func f -> "fn(" + String.join(",", f.paramTypes().stream().map(UiCheckedSourceOracle::type).toList())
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
        var sources = new TreeMap<String,String>();
        for (int i = 0; i < args.length; i += 2)
            sources.put(args[i], DealUiDealSource.parserSource(Files.readString(Path.of(args[i + 1]))));
        var snapshot = SourceAnalysis.check(sources, UiCheckedSource.CLOSED);
        if (snapshot.diagnostics().stream().anyMatch(d -> d.severity().equals("error"))) {
            for (var d : snapshot.diagnostics()) {
                var r = d.range();
                System.out.printf("D|%s|%s|%s|%d:%d|%d:%d%n",d.code(),d.message(),r.file(),r.startLine(),r.startColumn(),r.startScalarOffset(),r.endScalarOffset());
            }
            return;
        }
        for (var key : sources.keySet()) {
            var unit = snapshot.modules().get(key);
            for (var stmt : unit.ast().statements()) {
                boolean exported = stmt instanceof ExportDeclaration;
                var decl = stmt instanceof ExportDeclaration e ? e.declaration() : stmt;
                var selected = unit.checks().selections().declarations().get(decl);
                if (exported && selected instanceof Symbol.FunctionSymbol f) {
                    System.out.printf("H|%s|%s|%s%n",key,f.name(),type(f.funcType()));
                }
                if (selected instanceof Symbol.ClassSymbol c) {
                    System.out.printf("C|%s|%s%n",type(new Type.Class(c.name(),c.identity(),c.modulePath())),exported);
                    for (var field : c.fields()) {
                        var t = Objects.requireNonNull(unit.checks().selections().annotations().get(field.type()));
                        var r = field.span().range();
                        System.out.printf("F|%s|%s|%s|%s|%s|%d:%d%n",field.name(),field.optional(),field.readonly(),type(t),r.file(),r.startScalarOffset(),r.endScalarOffset());
                    }
                }
            }
        }
    }
}
