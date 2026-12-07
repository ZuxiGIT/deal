const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

function frozenJvmClasses(env = process.env) {
  const primary = env.ARKTS_JVM_CLASSES;
  const alias = env.DEAL_PARITY_JVM_CLASSES;
  if (!primary && !alias) throw Error('Set ARKTS_JVM_CLASSES to the frozen JVM classes directory');
  const resolve = value => {
    if (!value || !value.trim()) throw Error('Frozen JVM classes directory must not be empty');
    const directory = fs.realpathSync(path.resolve(value));
    if (!fs.statSync(directory).isDirectory()
        || !fs.statSync(path.join(directory, 'deal/Main.class')).isFile()) {
      throw Error('Frozen JVM classes directory must contain deal/Main.class: ' + directory);
    }
    return directory;
  };
  const selected = resolve(primary === undefined ? alias : primary);
  if (primary !== undefined && alias !== undefined && resolve(alias) !== selected) {
    throw Error('ARKTS_JVM_CLASSES and DEAL_PARITY_JVM_CLASSES select different directories');
  }
  return selected;
}

function compileAdapters(classes) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-jvm-adapters-'));
  const output = path.join(work, 'classes');
  const sourcepath = path.join(work, 'empty-sourcepath');
  fs.mkdirSync(output);
  fs.mkdirSync(sourcepath);
  const sources = ['DumpOutput.java', 'LexerDumpMain.java', 'ParserDumpMain.java',
    'CheckDumpMain.java', 'FrontendOracle.java'].map(file => path.join(__dirname, file));
  const result = spawnSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', sourcepath,
    '-cp', classes, '-d', output, ...sources], { encoding: 'utf8', timeout: 120000 });
  if (result.error || result.status !== 0) {
    fs.rmSync(work, { recursive: true, force: true });
    throw result.error || Error('Frozen JVM adapter compilation failed:\n' + result.stderr);
  }
  process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));
  return [output, classes].join(path.delimiter);
}

module.exports = { frozenJvmClasses, compileAdapters };
