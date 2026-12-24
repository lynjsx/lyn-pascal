// How much of src/ the tests run, line by line:   node tests/coverage.mjs [suite ...] [--missing=lyn_auth] [--keep]
// Free Pascal has no tool for this, and kcov stands still on macOS. So a copy of the project is built with each source
// line noting that it was run (tests/lines/), and the tests run on that. macOS on Apple silicon only.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { crc32 } from 'node:zlib';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
if (process.platform !== 'darwin' || process.arch !== 'arm64') { console.error('Only on macOS with Apple silicon'); process.exit(2); }
const options = process.argv.slice(2).filter(a => a.startsWith('--')), only = process.argv.slice(2).filter(a => !a.startsWith('--'));
const missing = options.find(o => o.startsWith('--missing='))?.slice(10);
const copy = path.join(root, 'build/coverage/project'), found = path.join(root, 'build/coverage/found');
const say = (bin, args, more = {}) => {
  const r = spawnSync(bin, args, { cwd: copy, encoding: 'utf8', maxBuffer: 1 << 28, ...more, env: { ...process.env, LYN_COVERAGE: found, ...more.env } });
  if (r.status !== 0) console.error(`${bin} ${args.join(' ')}: ${r.status}\n${(r.stdout + r.stderr).slice(-3000)}`);
  return r;
};

if (!options.includes('--keep')) {
  fs.rmSync(path.join(root, 'build/coverage'), { recursive: true, force: true });
  fs.mkdirSync(found, { recursive: true });
  const names = spawnSync('git', ['ls-files', '-co', '--exclude-standard'], { cwd: root, encoding: 'utf8' }).stdout.split('\n').filter(Boolean);
  for (const f of names) if (fs.existsSync(path.join(root, f))) fs.cpSync(path.join(root, f), path.join(copy, f), { recursive: true });
  fs.symlinkSync(path.join(root, 'node_modules'), path.join(copy, 'node_modules'));
  const fpc = `FPC=fpc -al -FD${path.join(copy, 'tests/lines')}`;
  if (say('make', ['bin/lynpa', 'build/units-check', 'build/visitor-check', fpc]).status !== 0) process.exit(1);
  const lib = path.join(copy, 'build/hits.dylib');
  if (say('cc', ['-dynamiclib', '-o', lib, path.join(copy, 'tests/lines/hits.c')]).status !== 0) process.exit(1);
  const env = { DYLD_INSERT_LIBRARIES: lib };
  const suites = only.length ? only : ['units', ...fs.readFileSync(path.join(root, 'Makefile'), 'utf8').match(/^SUITES := (.*)$/m)[1].split(' ')];
  for (const suite of suites) {
    const from = Date.now();
    const all = suite === 'units' ? ['units', 'visitor'].map(t => say(`build/${t}-check`, ['build/tmp/units/files'], { env })) : [say(process.execPath, [`tests/${suite}.mjs`], { env })];
    console.log(`${suite}: ${all.map(r => (r.stdout.trim().split('\n').at(-1))).join('; ')} (${Math.round((Date.now() - from) / 1000)} s)`);
  }
}

const run = new Set();
for (const f of fs.readdirSync(found).filter(f => f.endsWith('.hits'))) for (const l of fs.readFileSync(path.join(found, f), 'utf8').split('\n')) run.add(l);
let all = 0, hit = 0;
const rows = [];
for (const f of fs.readdirSync(path.join(root, 'src'), { recursive: true }).map(String).filter(f => /\.(pas|lpr)$/.test(f))) {
  const name = path.basename(f), list = path.join(found, `${name}.lines`);
  if (!fs.existsSync(list)) continue;
  const lines = fs.readFileSync(list, 'utf8').split(' ').map(Number), done = lines.filter(l => run.has(`${crc32(name)} ${l}`));
  all += lines.length;
  hit += done.length;
  rows.push([done.length / lines.length, `${(100 * done.length / lines.length).toFixed(1).padStart(6)} %  ${String(done.length).padStart(5)} of ${String(lines.length).padStart(5)}  ${f}`]);
  if (missing && name.startsWith(missing)) {
    const text = fs.readFileSync(path.join(root, 'src', f), 'utf8').split('\n'), was = new Set(done);
    for (const l of lines) if (!was.has(l)) console.log(`${String(l).padStart(5)}  ${text[l - 1]}`);
  }
}
for (const [, row] of rows.sort((a, b) => a[0] - b[0])) console.log(row);
console.log(`${(100 * hit / all).toFixed(1).padStart(6)} %  ${hit} of ${all} lines with code in src/`);
