package deal.arkts.test;

import deal.amend.*;
import deal.ast.FunctionDeclaration;
import deal.checker.ModuleResolver;
import deal.types.Type;
import java.util.*;

/** Test-only projection of frozen public SourceSnapshot and EffectAnalysis results. */
public final class EffectAnalysisOracle {
    private static final ModuleResolver CLOSED = new ModuleResolver() {
        public Map<String, Type> resolveModule(String path, String importer, Set<String> progress)
                throws ModuleNotFoundException {
            throw new ModuleNotFoundException(path);
        }
        public deal.checker.Symbol.ClassSymbol resolveClassSymbol(String name, String path, String importer)
                throws ModuleNotFoundException {
            throw new ModuleNotFoundException(path);
        }
    };

    private static String coordinate(SourceSnapshot source, NodeRef<?> node) {
        var span = Objects.requireNonNull(source.nodes().get(node));
        return source.node(node).getClass().getSimpleName() + "@" + node.module() + ":"
                + span.startScalarOffset() + ":" + span.endScalarOffset();
    }

    private static String binding(SourceSnapshot source, BindingRef ref) {
        return coordinate(source, source.binding(ref).declaration());
    }

    private static String path(SourceSnapshot source, AccessPath path) {
        String root = switch (path.root()) {
            case HeapRoot.Binding b -> binding(source, b.binding());
            case HeapRoot.Allocation a -> "allocation:" + coordinate(source, a.site()) + "@"
                    + String.join(",", a.context().stream().map(c -> coordinate(source, c)).toList());
        };
        return root + String.join("", path.steps().stream().map(step -> switch (step) {
            case PathStep.Field f -> "/" + binding(source, f.declaration());
            case PathStep.Key k -> "/key:" + k.value();
            case PathStep.Element ignored -> "/element";
        }).toList());
    }

    public static void main(String[] args) {
        var source = SourceAnalysis.check(Map.of("main.deal", args[1]), CLOSED);
        if (!source.diagnostics().isEmpty()) throw new IllegalStateException(source.diagnostics().toString());
        var root = source.references().stream().filter(r -> r.kind() == ReferenceKind.DECLARATION)
                .filter(r -> source.node(r.occurrence()) instanceof FunctionDeclaration fn && fn.name().equals(args[0]))
                .map(r -> r.target().orElseThrow()).findFirst().orElseThrow();
        var summary = EffectAnalysis.summarize(source, Set.of(root)).get(root);
        var lines = new ArrayList<String>();
        summary.reads().forEach(p -> lines.add("reads|" + path(source, p)));
        summary.writes().forEach(p -> lines.add("writes|" + path(source, p)));
        summary.escapes().forEach(p -> lines.add("escapes|" + path(source, p)));
        summary.returns().forEach(p -> lines.add("returns|" + path(source, p)));
        summary.aliases().forEach(a -> lines.add("aliases|" + coordinate(source, a.at()) + "|" + path(source, a.slot())
                + "|" + String.join(",", a.targets().stream().map(p -> path(source, p)).sorted().toList())));
        summary.unknowns().forEach(u -> lines.add("unknowns|" + coordinate(source, u.at()) + "|" + u.kind()));
        summary.calls().forEach(c -> lines.add("calls|" + c.dispatch() + "|" + c.complete() + "|"
                + c.intrinsicId().orElse("") + "|"
                + String.join(",", c.candidates().stream().map(b -> binding(source, b)).sorted().toList())));
        Collections.sort(lines);
        System.out.print(String.join("\n", lines));
    }
}
