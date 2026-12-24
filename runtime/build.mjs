// Builds minified runtime/dist/*.js + runtime/dist/pascal.json for Lyn Pascal.
// End-user apps using Lyn Pascal do NOT need Node.js — dist/ files are prebuilt and loaded directly by Free Pascal.
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const dist = join(here, 'dist');
const FILES = ['lyn', 'nav', 'hmr', 'blocks', 'components', 'context', 'live', 'call', 'server'];
// Copied as they are: the pages of Studio and Admin, which are the same files in every port, and this port's own texts
const COPIED = ['ui/studio.html', 'ui/studio-graph.js', 'ui/admin.html', 'ui/admin-login.html', 'ui/admin-forbidden.html', 'port/text.json', 'port/admin-docs.json'];
const SERVED = new Set(['lyn', 'nav', 'hmr']);

let minifyFn;
try {
  minifyFn = (await import('terser')).minify;
} catch {
  console.error('This needs terser: run npm install first.');
  process.exit(1);
}

const OPTIONS = { ecma: 2020, compress: { passes: 2 }, mangle: true, format: { comments: false } };
const banner = (name) => `/*! Lyn Pascal runtime${name === 'lyn' ? '' : ': ' + name} | MIT | https://lynjsx.com/pascal (source: runtime/${name}.js) */\n`;

async function min(code, what) {
  const res = await minifyFn(code, OPTIONS);
  return res.code;
}

function parseBuiltins(source) {
  const params = /^\(\((\{[^}]*\})\) => \{$/m.exec(source);
  if (!params) throw new Error('pascal.js: factory line not in expected shape');
  const helpers = {};
  const functions = {};
  let current = null;
  let kind = null;
  for (const line of source.split(/\r?\n/)) {
    let m;
    if ((m = /^  function ([A-Za-z_]\w*)\(/.exec(line))) {
      [kind, current] = ['helper', m[1]];
      helpers[current] = line;
      continue;
    }
    if (kind === 'helper') {
      helpers[current] += '\n' + line;
      if (line === '  }') [kind, current] = [null, null];
      continue;
    }
    if ((m = /^    ([A-Za-z_]\w*)(?:\(|,$|: )/.exec(line))) {
      [kind, current] = ['function', m[1]];
      functions[current] = line;
      continue;
    }
    if (kind === 'function') {
      if (line === '  };' || line.startsWith('    // ')) {
        [kind, current] = [null, null];
        continue;
      }
      functions[current] += '\n' + line;
    }
  }
  return { params: params[1], helpers, functions };
}

function needsOf(helpers, functions) {
  const needs = {};
  const all = { ...helpers, ...functions };
  for (const [name, code] of Object.entries(all)) {
    const deps = new Set();
    for (const m of code.matchAll(/\bpas\.([A-Za-z_]\w*)/g)) {
      if (m[1] !== name && m[1] in functions) deps.add(m[1]);
    }
    for (const helper of Object.keys(helpers)) {
      if (helper !== name && new RegExp('(?<![\\w$.])' + helper + '\\b').test(code)) deps.add(helper);
    }
    needs[name] = [...deps];
  }
  return needs;
}

async function buildBuiltins(source) {
  const { params, helpers, functions } = parseBuiltins(source);
  const out = { params: params.replace(/\s+/g, ''), helpers: {}, functions: {}, needs: needsOf(helpers, functions) };
  for (const [name, code] of Object.entries(helpers)) {
    out.helpers[name] = (await min(code, 'pascal.js ' + name)).replace(/;$/, '');
  }
  for (const [name, code] of Object.entries(functions)) {
    const clean = code.replace(/,\s*$/, '');
    const wrapped = await min('var o = {\n' + clean + '\n};', 'pascal.js ' + name);
    const m = /^var o=\{([\s\S]*)\};?$/.exec(wrapped);
    if (!m) throw new Error(`pascal.js ${name}: unexpected minified shape`);
    out.functions[name] = m[1];
  }
  return out;
}

mkdirSync(dist, { recursive: true });
const manifest = { sources: {} };
for (const name of [...FILES, 'pascal']) {
  const source = readFileSync(join(here, name + '.js'), 'utf8');
  manifest.sources[name + '.js'] = createHash('sha256').update(source).digest('hex');
  if (name === 'pascal') {
    writeFileSync(join(dist, 'pascal.json'), JSON.stringify(await buildBuiltins(source), null, 1) + '\n');
    continue;
  }
  const code = (SERVED.has(name) ? banner(name) : '') + (await min(source, name + '.js')) + '\n';
  writeFileSync(join(dist, name + '.js'), code);
}
for (const name of COPIED) {
  const content = readFileSync(join(here, name));
  manifest.sources[name] = createHash('sha256').update(content).digest('hex');
  writeFileSync(join(dist, basename(name)), content);
}
// The components that Studio can add to a project
const kit = JSON.parse(readFileSync(join(here, 'port/kit/kit.json'), 'utf8')).map((c) => ({ ...c, source: readFileSync(join(here, 'port/kit', c.name + '.lynpa'), 'utf8') }));
const kitText = JSON.stringify(kit, null, 1) + '\n';
manifest.sources['port/kit'] = createHash('sha256').update(kitText).digest('hex');
writeFileSync(join(dist, 'kit.json'), kitText);
writeFileSync(join(dist, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n');
console.log('Lyn Pascal runtime/dist built cleanly.');
