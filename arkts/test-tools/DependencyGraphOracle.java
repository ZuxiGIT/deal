package deal.arkts.test;

import deal.module.ModuleDependencyGraph;
import deal.semantic.HostDeclarationSurface;
import deal.semantic.ir.*;
import deal.types.Type;
import java.util.*;

/** Test-only public frozen phase calls; no compiler output rewriting. */
public final class DependencyGraphOracle {
    public static void main(String[] args) {
        if (args[0].equals("artifact")) {
            try {
                new deal.codegen.js.JsModuleArtifact(new ModuleId("main"), args[1], "", List.of());
                System.out.println("accepted");
            } catch (IllegalArgumentException failure) { System.out.println(failure.getMessage()); }
            return;
        }
        if (args[0].equals("names")) {
            Map<String,Type> exports = new LinkedHashMap<>();
            for (int i = 1; i < args.length; i++) exports.put(args[i], null);
            HostDeclarationSurface.sortedByName(exports).keySet().forEach(System.out::println);
            return;
        }
        if (args[0].equals("cycles")) {
            List<String> nodes = Arrays.asList(args[1].split(","));
            Map<String,List<String>> edges = new LinkedHashMap<>();
            for (int i = 2; i < args.length; i++) {
                String[] pair = args[i].split(":", -1);
                edges.put(pair[0], pair[1].isEmpty() ? List.of() : Arrays.asList(pair[1].split(",")));
            }
            for (var component : ModuleDependencyGraph.importCycles(nodes, edges))
                System.out.println(String.join(",", ModuleDependencyGraph.cyclePath(component, edges)));
            return;
        }
        var owner = new ModuleId("owner");
        var other = new ModuleId("other");
        var ref = new ClassFactoryId(3);
        var op = new OpId(owner, 17);
        Map<ModuleId,ClassFactoryRegistry> registries = new LinkedHashMap<>();
        if (!args[0].equals("missing")) registries.put(owner, new ClassFactoryRegistry(Map.of(ref, op)));
        if (args[0].equals("duplicate")) registries.put(other, new ClassFactoryRegistry(Map.of(ref, new OpId(other, 18))));
        if (args[0].equals("wrong-owner")) { registries.clear(); registries.put(other, new ClassFactoryRegistry(Map.of(ref, op))); }
        try {
            var result = ClassFactoryRegistry.ownerFactoryOp(registries, args[0].equals("null") ? null : ref);
            System.out.println(result == null ? "null" : result.toString());
        } catch (IllegalStateException failure) { System.out.println(failure.getMessage()); }
    }
}
