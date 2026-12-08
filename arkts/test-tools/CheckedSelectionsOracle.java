package deal.arkts.test;

import deal.ast.*;
import deal.checker.*;
import deal.lexer.Lexer;
import deal.parser.Parser;
import deal.types.Type;
import java.util.*;

/** Test-only projection of public frozen checker facts; never recompiles compiler sources. */
public final class CheckedSelectionsOracle {
    private record Module(ProgramNode program, NameResolver resolver, SymbolTable symbols, CheckResult checked) {}
    private static final class Resolver implements ModuleResolver {
        final Map<String,String> sources = new LinkedHashMap<>();
        final Map<String,Module> modules = new LinkedHashMap<>();
        Module load(String file) {
            if (modules.containsKey(file)) return modules.get(file);
            String source = Objects.requireNonNull(sources.get(file), file);
            var lexed = new Lexer(source,file).tokenize();
            var parsed = new Parser(lexed.tokens(),file).parse();
            if (!lexed.diagnostics().isEmpty() || !parsed.diagnostics().isEmpty()) throw new IllegalStateException("syntax: " + file);
            var resolver = new NameResolver(file,this);
            var symbols = resolver.resolve(parsed.program());
            var checked = TypeChecker.check(file,symbols,resolver,parsed.program());
            if (checked.hasErrors()) throw new IllegalStateException("checker: " + checked.diagnostics());
            var module = new Module(parsed.program(),resolver,symbols,checked);
            modules.put(file,module);
            return module;
        }
        public Map<String,Type> resolveModule(String path,String importer,Set<String> progress) {
            var module=load(path); var out=new LinkedHashMap<String,Type>();
            for(var statement:module.program.statements()) if(statement instanceof ExportDeclaration exported) {
                var declaration=exported.declaration();
                String name=declaration instanceof ClassDeclaration c?c.name():((FunctionDeclaration)declaration).name();
                var symbol=module.symbols.resolve(name);
                out.put(name,symbol instanceof Symbol.ClassSymbol c?new Type.Class(c.name(),c.identity(),c.modulePath()):((Symbol.FunctionSymbol)symbol).funcType());
            }
            return out;
        }
        public Map<String,Symbol.ClassSymbol> resolveModuleClassSymbols(String path,String importer,Set<String> progress) {
            var out=new LinkedHashMap<String,Symbol.ClassSymbol>();
            load(path).symbols.symbols().forEach((name,symbol)->{if(symbol instanceof Symbol.ClassSymbol c)out.put(name,c);});
            return out;
        }
        public Map<String,Symbol.FunctionSymbol> resolveModuleFunctionSymbols(String path,String importer,Set<String> progress) {
            var out=new LinkedHashMap<String,Symbol.FunctionSymbol>();
            load(path).symbols.symbols().forEach((name,symbol)->{if(symbol instanceof Symbol.FunctionSymbol f)out.put(name,f);});
            return out;
        }
        public Symbol.ClassSymbol resolveClassSymbol(String name,String path,String importer) {
            var symbol=load(path).symbols.resolve(name); return symbol instanceof Symbol.ClassSymbol c?c:null;
        }
        public Symbol.ClassSymbol resolveTypeNodeClassSymbolInModule(TypeNode node,String path,String importer) {
            return NameResolver.classSymbolInScope(load(path).symbols,node);
        }
        public Type resolveTypeNodeInModule(TypeNode node,String path,String importer) {
            return load(path).resolver.resolveTypeNode(node);
        }
    }
    private static String coordinate(Object node) {
        try {
            Span span=(Span)node.getClass().getMethod("span").invoke(node);
            return node.getClass().getSimpleName()+"@"+span.file()+":"+span.startScalarOffset()+":"+span.endScalarOffset();
        } catch(ReflectiveOperationException e) { throw new IllegalStateException(e); }
    }
    private static String type(Type type) {
        if(type instanceof Type.Class c)return "class@"+c.providerModule()+":"+c.name();
        if(type instanceof Type.Array a)return (a.readonly()?"readonly-":"")+"array("+type(a.element())+")";
        if(type instanceof Type.Nullable n)return "nullable("+type(n.inner())+","+n.admitsNull()+","+n.admitsUndefined()+")";
        if(type instanceof Type.Func f)return "func("+String.join(",",f.paramTypes().stream().map(CheckedSelectionsOracle::type).toList())+")->"+type(f.returnType())+":"+f.isAsync();
        return TypeChecker.typeName(type);
    }
    private static String target(Object value,IdentityHashMap<Symbol,Object> declarations) {
        if(value instanceof Symbol symbol) {
            var declaration=declarations.get(symbol);
            if(declaration==null)throw new IllegalStateException("No declaration identity for "+symbol);
            return coordinate(declaration);
        }
        return coordinate(value);
    }
    public static void main(String[] args) {
        var resolver=new Resolver();
        for(int i=0;i<args.length;i+=2)resolver.sources.put(args[i],args[i+1]);
        var checked=resolver.load(args[0]).checked;
        var declarations=new IdentityHashMap<Symbol,Object>();
        for(var module:resolver.modules.values())module.checked.selections().declarations().forEach((node,symbol)->declarations.put(symbol,node));
        var lines=new ArrayList<String>(); var s=checked.selections();
        s.intrinsics().forEach((node,value)->lines.add("intrinsics|"+coordinate(node)+"|"+value.id()));
        s.members().forEach((node,value)->lines.add("members|"+coordinate(node)+"|"+target(value,declarations)));
        s.types().forEach((node,value)->lines.add("typeTargets|"+coordinate(node)+"|"+target(value,declarations)));
        s.namespaces().forEach((node,value)->lines.add("namespaceTargets|"+coordinate(node)+"|"+target(value,declarations)));
        s.annotations().forEach((node,value)->lines.add("resolvedAnnotations|"+coordinate(node)+"|"+type(value)));
        s.callees().forEach((node,value)->lines.add("callees|"+coordinate(node)+"|"+target(value,declarations)));
        s.declarations().forEach((node,value)->lines.add("declarations|"+coordinate(node)+"|"+target(value,declarations)));
        checked.resolvedBindings().forEach((node,value)->lines.add("resolvedBindings|"+coordinate(node)+"|"+target(value,declarations)));
        checked.declaredReadTypes().forEach((node,value)->lines.add("declaredReadTypes|"+coordinate(node)+"|"+type(value)));
        checked.assignmentReads().forEach((node,value)->lines.add("assignmentReads|"+coordinate(node)+"|"+type(value)));
        checked.typeMap().forEach((node,value)->lines.add("typeMap|"+coordinate(node)+"|"+type(value)));
        Collections.sort(lines);
        System.out.print(String.join("\n",lines));
    }
}
