import { ClassField, NamedType } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import type { Span } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import { CanonicalClassIdentity, ModuleIdentityBuiltin } from "@bundle:dev.deal.harness/entry/ets/compiler/identity/identity";
import { TypeString } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
import type { DealType } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
export class BuiltinErrorField {
    readonly declaration: ClassField;
    readonly type: DealType;
    constructor(declaration: ClassField, type: DealType) {
        if (declaration === null) {
            throw new Error('declaration must not be null');
        }
        if (type === null) {
            throw new Error('type must not be null');
        }
        this.declaration = declaration;
        this.type = type;
    }
    name(): string {
        return this.declaration.name;
    }
    required(): boolean {
        return !this.declaration.optional;
    }
}
export class BuiltinErrorDeclaration {
    readonly identity: CanonicalClassIdentity;
    readonly fields: BuiltinErrorField[];
    constructor(identity: CanonicalClassIdentity, fields: BuiltinErrorField[]) {
        if (identity === null) {
            throw new Error('identity must not be null');
        }
        if (fields === null) {
            throw new Error('fields must not be null');
        }
        this.identity = identity;
        this.fields = fields.slice();
    }
    static intrinsicIdentity(): CanonicalClassIdentity {
        return new CanonicalClassIdentity(ModuleIdentityBuiltin.INSTANCE, 'Error');
    }
    static synthesized(span: Span): BuiltinErrorDeclaration {
        if (span === null) {
            throw new Error('span must not be null');
        }
        return new BuiltinErrorDeclaration(BuiltinErrorDeclaration.intrinsicIdentity(), [
            new BuiltinErrorField(new ClassField(span, 'code', false, false, new NamedType(span, 'string')), TypeString.INSTANCE),
            new BuiltinErrorField(new ClassField(span, 'message', false, false, new NamedType(span, 'string')), TypeString.INSTANCE)
        ]);
    }
}
