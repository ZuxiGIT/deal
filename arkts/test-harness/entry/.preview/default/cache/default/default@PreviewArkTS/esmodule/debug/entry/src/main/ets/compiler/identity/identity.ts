// Identity carriers — port of deal.identity (CanonicalModuleIdentity,
// CanonicalClassIdentity, ProjectModuleIdentity). Pure carrier shapes; the
// module-identity layer owns resolution.
export class CanonicalModuleIdentity {
    readonly kind: string;
    constructor(kind: string) {
        this.kind = kind;
    }
    equals(other: CanonicalModuleIdentity): boolean {
        return false;
    }
}
export class ProjectModuleIdentity {
    readonly configuredRootText: string;
    readonly normalizedRootPath: string;
    readonly relativeModuleComponents: string[];
    constructor(configuredRootText: string, normalizedRootPath: string, relativeModuleComponents: string[]) {
        if (configuredRootText === null) {
            throw new Error('configuredRootText');
        }
        if (normalizedRootPath === null) {
            throw new Error('normalizedRootPath');
        }
        if (relativeModuleComponents === null) {
            throw new Error('relativeModuleComponents');
        }
        this.configuredRootText = configuredRootText;
        this.normalizedRootPath = normalizedRootPath;
        this.relativeModuleComponents = relativeModuleComponents.slice();
    }
    equals(other: ProjectModuleIdentity): boolean {
        if (other === this) {
            return true;
        }
        if (other === null) {
            return false;
        }
        if (this.configuredRootText !== other.configuredRootText
            || this.normalizedRootPath !== other.normalizedRootPath
            || this.relativeModuleComponents.length !== other.relativeModuleComponents.length) {
            return false;
        }
        for (let i = 0; i < this.relativeModuleComponents.length; i++) {
            if (this.relativeModuleComponents[i] !== other.relativeModuleComponents[i]) {
                return false;
            }
        }
        return true;
    }
}
export class ModuleIdentityProject extends CanonicalModuleIdentity {
    readonly projectIdentity: ProjectModuleIdentity;
    constructor(projectIdentity: ProjectModuleIdentity) {
        super('project');
        if (projectIdentity === null) {
            throw new Error('projectIdentity');
        }
        this.projectIdentity = projectIdentity;
    }
    equals(other: CanonicalModuleIdentity): boolean {
        return other instanceof ModuleIdentityProject
            && this.projectIdentity.equals((other as ModuleIdentityProject).projectIdentity);
    }
}
export class ModuleIdentityExternal extends CanonicalModuleIdentity {
    readonly rawImportSpecifier: string;
    constructor(rawImportSpecifier: string) {
        super('external');
        if (rawImportSpecifier === null) {
            throw new Error('rawImportSpecifier');
        }
        this.rawImportSpecifier = rawImportSpecifier;
    }
    equals(other: CanonicalModuleIdentity): boolean {
        return other instanceof ModuleIdentityExternal
            && this.rawImportSpecifier === (other as ModuleIdentityExternal).rawImportSpecifier;
    }
}
export class ModuleIdentityBuiltin extends CanonicalModuleIdentity {
    static readonly INSTANCE: ModuleIdentityBuiltin = new ModuleIdentityBuiltin();
    private constructor() {
        super('builtin');
    }
    equals(other: CanonicalModuleIdentity): boolean {
        return other instanceof ModuleIdentityBuiltin;
    }
}
export class CanonicalClassIdentity {
    readonly moduleIdentity: CanonicalModuleIdentity;
    readonly className: string;
    constructor(moduleIdentity: CanonicalModuleIdentity, className: string) {
        if (moduleIdentity === null) {
            throw new Error('moduleIdentity');
        }
        if (className === null) {
            throw new Error('className');
        }
        this.moduleIdentity = moduleIdentity;
        this.className = className;
    }
    equals(other: CanonicalClassIdentity): boolean {
        if (other === this) {
            return true;
        }
        if (other === null) {
            return false;
        }
        return this.className === other.className
            && this.moduleIdentity.equals(other.moduleIdentity);
    }
}
