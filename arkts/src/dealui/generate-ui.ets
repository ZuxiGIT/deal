// generate-ui — the Deal UI generation entry (port of UiSourceGenerator +
// the UiDumpMain parity surface): parse the view/deal/pack, check, generate
// the session source, and print the canonical dump.

import { UiParser } from './parser';
import { UiChecker } from './checker';
import { UiDealGenerator, GeneratedOutput } from './generator';
import { CheckedProgram, PackModule, ViewModule } from './model';
import { UiDiagnostic } from './diagnostic';
import { InspectionDiagnostics } from './inspection-diagnostics';
import { UiCheckedSource } from './checked-source';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { UiRendererProps } from './renderer-props';
import { UiViewFlow } from './checked-expression';

export function inspectUiWire(viewPath: string, viewSource: string, dealPath: string,
                              dealSource: string, packSpecifier: string, packSource: string,
                              framework: Map<string, string>): string {
  const diagnostics = new InspectionDiagnostics();
  let internalError: string | null = null;
  try {
    const views = UiParser.inspectViews(viewPath, viewSource, diagnostics).module;
    const checker = new UiChecker();
    const deal = checker.inspectDeal(dealPath, dealSource, diagnostics);
    let pack: PackModule | null = null;
    try {
      pack = UiParser.parsePack(dealPath + '.pack', packSource);
    } catch (error) {
      if (!(error instanceof UiDiagnostic)) {
        throw error as Error;
      }
      diagnostics.ui(error.file === '<source>'
        ? new UiDiagnostic(error.code, error.message, dealPath + '.pack', error.line,
          error.column, error.expected, error.actual, error.endLine, error.endColumn,
          error.repairArtifact) : error);
    }
    if (views !== null && deal !== null && pack !== null) {
      const packs = new Map<string, PackModule>();
      packs.set(packSpecifier, pack);
      checker.diagnose(viewPath, views, dealPath, deal, packs, diagnostics,
        diagnostics.diagnostics.length > 0);
    }
  } catch (error) {
    internalError = error instanceof Error ? error.message : String(error);
  }
  return '{"diagnostics":' + JSON.stringify(diagnostics.diagnostics)
    + ',"internalError":' + JSON.stringify(internalError)
    + ',"truncated":' + diagnostics.truncated + '}';
}

export class GeneratedResult {
  readonly source: string;
  readonly augmentation: string;
  readonly checked: CheckedProgram;

  constructor(source: string, augmentation: string, checked: CheckedProgram) {
    this.source = source;
    this.augmentation = augmentation;
    this.checked = checked;
  }
}

export function generateUi(viewPath: string, viewSource: string, dealPath: string,
                           dealSource: string, packSpecifier: string, packSource: string,
                           framework: Map<string, string>): GeneratedResult {
  const checked = checkUi(viewPath, viewSource, dealPath, dealSource, packSpecifier, packSource);
  const generated = new UiDealGenerator(checked, framework).generateSession();
  return new GeneratedResult(generated.source, generated.appAugmentation, checked);
}

// Complete caller-supplied source closure, including declaration files and
// framework modules. Framework names select the same bytes checked by core.
// For a declaration constructed by the entry, supply its import spelling
// from that entry (source id -> specifier), not from the originating module.
// Use the same external specifiers when compiling the generated source.
// A complete specifier -> source ID declaration inventory opts into the JVM
// bridge digest. It may include declarations the generated entry never imports.
// Session bridges, structured renderer props and typed events are independent,
// default-off opt-ins. The latter two use the sibling application import and
// the exact declaration keys above as pack import targets.
export class UiGenerationSources {
  readonly sources: Map<string, string>;
  readonly importTargets: Map<string, Map<string, string>>;
  readonly frameworkModules: Map<string, string>;
  readonly entryDeclarationSpecifiers: Map<string, string>;
  readonly sessionBridges: boolean;
  readonly structuredRendererProps: boolean;
  readonly typedEvents: boolean;
  private readonly declarationFiles: Map<string, string> | null;

  constructor(sources: Map<string, string>, importTargets: Map<string, Map<string, string>>,
              frameworkModules: Map<string, string>, entryDeclarationSpecifiers: Map<string, string>,
              declarationFiles: Map<string, string> | null = null, sessionBridges: boolean = false,
              structuredRendererProps: boolean = false, typedEvents: boolean = false) {
    this.sessionBridges = sessionBridges;
    this.structuredRendererProps = structuredRendererProps;
    this.typedEvents = typedEvents;
    this.sources = new Map<string, string>(sources);
    this.importTargets = new Map<string, Map<string, string>>();
    importTargets.forEach((targets: Map<string, string>, path: string) => {
      this.importTargets.set(path, new Map<string, string>(targets));
    });
    this.frameworkModules = new Map<string, string>(frameworkModules);
    this.entryDeclarationSpecifiers = new Map<string, string>(entryDeclarationSpecifiers);
    this.declarationFiles = declarationFiles === null ? null : new Map<string, string>(declarationFiles);
    const specifiers = new Set<string>();
    this.entryDeclarationSpecifiers.forEach((specifier: string, id: string) => {
      if (!id.endsWith('.d.deal') || !this.sources.has(id) || specifier.length === 0
          || specifiers.has(specifier)) {
        throw new Error('Invalid supplied entry declaration import: ' + id);
      }
      specifiers.add(specifier);
    });
    if (this.declarationFiles !== null) {
      const seen = new Set<string>();
      this.declarationFiles.forEach((file: string, specifier: string) => {
        if (specifier.length === 0 || !file.endsWith('.d.deal') || !this.sources.has(file) || seen.has(file)) {
          throw new Error('Invalid supplied schema declaration: ' + specifier);
        }
        seen.add(file);
      });
      this.sources.forEach((source: string, file: string) => {
        if (file.endsWith('.d.deal') && !seen.has(file)) {
          throw new Error('Missing supplied schema declaration: ' + file);
        }
      });
      this.entryDeclarationSpecifiers.forEach((specifier: string, file: string) => {
        if (this.declarationFiles?.get(specifier) !== file) {
          throw new Error('Inconsistent supplied schema declaration: ' + specifier);
        }
      });
    }
  }

  schemaDeclarations(checked: UiCheckedSource): Map<string, string> | null {
    const files = this.declarationFiles;
    if (files === null) return null;
    // An exact external key must name the same provider in the digest and in
    // the checked closure. Ordinary relative edges still use caller resolution.
    if (files.size !== 0) {
      for (const importer of this.sources.keys()) {
        for (const imported of checked.imports(importer)) {
          const expected = files.get(imported.specifier);
          if (expected !== undefined && expected !== imported.target) {
            throw new Error('Inconsistent schema declaration import: ' + importer + ' -> ' + imported.specifier);
          }
        }
      }
    }
    const declarations = new Map<string, string>();
    files.forEach((file: string, specifier: string) => {
      const source = this.sources.get(file);
      if (source === undefined) throw new Error('Missing supplied schema declaration: ' + file);
      declarations.set(specifier, source);
    });
    return declarations;
  }
}

export class CheckedGenerationResult {
  readonly generated: GeneratedResult | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(generated: GeneratedResult | null, diagnostics: CompilerDiagnostic[]) {
    this.generated = generated;
    this.diagnostics = diagnostics.slice();
  }
}

export function generateUiChecked(viewPath: string, viewSource: string, dealPath: string,
                                  packSpecifier: string, packSource: string,
                                  context: UiGenerationSources): CheckedGenerationResult {
  const sources = context.sources;
  const dealSource: string | undefined = sources.get(dealPath);
  if (dealSource === undefined || dealPath.endsWith('.d.deal')) {
    throw new Error('Missing supplied application source: ' + dealPath);
  }
  const views = UiParser.parseViews(viewPath, viewSource);
  const pack = UiParser.parsePack(dealPath + '.pack', packSource);
  if (context.structuredRendererProps || context.typedEvents) UiRendererProps.validatePackFields(pack);
  const legacyChecked = context.structuredRendererProps ? null : checkUiModules(viewPath, views, dealPath, dealSource, packSpecifier, pack, context.typedEvents);
  const rawFramework = UiDealGenerator.frameworkFromSources(sources, context.frameworkModules);
  // The raw inventory remains authoritative for the UI parser and digest;
  // core checking sees the standard directive-masked text.
  const parserSources = new Map<string, string>();
  sources.forEach((source: string, path: string) => {
    parserSources.set(path, UiChecker.parserSource(source));
  });
  const strictFramework = context.sessionBridges || context.structuredRendererProps || context.typedEvents;
  if (strictFramework) {
    // The legacy directive mask is textual: it can also match template text.
    // Require exact raw/parser equality for every selected framework unit.
    context.frameworkModules.forEach((id: string, name: string) => {
      const raw = rawFramework.get(name);
      if (raw !== undefined && raw !== parserSources.get(id)) {
        throw new Error('Unsupported masked framework source: ' + id);
      }
    });
  }
  const result = UiCheckedSource.check(parserSources, context.importTargets);
  if (result.context === null) return new CheckedGenerationResult(null, result.diagnostics);
  const flow = context.structuredRendererProps ? new UiViewFlow(dealPath, parserSources, context.importTargets, result.context) : null;
  const checked = legacyChecked ?? checkUiModules(viewPath, views, dealPath, dealSource, packSpecifier, pack, context.typedEvents, flow);
  const framework = strictFramework
    ? UiDealGenerator.frameworkFromCheckedSource(result.context, context.frameworkModules) : rawFramework;
  if (!strictFramework) {
    UiDealGenerator.validateFrameworkImports(framework, context.frameworkModules, result.context);
  }
  const declarations = context.schemaDeclarations(result.context);
  const schemaDigest = declarations === null ? null : result.context.schemaDigest(dealPath,
    checked.rootStateType, declarations, checked.metadata.packDigests);
  const renderer = context.structuredRendererProps || context.typedEvents ? new UiRendererProps(checked, views, pack, result.context,
    parserSources, context.importTargets, context.frameworkModules, context.entryDeclarationSpecifiers,
    './' + UiDealGenerator.moduleName(dealPath), context.typedEvents, context.structuredRendererProps, flow) : null;
  const generated = new UiDealGenerator(checked, framework).generateCheckedSession(result.context,
    context.entryDeclarationSpecifiers, schemaDigest, context.sessionBridges ? context.frameworkModules : null, renderer);
  return new CheckedGenerationResult(new GeneratedResult(generated.source,
    generated.appAugmentation, checked), result.diagnostics);
}

function checkUi(viewPath: string, viewSource: string, dealPath: string,
                 dealSource: string, packSpecifier: string, packSource: string): CheckedProgram {
  const views = UiParser.parseViews(viewPath, viewSource);
  const pack: PackModule = UiParser.parsePack(dealPath + '.pack', packSource);
  return checkUiModules(viewPath, views, dealPath, dealSource, packSpecifier, pack);
}

function checkUiModules(viewPath: string, views: ViewModule, dealPath: string,
                        dealSource: string, packSpecifier: string, pack: PackModule,
                        typedEvents: boolean = false, flow: UiViewFlow | null = null): CheckedProgram {
  const packs = new Map<string, PackModule>();
  packs.set(packSpecifier, pack);
  const checker = new UiChecker(typedEvents, flow);
  return checker.check(viewPath, views, dealPath,
    checker.parseDeal(dealPath, dealSource), packs);
}

// The UiFacade wire document: the native generateUi NAPI's result shape
// ({source, augmentation, checked, diagnostics, internalError}).
export function generateUiWire(viewPath: string, viewSource: string, dealPath: string,
                               dealSource: string, packSpecifier: string, packSource: string,
                               framework: Map<string, string>): string {
  try {
    const result = generateUi(viewPath, viewSource, dealPath, dealSource, packSpecifier,
      packSource, framework);
    const checked = result.checked;
    const checkedDoc = '{"title":' + JSON.stringify(checked.title)
      + ',"rootStateType":' + JSON.stringify(checked.rootStateType)
      + ',"reachableInputActions":' + JSON.stringify(checked.metadata.reachableInputActions)
      + ',"effectCompletionActions":'
      + JSON.stringify(checked.metadata.effectCompletionActions)
      + ',"usedComponents":' + JSON.stringify(checked.metadata.usedComponents)
      + ',"componentCapabilities":'
      + JSON.stringify(UiDumpEntry.mapObject(checked.metadata.componentCapabilities))
      + ',"packVersions":' + JSON.stringify(UiDumpEntry.mapObject(
        checked.metadata.packVersions))
      + ',"packDigests":' + JSON.stringify(UiDumpEntry.mapObject(
        checked.metadata.packDigests)) + '}';
    return '{"source":' + JSON.stringify(result.source) + ',"augmentation":'
      + JSON.stringify(result.augmentation) + ',"checked":' + checkedDoc
      + ',"diagnostics":[],"internalError":null}';
  } catch (error) {
    if (error instanceof UiDiagnostic) {
      const failure = error as UiDiagnostic;
      const diag = '{"code":' + JSON.stringify(failure.code) + ',"severity":"error",'
        + '"message":' + JSON.stringify(failure.message) + ',"range":{"file":'
        + JSON.stringify(failure.file) + ',"startLine":' + failure.line
        + ',"startColumn":' + failure.column + ',"endLine":' + failure.endLine
        + ',"endColumn":' + failure.endColumn + '},"expected":'
        + JSON.stringify(failure.expected) + ',"actual":' + JSON.stringify(failure.actual)
        + ',"repairArtifact":' + JSON.stringify(failure.repairArtifact)
        + ',"notes":[]}';
      return '{"source":null,"augmentation":null,"checked":null,"diagnostics":['
        + diag + '],"internalError":null}';
    }
    return '{"source":null,"augmentation":null,"checked":null,"diagnostics":[],'
      + '"internalError":' + JSON.stringify(error instanceof Error
        ? error.message : String(error)) + '}';
  }
}

// The canonical parity dump (byte-identical to the JVM's UiDumpMain).
export function generateUiDump(viewPath: string, viewSource: string, dealPath: string,
                               dealSource: string, packSpecifier: string, packSource: string,
                               framework: Map<string, string>): string {
  try {
    const result = generateUi(viewPath, viewSource, dealPath, dealSource, packSpecifier,
      packSource, framework);
    const checked = result.checked;
    let out = '==SOURCE==\n';
    out += result.source;
    out += '==AUGMENTATION==\n';
    out += result.augmentation;
    out += '==CHECKED==\n';
    out += 'title=' + checked.title + '\n';
    out += 'rootStateType=' + checked.rootStateType + '\n';
    out += 'reachableInputActions='
      + UiDumpEntry.javaListText(checked.metadata.reachableInputActions) + '\n';
    out += 'effectCompletionActions='
      + UiDumpEntry.javaListText(checked.metadata.effectCompletionActions) + '\n';
    out += 'usedComponents=' + UiDumpEntry.javaListText(checked.metadata.usedComponents)
      + '\n';
    out += 'componentCapabilities='
      + UiDumpEntry.javaMapText(checked.metadata.componentCapabilities) + '\n';
    out += 'packVersions=' + UiDumpEntry.javaMapText(checked.metadata.packVersions)
      + '\n';
    out += 'packDigests=' + UiDumpEntry.javaMapText(checked.metadata.packDigests) + '\n';
    out += '==DIAGNOSTICS==\n0\n';
    return out;
  } catch (error) {
    if (error instanceof UiDiagnostic) {
      const failure = error as UiDiagnostic;
      return '==DIAGNOSTIC==\n' + failure.code + '\n' + failure.message + '\n'
        + failure.file + '\n' + failure.line + ':' + failure.column + ' '
        + failure.endLine + ':' + failure.endColumn + '\n';
    }
    return '==ERROR==\n' + (error instanceof Error ? error.message : String(error)) + '\n';
  }
}

export class UiDumpEntry {
  static mapObject(map: Map<string, string>): Object {
    const result: Record<string, string> = {};
    map.forEach((value: string, key: string) => {
      result[key] = value;
    });
    return result;
  }

  // The Java List.toString() spelling: [a, b, c].
  static javaListText(values: string[]): string {
    return '[' + values.join(', ') + ']';
  }

  // The Java LinkedHashMap.toString() spelling: {k=v, k2=v2}.
  static javaMapText(map: Map<string, string>): string {
    const entries: string[] = [];
    map.forEach((value: string, key: string) => {
      entries.push(key + '=' + value);
    });
    return '{' + entries.join(', ') + '}';
  }
}
