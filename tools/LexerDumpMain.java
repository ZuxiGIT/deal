package deal.parity;

import deal.diagnostics.CompilerDiagnostic;
import deal.diagnostics.DiagnosticRange;
import deal.lexer.CompilerDirective;
import deal.lexer.LexResult;
import deal.lexer.Lexer;
import deal.lexer.Token;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * JVM-side lexer dump for the ArkTS parity harness: prints the deterministic
 * record dump of one source (the identical shape the ArkTS compiler's lexDump
 * emits — see arkts/src/compiler.ets). Dev tool only; not a gate suite.
 *
 * Usage: java -cp build:build/test-classes deal.parity.LexerDumpMain <file> <source>
 */
public final class LexerDumpMain {

    private LexerDumpMain() {
    }

    private static String escapeDump(String text) {
        StringBuilder out = new StringBuilder(text.length());
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            switch (c) {
                case '\\' -> out.append("\\\\");
                case '|' -> out.append("\\|");
                case '\n' -> out.append("\\n");
                case '\r' -> out.append("\\r");
                default -> out.append(c);
            }
        }
        return out.toString();
    }

    private static String dumpRange(DiagnosticRange range) {
        return range.startLine() + "|" + range.startColumn() + "|" + range.endLine() + "|"
            + range.endColumn() + "|" + range.startScalarOffset() + "|" + range.endScalarOffset()
            + "|" + range.scalarLength() + "|" + range.origin().name();
    }

    private static String dumpDiagnostic(CompilerDiagnostic d) {
        StringBuilder sb = new StringBuilder();
        sb.append("D|").append(d.severity()).append('|').append(d.code()).append('|')
            .append(escapeDump(d.message())).append('|').append(dumpRange(d.range())).append('\n');
        for (var note : d.notes()) {
            sb.append("N|").append(escapeDump(note.message()));
            if (note.range() == null) {
                sb.append("|-");
            } else {
                sb.append('|').append(dumpRange(note.range()));
            }
            sb.append('\n');
        }
        return sb.toString();
    }

    private static String dumpToken(Token t) {
        return "T|" + t.type().name() + "|" + escapeDump(t.lexeme()) + "|" + t.line() + "|" + t.column()
            + "|" + t.length() + "|" + t.startScalarOffset() + "|" + t.scalarLength();
    }

    private static String dumpDirective(CompilerDirective e) {
        String name = e.name() == null ? "-" : e.name().text();
        String anchor = e.declarationAnchorTokenIndex() == null
            ? "-" : String.valueOf(e.declarationAnchorTokenIndex());
        return "V|" + e.eventIndex() + "|" + name + "|" + escapeDump(e.rawArgument()) + "|"
            + escapeDump(e.trimmedArgument()) + "|" + e.precedingNonCommentTokenCount() + "|" + anchor;
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 2) {
            System.err.println("usage: LexerDumpMain <file> <source>");
            System.exit(2);
            return;
        }
        String file = args[0];
        String source = args[1];
        LexResult result = new Lexer(source, file).tokenize();
        StringBuilder sb = new StringBuilder();
        for (Token t : result.tokens()) {
            sb.append(dumpToken(t)).append('\n');
        }
        for (CompilerDiagnostic d : result.diagnostics()) {
            sb.append(dumpDiagnostic(d));
        }
        for (CompilerDirective e : result.directiveEvents()) {
            sb.append(dumpDirective(e)).append('\n');
        }
        System.out.print(sb);
    }
}
