const fs = require('node:fs');
const path = require('node:path');

// Stage author-owned inputs byte-for-byte, with the same declaration precedence
// as embedding/tools/protocol-build.py. No imported API or author source is erased.
function stageControllerProbe(directory, embeddingRoot, uiRoot) {
  const source = path.join(directory, 'src');
  fs.mkdirSync(source, { recursive: true });
  fs.cpSync(path.join(uiRoot, 'ui'), path.join(source, 'ui'), { recursive: true });
  for (const declarations of ['api', 'core/host']) {
    for (const file of fs.readdirSync(path.join(embeddingRoot, declarations))) {
      if (file.endsWith('.d.deal')) {
        fs.copyFileSync(path.join(embeddingRoot, declarations, file), path.join(source, file));
      }
    }
  }
  fs.copyFileSync(path.join(embeddingRoot, 'tools/controller-mechanisms.d.deal'),
    path.join(source, 'controller-mechanisms.d.deal'));
  fs.copyFileSync(path.join(embeddingRoot, 'core/controller.deal'), path.join(source, 'main.deal'));
  const externals = {
    embedding: { declaration: 'src/embedding.d.deal' },
    'embedding/controller-mechanisms': { declaration: 'src/controller-mechanisms.d.deal' }
  };
  const manifest = { languageVersion: '1.6', backend: 'js', moduleRoots: ['src'], externals };
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify(manifest));
  const { projectInput } = require('../host-run.cjs');
  const descriptor = projectInput(path.join(source, 'main.deal'), path.join(directory, 'out'));
  fs.writeFileSync(path.join(directory, 'controller-descriptor.json'), JSON.stringify(descriptor));
  return { manifest, descriptor, entry: path.join(source, 'main.deal') };
}

module.exports = { stageControllerProbe };
