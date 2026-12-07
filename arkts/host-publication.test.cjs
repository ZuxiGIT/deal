const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const test = require('node:test');

const repo = path.resolve(__dirname, '..');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const accepted = 'export function main(): void {}\n';
const rejected = 'export function main(): void { console.log(String(true)); }\n';

function write(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, value);
}

function snapshot(file) {
  let stat;
  try {
    stat = fs.lstatSync(file);
  } catch (error) {
    if (error.code === 'ENOENT' || error.code === 'ENOTDIR') return null;
    throw error;
  }
  if (stat.isSymbolicLink()) return { link: fs.readlinkSync(file) };
  if (stat.isFile()) return { bytes: fs.readFileSync(file) };
  assert.ok(stat.isDirectory(), file);
  return Object.fromEntries(fs.readdirSync(file).sort()
    .map(name => [name, snapshot(path.join(file, name))]));
}

function equalSnapshot(actual, expected, label) {
  if (actual === null || expected === null) {
    assert.equal(actual === null, expected === null, label + ' presence');
    return;
  }
  assert.deepEqual(Object.keys(actual).sort(), Object.keys(expected).sort(), label + ' inventory');
  for (const key of Object.keys(expected)) {
    if (Buffer.isBuffer(expected[key])) {
      assert.ok(Buffer.isBuffer(actual[key]) && actual[key].equals(expected[key]),
        label + '/' + key + ' exact bytes');
    } else if (typeof expected[key] === 'string') {
      assert.equal(actual[key], expected[key], label + '/' + key);
    } else {
      equalSnapshot(actual[key], expected[key], label + '/' + key);
    }
  }
}

function invoke(side, directory, scenario) {
  fs.rmSync(directory, { recursive: true, force: true });
  fs.mkdirSync(directory);
  const entry = path.join(directory, 'src/main.deal');
  const output = scenario.output ? scenario.output(directory) : path.join(directory, 'out');
  const diagnostics = path.join(directory, scenario.diagnostics || 'diagnostics.json');
  write(entry, scenario.source || accepted);
  write(path.join(directory, 'deal.json'), scenario.manifest
    || '{"languageVersion":"1.6","backend":"js","moduleRoots":["src"]}\n');
  write(path.join(directory, 'outside/sentinel'), 'outside sentinel\n');
  if (scenario.setup) scenario.setup({ directory, entry, output, diagnostics });
  const before = {
    output: snapshot(output),
    outside: snapshot(path.join(directory, 'outside')),
  };
  const args = ['compile', entry, '--backend', 'js', '--output', output,
    '--diagnostics-json', diagnostics];
  const command = side === 'jvm' ? 'java' : process.execPath;
  const prefix = side === 'jvm' ? ['-cp', classes, 'deal.Main']
    : [path.join(repo, 'arkts/host-run.cjs')];
  const result = spawnSync(command, [...prefix, ...args], {
    cwd: repo, encoding: 'utf8', timeout: 30000, maxBuffer: 8 * 1024 * 1024,
    env: scenario.env || process.env,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null);
  const after = {
    output: snapshot(output),
    outside: snapshot(path.join(directory, 'outside')),
  };
  return {
    before,
    after,
    status: result.status,
    diagnostics: snapshot(diagnostics),
    tree: snapshot(directory),
    stderr: result.stderr,
    residue: fs.readdirSync(directory).filter(name =>
      name.startsWith('out.deal-stage-') || name.startsWith('out.deal-retired-')).sort(),
  };
}

const scenarios = [
  {
    name: 'successful publication replaces the complete prior generation', status: 0,
    setup: ({ output }) => write(path.join(output, 'obsolete.txt'), 'old generation\n'),
    verify: result => assert.equal(result.after.output['obsolete.txt'], undefined),
  },
  {
    name: 'artifact symlinks never redirect writes outside the live tree', status: 0,
    setup: ({ directory, output }) => {
      fs.mkdirSync(output);
      fs.symlinkSync(path.join(directory, 'outside/sentinel'), path.join(output, 'main.js'));
    },
  },
  {
    name: 'runtime symlinks never redirect writes outside the live tree', status: 0,
    setup: ({ directory, output }) => {
      fs.mkdirSync(path.join(output, 'deal'), { recursive: true });
      fs.symlinkSync(path.join(directory, 'outside/sentinel'), path.join(output, 'deal/runtime.js'));
    },
  },
  {
    name: 'existing file at the publication root is preserved on failure', status: 1,
    setup: ({ output }) => write(output, 'old output file\n'),
    verify: result => equalSnapshot(result.after.output, result.before.output, 'preserved output'),
  },
  {
    name: 'publication follows an existing output-directory alias like the frozen JVM', status: 0,
    setup: ({ directory, output }) => {
      const target = path.join(directory, 'alias-target');
      fs.mkdirSync(target);
      fs.symlinkSync(target, output);
    },
    verify: result => assert.ok(result.tree['alias-target']['main.js']),
  },
  {
    name: 'a regular file blocking the output parent matches frozen diagnostics', status: 1,
    output: directory => path.join(directory, 'blocked/out'),
    setup: ({ directory }) => write(path.join(directory, 'blocked'), 'blocked parent\n'),
  },
  {
    name: 'a device file blocking the output parent matches frozen diagnostics', status: 1,
    output: () => '/dev/null/out',
  },
  {
    name: 'a blocked lock path preserves the prior output generation', status: 1,
    setup: ({ output }) => {
      write(path.join(output, 'sentinel'), 'prior generation\n');
      fs.mkdirSync(output + '.deal-publish.lock');
    },
    verify: result => equalSnapshot(result.after.output, result.before.output, 'preserved output'),
  },
  {
    name: 'missing diagnostics parent is not implicitly created after publication', status: 1,
    diagnostics: 'missing/diagnostics.json',
    verify: result => {
      assert.equal(result.diagnostics, null);
      assert.ok(result.after.output['main.js']);
    },
  },
  {
    name: 'diagnostics directory failure retains the successfully published generation', status: 1,
    setup: ({ diagnostics, output }) => {
      fs.mkdirSync(diagnostics);
      write(path.join(diagnostics, 'sentinel'), 'diagnostics directory\n');
      write(path.join(output, 'obsolete.txt'), 'old generation\n');
    },
    verify: result => assert.ok(result.after.output['main.js']),
  },
  {
    name: 'diagnostics at the output directory fail only after publication', status: 1,
    diagnostics: 'out',
    setup: ({ output }) => write(path.join(output, 'obsolete.txt'), 'old generation\n'),
  },
  {
    name: 'diagnostics collision with a generated file follows the frozen write order', status: 0,
    diagnostics: 'out/main.js',
    verify: result => assert.equal(JSON.parse(result.after.output['main.js'].bytes).status, 'accepted'),
  },
  {
    name: 'rejected source preserves the prior output generation', status: 1,
    source: rejected,
    setup: ({ output }) => write(path.join(output, 'sentinel'), 'old generation\n'),
    verify: result => equalSnapshot(result.after.output, result.before.output, 'preserved output'),
  },
  {
    name: 'source rejection does not create missing diagnostics parents', status: 1,
    source: rejected, diagnostics: 'missing/diagnostics.json',
    verify: result => assert.equal(result.diagnostics, null),
  },
  {
    name: 'manifest rejection does not create missing diagnostics parents', status: 1,
    manifest: '{"languageVersion":"1.5"}', diagnostics: 'missing/diagnostics.json',
    verify: result => assert.equal(result.diagnostics, null),
  },
  {
    name: 'publish start removes abandoned stage and retired trees', status: 0,
    setup: ({ output }) => {
      write(path.join(output, 'obsolete.txt'), 'old generation\n');
      write(path.join(output + '.deal-stage-abandoned', 'sentinel'), 'stale stage\n');
      write(path.join(output + '.deal-retired-abandoned', 'sentinel'), 'stale retired\n');
    },
  },
];

test('missing python3 reports an operational failure without changing the prior generation', () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-host-python-'));
  try {
    const result = invoke('host', directory, {
      env: { ...process.env, PATH: directory },
      setup: ({ output }) => write(path.join(output, 'sentinel'), 'prior generation\n'),
    });
    assert.equal(result.status, 1);
    equalSnapshot(result.after.output, result.before.output, 'preserved output');
    const report = JSON.parse(result.diagnostics.bytes);
    assert.equal(report.status, 'failed');
    assert.equal(report.failures[0].reason, 'publication.stage-failed');
    assert.match(result.stderr, /python3 is required/);
    assert.doesNotMatch(result.stderr, /\n\s+at /);
    assert.deepEqual(result.residue, []);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test('killing the lock owner cannot leave a publisher alive after failure', { timeout: 20000 }, async () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-host-lifecycle-'));
  const output = path.join(directory, 'out');
  const publication = path.join(__dirname, 'host-publication.cjs');
  const ownerFile = path.join(directory, 'owner');
  const pausedFile = path.join(directory, 'paused');
  const releaseFile = path.join(directory, 'release');
  const successFile = path.join(directory, 'published');
  const resultFile = path.join(directory, 'result');
  const hook = path.join(directory, 'hook.cjs');
  let caller;
  let exited;
  let recoveryPid;
  const waitFor = async (predicate, milliseconds = 5000) => {
    const deadline = Date.now() + milliseconds;
    while (!predicate()) {
      if (Date.now() >= deadline) return false;
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    return true;
  };
  const probeLock = () => {
    const result = spawnSync('python3', ['-c', [
      'import fcntl, sys',
      'with open(sys.argv[1], "a") as lock:',
      '    try: fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)',
      '    except BlockingIOError: sys.exit(1)',
    ].join('\n'), output + '.deal-publish.lock'], { encoding: 'utf8', timeout: 2000 });
    assert.ifError(result.error);
    assert.equal(result.signal, null);
    assert.ok(result.status === 0 || result.status === 1, result.stderr);
    return result.status === 0;
  };
  try {
    write(path.join(output, 'sentinel'), 'prior generation\n');
    const before = snapshot(output);
    write(hook, `
      const fs = require('node:fs');
      if (process.argv[1] === ${JSON.stringify(publication)}) {
        const write = fs.writeFileSync;
        const rename = fs.renameSync;
        fs.renameSync = function(source, target) {
          // Pause after all stage writes and closes, before retiring the live tree.
          if (source === ${JSON.stringify(output)}) {
            write(${JSON.stringify(pausedFile)}, String(process.pid));
            const deadline = Date.now() + 10000;
            while (!fs.existsSync(${JSON.stringify(releaseFile)})) {
              if (Date.now() >= deadline) throw Error('publication test pause timed out');
              Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
            }
          }
          const result = rename.call(this, source, target);
          if (target === ${JSON.stringify(output)} && source.startsWith(${JSON.stringify(output + '.deal-stage-')})) {
            write(${JSON.stringify(successFile)}, 'published');
          }
          return result;
        };
      }
    `);
    // Record the PID before Python acquires the lock. exec must retain this same PID
    // through the actual Node mutation, not leave a separately killable coordinator.
    const recordOwner = 'import os\nwith open(' + JSON.stringify(ownerFile)
      + ', "w") as marker: marker.write(str(os.getpid()))\n';
    const script = `
      const fs = require('node:fs');
      const cp = require('node:child_process');
      const spawnSync = cp.spawnSync;
      cp.spawnSync = (command, args, options) => {
        if (command === 'python3') args = ['-c', ${JSON.stringify(recordOwner)} + args[1], ...args.slice(2)];
        return spawnSync(command, args, options);
      };
      const result = require(${JSON.stringify(publication)}).publishArtifacts(
        ${JSON.stringify(output)}, [['main.js', 'failed generation']]);
      fs.writeFileSync(${JSON.stringify(resultFile)}, JSON.stringify(result));
    `;
    caller = spawn(process.execPath, ['-e', script], {
      detached: true, stdio: 'ignore',
      env: { ...process.env, NODE_OPTIONS: '--require=' + hook },
    });
    exited = new Promise(resolve => {
      caller.once('error', error => resolve({ error }));
      caller.once('exit', (code, signal) => resolve({ code, signal }));
    });
    assert.ok(await waitFor(() => fs.existsSync(pausedFile)), 'actual publication worker paused');
    const owner = Number(fs.readFileSync(ownerFile, 'utf8'));
    const worker = Number(fs.readFileSync(pausedFile, 'utf8'));
    assert.equal(probeLock(), false, 'lock held while Node is mutating the stage');
    process.kill(owner, 'SIGKILL');
    assert.ok(await waitFor(probeLock), 'lock available after owner death');
    const failedBeforeRelease = await waitFor(() => fs.existsSync(resultFile), 1000);
    let survivingWorker = true;
    try { process.kill(worker, 0); } catch (error) {
      if (error.code !== 'ESRCH') throw error;
      survivingWorker = false;
    }
    // Release even a buggy orphan, so a failed assertion never leaves it paused.
    write(releaseFile, 'release');
    assert.ok(await waitFor(() => caller.exitCode !== null || caller.signalCode !== null), 'caller exited');
    assert.deepEqual(await exited, { code: 0, signal: null });
    const result = JSON.parse(fs.readFileSync(resultFile, 'utf8'));
    assert.deepEqual(result, {
      operation: 'publication.stage', reason: 'host publication lock coordinator failed: SIGKILL',
    });
    assert.deepEqual({
      sameProcess: owner === worker,
      failedBeforeRelease,
      survivingWorker,
      publishedAfterDeath: fs.existsSync(successFile),
    }, {
      sameProcess: true, failedBeforeRelease: true, survivingWorker: false, publishedAfterDeath: false,
    });
    equalSnapshot(snapshot(output), before, 'failed caller preserves prior generation');
    // A following publisher can acquire the released lock and clean the abandoned stage.
    const next = spawnSync(process.execPath, ['-e', `
      const result = require(${JSON.stringify(publication)}).publishArtifacts(
        ${JSON.stringify(output)}, [['main.js', 'next generation']]);
      process.stdout.write(JSON.stringify(result));
    `], { encoding: 'utf8', timeout: 5000, killSignal: 'SIGKILL', detached: true });
    recoveryPid = next.pid;
    assert.ifError(next.error);
    assert.equal(next.status, 0, next.stderr);
    assert.equal(next.stdout, 'null');
    assert.equal(fs.readFileSync(path.join(output, 'main.js'), 'utf8'), 'next generation');
    assert.deepEqual(fs.readdirSync(directory).filter(name =>
      name.startsWith('out.deal-stage-') || name.startsWith('out.deal-retired-')), []);
    assert.equal(probeLock(), true, 'successful worker also releases its lock');
  } finally {
    if (recoveryPid) {
      try { process.kill(-recoveryPid, 'SIGKILL'); } catch (error) {
        if (error.code !== 'ESRCH') throw error;
      }
    }
    if (caller && caller.pid) {
      try { process.kill(-caller.pid, 'SIGKILL'); } catch (error) {
        if (error.code !== 'ESRCH') throw error;
      }
      await waitFor(() => caller.exitCode !== null || caller.signalCode !== null, 2000);
    }
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

for (const step of ['stage-write', 'retire-move', 'stage-to-live', 'fresh-stage-to-live']) {
  test(step + ' failure discards staged files and preserves the prior generation', () => {
    const { publish } = require('./host-publication.cjs');
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-host-rollback-'));
    const output = path.join(directory, 'out');
    const fresh = step === 'fresh-stage-to-live';
    try {
      if (!fresh) write(path.join(output, 'sentinel'), 'prior generation\n');
      const before = snapshot(output);
      const io = Object.create(fs);
      let injected = false;
      io.writeFileSync = (file, bytes) => {
        if (step === 'stage-write') {
          injected = true;
          throw Error('injected stage write failure');
        }
        return fs.writeFileSync(file, bytes);
      };
      io.renameSync = (source, target) => {
        if (!injected && ((step === 'retire-move' && source === output)
            || (step.endsWith('stage-to-live') && source.startsWith(output + '.deal-stage-')))) {
          injected = true;
          throw Error('injected move failure');
        }
        return fs.renameSync(source, target);
      };
      const failure = publish(output, [['main.js', 'new generation']], io);
      assert.equal(injected, true);
      assert.equal(failure.operation, step === 'stage-write' ? 'publication.stage' : 'publication.replace');
      equalSnapshot(snapshot(output), before, 'restored output');
      assert.deepEqual(fs.readdirSync(directory).sort(), fresh ? [] : ['out']);
    } finally {
      fs.rmSync(directory, { recursive: true, force: true });
    }
  });
}

test('a failed restore retains the retired generation for the next recovery', () => {
  const { publish } = require('./host-publication.cjs');
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-host-recovery-'));
  const output = path.join(directory, 'out');
  try {
    write(path.join(output, 'sentinel'), 'prior generation\n');
    const before = snapshot(output);
    const io = Object.create(fs);
    io.renameSync = (source, target) => {
      if (target === output) throw Error('injected publish and restore failure');
      return fs.renameSync(source, target);
    };
    assert.equal(publish(output, [['main.js', 'failed generation']], io).operation, 'publication.replace');
    assert.equal(snapshot(output), null);
    const retired = fs.readdirSync(directory);
    assert.equal(retired.length, 1);
    assert.ok(retired[0].startsWith('out.deal-retired-'));
    equalSnapshot(snapshot(path.join(directory, retired[0])), before, 'retained generation');
    const recovery = Object.create(fs);
    recovery.renameSync = (source, target) => {
      if (source.startsWith(output + '.deal-stage-')) throw Error('injected next publish failure');
      return fs.renameSync(source, target);
    };
    assert.equal(publish(output, [['main.js', 'next generation']], recovery).operation, 'publication.replace');
    equalSnapshot(snapshot(output), before, 'recovered prior generation');
    assert.deepEqual(fs.readdirSync(directory), ['out']);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test('a retired-delete failure does not invalidate a completed publication', () => {
  const { publish } = require('./host-publication.cjs');
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-host-retired-'));
  const output = path.join(directory, 'out');
  try {
    write(path.join(output, 'sentinel'), 'prior generation\n');
    const io = Object.create(fs);
    io.rmSync = (file, options) => {
      if (file.startsWith(output + '.deal-retired-')) throw Error('injected retired delete failure');
      return fs.rmSync(file, options);
    };
    assert.equal(publish(output, [['main.js', 'new generation']], io), null);
    assert.equal(fs.readFileSync(path.join(output, 'main.js'), 'utf8'), 'new generation');
    assert.equal(fs.readdirSync(directory).length, 2);
    assert.equal(publish(output, [['main.js', 'following generation']]), null);
    assert.deepEqual(fs.readdirSync(directory), ['out']);
    assert.equal(fs.readFileSync(path.join(output, 'main.js'), 'utf8'), 'following generation');
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

for (const scenario of scenarios) {
  test(scenario.name, () => {
    assert.ok(fs.existsSync(path.join(classes, 'deal/Main.class')), 'frozen JVM classes required');
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-host-publication-'));
    try {
      const expected = invoke('jvm', directory, scenario);
      assert.equal(expected.status, scenario.status, expected.stderr);
      equalSnapshot(expected.after.outside, expected.before.outside, 'oracle outside sentinel');
      assert.deepEqual(expected.residue, []);
      if (scenario.verify) scenario.verify(expected);
      const actual = invoke('host', directory, scenario);
      assert.equal(actual.status, expected.status, actual.stderr);
      equalSnapshot(actual.diagnostics, expected.diagnostics, 'raw diagnostics');
      equalSnapshot(actual.after.output, expected.after.output, 'publication artifacts');
      equalSnapshot(actual.tree, expected.tree, 'complete project tree');
      equalSnapshot(actual.after.outside, actual.before.outside, 'outside sentinel preserved');
      assert.deepEqual(actual.residue, [], 'no staging/retired residue');
      if (scenario.verify) scenario.verify(actual);
    } finally {
      fs.rmSync(directory, { recursive: true, force: true });
    }
  });
}
