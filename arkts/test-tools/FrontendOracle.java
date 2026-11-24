package deal.arkts.test;

import deal.ast.TypeNode;
import deal.checker.*;
import deal.diagnostics.*;
import deal.identity.CanonicalModuleIdentity;
import deal.lexer.Lexer;
import deal.module.StdlibModuleResolver;
import deal.parser.Parser;
import deal.types.Type;
import java.nio.file.Path;
import java.util.*;

/** External test adapter; invokes frozen JVM phases, without modifying them.
 * The old CheckDumpMain emits only TypeChecker diagnostics. Production also
 * collects lexer/parser/name diagnostics and stops after name errors.
 */
public final class FrontendOracle {
    private static final class Resolver implements ModuleResolver {
        private final Map<String, Map<String, Type>> stdlib = StdlibModuleResolver.stdlibExports(
            Path.of("std").toAbsolutePath().normalize().toString());
        public Map<String, Type> resolveModule(String path, String importer, Set<String> progress) throws ModuleNotFoundException {
            var exports = stdlib.get(path);
            if (exports == null) throw new ModuleNotFoundException("Module not found: " + path);
            return exports;
        }
        public Map<String, Symbol.ClassSymbol> resolveModuleClassSymbols(String p, String i, Set<String> s) { return Map.of(); }
        public Map<String, Symbol.FunctionSymbol> resolveModuleFunctionSymbols(String p, String i, Set<String> s) { return Map.of(); }
        public Symbol.ClassSymbol resolveClassSymbol(String n, String p, String i) { return null; }
        public Symbol.ClassSymbol resolveTypeNodeClassSymbolInModule(TypeNode t, String p, String i) { return null; }
        public Type resolveTypeNodeInModule(TypeNode t, String p, String i) { return null; }
        public boolean isFunctionExportedFromModule(CanonicalModuleIdentity m, String n, String i) { return false; }
    }
    public static void main(String[] args) {
        String file = args[0];
        var lexed = new Lexer(args[1], file).tokenize();
        var parsed = new Parser(lexed.tokens(), file, lexed.directiveEvents()).parse();
        var diagnostics = new ArrayList<>(lexed.diagnostics());
        diagnostics.addAll(parsed.diagnostics());
        if (diagnostics.stream().noneMatch(d -> d.severity().equals("error"))) {
            var resolver = new NameResolver(file, new Resolver());
            var symbols = resolver.resolve(parsed.program());
            diagnostics.addAll(resolver.diagnostics());
            if (diagnostics.stream().noneMatch(d -> d.severity().equals("error"))) {
                diagnostics.addAll(TypeChecker.check(file, symbols, resolver, parsed.program()).diagnostics());
            }
        }
        System.out.print(DiagnosticStructuredOutput.toJson(diagnostics));
    }
}
