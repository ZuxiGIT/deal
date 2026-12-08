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
