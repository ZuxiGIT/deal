import deal.ui.UiParser;
import deal.ui.UiSourceGenerator;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;

/** Stage the actual JVM generator's session source, without rewriting it. */
public class UiRendererPropsOracle {
    public static void main(String[] args) throws Exception {
        if (args[0].equals("parse-pack")) {
            Path pack = Path.of(args[1]);
            try {
                UiParser.parsePack(pack, Files.readString(pack));
                System.out.println("accepted");
            } catch (deal.ui.UiDiagnostic failure) {
                System.out.println(failure.code());
                System.out.println(failure.getMessage());
                System.out.println(failure.line() + ":" + failure.column() + " "
                    + failure.endLine() + ":" + failure.endColumn());
            }
            return;
        }
        Path fixture = Path.of(args[0]);
        Path view = fixture.resolve("app.dealui"), app = fixture.resolve("app.deal");
        Path pack = fixture.resolve("surface.dealui-pack");
        var declarations = new LinkedHashMap<String, String>();
        for (int i = 2; i < args.length; i += 2) {
            declarations.put(args[i], Files.readString(fixture.resolve(args[i + 1])));
        }
        var generated = UiSourceGenerator.generate(view, Files.readString(view), app, Files.readString(app),
            Map.of("./surface.dealui-pack", UiParser.parsePack(pack, Files.readString(pack))),
            Path.of(args[1]), declarations);
        Files.writeString(fixture.resolve("generated.deal"), generated.source());
        Files.writeString(fixture.resolve("app.deal"),
            UiSourceGenerator.compilerSource(Files.readString(app) + generated.augmentation()));
    }
}
