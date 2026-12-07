package deal.arkts.test;

import deal.lexer.Lexer;

public final class LexerDumpMain {
    public static void main(String[] args) {
        var result = new Lexer(args[1], args[0]).tokenize();
        var out = new StringBuilder();
        for (var token : result.tokens()) {
            out.append("T|").append(token.type().name()).append('|')
                .append(DumpOutput.escape(token.lexeme())).append('|')
                .append(token.line()).append('|').append(token.column()).append('|')
                .append(token.length()).append('|').append(token.startScalarOffset()).append('|')
                .append(token.scalarLength()).append('\n');
        }
        for (var diagnostic : result.diagnostics()) out.append(DumpOutput.diagnostic(diagnostic));
        System.out.print(out);
    }
}
