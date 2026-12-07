package deal.arkts.test;

import deal.ast.TypeNode;
import deal.checker.*;
import deal.diagnostics.*;
import deal.lexer.Lexer;
import deal.parser.Parser;
import deal.types.Type;
import java.util.*;

public final class FrontendOracle {
    private static final class Resolver implements ModuleResolver {
        public Map<String, Type> resolveModule(String path, String importer, Set<String> progress) throws ModuleNotFoundException {
            throw new ModuleNotFoundException("Module not found: " + path);
        }
        public Symbol.ClassSymbol resolveClassSymbol(String n, String p, String i) { return null; }
        public Symbol.ClassSymbol resolveTypeNodeClassSymbolInModule(TypeNode t, String p, String i) { return null; }
        public Type resolveTypeNodeInModule(TypeNode t, String p, String i) { return null; }
    }

    static List<CompilerDiagnostic> diagnostics(String source, String file) {
        var lexed = new Lexer(source, file).tokenize();
        var diagnostics = new ArrayList<>(lexed.diagnostics());
        if (hasErrors(diagnostics)) return diagnostics;
        var parsed = new Parser(lexed.tokens(), file).parse();
        diagnostics.addAll(parsed.diagnostics());
        if (hasErrors(diagnostics)) return diagnostics;
        var resolver = new NameResolver(file, new Resolver());
        var symbols = resolver.resolve(parsed.program());
        diagnostics.addAll(resolver.diagnostics());
        if (hasErrors(diagnostics)) return diagnostics;
        int resolvedCount = resolver.diagnostics().size();
        var checked = TypeChecker.check(file, symbols, resolver, parsed.program());
        diagnostics.addAll(resolver.diagnostics().subList(resolvedCount, resolver.diagnostics().size()));
        diagnostics.addAll(checked.diagnostics());
        return diagnostics;
    }

    private static boolean hasErrors(List<CompilerDiagnostic> diagnostics) {
        return diagnostics.stream().anyMatch(d -> d.severity().equals("error"));
    }

    public static void main(String[] args) {
        System.out.print(DiagnosticStructuredOutput.toJson(diagnostics(args[1], args[0])));
    }
}
