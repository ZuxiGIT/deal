import deal.ui.UiParser;
import deal.ui.UiSourceGenerator;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;

/** Project the export of the unmodified JVM UI generator. */
public class BridgeSchemaOracle {
    public static void main(String[] args) throws Exception {
        Path fixture = Path.of(args[0]);
        Path view = fixture.resolve("app.dealui"), app = fixture.resolve("app.deal");
        Path pack = fixture.resolve("test.dealui-pack");
        Map<String, String> declarations = new LinkedHashMap<>();
        for (int i = 2; i < args.length; i += 2) {
            declarations.put(args[i], Files.readString(fixture.resolve(args[i + 1])));
        }
        var generated = UiSourceGenerator.generate(view, Files.readString(view), app, Files.readString(app),
            Map.of("./test.dealui-pack", UiParser.parsePack(pack, Files.readString(pack))), Path.of(args[1]), declarations);
        System.out.println(generated.source().lines().filter(line -> line.startsWith("export function bridgeSchemaDigest()"))
            .findFirst().orElseThrow());
    }
}
