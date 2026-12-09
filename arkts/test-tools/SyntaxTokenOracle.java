import deal.amend.CompilerProtocolJson;
import deal.diagnostics.DiagnosticStructuredOutput;
import deal.lexer.Lexer;

import java.util.List;

/** Test-only projection of the current JVM lexical result, without parsing values. */
public final class SyntaxTokenOracle {
    public static void main(String[] args) {
        var result = new Lexer(args[1], args[0]).tokenize();
        System.out.println(CompilerProtocolJson.encode(result.tokens().stream().map(token -> List.of(
            token.type().name(), token.lexeme(), token.line(), token.column(),
            token.startScalarOffset(), token.endScalarOffset())).toList()));
        System.out.print(DiagnosticStructuredOutput.toJson(result.diagnostics()));
    }
}
