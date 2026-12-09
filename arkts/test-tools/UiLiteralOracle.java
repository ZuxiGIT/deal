import deal.codegen.jvm.JvmJson;
import deal.ui.UiDiagnostic;
import deal.ui.UiModel;
import deal.ui.UiParser;
import deal.ui.UiSourceGenerator;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** Host-test projection of the public, current JVM UI literal and diagnostic surfaces. */
public final class UiLiteralOracle {
    private static List<Object> range(Path file, int line, int column, int endLine, int endColumn) {
        return List.of(file.toString(), line, column, endLine, endColumn);
    }

    private static List<Object> span(UiModel.Span span) {
        return range(span.file(), span.line(), span.column(), span.endLine(), span.endColumn());
    }

    private static List<Object> imports(List<UiModel.Import> imports) {
        return imports.stream().<Object>map(i -> List.of(i.alias(), i.specifier(), span(i.span()))).toList();
    }

    private static List<Object> literal(UiModel.Expr expr) {
        var literal = (UiModel.Literal) expr;
        return List.of(literal.type(), literal.value(), span(literal.span()));
    }

    private static List<Object> views(UiModel.ViewModule module) {
        var result = new ArrayList<>();
        for (var view : module.views()) {
            var calls = new ArrayList<>();
            for (var node : view.nodes()) {
                var call = (UiModel.Call) node;
                calls.add(List.of(call.name(), span(call.span()), literal(call.arguments().get("value"))));
            }
            result.add(List.of(view.name(), view.root(), view.exported(), span(view.span()), calls));
        }
        return List.of(imports(module.imports()), result);
    }

    private static List<Object> pack(UiModel.PackModule pack) {
        var field = pack.classes().get("Props").fields().getFirst();
        var capability = (UiModel.Capability) pack.components().get("Text").contracts().getFirst();
        return List.of(imports(pack.imports()), pack.version(), literal(field.defaultValue()),
                literal(pack.tokens().get("Label").value()), capability.name());
    }

    public static void main(String[] args) throws Exception {
        Path file = Path.of(args[1]);
        String source = Files.readString(file);
        try {
            switch (args[0]) {
                case "views" -> System.out.print(json(views(UiParser.parseViews(file, source))));
                case "pack" -> System.out.print(json(pack(UiParser.parsePack(file, source))));
                case "generate" -> {
                    Path app = Path.of(args[2]), pack = Path.of(args[3]);
                    var result = UiSourceGenerator.generate(file, source, app, Files.readString(app),
                            Map.of(args[4], UiParser.parsePack(pack, Files.readString(pack))), Path.of(args[5]));
                    System.out.print(result.source());
                }
                default -> throw new IllegalArgumentException(args[0]);
            }
        } catch (UiDiagnostic error) {
            if (!error.sources().get(error.file().toString()).equals(Files.readString(error.file()))) {
                throw new AssertionError("UI diagnostic lost original source bytes");
            }
            System.out.print(json(List.of(error.code(), error.getMessage(),
                    range(error.file(), error.line(), error.column(), error.endLine(), error.endColumn()),
                    error.expected(), error.actual(), error.repairArtifact(), error.notes())));
        }
    }

    private static String json(Object data) {
        if (data instanceof List<?> list) {
            return "[" + String.join(",", list.stream().map(UiLiteralOracle::json).toList()) + "]";
        }
        if (data instanceof String text) return '"' + JvmJson.escapeString(text) + '"';
        if (data instanceof Number || data instanceof Boolean) return data.toString();
        throw new AssertionError("Unexpected projection: " + data);
    }
}
