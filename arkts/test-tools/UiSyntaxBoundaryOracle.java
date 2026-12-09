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
    private static Object facts(Path file, String source) {
        try {
            var parsed = UiParser.parseViews(file, source);
            return List.of("ok", parsed.imports().stream().map(i -> List.of(i.alias(), i.specifier(), span(i.span()))).toList(),
                parsed.views().stream().map(v -> List.of(v.name(), v.exported(), v.root(),
                    v.parameters().stream().map(p -> List.of(p.name(), type(p.type()))).toList(),
                    span(v.span()), span(parsed.geometry().get(v.span()).body()))).toList(),
                FragmentRegions.describe("", "", "", source));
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
