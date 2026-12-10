package deal.ui;

import deal.ast.ExportDeclaration;
import deal.ast.FunctionDeclaration;
import deal.ast.LiteralExpr;
import deal.ast.LiteralValue;
import deal.ast.ReturnStatement;
import deal.lexer.Lexer;
import deal.parser.Parser;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;

/** Read the real JVM UI generator's event exports; do not reclassify its types. */
public final class UiEventPayloadOracle {
    public static void main(String[] args) throws Exception {
        Path root = Path.of(args[0]);
        Path pack = root.resolve("controls.dealui-pack");
        Path view = root.resolve("controls.dealui");
        Path app = root.resolve("app.deal");
        var declarations = new LinkedHashMap<String, String>();
        for (int i = 1; i < args.length; i += 2) {
            declarations.put(args[i], Files.readString(Path.of(args[i + 1])));
        }
        UiSourceGenerator.Result result;
        try {
            result = UiSourceGenerator.generate(view, Files.readString(view), app, Files.readString(app),
                Map.of("./controls", UiParser.parsePack(pack, Files.readString(pack))), root, declarations);
        } catch (UiDiagnostic diagnostic) {
            System.out.println("D|" + diagnostic.code() + "|" + diagnostic.getMessage());
            return;
        }
        var lexer = new Lexer(result.source(), "entry.deal").tokenize();
        var parser = new Parser(lexer.tokens(), "entry.deal").parse();
        if (!lexer.diagnostics().isEmpty() || !parser.diagnostics().isEmpty()) {
            throw new IllegalStateException("Could not parse generated JVM UI source");
        }
        boolean decoder = false;
        String kind = null;
        for (var statement : parser.program().statements()) {
            if (!(statement instanceof ExportDeclaration e) || !(e.declaration() instanceof FunctionDeclaration f)) {
                continue;
            }
            if (f.name().equals("decodePayload_0")) decoder = true;
            if (f.name().equals("payloadType_0") && f.body().statements().getFirst() instanceof ReturnStatement r
                && r.expr().orElseThrow() instanceof LiteralExpr l && l.value() instanceof LiteralValue.StringLiteral s) {
                kind = s.value();
            }
        }
        if (kind == null) throw new IllegalStateException("No generated payload kind export");
        System.out.println("KIND|" + kind + "|" + decoder);
    }
}
