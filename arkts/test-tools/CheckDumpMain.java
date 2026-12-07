package deal.arkts.test;

import deal.ast.*;
import deal.checker.*;
import deal.diagnostics.CompilerDiagnostic;
import deal.lexer.Lexer;
import deal.parser.Parser;
import deal.types.Type;
import java.util.*;

public final class CheckDumpMain {
    private static final class Resolver implements ModuleResolver {
        private final Map<String, Map<String, Type>> modules = new LinkedHashMap<>();

        Resolver() {
            declarations("std/console", "export function log(value: string): void; export function error(value: string): void;");
            declarations("std/json", "export function stringify(value: unknown): string | undefined; export function parse(text: string): Record<string, unknown>;");
            declarations("std/math", "export function floor(value: number): number; export function ceil(value: number): number; export function sqrt(value: number): number; export function absNumber(value: number): number;");
            declarations("std/string", "export function length(value: string): number; export function substring(value: string, start: number, end: number): string; export function contains(value: string, part: string): boolean; export function startsWith(value: string, part: string): boolean; export function endsWith(value: string, part: string): boolean; export function replace(value: string, from: string, to: string): string; export function split(value: string, separator: string): string[]; export function trim(value: string): string;");
            declarations("std/table", "export function keys(value: Record<string, unknown>): string[];");
            declarations("std/time", "export function nowMillis(): number;");
        }

        private void declarations(String module, String source) {
            String file = module + ".d.deal";
            var lexed = new Lexer(source, file).tokenize();
            var parsed = new Parser(lexed.tokens(), file).parse();
            if (!lexed.diagnostics().isEmpty() || !parsed.diagnostics().isEmpty()) {
                throw new IllegalStateException("Invalid standalone module declarations: " + module);
            }
            var resolver = new NameResolver(file, this);
            var symbols = resolver.resolve(parsed.program());
            if (!resolver.diagnostics().isEmpty()) {
                throw new IllegalStateException("Invalid standalone module types: " + module + ": " + resolver.diagnostics());
            }
            var exports = new LinkedHashMap<String, Type>();
            for (var statement : parsed.program().statements()) {
                if (statement instanceof ExportDeclaration exported
                        && exported.declaration() instanceof FunctionDeclaration function) {
                    var symbol = (Symbol.FunctionSymbol) symbols.resolve(function.name());
                    exports.put(function.name(), symbol.funcType());
                }
            }
            modules.put(module, exports);
        }

        public Map<String, Type> resolveModule(String module, String importer, Set<String> progress) throws ModuleNotFoundException {
            var exports = modules.get(module);
            if (exports == null) throw new ModuleNotFoundException("Module not found: " + module);
            return exports;
        }

        public Symbol.ClassSymbol resolveClassSymbol(String name, String module, String importer) { return null; }
    }

    public static void main(String[] args) {
        var lexed = new Lexer(args[1], args[0]).tokenize();
        var diagnostics = new ArrayList<>(lexed.diagnostics());
        if (!hasErrors(diagnostics)) {
            var parsed = new Parser(lexed.tokens(), args[0]).parse();
            diagnostics.addAll(parsed.diagnostics());
            if (!hasErrors(diagnostics)) {
                var resolver = new NameResolver(args[0], new Resolver());
                var symbols = resolver.resolve(parsed.program());
                diagnostics.addAll(resolver.diagnostics());
                if (!hasErrors(diagnostics)) {
                    int count = resolver.diagnostics().size();
                    var checked = TypeChecker.check(args[0], symbols, resolver, parsed.program());
                    diagnostics.addAll(resolver.diagnostics().subList(count, resolver.diagnostics().size()));
                    diagnostics.addAll(checked.diagnostics());
                }
            }
        }
        var out = new StringBuilder();
        for (var diagnostic : diagnostics) out.append(DumpOutput.diagnostic(diagnostic));
        System.out.print(out);
    }

    private static boolean hasErrors(List<CompilerDiagnostic> diagnostics) {
        return diagnostics.stream().anyMatch(d -> d.severity().equals("error"));
    }
}
