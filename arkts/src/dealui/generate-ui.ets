// generate-ui — the Deal UI generation entry (port of UiSourceGenerator +
// the UiDumpMain parity surface): parse the view/deal/pack, check, generate
// the session source, and print the canonical dump.

import { UiParser } from './parser';
import { UiChecker } from './checker';
import { UiDealGenerator, GeneratedOutput } from './generator';
import { CheckedProgram, PackModule } from './model';
import { UiDiagnostic } from './diagnostic';
import { InspectionDiagnostics } from './inspection-diagnostics';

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
  const views = UiParser.parseViews(viewPath, viewSource);
  const pack: PackModule = UiParser.parsePack(dealPath + '.pack', packSource);
  const packs = new Map<string, PackModule>();
  packs.set(packSpecifier, pack);
  const checker = new UiChecker();
  const checked = checker.check(viewPath, views, dealPath,
    checker.parseDeal(dealPath, dealSource), packs);
  const generated = new UiDealGenerator(checked, framework).generateSession();
  return new GeneratedResult(generated.source, generated.appAugmentation, checked);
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
