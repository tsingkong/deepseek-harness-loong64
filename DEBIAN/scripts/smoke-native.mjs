/** Exercise the copied require-builtin, flock, and PTY modules from the staged CLI. */
import assert from 'node:assert/strict';
import { closeSync, openSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';
const [app, cwd] = process.argv.slice(2);
const require = createRequire(join(app, 'package.json'));
assert.ok(require('node-addon-require-builtin').requireBuiltin('internal/modules/esm/loader'));
const fd = openSync(join(cwd, 'flock'), 'w');
try { await require('@deepseek-ai/node-addon-system/flock').tryLockExclusive(fd); }
finally { closeSync(fd); }
await new Promise((resolve, reject) => {
  const terminal = require('node-pty').spawn('/bin/sh', ['-c', 'printf DSH_DEB_PTY_OK'], { cwd, cols: 80, rows: 24, name: 'xterm', env: { PATH: '/usr/bin:/bin' } });
  let output = '';
  const timeout = setTimeout(() => { terminal.kill(); reject(new Error('packaged PTY smoke timed out')); }, 10000);
  terminal.onData(data => { output += data; });
  terminal.onExit(({ exitCode }) => {
    clearTimeout(timeout);
    if (exitCode !== 0 || !output.includes('DSH_DEB_PTY_OK')) reject(new Error(`packaged PTY failed: ${exitCode}: ${output}`));
    else resolve();
  });
});
console.log('CLI, pnpm, require-builtin, flock, and PTY checks passed');
