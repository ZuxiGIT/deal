package deal.parity;

import deal.ast.*;
import deal.diagnostics.CompilerDiagnostic;
import deal.diagnostics.DiagnosticRange;
import deal.lexer.LexResult;
import deal.lexer.Lexer;
import deal.parser.ParseResult;
import deal.parser.Parser;

/**
 * JVM-side parser dump for the ArkTS parity harness: prints the deterministic
 * AST s-expression + diagnostic records (the identical shape the ArkTS
 * compiler's parseDump emits — see arkts/src/compiler.ets). Dev tool only.
 *
 * Usage: java -cp build:build/test-classes deal.parity.ParserDumpMain <file> <source>
 */
public final class ParserDumpMain {

    private ParserDumpMain() {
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

    private static String escapeSexpr(String text) {
        StringBuilder out = new StringBuilder(text.length());
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            switch (c) {
                case '\\' -> out.append("\\\\");
                case '"' -> out.append("\\\"");
                case '\n' -> out.append("\\n");
                case '\r' -> out.append("\\r");
                default -> out.append(c);
            }
        }
        return out.toString();
    }

    private static String formatDouble(double value) {
        if (Double.isNaN(value)) return "NaN";
        if (Double.isInfinite(value)) return value > 0 ? "Infinity" : "-Infinity";
        if (value == (long) value && Math.abs(value) < 1e15) return (long) value + ".0";
        return Double.toString(value);
    }

    private static String spanText(Span sp) {
        return "@" + sp.startLine() + ":" + sp.startColumn() + "-" + sp.endLine() + ":" + sp.endColumn()
            + "/" + sp.startScalarOffset() + "-" + sp.endScalarOffset();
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

    private static String dumpType(TypeNode type) {
        if (type instanceof NamedType n) {
            return "(NamedType" + spanText(n.span()) + " " + n.name() + ")";
        }
        if (type instanceof ArrayType a) {
            return "(ArrayType" + spanText(a.span()) + " " + dumpType(a.elementType()) + ")";
        }
        if (type instanceof NullableType n) {
            return "(NullableType" + spanText(n.span()) + " " + dumpType(n.innerType())
                + " undef=" + n.undefinedMember() + ")";
        }
        if (type instanceof FunctionType f) {
            StringBuilder out = new StringBuilder("(FunctionType" + spanText(f.span()));
            for (FunctionTypeParam p : f.params()) {
                out.append(" (Param").append(spanText(p.span())).append(' ').append(p.name())
                    .append(' ').append(dumpType(p.type())).append(')');
            }
            out.append(' ').append(dumpType(f.returnType()))
                .append(" async=").append(f.isAsync()).append(')');
            return out.toString();
        }
        if (type instanceof QualifiedType q) {
            return "(QualifiedType" + spanText(q.span()) + " " + q.moduleName() + "." + q.typeName() + ")";
        }
        return "(Type?)";
    }

    private static String dumpExpr(ExpressionNode expr) {
        if (expr instanceof LiteralExpr l) {
            String valueText;
            if (l.value() instanceof LiteralValue.NullLiteral) {
                valueText = "null";
            } else if (l.value() instanceof LiteralValue.BooleanLiteral b) {
                valueText = String.valueOf(b.value());
            } else if (l.value() instanceof LiteralValue.NumberLiteral n) {
                valueText = formatDouble(n.value());
            } else {
                valueText = "\"" + escapeSexpr(((LiteralValue.StringLiteral) l.value()).value()) + "\"";
            }
            return "(Literal" + spanText(l.span()) + " " + valueText + ")";
        }
        if (expr instanceof IdentifierExpr id) {
            return "(Ident" + spanText(id.span()) + " " + id.name() + ")";
        }
        if (expr instanceof BinaryExpr b) {
            return "(Bin" + spanText(b.span()) + " " + b.op().name() + " "
                + dumpExpr(b.left()) + " " + dumpExpr(b.right()) + ")";
        }
        if (expr instanceof UnaryExpr u) {
            return "(Un" + spanText(u.span()) + " " + u.op().name() + " " + dumpExpr(u.expr()) + ")";
        }
        if (expr instanceof AssertionExpr a) {
            return "(As" + spanText(a.span()) + " " + dumpExpr(a.value()) + " " + dumpType(a.target()) + ")";
        }
        if (expr instanceof InstanceofExpr i) {
            return "(Instanceof" + spanText(i.span()) + " " + dumpExpr(i.value()) + " " + dumpType(i.target()) + ")";
        }
        if (expr instanceof CallExpr c) {
            StringBuilder out = new StringBuilder("(Call" + spanText(c.span()) + " " + dumpExpr(c.callee()));
            for (ExpressionNode arg : c.args()) out.append(' ').append(dumpExpr(arg));
            return out.append(')').toString();
        }
        if (expr instanceof MemberAccessExpr m) {
            return "(Member" + spanText(m.span()) + " " + dumpExpr(m.object()) + " " + m.field() + ")";
        }
        if (expr instanceof IndexExpr i) {
            return "(Index" + spanText(i.span()) + " " + dumpExpr(i.array()) + " " + dumpExpr(i.index()) + ")";
        }
        if (expr instanceof ArrayLiteralExpr a) {
            StringBuilder out = new StringBuilder("(Array" + spanText(a.span()));
            for (ExpressionNode e : a.elements()) out.append(' ').append(dumpExpr(e));
            return out.append(')').toString();
        }
        if (expr instanceof ObjectLiteralExpr o) {
            StringBuilder out = new StringBuilder("(Object" + spanText(o.span()));
            for (Property p : o.properties()) {
                out.append(" (Prop").append(spanText(p.span())).append(' ').append(p.name())
                    .append(' ').append(dumpExpr(p.value())).append(')');
            }
            return out.append(')').toString();
        }
        if (expr instanceof FunctionExpr f) {
            StringBuilder out = new StringBuilder("(FunctionExpr" + spanText(f.span()));
            for (Parameter p : f.params()) {
                out.append(" (Param").append(spanText(p.span())).append(' ').append(p.name())
                    .append(' ').append(dumpType(p.type())).append(')');
            }
            out.append(' ').append(dumpType(f.returnType())).append(' ').append(dumpStmt(f.body()))
                .append(" async=").append(f.isAsync()).append(')');
            return out.toString();
        }
        if (expr instanceof HasExpr h) {
            return "(Has" + spanText(h.span()) + " " + dumpExpr(h.object()) + " \""
                + escapeSexpr(h.field()) + "\" " + dumpExpr(h.key()) + ")";
        }
        if (expr instanceof AssignmentExpr a) {
            return "(Assign" + spanText(a.span()) + " " + dumpExpr(a.target()) + " " + dumpExpr(a.value()) + ")";
        }
        if (expr instanceof TemplateLiteralExpr t) {
            StringBuilder out = new StringBuilder("(Template" + spanText(t.span()));
            for (ExpressionNode p : t.parts()) out.append(' ').append(dumpExpr(p));
            return out.append(')').toString();
        }
        if (expr instanceof AwaitExpression a) {
            return "(Await" + spanText(a.span()) + " " + dumpExpr(a.callee()) + ")";
        }
        return "(Expr?)";
    }

    private static String dumpStmt(StatementNode stmt) {
        if (stmt instanceof Block b) {
            StringBuilder out = new StringBuilder("(Block" + spanText(b.span()));
            for (StatementNode s : b.statements()) out.append(' ').append(dumpStmt(s));
            return out.append(')').toString();
        }
        if (stmt instanceof ClassDeclaration c) {
            StringBuilder out = new StringBuilder("(ClassDeclaration" + spanText(c.span()) + " " + c.name());
            for (ClassField f : c.fields()) {
                out.append(" (Field").append(spanText(f.span())).append(' ').append(f.name())
                    .append(" opt=").append(f.optional()).append(" null=").append(f.nullable())
                    .append(' ').append(dumpType(f.type())).append(')');
            }
            return out.append(')').toString();
        }
        if (stmt instanceof FunctionDeclaration f) {
            StringBuilder out = new StringBuilder("(Function" + spanText(f.span()) + " " + f.name());
            for (Parameter p : f.params()) {
                out.append(" (Param").append(spanText(p.span())).append(' ').append(p.name())
                    .append(' ').append(dumpType(p.type())).append(')');
            }
            out.append(' ').append(dumpType(f.returnType())).append(' ').append(dumpStmt(f.body()))
                .append(" async=").append(f.isAsync())
                .append(" external=").append(f.isExternal()).append(')');
            return out.toString();
        }
        if (stmt instanceof VariableDeclaration v) {
            return "(Let" + spanText(v.span()) + " " + v.name() + " "
                + (v.typeAnnotation().isEmpty() ? "-" : dumpType(v.typeAnnotation().get())) + " "
                + dumpExpr(v.initializer()) + ")";
        }
        if (stmt instanceof ReturnStatement r) {
            return "(Return" + spanText(r.span()) + " "
                + (r.expr().isEmpty() ? "-" : dumpExpr(r.expr().get())) + ")";
        }
        if (stmt instanceof IfStatement i) {
            StringBuilder out = new StringBuilder("(If" + spanText(i.span()) + " " + dumpExpr(i.condition())
                + " " + dumpStmt(i.thenBlock()));
            if (i.elseBranch().isPresent()) {
                Either<IfStatement, Block> branch = i.elseBranch().get();
                if (branch instanceof Either.Left<IfStatement, Block> left) {
                    out.append(" (Else ").append(dumpStmt(left.value())).append(')');
                } else {
                    out.append(" (Else ").append(dumpStmt(((Either.Right<IfStatement, Block>) branch).value())).append(')');
                }
            } else {
                out.append(" (Else -)");
            }
            return out.append(')').toString();
        }
        if (stmt instanceof WhileStatement w) {
            return "(While" + spanText(w.span()) + " " + dumpExpr(w.condition()) + " " + dumpStmt(w.body()) + ")";
        }
        if (stmt instanceof ForOfStatement f) {
            return "(ForOf" + spanText(f.span()) + " " + f.varName() + " "
                + (f.varType() == null ? "-" : dumpType(f.varType())) + " "
                + dumpExpr(f.iterable()) + " " + dumpStmt(f.body()) + ")";
        }
        if (stmt instanceof BreakStatement) {
            return "(Break" + spanText(stmt.span()) + ")";
        }
        if (stmt instanceof ContinueStatement) {
            return "(Continue" + spanText(stmt.span()) + ")";
        }
        if (stmt instanceof ExpressionStatement e) {
            return "(ExprStmt" + spanText(e.span()) + " " + dumpExpr(e.expr()) + ")";
        }
        if (stmt instanceof ImportDeclaration i) {
            return "(Import" + spanText(i.span()) + " " + i.alias() + " \"" + escapeSexpr(i.modulePath()) + "\")";
        }
        if (stmt instanceof ExportDeclaration e) {
            return "(Export" + spanText(e.span()) + " " + dumpStmt(e.declaration()) + ")";
        }
        if (stmt instanceof DeleteStatement d) {
            return "(Delete" + spanText(d.span()) + " " + dumpExpr(d.target()) + ")";
        }
        if (stmt instanceof TryStatement t) {
            return "(Try" + spanText(t.span()) + " " + dumpStmt(t.tryBlock()) + " "
                + t.catchVar() + spanText(t.catchVarSpan()) + " " + dumpStmt(t.catchBlock()) + ")";
        }
        if (stmt instanceof ThrowStatement t) {
            return "(Throw" + spanText(t.span()) + " " + dumpExpr(t.expr()) + ")";
        }
        return "(Stmt?)";
    }

    public static void main(String[] args) {
        if (args.length != 2) {
            System.err.println("usage: ParserDumpMain <file> <source>");
            System.exit(2);
            return;
        }
        String file = args[0];
        String source = args[1];
        LexResult lexResult = new Lexer(source, file).tokenize();
        Parser parser = new Parser(lexResult.tokens(), file, lexResult.directiveEvents());
        ParseResult result = parser.parse();
        StringBuilder sb = new StringBuilder();
        sb.append(dumpStmt(new Block(result.program().span(), result.program().statements()))).append('\n');
        for (CompilerDiagnostic d : result.diagnostics()) {
            sb.append(dumpDiagnostic(d));
        }
        System.out.print(sb);
    }
}
