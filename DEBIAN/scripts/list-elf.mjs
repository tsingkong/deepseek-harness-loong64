/** Emit NUL-delimited LoongArch glibc addon and shared-library paths for dpkg-shlibdeps. */
import { openSync, readSync, closeSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
function walk(directory) {
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) { if (!entry.name.includes('musl')) walk(path); continue; }
    if (!entry.isFile() || !/(?:\.node|\.so(?:\.[\d.]+)?)$/.test(path)) continue;
    const fd = openSync(path, 'r');
    const header = Buffer.alloc(20);
    const length = readSync(fd, header, 0, header.length, 0);
    closeSync(fd);
    if (length === 20 && header.toString('hex', 0, 4) === '7f454c46' && header.readUInt16LE(18) === 258) process.stdout.write(`${path}\0`);
  }
}
for (const directory of process.argv.slice(2)) walk(directory);
