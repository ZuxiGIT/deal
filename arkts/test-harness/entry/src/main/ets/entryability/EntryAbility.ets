// On-device DEAL compiler parity harness. Runs one compiler dump command and
// streams the result to hilog (one `DEAL|`-prefixed line per output line) so
// the host can capture it, since the app's el2 sandbox is not reachable from
// hdc. The result is also written to filesDir/output.txt for debugging.
//
// Intent parameters (passed via `aa start --ps key value`):
//   cmd    lex | parse | check      (default: check)
//   code   inline .deal source text (preferred; fallback below)
//   source source file name under filesDir (used only when code is absent)

import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import fs from '@ohos.file.fs';
import util from '@ohos.util';

import { runCommand } from '../compiler/main';

const OUTPUT_NAME: string = 'output.txt';

function paramString(params: Record<string, Object> | undefined, key: string, fallback: string): string {
  if (params === undefined) {
    return fallback;
  }
  const value = params[key];
  return typeof value === 'string' && value.length > 0 ? value as string : fallback;
}

function decodeBase64(b64: string): string {
  const helper = new util.Base64Helper();
  const bytes = helper.decodeSync(b64);
  return util.TextDecoder.create('utf-8').decodeToString(bytes);
}

function writeText(path: string, text: string): void {
  const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, text);
  fs.closeSync(file);
}

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void {
    const cmd = paramString(want.parameters, 'cmd', 'check');
    const code64 = paramString(want.parameters, 'code64', '');
    const code = paramString(want.parameters, 'code', '');
    const sourceName = paramString(want.parameters, 'source', 'input.deal');
    const rootDir = paramString(want.parameters, 'root', '');
    const host64 = paramString(want.parameters, 'host64', '');

    let output: string;
    try {
      let source: string;
      if (code64.length > 0) {
        source = decodeBase64(code64);
      } else if (code.length > 0) {
        source = code;
      } else {
        source = fs.readTextSync(this.context.filesDir + '/' + sourceName);
      }
      const hostDecls = host64.length > 0 ? decodeBase64(host64) : '';
      output = runCommand([cmd, sourceName, source, rootDir, hostDecls]);
    } catch (error) {
      output = 'ERROR: ' + (error instanceof Error ? error.message : String(error));
    }

    try {
      writeText(this.context.filesDir + '/' + OUTPUT_NAME, output);
    } catch (error) {
      console.error('deal-harness: failed to write output: '
        + (error instanceof Error ? error.message : String(error)));
    }

    let text = output;
    if (text.length > 0 && text.endsWith('\n')) {
      text = text.substring(0, text.length - 1);
    }
    const lines = text.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (line.length <= 1500) {
        console.log('DEAL|' + line);
        continue;
      }
      console.log('DEAL|' + line.substring(0, 1500));
      for (let off = 1500; off < line.length; off += 1500) {
        console.log('DEAL+|' + line.substring(off, Math.min(off + 1500, line.length)));
      }
    }

    this.context.terminateSelf();
  }
}
