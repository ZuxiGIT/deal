import deal.amend.CompilerProtocolJson;
import deal.amend.SourcePrinter;
import deal.ast.*;
import deal.diagnostics.DiagnosticStructuredOutput;
import deal.lexer.Lexer;
import deal.parser.Parser;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;

/** Test-only adapter; compiled alongside the actual embedding FragmentSyntax.java. */
public final class FragmentSyntaxOracle {
    private static List<Object> span(Span s) {
        return List.of(s.file(), s.startLine(), s.startColumn(), s.endLine(), s.endColumn(),
                s.startScalarOffset(), s.endScalarOffset());
    }

    private static void collectTargets(ExpressionNode expression, String source, boolean valid, List<Object> targets) {
        switch (expression) {
            case AssertionExpr a -> {
                targets.add(target("as", a, a.target(), source, valid));
                collectTargets(a.value(), source, valid, targets);
            }
            case InstanceofExpr i -> {
                targets.add(target("instanceof", i, i.target(), source, valid));
                collectTargets(i.value(), source, valid, targets);
            }
            case BinaryExpr b -> {
                collectTargets(b.left(), source, valid, targets);
                collectTargets(b.right(), source, valid, targets);
            }
            case CallExpr c -> collectTargets(c.callee(), source, valid, targets);
            case MemberAccessExpr m -> collectTargets(m.object(), source, valid, targets);
            case IndexExpr i -> collectTargets(i.array(), source, valid, targets);
            case TemplateLiteralExpr t -> t.parts().forEach(p -> collectTargets(p, source, valid, targets));
            default -> { }
        }
    }

    private static List<Object> target(String operator, ExpressionNode expression, TypeNode type,
                                       String source, boolean valid) {
        return List.of(operator, span(expression.span()), span(type.span()), FragmentSyntax.type(type),
                valid ? FragmentSyntax.expression(expression, source) : "");
    }

    private static void grouped(String source, ProgramNode program, List<deal.diagnostics.CompilerDiagnostic> diagnostics) {
        boolean valid = diagnostics.isEmpty();
        var bindings = new ArrayList<Object>();
        for (var statement : program.statements()) {
            if (!(statement instanceof VariableDeclaration v) || v.initializer() == null) {
                throw new IllegalArgumentException("Expected fixture binding with an initializer: " + statement);
            }
            var targets = new ArrayList<Object>();
            collectTargets(v.initializer(), source, valid, targets);
            bindings.add(List.of(v.name(), valid ? FragmentSyntax.expression(v.initializer(), source) : "",
                    span(v.initializer().span()), targets));
        }
        var ranges = diagnostics.stream().map(d -> List.of(d.code(), d.message(), d.range())).toList();
        System.out.print(CompilerProtocolJson.encode(List.of(bindings, ranges)));
    }

    public static void main(String[] args) throws Exception {
        String source = Files.readString(Path.of(args[1]));
        var lexed = new Lexer(source, FragmentSyntax.MODULE).tokenize();
        var parsed = new Parser(lexed.tokens(), FragmentSyntax.MODULE).parse();
        var diagnostics = new ArrayList<>(lexed.diagnostics());
        diagnostics.addAll(parsed.diagnostics());
        if (args[0].equals("diagnostics")) {
            System.out.print(DiagnosticStructuredOutput.toJson(diagnostics));
            return;
        }
        if (args[0].equals("grouped")) {
            grouped(source, parsed.program(), diagnostics);
            return;
        }
        var program = FragmentSyntax.parse(source);
        var types = new ArrayList<String>();
        var initializers = new ArrayList<String>();
        for (var statement : program.statements()) {
            switch (FragmentSyntax.unwrap(statement)) {
                case VariableDeclaration v -> {
                    v.typeAnnotation().ifPresent(t -> types.add(FragmentSyntax.type(t)));
                    if (v.initializer() != null) initializers.add(FragmentSyntax.expression(v.initializer(), source));
                }
                case ClassDeclaration c -> c.fields().forEach(f -> types.add(FragmentSyntax.type(f.type())));
                case FunctionDeclaration f -> {
                    f.params().forEach(p -> types.add(FragmentSyntax.type(p.type())));
                    types.add(FragmentSyntax.type(f.returnType()));
                }
                default -> throw new IllegalArgumentException("Unexpected statement in fixture: " + statement);
            }
        }
        var envelopes = parsed.expressionEnvelopes().entrySet().stream()
                .map(e -> List.of(span(e.getKey().span()), span(e.getValue())))
                .sorted((a,b) -> Integer.compare((Integer)a.getLast().get(5), (Integer)b.getLast().get(5)))
                .toList();
        // For pure binding annotations, also exercise the direct unchecked printer.
        String printedTypes = args[0].equals("types") ? SourcePrinter.print(program).source() : "";
        System.out.print(CompilerProtocolJson.encode(List.of(types, initializers, envelopes, printedTypes)));
    }
}
