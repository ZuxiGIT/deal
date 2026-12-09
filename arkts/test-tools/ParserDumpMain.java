package deal.arkts.test;

import deal.ast.*;
import deal.lexer.Lexer;
import deal.parser.Parser;

public final class ParserDumpMain {
    private static String span(Span s) {
        return "@" + s.startLine() + ":" + s.startColumn() + "-" + s.endLine() + ":" + s.endColumn()
            + "/" + s.startScalarOffset() + "-" + s.endScalarOffset();
    }

    private static String escape(String text) {
        return text.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r");
    }

    private static String number(double value) {
        if (Double.isNaN(value)) return "NaN";
        if (Double.isInfinite(value)) return value > 0 ? "Infinity" : "-Infinity";
        if (value == (long) value && Math.abs(value) < 1e15) return (long) value + ".0";
        return Double.toString(value);
    }

    private static String type(TypeNode t) {
        if (t instanceof NamedType n) return "(NamedType" + span(n.span()) + " " + n.name() + ")";
        if (t instanceof ArrayType a) return "(ArrayType" + span(a.span()) + " " + type(a.elementType()) + ")";
        if (t instanceof NullableType n) return "(NullableType" + span(n.span()) + " " + type(n.innerType()) + " undef=" + n.undefinedMember() + ")";
        if (t instanceof FunctionType f) {
            var out = new StringBuilder("(FunctionType" + span(f.span()));
            for (var p : f.params()) out.append(" (Param").append(span(p.span())).append(' ').append(p.name()).append(' ').append(type(p.type())).append(')');
            return out.append(' ').append(type(f.returnType())).append(" async=").append(f.isAsync()).append(')').toString();
        }
        if (t instanceof QualifiedType q) return "(QualifiedType" + span(q.span()) + " " + q.moduleName() + "." + q.typeName() + ")";
        return "(Type?)";
    }

    private static String expr(ExpressionNode e) {
        if (e instanceof LiteralExpr l) {
            String value;
            if (l.value() instanceof LiteralValue.NullLiteral) value = "null";
            else if (l.value() instanceof LiteralValue.BooleanLiteral b) value = String.valueOf(b.value());
            else if (l.value() instanceof LiteralValue.NumberLiteral n) value = number(n.value());
            else value = "\"" + escape(((LiteralValue.StringLiteral) l.value()).value()) + "\"";
            return "(Literal" + span(l.span()) + " " + value + ")";
        }
        if (e instanceof IdentifierExpr i) return "(Ident" + span(i.span()) + " " + i.name() + ")";
        if (e instanceof BinaryExpr b) return "(Bin" + span(b.span()) + " " + b.op().name() + " " + expr(b.left()) + " " + expr(b.right()) + ")";
        if (e instanceof UnaryExpr u) return "(Un" + span(u.span()) + " " + u.op().name() + " " + expr(u.expr()) + ")";
        if (e instanceof AssertionExpr a) return "(As" + span(a.span()) + " " + expr(a.value()) + " " + type(a.target()) + ")";
        if (e instanceof InstanceofExpr i) return "(Instanceof" + span(i.span()) + " " + expr(i.value()) + " " + type(i.target()) + ")";
        if (e instanceof CallExpr c) {
            var out = new StringBuilder("(Call" + span(c.span()) + " " + expr(c.callee()));
            for (var a : c.args()) out.append(' ').append(expr(a));
            return out.append(')').toString();
        }
        if (e instanceof OptionalGuardExpr g) return "(OptionalGuard" + span(g.span()) + " " + expr(g.value()) + ")";
        if (e instanceof OptionalChainExpr c) return "(OptionalChain" + span(c.span()) + " " + expr(c.expression()) + ")";
        if (e instanceof MemberAccessExpr m) return "(Member" + span(m.span()) + " " + expr(m.object()) + " " + m.field() + ")";
        if (e instanceof IndexExpr i) return "(Index" + span(i.span()) + " " + expr(i.array()) + " " + expr(i.index()) + ")";
        if (e instanceof ArrayLiteralExpr a) {
            var out = new StringBuilder("(Array" + span(a.span()));
            for (var item : a.elements()) out.append(' ').append(expr(item));
            return out.append(')').toString();
        }
        if (e instanceof ObjectLiteralExpr o) {
            var out = new StringBuilder("(Object" + span(o.span()));
            for (var p : o.properties()) out.append(" (Prop").append(span(p.span())).append(' ').append(p.name()).append(' ').append(expr(p.value())).append(')');
            return out.append(')').toString();
        }
        if (e instanceof FunctionExpr f) {
            var out = new StringBuilder("(FunctionExpr" + span(f.span()));
            for (var p : f.params()) out.append(" (Param").append(span(p.span())).append(' ').append(p.name()).append(' ').append(type(p.type())).append(')');
            return out.append(' ').append(type(f.returnType())).append(' ').append(stmt(f.body())).append(" async=").append(f.isAsync()).append(')').toString();
        }
        if (e instanceof HasExpr h) return "(Has" + span(h.span()) + " " + expr(h.object()) + " \"" + escape(h.field()) + "\" " + expr(h.key()) + ")";
        if (e instanceof AssignmentExpr a) return "(Assign" + span(a.span()) + " " + expr(a.target()) + " " + expr(a.value()) + ")";
        if (e instanceof TemplateLiteralExpr t) {
            var out = new StringBuilder("(Template" + span(t.span()));
            for (var p : t.parts()) out.append(' ').append(expr(p));
            return out.append(')').toString();
        }
        if (e instanceof AwaitExpression a) return "(Await" + span(a.span()) + " " + expr(a.callee()) + ")";
        return "(Expr?)";
    }

    private static String stmt(StatementNode s) {
        if (s instanceof Block b) {
            var out = new StringBuilder("(Block" + span(b.span()));
            for (var child : b.statements()) out.append(' ').append(stmt(child));
            return out.append(')').toString();
        }
        if (s instanceof ClassDeclaration c) {
            var out = new StringBuilder("(ClassDeclaration" + span(c.span()) + " " + c.name());
            for (var f : c.fields()) out.append(" (Field").append(span(f.span())).append(' ').append(f.name()).append(" opt=").append(f.optional()).append(" null=").append(f.nullable()).append(' ').append(type(f.type())).append(')');
            return out.append(')').toString();
        }
        if (s instanceof FunctionDeclaration f) {
            var out = new StringBuilder("(Function" + span(f.span()) + " " + f.name());
            for (var p : f.params()) out.append(" (Param").append(span(p.span())).append(' ').append(p.name()).append(' ').append(type(p.type())).append(')');
            return out.append(' ').append(type(f.returnType())).append(' ').append(stmt(f.body())).append(" async=").append(f.isAsync()).append(" external=").append(f.isExternal()).append(')').toString();
        }
        if (s instanceof VariableDeclaration v) return "(Let" + span(v.span()) + " " + v.name() + " " + (v.typeAnnotation().isEmpty() ? "-" : type(v.typeAnnotation().get())) + " " + expr(v.initializer()) + ")";
        if (s instanceof ReturnStatement r) return "(Return" + span(r.span()) + " " + (r.expr().isEmpty() ? "-" : expr(r.expr().get())) + ")";
        if (s instanceof IfStatement i) {
            var out = new StringBuilder("(If" + span(i.span()) + " " + expr(i.condition()) + " " + stmt(i.thenBlock()));
            if (i.elseBranch().isPresent()) {
                var branch = i.elseBranch().get();
                if (branch instanceof Either.Left<IfStatement, Block> l) out.append(" (Else ").append(stmt(l.value())).append(')');
                else out.append(" (Else ").append(stmt(((Either.Right<IfStatement, Block>) branch).value())).append(')');
            } else out.append(" (Else -)");
            return out.append(')').toString();
        }
        if (s instanceof WhileStatement w) return "(While" + span(w.span()) + " " + expr(w.condition()) + " " + stmt(w.body()) + ")";
        if (s instanceof ForOfStatement f) return "(ForOf" + span(f.span()) + " " + f.varName() + " " + (f.varType() == null ? "-" : type(f.varType())) + " " + expr(f.iterable()) + " " + stmt(f.body()) + ")";
        if (s instanceof BreakStatement) return "(Break" + span(s.span()) + ")";
        if (s instanceof ContinueStatement) return "(Continue" + span(s.span()) + ")";
        if (s instanceof ExpressionStatement e) return "(ExprStmt" + span(e.span()) + " " + expr(e.expr()) + ")";
        if (s instanceof ImportDeclaration i) return "(Import" + span(i.span()) + " " + i.alias() + " \"" + escape(i.modulePath()) + "\")";
        if (s instanceof ExportDeclaration e) return "(Export" + span(e.span()) + " " + stmt(e.declaration()) + ")";
        if (s instanceof DeleteStatement d) return "(Delete" + span(d.span()) + " " + expr(d.target()) + ")";
        if (s instanceof TryStatement t) return "(Try" + span(t.span()) + " " + stmt(t.tryBlock()) + " " + t.catchVar() + span(t.catchVarSpan()) + " " + stmt(t.catchBlock()) + ")";
        if (s instanceof ThrowStatement t) return "(Throw" + span(t.span()) + " " + expr(t.expr()) + ")";
        return "(Stmt?)";
    }

    public static void main(String[] args) {
        var lexed = new Lexer(args[1], args[0]).tokenize();
        var result = new Parser(lexed.tokens(), args[0]).parse();
        var out = new StringBuilder(stmt(new Block(result.program().span(), result.program().statements())) + "\n");
        for (var diagnostic : result.diagnostics()) out.append(DumpOutput.diagnostic(diagnostic));
        System.out.print(out);
    }
}
