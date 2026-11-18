import { Block, IfStatement, ElseIfBranch, TryStatement, WhileStatement, ForOfStatement, ReturnStatement, ThrowStatement, BreakStatement, ContinueStatement, LiteralExpr, BooleanLiteral } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import type { StatementNode, ElseBlockBranch, ExpressionNode } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
export class ReturnAnalysis {
    static definitelyReturnsBlock(block: Block): boolean {
        return ReturnAnalysis.blockReturns(block.statements);
    }
    static definitelyReturnsStmt(stmt: StatementNode): boolean {
        return ReturnAnalysis.returnsOnAllPaths(stmt);
    }
    private static blockReturns(stmts: StatementNode[]): boolean {
        for (let i = 0; i < stmts.length; i++) {
            const stmt = stmts[i];
            if (!ReturnAnalysis.cannotCompleteNormally(stmt)) {
                continue;
            }
            return ReturnAnalysis.returnsOnAllPaths(stmt);
        }
        return false;
    }
    private static returnsOnAllPaths(stmt: StatementNode): boolean {
        if (stmt instanceof ReturnStatement) {
            return true;
        }
        if (stmt instanceof ThrowStatement) {
            return true;
        }
        if (stmt instanceof BreakStatement) {
            return false;
        }
        if (stmt instanceof ContinueStatement) {
            return false;
        }
        if (stmt instanceof Block) {
            return ReturnAnalysis.blockReturns(stmt.statements);
        }
        if (stmt instanceof IfStatement) {
            const branch = stmt.elseBranch;
            if (branch === null) {
                return false;
            }
            if (!ReturnAnalysis.returnsOnAllPaths(stmt.thenBlock)) {
                return false;
            }
            if (branch instanceof ElseIfBranch) {
                return ReturnAnalysis.returnsOnAllPaths(branch.value);
            }
            return ReturnAnalysis.returnsOnAllPaths((branch as ElseBlockBranch).value);
        }
        if (stmt instanceof TryStatement) {
            return ReturnAnalysis.returnsOnAllPaths(stmt.tryBlock)
                && ReturnAnalysis.returnsOnAllPaths(stmt.catchBlock);
        }
        if (stmt instanceof WhileStatement) {
            return ReturnAnalysis.isLiteralTrue(stmt.condition)
                && ReturnAnalysis.returnsOnAllPaths(stmt.body)
                && !ReturnAnalysis.containsBreak(stmt.body);
        }
        return false;
    }
    static returnsViaReturnBlock(block: Block): boolean {
        return ReturnAnalysis.blockReturnsViaReturn(block.statements);
    }
    static returnsViaReturnStmt(stmt: StatementNode): boolean {
        return ReturnAnalysis.returnsOnAllPathsViaReturn(stmt);
    }
    static tryCatchFallthroughs(block: Block): TryStatement[] {
        const out: TryStatement[] = [];
        ReturnAnalysis.collectTryCatchFallthroughs(block.statements, out);
        return out;
    }
    private static collectTryCatchFallthroughs(stmts: StatementNode[], out: TryStatement[]): void {
        for (let i = 0; i < stmts.length; i++) {
            const stmt = stmts[i];
            ReturnAnalysis.collectStatementFallthroughs(stmt, out);
            if (ReturnAnalysis.cannotCompleteNormally(stmt)) {
                return;
            }
        }
    }
    private static collectStatementFallthroughs(stmt: StatementNode, out: TryStatement[]): void {
        if (stmt instanceof Block) {
            ReturnAnalysis.collectTryCatchFallthroughs(stmt.statements, out);
            return;
        }
        if (stmt instanceof IfStatement) {
            ReturnAnalysis.collectTryCatchFallthroughs(stmt.thenBlock.statements, out);
            const branch = stmt.elseBranch;
            if (branch !== null) {
                if (branch instanceof ElseIfBranch) {
                    ReturnAnalysis.collectStatementFallthroughs(branch.value, out);
                }
                else {
                    ReturnAnalysis.collectTryCatchFallthroughs((branch as ElseBlockBranch).value.statements, out);
                }
            }
            return;
        }
        if (stmt instanceof TryStatement) {
            if (ReturnAnalysis.returnsViaReturnBlock(stmt.tryBlock)
                && !ReturnAnalysis.returnsOnAllPaths(stmt.catchBlock)) {
                out.push(stmt);
            }
            ReturnAnalysis.collectTryCatchFallthroughs(stmt.tryBlock.statements, out);
            ReturnAnalysis.collectTryCatchFallthroughs(stmt.catchBlock.statements, out);
            return;
        }
        if (stmt instanceof WhileStatement) {
            ReturnAnalysis.collectTryCatchFallthroughs(stmt.body.statements, out);
            return;
        }
        if (stmt instanceof ForOfStatement) {
            ReturnAnalysis.collectTryCatchFallthroughs(stmt.body.statements, out);
        }
    }
    private static returnsOnAllPathsViaReturn(stmt: StatementNode): boolean {
        if (stmt instanceof ReturnStatement) {
            return true;
        }
        if (stmt instanceof ThrowStatement) {
            return false;
        }
        if (stmt instanceof BreakStatement) {
            return false;
        }
        if (stmt instanceof ContinueStatement) {
            return false;
        }
        if (stmt instanceof Block) {
            return ReturnAnalysis.blockReturnsViaReturn(stmt.statements);
        }
        if (stmt instanceof IfStatement) {
            const branch = stmt.elseBranch;
            if (branch === null) {
                return false;
            }
            if (!ReturnAnalysis.returnsOnAllPathsViaReturn(stmt.thenBlock)) {
                return false;
            }
            if (branch instanceof ElseIfBranch) {
                return ReturnAnalysis.returnsOnAllPathsViaReturn(branch.value);
            }
            return ReturnAnalysis.returnsOnAllPathsViaReturn((branch as ElseBlockBranch).value);
        }
        if (stmt instanceof TryStatement) {
            return ReturnAnalysis.returnsOnAllPathsViaReturn(stmt.tryBlock)
                && ReturnAnalysis.returnsOnAllPathsViaReturn(stmt.catchBlock);
        }
        if (stmt instanceof WhileStatement) {
            return ReturnAnalysis.isLiteralTrue(stmt.condition)
                && ReturnAnalysis.returnsOnAllPathsViaReturn(stmt.body)
                && !ReturnAnalysis.containsBreak(stmt.body);
        }
        return false;
    }
    private static blockReturnsViaReturn(stmts: StatementNode[]): boolean {
        for (let i = 0; i < stmts.length; i++) {
            const stmt = stmts[i];
            if (!ReturnAnalysis.cannotCompleteNormally(stmt)) {
                continue;
            }
            return ReturnAnalysis.returnsOnAllPathsViaReturn(stmt);
        }
        return false;
    }
    static cannotCompleteNormally(stmt: StatementNode): boolean {
        if (stmt instanceof ReturnStatement) {
            return true;
        }
        if (stmt instanceof ThrowStatement) {
            return true;
        }
        if (stmt instanceof BreakStatement) {
            return true;
        }
        if (stmt instanceof ContinueStatement) {
            return true;
        }
        if (stmt instanceof Block) {
            return ReturnAnalysis.blockCannotComplete(stmt.statements);
        }
        if (stmt instanceof IfStatement) {
            const branch = stmt.elseBranch;
            if (branch === null) {
                return false;
            }
            if (!ReturnAnalysis.cannotCompleteNormally(stmt.thenBlock)) {
                return false;
            }
            if (branch instanceof ElseIfBranch) {
                return ReturnAnalysis.cannotCompleteNormally(branch.value);
            }
            return ReturnAnalysis.cannotCompleteNormally((branch as ElseBlockBranch).value);
        }
        if (stmt instanceof TryStatement) {
            return ReturnAnalysis.cannotCompleteNormally(stmt.tryBlock)
                && ReturnAnalysis.cannotCompleteNormally(stmt.catchBlock);
        }
        if (stmt instanceof WhileStatement) {
            return ReturnAnalysis.isLiteralTrue(stmt.condition)
                && ReturnAnalysis.cannotCompleteNormally(stmt.body)
                && !ReturnAnalysis.containsBreak(stmt.body);
        }
        return false;
    }
    private static blockCannotComplete(stmts: StatementNode[]): boolean {
        for (let i = 0; i < stmts.length; i++) {
            if (ReturnAnalysis.cannotCompleteNormally(stmts[i])) {
                return true;
            }
        }
        return false;
    }
    private static isLiteralTrue(expression: ExpressionNode): boolean {
        if (expression instanceof LiteralExpr) {
            const literal = expression as LiteralExpr;
            if (literal.value instanceof BooleanLiteral) {
                return (literal.value as BooleanLiteral).value;
            }
        }
        return false;
    }
    private static containsBreak(stmt: StatementNode): boolean {
        if (stmt instanceof BreakStatement) {
            return true;
        }
        if (stmt instanceof Block) {
            for (let i = 0; i < stmt.statements.length; i++) {
                const child = stmt.statements[i];
                if (ReturnAnalysis.containsBreak(child)) {
                    return true;
                }
                if (ReturnAnalysis.cannotCompleteNormally(child)) {
                    return false;
                }
            }
            return false;
        }
        if (stmt instanceof IfStatement) {
            if (ReturnAnalysis.containsBreak(stmt.thenBlock)) {
                return true;
            }
            const branch = stmt.elseBranch;
            if (branch === null) {
                return false;
            }
            if (branch instanceof ElseIfBranch) {
                return ReturnAnalysis.containsBreak(branch.value);
            }
            return ReturnAnalysis.containsBreak((branch as ElseBlockBranch).value);
        }
        if (stmt instanceof TryStatement) {
            return ReturnAnalysis.containsBreak(stmt.tryBlock)
                || ReturnAnalysis.containsBreak(stmt.catchBlock);
        }
        return false;
    }
}
