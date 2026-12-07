package deal.arkts.test;

import deal.diagnostics.CompilerDiagnostic;
import deal.diagnostics.DiagnosticRange;

final class DumpOutput {
    static String escape(String text) {
        return text.replace("\\", "\\\\").replace("|", "\\|").replace("\n", "\\n").replace("\r", "\\r");
    }

    static String range(DiagnosticRange range) {
        return range.startLine() + "|" + range.startColumn() + "|" + range.endLine() + "|"
            + range.endColumn() + "|" + range.startScalarOffset() + "|" + range.endScalarOffset()
            + "|" + range.scalarLength() + "|" + range.origin().name();
    }

    static String diagnostic(CompilerDiagnostic d) {
        var out = new StringBuilder("D|" + d.severity() + "|" + d.code() + "|"
            + escape(d.message()) + "|" + range(d.range()) + "\n");
        for (var note : d.notes()) {
            out.append("N|").append(escape(note.message())).append('|')
                .append(note.range() == null ? "-" : range(note.range())).append('\n');
        }
        return out.toString();
    }
}
