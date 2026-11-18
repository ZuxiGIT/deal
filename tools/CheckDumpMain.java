package deal.parity;

import deal.checker.CheckResult;
import deal.checker.ModuleResolver;
import deal.checker.NameResolver;
import deal.checker.Symbol;
import deal.checker.TypeChecker;
import deal.diagnostics.CompilerDiagnostic;
import deal.diagnostics.DiagnosticRange;
import deal.identity.CanonicalModuleIdentity;
import deal.lexer.LexResult;
import deal.lexer.Lexer;
import deal.module.StdlibModuleResolver;
import deal.parser.ParseResult;
import deal.parser.Parser;
import deal.ast.TypeNode;
import deal.types.Type;

import java.nio.file.Path;
import java.util.HashMap;
import java.util.Map;
import java.util.Set;

/**
 * JVM-side checker dump for the ArkTS parity harness: runs the full frontend
 * (lex → parse → resolve → check) with a stdlib-backed module resolver and
 * prints the diagnostics records (the identical shape the ArkTS compiler's
 * checkDump emits). Dev tool only.
 *
 * Usage: java -cp build:build/test-classes deal.parity.CheckDumpMain <file> <source>
 */
public final class CheckDumpMain {

    private CheckDumpMain() {
    }

    /** The stdlib-backed resolver, mirroring deal.test.StubModuleResolver. */
    private static final class StubResolver implements ModuleResolver {
        private final Map<String, Map<String, Type>> modules = new HashMap<>();

        StubResolver() {
            modules.putAll(StdlibModuleResolver.stdlibExports(
                Path.of("std").toAbsolutePath().normalize().toString()));
        }

        @Override
        public Map<String, Type> resolveModule(String modulePath, String importingModule,
                                               Set<String> modulesInProgress)
                throws ModuleNotFoundException {
            Map<String, Type> exports = modules.get(modulePath);
            if (exports != null) {
                return exports;
            }
            throw new ModuleNotFoundException("Module not found: " + modulePath);
        }

        @Override
        public Map<String, Symbol.ClassSymbol> resolveModuleClassSymbols(
                String modulePath, String importingModule, Set<String> modulesInProgress) {
            return Map.of();
        }

        @Override
        public Map<String, Symbol.FunctionSymbol> resolveModuleFunctionSymbols(
                String modulePath, String importingModule, Set<String> modulesInProgress) {
            return Map.of();
        }

        @Override
        public Symbol.ClassSymbol resolveClassSymbol(String className, String modulePath,
                                                      String importingModule) {
            return null;
        }

        @Override
        public Symbol.ClassSymbol resolveTypeNodeClassSymbolInModule(
                TypeNode typeNode, String modulePath, String importingModule) {
            return null;
        }

        @Override
        public Type resolveTypeNodeInModule(TypeNode typeNode, String modulePath,
                                            String importingModule) {
            return null;
        }

        @Override
        public boolean isFunctionExportedFromModule(
                CanonicalModuleIdentity declaringModule, String functionName,
                String importingModule) {
            return false;
        }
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

    public static void main(String[] args) {
        if (args.length != 2) {
            System.err.println("usage: CheckDumpMain <file> <source>");
            System.exit(2);
            return;
        }
        String file = args[0];
        String source = args[1];
        LexResult lex = new Lexer(source, file).tokenize();
        Parser parser = new Parser(lex.tokens(), file, lex.directiveEvents());
        ParseResult parsed = parser.parse();
        NameResolver resolver = new NameResolver(file, new StubResolver());
        var symbols = resolver.resolve(parsed.program());
        CheckResult result = TypeChecker.check(file, symbols, resolver, parsed.program());
        StringBuilder sb = new StringBuilder();
        for (CompilerDiagnostic d : result.diagnostics()) {
            sb.append(dumpDiagnostic(d));
        }
        System.out.print(sb);
    }
}
