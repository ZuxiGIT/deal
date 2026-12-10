import deal.diagnostics.CompilerDiagnostic;
import deal.diagnostics.DiagnosticFacts;
import deal.diagnostics.DiagnosticNote;
import deal.diagnostics.DiagnosticOccurrence;
import deal.diagnostics.DiagnosticRange;
import deal.diagnostics.RangeOrigin;
import deal.ui.UiDiagnostic;
import deal.ui.UiDiagnosticJson;
import deal.ui.UiParser;
import deal.ui.UiRepairDiagnostics;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;

/** Test adapter: actual JVM parser and diagnostic encoder, no report reconstruction. */
public final class UiDiagnosticV3Oracle {
    public static void main(String[] args) throws Exception {
        switch (args[0]) {
            case "parse" -> parse(Path.of(args[1]), Path.of(args[2]));
            case "registry" -> registry();
            case "batch" -> batch(Path.of(args[1]));
            default -> throw new IllegalArgumentException(args[0]);
        }
    }

    private static void parse(Path root, Path file) throws Exception {
        try {
            UiParser.parseViews(file, Files.readString(file));
        } catch (UiDiagnostic diagnostic) {
            System.out.print(diagnostic.toJson(root));
            return;
        }
        throw new AssertionError("Expected a JVM parser rejection for " + file);
    }

    private static void registry() {
        var codes = new TreeSet<>(UiRepairDiagnostics.registry().codes().keySet());
        codes.removeIf(code -> !code.startsWith("UI") && !code.startsWith("CP"));
        codes.addAll(List.of("UI1017", "UI2009", "UI3003", "CP2027", "E1037", "E9999"));
        var diagnostics = codes.stream().map(code -> new UiDiagnostic(code, "classification", null, 1, 1))
                .flatMap(diagnostic -> diagnostic.diagnostics().stream()).toList();
        System.out.print(UiDiagnosticJson.encode(null, diagnostics, Map.of()));
    }

    // Deliberately noncanonical order and repeats. Supply occurrences/notes
    // directly to exercise transport, not to simulate a checker result.
    private static void batch(Path root) {
        Path file = root.resolve("app.deal"), provider = root.resolve("provider.deal");
        var late = new DiagnosticRange(file.toString(), 1, 4, 1, 5, 3, 4, 1, RangeOrigin.SOURCE);
        var early = new DiagnosticRange(file.toString(), 1, 1, 1, 2, 0, 1, 1, RangeOrigin.SOURCE);
        var target = new DiagnosticRange(provider.toString(), 1, 1, 1, 2, 0, 1, 1, RangeOrigin.SOURCE);
        var first = new CompilerDiagnostic("E1037", "error", "first", late,
                List.of(new DiagnosticNote("provider", target)), null, List.of(),
                new DiagnosticFacts("test.producer", "parse.expression", "expression", "token", List.of("guidance")))
                .withOccurrence(new DiagnosticOccurrence("original-revision", "root", null));
        var warning = new CompilerDiagnostic("E1037", "warning", "warning", early, List.of(), null);
        var last = new CompilerDiagnostic("E1037", "error", "last", early,
                List.of(new DiagnosticNote("related", late)), null)
                .withOccurrence(new DiagnosticOccurrence("original-revision", "dependent", "root"));
        var diagnostics = new ArrayList<>(List.of(first, warning, warning, last));
        var failure = UiDiagnostic.compilerBatch(diagnostics, file, "abcd")
                .withSources(Map.of(provider.toString(), "x"));
        diagnostics.clear();
        System.out.print(failure.toJson(root));
    }
}
