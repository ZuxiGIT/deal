// Host tooling only: erase ArkTS's TypeScript-compatible syntax so the same
// compiler algorithms can be exercised by Node. This is not an Ark runtime
// test and is never bundled into messenger or used as a runtime fallback.
const fs = require('node:fs');
const path = require('node:path');
const Module = require('node:module');
const candidates = [process.env.DEAL_TYPESCRIPT,
  process.env.OHOS_SDK && path.join(process.env.OHOS_SDK, 'ets/dynamic/build-tools/ets-loader/node_modules/typescript'),
  '/home/huawei/ohos/arkts_agent_kit/.generated/arkweb-build/download-26-beta/command_line_tools/ohpm/node_modules/typescript',
].filter(Boolean);
let ts;
try { ts = require('typescript'); } catch (error) {
  if (error.code !== 'MODULE_NOT_FOUND') throw error;
  const location = candidates.find(candidate => fs.existsSync(candidate));
  if (!location) throw Error('Set DEAL_TYPESCRIPT to the TypeScript package used by the SDK');
  ts = require(location);
}
const source = path.join(__dirname, 'src') + path.sep;
function transpileSource(text, filename) {
  const output = ts.transpileModule(text, {
    fileName: filename.replace(/\.ets$/, '.ts'), reportDiagnostics: true,
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS, useDefineForClassFields: false },
  });
  const errors = (output.diagnostics || []).filter(d => d.category === ts.DiagnosticCategory.Error);
  if (errors.length) throw Error(ts.formatDiagnosticsWithColorAndContext(errors, {
    getCanonicalFileName: file => file, getCurrentDirectory: () => process.cwd(), getNewLine: () => '\n',
  }));
  return output.outputText;
}
Module._extensions['.ets'] = (mod, filename) => {
  if (!filename.startsWith(source)) throw Error('Host loader is limited to the canonical compiler: ' + filename);
  mod._compile(transpileSource(fs.readFileSync(filename, 'utf8'), filename), filename);
};
module.exports = { transpileSource };
