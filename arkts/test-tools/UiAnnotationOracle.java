import deal.ast.ClassDeclaration;
import deal.ast.ProgramNode;
import deal.checker.ModuleResolver;
import deal.checker.NameResolver;
import deal.checker.Symbol;
import deal.codegen.jvm.JvmJson;
import deal.diagnostics.CompilerDiagnostic;
import deal.diagnostics.DiagnosticRange;
import deal.lexer.Lexer;
import deal.parser.Parser;
import deal.types.Type;
import deal.ui.UiDiagnostic;
import deal.ui.UiModel;
import deal.ui.UiParser;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Test-only projection of public current JVM UI and core phase results. */
public final class UiAnnotationOracle {
    private static List<Object> type(UiModel.TypeRef t) {
        return List.of(t.name(), t.optional(), t.undefined(), t.dimensions(),
                t.readonlyLayers(), t.nullableElements(), t.undefinedElements());
    }

    private static Object views(Path file, String source) {
        try {
            var module = UiParser.parseViews(file, source);
            return List.of("views", module.views().stream().map(view -> List.of(view.name(),
                    view.parameters().stream().map(p -> List.of(p.name(), type(p.type()))).toList())).toList());
        } catch (UiDiagnostic failure) {
            return List.of("error", failure.code(), failure.getMessage(), List.of(failure.file().toString(),
                    failure.line(), failure.column(), failure.endLine(), failure.endColumn()), failure.actual());
        }
    }

    private static List<Object> range(DiagnosticRange r) {
        return List.of(r.file(), r.startLine(), r.startColumn(), r.endLine(), r.endColumn(),
                r.startScalarOffset(), r.endScalarOffset());
    }

    private static Object diagnostic(CompilerDiagnostic d) {
        return List.of(d.code(), d.severity(), d.message(), range(d.range()), d.facts().reason(),
                d.notes().stream().map(n -> List.of(n.message(), range(n.range()))).toList());
    }

    // Input is a real class-field source fixture. For the shape lane the fixture
    // supplies explicit builtin/unknown leaves; the adapter performs no erasure.
    private static Object core(Path file, String source, boolean checkShape) {
        var lexed = new Lexer(source, file.toString()).tokenize();
        var parsed = new Parser(lexed.tokens(), file.toString()).parse();
        var diagnostics = new ArrayList<>(lexed.diagnostics());
        diagnostics.addAll(parsed.diagnostics());
        if (checkShape && diagnostics.stream().noneMatch(d -> d.severity().equals("error"))) {
            var node = ((ClassDeclaration) parsed.program().statements().getFirst()).fields().getFirst().type();
            var resolver = new NameResolver(file.toString(), new ModuleResolver() {
                @Override public Map<String, Type> resolveModule(String path, String from, Set<String> inProgress)
                        throws ModuleNotFoundException { throw new ModuleNotFoundException(path); }
                @Override public Symbol.ClassSymbol resolveClassSymbol(String name, String path, String from) { return null; }
            });
            resolver.resolve(new ProgramNode(node.span(), List.of()));
            resolver.resolveTypeNode(node);
            diagnostics.addAll(resolver.diagnostics());
        }
        return diagnostics.stream().map(UiAnnotationOracle::diagnostic).toList();
    }

    public static void main(String[] args) throws Exception {
        for (int i = 1; i < args.length; i++) {
            Path file = Path.of(args[i]);
            String source = Files.readString(file);
            Object facts = switch (args[0]) {
                case "views" -> views(file, source);
                case "syntax" -> core(file, source, false);
                case "shape" -> core(file, source, true);
                default -> throw new IllegalArgumentException(args[0]);
            };
            System.out.println(json(facts));
        }
    }

    private static String json(Object data) {
        if (data instanceof List<?> list) {
            return "[" + String.join(",", list.stream().map(UiAnnotationOracle::json).toList()) + "]";
        }
        if (data instanceof String text) return '"' + JvmJson.escapeString(text) + '"';
        if (data instanceof Number || data instanceof Boolean) return data.toString();
        throw new AssertionError("Unexpected projection: " + data);
    }
}
