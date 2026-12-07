const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
if (!process.env.OHOS_SDK) throw Error('Set OHOS_SDK to the SDK root containing ets/dynamic');
const ets = path.join(path.resolve(process.env.OHOS_SDK), 'ets/dynamic');
const loader = path.join(ets, 'build-tools/ets-loader');
const ts = require(path.join(loader, 'node_modules/typescript'));
const api = ts.ArkTSLinter_1_1;
if (!api) throw Error('The selected SDK does not expose the ArkTS 1.1 linter');
const harness = path.join(root, 'test-harness/entry/src/main/ets');
const packaged = path.join(harness, 'compiler') + path.sep;
const files = [
  ...ts.sys.readDirectory(path.join(root, 'src'), ['.ets']),
  ...ts.sys.readDirectory(harness, ['.ets']).filter(file => !file.startsWith(packaged)),
];
if (files.length === 0) throw Error('No compiler or harness sources found');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-sdk-lint-'));
try {
  const options = {
    target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS, strictNullChecks: true,
    baseUrl: ets,
    paths: { '@ohos.*': ['api/@ohos.*'], '@kit.*': ['kits/@kit.*'], '@arkts.*': ['arkts/@arkts.*'] },
    incremental: true, composite: false, noEmit: true, compatibleSdkVersion: 12,
    compatibleSdkVersionStage: 'beta1', etsLoaderPath: loader, tsImportSendableEnable: true,
    tsBuildInfoFile: path.join(work, 'lint.tsbuildinfo'),
  };
  const probe = path.join(work, 'probe.ets');
  fs.writeFileSync(probe, 'export class LintProbe { constructor(public forbidden: number) {} }\n');
  const builder = ts.createIncrementalProgram({ rootNames: [...files, probe], options });
  const diagnostics = api.runArkTSLinter(builder, undefined, undefined, 'ArkTS_1_1');
  const program = builder.getProgram();
  api.LinterConfig.initStatic();
  api.TypeScriptLinter.initGlobals(options);
  const expected = new Set(files);
  const checked = new Set();
  let probeChecked = false;
  for (const file of program.getSourceFiles()) {
    if (file.isDeclarationFile || (!expected.has(file.fileName) && file.fileName !== probe)) continue;
    api.TypeScriptLinter.initStatic();
    const linter = new api.TypeScriptLinter(file, program, true, new Map());
    api.setTypeChecker(api.TypeScriptLinter.tsTypeChecker);
    api.setMixCompile(false);
    linter.lint();
    const problems = api.TypeScriptLinter.problemsInfos;
    if (file.fileName === probe) {
      if (!problems.some(problem => problem.problem === 'ParameterProperties')) {
        throw Error('SDK linter did not reject the constructor-property positive control');
      }
      probeChecked = true;
    } else {
      diagnostics.push(...problems.map(problem => api.translateDiag(file, problem)));
      checked.add(file.fileName);
    }
  }
  if (!probeChecked || [...expected].some(file => !checked.has(file))) {
    throw Error('SDK linter did not check every compiler and harness source');
  }
  const local = diagnostics.filter(item => item.file && expected.has(item.file.fileName));
  const output = local.map(item => {
    const position = item.file.getLineAndCharacterOfPosition(item.start || 0);
    return {
      file: path.relative(root, item.file.fileName), line: position.line + 1,
      column: position.character + 1, category: ts.DiagnosticCategory[item.category], code: item.code,
      message: ts.flattenDiagnosticMessageText(item.messageText, '\n'),
    };
  });
  for (const item of output) {
    console.log(`${item.file}:${item.line}:${item.column} ${item.category} ${item.code}: ${item.message}`);
  }
  console.log(`SDK ArkTS 1.1 lint: ${checked.size} ETS files; constructor positive control passed; ${output.length} project diagnostics`);
  if (local.some(item => item.category === ts.DiagnosticCategory.Error)) process.exitCode = 1;
} finally {
  fs.rmSync(work, { recursive: true, force: true });
}
