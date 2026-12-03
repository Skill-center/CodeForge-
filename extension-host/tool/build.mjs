// Bundles the host into one file the app runs under the sealed runtime's
// node: build/extension_host.cjs (CommonJS, no dependencies, no network).
import { mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
mkdirSync(join(root, 'build'), { recursive: true });

await build({
  entryPoints: [join(root, 'src', 'main.ts')],
  bundle: true,
  platform: 'node',
  format: 'cjs',
  target: 'node22',
  outfile: join(root, 'build', 'extension_host.cjs'),
  legalComments: 'none',
  logLevel: 'warning',
});
console.log('built build/extension_host.cjs');
