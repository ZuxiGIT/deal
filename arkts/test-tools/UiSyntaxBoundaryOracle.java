import deal.codegen.jvm.JvmJson;
import deal.ui.UiDiagnostic;
import deal.ui.UiModel;
import deal.ui.UiParser;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;

/** Public current JVM UI syntax and real embedding region facts, without admission. */
public final class UiSyntaxBoundaryOracle {
    private static List<Object> type(UiModel.TypeRef t) {
        return List.of(t.name(), t.optional(), t.undefined(), t.dimensions(),
                t.readonlyLayers(), t.nullableElements(), t.undefinedElements());
    }
    private static Object span(UiModel.Span s) {
        return s == null ? List.of() : List.of(s.line(), s.column(), s.endLine(), s.endColumn());
    }
    private static Object expr(UiModel.Expr e) {
        return switch (e) {
            case UiModel.Literal l -> List.of("literal", l.type(), l.value() == null ? "null" : l.value(), span(l.span()));
            case UiModel.PathExpr p -> List.of("path", p.parts(), span(p.span()));
            case UiModel.Unary u -> List.of("unary", u.operator(), expr(u.operand()), span(u.span()));
            case UiModel.Binary b -> List.of("binary", b.operator(), expr(b.left()), expr(b.right()), span(b.span()));
            case UiModel.Has h -> List.of("has", expr(h.path()), span(h.span()));
            case UiModel.Action a -> List.of("action", a.name(), fields(a.fields()), span(a.span()));
        };
    }
    private static Object fields(Map<String, UiModel.Expr> fields) {
        return fields.entrySet().stream().map(e -> List.of(e.getKey(), expr(e.getValue()))).toList();
    }
    private static Object nodes(List<UiModel.Node> nodes, UiModel.ViewModule module) {
        return nodes.stream().map(n -> {
            var envelope = module.geometry().get(n.span());
            return switch (n) {
                case UiModel.Call c -> List.of("call", c.name(), fields(c.arguments()), span(c.span()),
                        span(envelope.arguments()), span(envelope.body()), nodes(c.children(), module));
                case UiModel.When w -> List.of("when", expr(w.condition()), span(w.span()),
                        nodes(w.thenNodes(), module), nodes(w.elseNodes(), module));
                case UiModel.ForEach f -> List.of("each", expr(f.source()), List.of(f.item().name(), type(f.item().type())),
                        expr(f.key()), span(f.span()), span(envelope.body()), nodes(f.children(), module));
            };
        }).toList();
    }
    private static Object facts(Path file, String source) {
        try {
            var parsed = UiParser.parseViews(file, source);
            return List.of("ok", parsed.imports().stream().map(i -> List.of(i.alias(), i.specifier(), span(i.span()))).toList(),
                parsed.views().stream().map(v -> List.of(v.name(), v.exported(), v.root(),
                    v.parameters().stream().map(p -> List.of(p.name(), type(p.type()))).toList(),
                    span(v.span()), span(parsed.geometry().get(v.span()).body()))).toList(),
                FragmentRegions.describe("", "", "", source),
                parsed.views().stream().map(v -> nodes(v.nodes(), parsed)).toList());
        } catch (UiDiagnostic failure) {
            return List.of("error", failure.code(), failure.getMessage(), failure.file().toString(),
                failure.line(), failure.column(), failure.endLine(), failure.endColumn(), failure.expected(), failure.actual());
        }
    }
    public static void main(String[] args) throws Exception {
        for (String arg : args) {
            var file = Path.of(arg);
            System.out.println(json(facts(file, Files.readString(file))));
        }
    }
    private static String json(Object data) {
        if (data instanceof List<?> list) return "[" + String.join(",", list.stream().map(UiSyntaxBoundaryOracle::json).toList()) + "]";
        if (data instanceof Map<?, ?> map) return "{" + String.join(",", map.entrySet().stream().map(e -> json(e.getKey()) + ":" + json(e.getValue())).toList()) + "}";
        if (data instanceof String text) return '"' + JvmJson.escapeString(text) + '"';
        if (data instanceof Number || data instanceof Boolean) return data.toString();
        throw new AssertionError("Unexpected projection: " + data);
    }
}
