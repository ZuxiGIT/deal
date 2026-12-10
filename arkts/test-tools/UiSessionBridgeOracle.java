import deal.ui.UiParser;
import deal.ui.UiSourceGenerator;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;

/** Emit the complete unmodified JVM-generated entry and application augmentation. */
public class UiSessionBridgeOracle {
    public static void main(String[] args) throws Exception {
        Path fixture = Path.of(args[0]);
        Path view = fixture.resolve("app.dealui"), app = fixture.resolve("app.deal");
        Path pack = fixture.resolve("test.dealui-pack");
        var generated = UiSourceGenerator.generate(view, Files.readString(view), app, Files.readString(app),
            Map.of("./test.dealui-pack", UiParser.parsePack(pack, Files.readString(pack))), Path.of(args[1]));
        Files.writeString(fixture.resolve("generated.deal"), generated.source());
        Files.writeString(fixture.resolve("app.deal"), Files.readString(app) + generated.augmentation());
    }
}
