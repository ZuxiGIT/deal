const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

// Leave stdin unread for exec; drain it only on setup failure so the caller
// receives the original path diagnostic rather than an early broken-pipe error.
const lockRunner = [
  'import fcntl, os, sys',
  'try:',
  '    try:',
  '        os.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True)',
  '    except FileExistsError as error:',
  '        sys.stdin.buffer.read()',
  '        import json',
  '        print(json.dumps({"operation": "publication.stage", "reason": str(error.filename)}))',
  '        sys.exit(0)',
  '    with open(sys.argv[1], "a") as lock:',
  '        fcntl.lockf(lock, fcntl.LOCK_EX)',
  // POSIX record locks survive exec, but not fork. The mutating Node worker
  // must be this process, with the lock descriptor kept open until it exits.
  '        os.set_inheritable(lock.fileno(), True)',
  '        os.execv(sys.argv[2], sys.argv[2:])',
  'except OSError as error:',
  '    sys.stdin.buffer.read()',
  '    import json',
  '    print(json.dumps({"operation": "publication.stage", "reason": str(error.filename) + (": " + error.strerror if error.errno != 2 else "")}))',
].join('\n');

function exists(file) {
  try { return fs.lstatSync(file); }
  catch (error) {
    if (error.code === 'ENOENT' || error.code === 'ENOTDIR') return null;
    throw error;
  }
}

function reason(error) {
  const messages = {
    EACCES: 'Permission denied', EPERM: 'Operation not permitted', ENOSPC: 'No space left on device',
    ENOTDIR: 'Not a directory', EISDIR: 'Is a directory', EROFS: 'Read-only file system',
    EEXIST: 'File exists', ENOTEMPTY: 'Directory not empty',
  };
  if (!error.code) return error.message;
  const location = error.path || '';
  const target = error.dest ? ' -> ' + error.dest : '';
  return location + target + (error.code === 'ENOENT' ? '' : ': ' + (messages[error.code] || error.message));
}

function publish(root, artifacts, io = fs) {
  const parent = path.dirname(root);
  if (parent === root) return { operation: 'publication.stage', reason: 'the publication root has no sibling namespace: ' + root };
  const nonce = crypto.randomUUID();
  const stage = root + '.deal-stage-' + nonce;
  const retired = root + '.deal-retired-' + nonce;
  let operation = 'publication.stage';
  try {
    io.mkdirSync(stage);
    for (const [relative, content] of artifacts) {
      if (!relative || path.isAbsolute(relative) || relative.split('/').some(part => part === '..' || part === '.' || part === '')) {
        throw Error('Invalid artifact relative path: ' + relative);
      }
      const target = path.join(stage, relative);
      io.mkdirSync(path.dirname(target), { recursive: true });
      io.writeFileSync(target, content);
    }
    operation = 'publication.replace';
    const siblings = io.readdirSync(parent).sort().filter(name => {
      return (name.startsWith(path.basename(root) + '.deal-stage-')
        || name.startsWith(path.basename(root) + '.deal-retired-'))
        && io.lstatSync(path.join(parent, name)).isDirectory();
    });
    const old = siblings.filter(name => name.startsWith(path.basename(root) + '.deal-retired-'));
    if (!exists(root) && old.length > 0) {
      io.renameSync(path.join(parent, old.shift()), root);
    }
    for (const name of siblings) {
      const sibling = path.join(parent, name);
      if (sibling !== stage) io.rmSync(sibling, { recursive: true, force: true });
    }
    const live = exists(root);
    if (live) {
      if (!live.isDirectory()) throw Error('the live path exists and is not a directory: ' + root);
      io.renameSync(root, retired);
    }
    try {
      io.renameSync(stage, root);
    } catch (error) {
      if (live) {
        try { io.renameSync(retired, root); } catch {}
      }
      throw error;
    }
    try { io.rmSync(retired, { recursive: true, force: true }); } catch {}
    return null;
  } catch (error) {
    return { operation, reason: reason(error) };
  } finally {
    try { io.rmSync(stage, { recursive: true, force: true }); } catch {}
  }
}

function publishArtifacts(root, artifacts) {
  if (path.dirname(root) === root) return publish(root, artifacts);
  const result = spawnSync('python3', ['-c', lockRunner, root + '.deal-publish.lock',
    process.execPath, __filename, root], {
    input: JSON.stringify(artifacts), encoding: 'utf8', maxBuffer: 8 * 1024 * 1024,
  });
  if (result.error) {
    return { operation: 'publication.stage', reason: result.error.code === 'ENOENT'
      ? 'python3 is required for host publication locking and was not found on PATH'
      : 'cannot start host publication lock coordinator: ' + reason(result.error) };
  }
  if (result.status !== 0 || result.signal) {
    return { operation: 'publication.stage', reason: 'host publication lock coordinator failed: '
      + (result.stderr.trim() || result.signal || String(result.status)) };
  }
  try { return JSON.parse(result.stdout); }
  catch { return { operation: 'publication.stage', reason: 'invalid host publication worker response' }; }
}

module.exports = { publishArtifacts, publish, reason };
if (require.main === module) {
  const artifacts = JSON.parse(fs.readFileSync(0, 'utf8'));
  process.stdout.write(JSON.stringify(publish(process.argv[2], artifacts)));
}
