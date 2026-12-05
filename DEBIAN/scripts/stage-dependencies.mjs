/** Copy the installed production graph into an independent CLI runtime without downloads. */
import { cpSync, existsSync, globSync, mkdirSync, readFileSync, readdirSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, isAbsolute, join, matchesGlob, relative } from 'node:path';

const [root, app] = process.argv.slice(2);
const modules = join(app, 'node_modules');
const nodes = new Map();
const readManifest = directory => JSON.parse(readFileSync(join(directory, 'package.json'), 'utf8'));
const inside = (parent, path) => { const rel = relative(parent, path); return rel !== '..' && !rel.startsWith('../') && !isAbsolute(rel); };
const writeJson = (path, value) => writeFileSync(path, `${JSON.stringify(value, null, 2)}\n`);

// Resolve physical installations even when a package does not export package.json.
function locate(source, name) {
  const lookup = createRequire(join(source, 'package.json')).resolve.paths(name) ?? [];
  for (const base of lookup) {
    const candidate = join(base, name);
    if (!existsSync(join(candidate, 'package.json'))) continue;
    const directory = realpathSync(candidate);
    if (!inside(root, directory)) throw new Error(`dependency ${name} resolves outside the checkout: ${directory}`);
    return directory;
  }
}

function visit(source) {
  source = realpathSync(source);
  if (nodes.has(source)) return nodes.get(source);
  const manifest = readManifest(source);
  const node = { source, manifest, target: join(modules, '.dsh-deps', String(nodes.size), manifest.name), edges: new Map() };
  nodes.set(source, node);
  const optional = manifest.optionalDependencies ?? {};
  const peers = manifest.peerDependencies ?? {};
  const names = new Set([...Object.keys(manifest.dependencies ?? {}), ...Object.keys(optional), ...Object.keys(peers), ...(manifest.bundleDependencies ?? manifest.bundledDependencies ?? [])]);
  for (const name of names) {
    const dependency = locate(source, name);
    if (dependency === undefined) {
      if (name in optional || manifest.peerDependenciesMeta?.[name]?.optional) continue;
      throw new Error(`missing production dependency ${name} of ${manifest.name}; run pnpm install first`);
    }
    const depManifest = readManifest(dependency);
    const accepts = (values, value) => !values || (!values.includes(`!${value}`) && (!values.some(item => !item.startsWith('!')) || values.includes(value) || values.includes('any')));
    if (name in optional && (!accepts(depManifest.os, process.platform) || !accepts(depManifest.cpu, process.arch))) continue;
    node.edges.set(name, visit(dependency));
  }
  return node;
}

const cli = visit(join(root, 'apps/cli'));
const pnpmVersion = readManifest(root).packageManager.match(/^pnpm@([^+]+)/)?.[1];
if (!pnpmVersion) throw new Error('package.json must pin pnpm');
visit(join(root, 'node_modules/.pnpm', `pnpm@${pnpmVersion}`, 'node_modules/pnpm'));
// The local Loongnix binding is an additional installed dependency of this port.
const bindingName = 'node-addon-require-builtin-linux-loong64-gnu';
const bindingSource = locate(join(root, 'node_modules/.pnpm'), bindingName) ?? locate(cli.source, bindingName);
if (bindingSource) {
  const binding = visit(bindingSource);
  for (const node of nodes.values()) if (node.manifest.name === 'node-addon-require-builtin') node.edges.set(bindingName, binding);
}

function link(path, target) {
  mkdirSync(dirname(path), { recursive: true });
  symlinkSync(relative(dirname(path), target), path);
}

for (const node of nodes.values()) {
  const { source, target, manifest } = node;
  mkdirSync(target, { recursive: true });
  const workspace = !inside(join(root, 'node_modules'), source);
  if (workspace && !Array.isArray(manifest.files)) throw new Error(`workspace package has no files list: ${source}`);
  const omitted = (manifest.files ?? []).filter(pattern => pattern.startsWith('!')).map(pattern => pattern.slice(1));
  const copy = entry => {
    const from = join(source, entry);
    if (!existsSync(from)) return;
    cpSync(from, join(target, entry), {
      recursive: true, verbatimSymlinks: true,
      filter(path) {
        const local = relative(source, path);
        const parts = local.split('/');
        if (workspace && parts.includes('node_modules')) return false;
        if (local === 'build/node_gyp_bins') return false;
        if (parts.some(part => part === '.git' || part === '.env' || part.startsWith('.env.'))) return false;
        return !omitted.some(pattern => matchesGlob(local, pattern) || local.startsWith(`${pattern.replace(/\/$/, '')}/`));
      },
    });
  };
  // External dist/node_modules can contain bundled dependencies; exclude only the root container.
  const entries = workspace
    ? new Set(globSync(manifest.files.filter(pattern => !pattern.startsWith('!')), { cwd: source }))
    : new Set(readdirSync(source).filter(entry => entry !== 'node_modules'));
  for (const entry of readdirSync(source)) if (/^(?:readme|licen[cs]e|copying|notice)(?:\.|$)/i.test(entry)) entries.add(entry);
  entries.add('package.json');
  for (const entry of entries) copy(entry);
  const shipped = structuredClone(manifest);
  delete shipped.devDependencies;
  // The installed dependency graph is materialized below; package manager links cannot escape the deb.
  for (const section of ['dependencies', 'optionalDependencies', 'peerDependencies']) {
    for (const [name, spec] of Object.entries(shipped[section] ?? {})) {
      if (/^(?:workspace:|link:|file:)/.test(spec) && node.edges.has(name)) shipped[section][name] = node.edges.get(name).manifest.version;
    }
  }
  writeJson(join(target, 'package.json'), shipped);
}

for (const node of nodes.values()) {
  for (const [name, dependency] of node.edges) link(join(node.target, 'node_modules', name), dependency.target);
  const rootLink = join(modules, node.manifest.name);
  if (!existsSync(rootLink)) link(rootLink, node.target);
}

// vscode-ripgrep has no LoongArch binary. Use the Debian ripgrep dependency.
const rg = join(modules, '@vscode/ripgrep-linux-loong64');
mkdirSync(join(rg, 'bin'), { recursive: true });
writeJson(join(rg, 'package.json'), { name: '@vscode/ripgrep-linux-loong64', version: '0.0.0', private: true });
symlinkSync('/usr/bin/rg', join(rg, 'bin/rg'));
for (const node of nodes.values()) if (node.manifest.name === '@vscode/ripgrep') link(join(node.target, 'node_modules/@vscode/ripgrep-linux-loong64'), rg);
writeJson(join(app, 'package.json'), { name: 'deepseek-harness-debian', private: true, version: cli.manifest.version, type: 'module' });
writeJson(join(app, 'build-info.json'), { version: cli.manifest.version, node: process.version, pnpm: pnpmVersion, packages: [...nodes.values()].map(node => ({ name: node.manifest.name, version: node.manifest.version })) });

// Reject source-tree and build-machine links; /usr/bin/rg is the declared system dependency.
function checkLinks(directory) {
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name);
    if (entry.isSymbolicLink()) {
      if (path === join(rg, 'bin/rg')) continue;
      if (!existsSync(path) || !inside(app, realpathSync(path))) throw new Error(`non-relocatable package link: ${path}`);
    } else if (entry.isDirectory()) checkLinks(path);
  }
}
checkLinks(app);
console.log(`Staged ${nodes.size} installed packages, including pnpm ${pnpmVersion}`);
