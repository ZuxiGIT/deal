// generate-ui — the Deal UI generation entry (port of UiSourceGenerator +
// the UiDumpMain parity surface): parse the view/deal/pack, check, generate
// the session source, and print the canonical dump.

import { UiParser } from './parser';
import { UiChecker } from './checker';
import { UiDealGenerator, GeneratedOutput } from './generator';
import { CheckedProgram, PackModule } from './model';
import { UiDiagnostic } from './diagnostic';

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
