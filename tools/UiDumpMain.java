package deal.ui;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;

/** Parity dump main: runs UiSourceGenerator.generate over one fixture (view +
 * deal + pack + the seven framework modules staged under a writable root) and
 * prints the canonical result: source, augmentation, the checked metadata JSON,
 * and the thrown-diagnostic surface. */
public final class UiDumpMain {
    private UiDumpMain() {}

    private static final String[] FRAMEWORK_MODULES =
        {"core", "store", "actions", "effects", "interaction", "reconcile", "session"};

    public static void main(String[] args) throws Exception {
        String viewPath = args[0];
        String dealPath = args[1];
        String packPath = args[2];
        String frameworkRootPath = args[3];
        String packSpecifier = args.length > 4 ? args[4] : "./platform-ui.dealui-pack";
        String viewSource = Files.readString(Path.of(viewPath));
        String dealSource = Files.readString(Path.of(dealPath));
        String packSource = Files.readString(Path.of(packPath));
        Map<String, UiModel.PackModule> packs = new LinkedHashMap<>();
        packs.put(packSpecifier, UiParser.parsePack(Path.of(packPath), packSource));
        try {
            UiSourceGenerator.Result result = UiSourceGenerator.generate(
                Path.of(viewPath), viewSource, Path.of(dealPath), dealSource, packs,
                Path.of(frameworkRootPath));
            UiModel.CheckedProgram checked = result.checked();
            System.out.println("==SOURCE==");
            System.out.print(result.source());
            System.out.println("==AUGMENTATION==");
            System.out.print(result.augmentation());
            System.out.println("==CHECKED==");
            System.out.println("title=" + checked.title());
            System.out.println("rootStateType=" + checked.rootStateType());
            System.out.println("reachableInputActions=" + checked.metadata().reachableInputActions());
            System.out.println("effectCompletionActions=" + checked.metadata().effectCompletionActions());
            System.out.println("usedComponents=" + checked.metadata().usedComponents());
            System.out.println("componentCapabilities=" + checked.metadata().componentCapabilities());
            System.out.println("packVersions=" + checked.metadata().packVersions());
            System.out.println("packDigests=" + checked.metadata().packDigests());
            System.out.println("==DIAGNOSTICS==");
            System.out.println(0);
        } catch (UiDiagnostic failure) {
            System.out.println("==DIAGNOSTIC==");
            System.out.println(failure.code());
            System.out.println(failure.getMessage());
            System.out.println(failure.file());
            System.out.println(failure.line() + ":" + failure.column() + " "
                + failure.endLine() + ":" + failure.endColumn());
        }
    }
}
