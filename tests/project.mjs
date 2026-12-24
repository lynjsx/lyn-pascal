// An app's files: the standard folders and the older ones, lyn.json, .env, the two extensions, and lynpa's makers.
import fs from 'node:fs';
import path from 'node:path';
import { app, serve, ask, rpc, run, check, same, done, view, sleep, freePort, TMP } from './lib.mjs';

const text = f => fs.readFileSync(f, 'utf8');
const files = dir => fs.readdirSync(dir, { recursive: true }).map(String).filter(f => !f.startsWith('.lyn-cache') && fs.statSync(path.join(dir, f)).isFile()).sort();
const page = (name, url, body, notes = '') => view(name, '', `  Result := (${body});`, `// @Page('${url}')${notes}`);
const checked = async dir => { const r = await run(['check', dir]); return { ok: r.code === 0, out: r.out }; };

// ---- A new app: folders, lyn.json, .env, and both extensions ----
for (const [preset, ext] of [['default', 'lynpa'], ['minimal', 'lpas'], ['api', 'lpas'], ['saas', 'lpas']]) {
  const dir = path.join(TMP, `my-${preset} shop`);
  fs.rmSync(dir, { recursive: true, force: true });
  const r = await run(['new', dir, `--preset=${preset}`, ...(ext === 'lynpa' ? [] : [`--ext=${ext}`])]);
  check(r.code === 0, `lynpa new --preset=${preset} --ext=${ext}`, r.out);
  const names = files(dir), cfg = JSON.parse(text(path.join(dir, 'lyn.json')));
  same(Object.keys(cfg), ['name', 'sources', 'pages', 'components', 'extension', 'public', 'cache', 'navigation', 'bootstrap', 'database', 'migrations', 'port'], `lyn.json has every key (${preset})`);
  same([cfg.extension, cfg.port, cfg.pages, cfg.database], [ext, 8080, preset === 'api' ? false : 'ui/pages', 'database/app.sqlite'], `and the standard values (${preset})`);
  check(names.some(f => f.endsWith(`.${ext}`)) && !names.some(f => f.endsWith(ext === 'lpas' ? '.lynpa' : '.lpas')), `the files end in .${ext} (${preset})`, names);
  check(!names.some(f => /lynpa/.test(text(path.join(dir, f)))) || ext === 'lynpa', `and no file speaks of the other ending (${preset})`);
  for (const f of ['app/boot.pas', 'database/migrations/.gitkeep', '.gitignore', '.env', ...(preset === 'api' ? [] : [`ui/pages/Index.${ext}`, 'ui/components/.gitkeep'])]) check(names.includes(f), `${f} (${preset})`, names);
  const env = text(path.join(dir, '.env'));
  check(/^APP_ENV=development$/m.test(env) && /^APP_KEY=\w{64}$/m.test(env) && /^APP_NAME="My /m.test(env), `.env (${preset})`, env.replace(/KEY=.*/, 'KEY=...'));
  const c = await checked(dir);
  check(c.ok, `it compiles (${preset}, .${ext})`, c.out);
}
{
  const dir = path.join(TMP, 'wrong-ext');
  fs.rmSync(dir, { recursive: true, force: true });
  const r = await run(['new', dir, '--ext=pas']);
  check(r.code !== 0 && /lynpa or lpas/.test(r.out) && !fs.existsSync(dir), 'an ending that isn\'t one is refused before anything is written', r.out);
}

// ---- A build tidies up after itself, and deletes nothing of the app's, also with the app as its cache folder ----
{
  const own = { 'gen/notes.pas': 'mine', 'gen/table.js': 'mine', 'bin/app_start.sh': 'mine', 'studio/mail/list.json': 'mine', 'studio/mail/a.txt': 'mine',
    ...Object.fromEntries([1, 2, 3, 4, 5, 6].map(n => [`bin/app_v${n}`, 'mine'])) };
  const made = Object.fromEntries([1, 2, 3, 4, 5, 6].map(n => [`bin/app_${String(n).repeat(16)}`, 'an old program']));
  const dir = app('own-cache', { 'ui/pages/Index.lynpa': page('Index', '/', '<main>one</main>'), 'ui/pages/Gone.lynpa': page('Gone', '/gone', '<main>two</main>'), ...own, ...made }, { cache: '.' });
  const old = new Date(Date.now() - 86400000 * 30);
  for (const f of Object.keys({ ...own, ...made })) fs.utimesSync(path.join(dir, f), old, old);
  const s = await serve(dir);
  same((await ask(s, '/')).status, 200, 'an app with "cache": "." runs');
  await s.stop();
  const unit = fs.readdirSync(path.join(dir, 'gen')).find(f => /gone.*\.pas$/i.test(f));
  fs.rmSync(path.join(dir, 'ui/pages/Gone.lynpa'));
  const r = await run(['check', dir]);
  check(r.code === 0, 'and is compiled again', r.out);
  same(Object.keys(own).filter(f => !fs.existsSync(path.join(dir, f)) || text(path.join(dir, f)) !== 'mine'), [], 'everything of the app is still there');
  check(unit && !fs.existsSync(path.join(dir, 'gen', unit)), 'the unit of a page that is gone is not', unit);
  check(Object.keys(made).filter(f => fs.existsSync(path.join(dir, f))).length < 6, 'nor are all of the old programs');
}

// ---- Both endings side by side ----
{
  const dir = app('both', {
    'ui/pages/Index.lynpa': `uses card_ui;\n${page('Index', '/', '<main><Card text="one"/></main>')}`,
    'ui/pages/about.lpas': `uses card_ui;\n${view('About', '', '  Result := (<main>about <Card text="two"/></main>);')}`,
    'ui/pages/Layout.lpas': view('Layout', '', `  Result := (<div id="own">{props['children']}</div>);`, '// @Layout'),
    'ui/pages/404.lpas': view('Lost', '', '  Result := (<p>lost here</p>);', '// @NotFound'),
    'ui/components/Card.lpas': `// @Unit('card_ui')\n${view('Card', 'n: TLynVal;', `  n := state(0);\n  Result := (<b onClick={procedure begin n := n + 1; end}>card {props['text']} {n}</b>);`)}`,
    'ui/data/Api.lpas': `// @Rpc\n// @Public\nfunction plus(a, b: Integer): Integer;\nbegin\n  Result := a + b;\nend;\n`,
    'ui/pages/Old.LPAS': page('Shout', '/shout', '<p>x</p>'),
    'ui/pages/Notes.lpas.txt': 'not source',
  }, { sources: ['ui'], extension: 'lpas' });
  const s = await serve(dir);
  const home = await ask(s, '/'), about = await ask(s, '/about');
  check(home.status === 200 && /id="own"/.test(home.text) && /card (<!--[^>]*-->)*one/.test(home.text), 'a page in .lynpa with a component and a layout in .lpas', home.text.slice(0, 400));
  check(about.status === 200 && /card (<!--[^>]*-->)*two/.test(about.text), 'a page by the name of its .lpas file', about.text.slice(0, 400));
  const lost = await ask(s, '/nowhere');
  check(lost.status === 404 && /lost here/.test(lost.text), 'a 404 page in .lpas', lost.text.slice(0, 200));
  same((await rpc(s, 'plus', [2, 3])).json?.result, 5, 'a function in .lpas, in a folder called data');
  same((await ask(s, '/shout')).status, 404, 'only the exact endings are source');
  await s.stop();
  const list = JSON.parse((await run(['list', dir, '--json'])).out);
  check(JSON.stringify(list).includes('about.lpas') && JSON.stringify(list).includes('Index.lynpa'), 'lynpa list names both');

  // Renamed: nothing of the old file stays
  fs.renameSync(path.join(dir, 'ui/pages/Index.lynpa'), path.join(dir, 'ui/pages/Index.lpas'));
  fs.renameSync(path.join(dir, 'ui/pages/about.lpas'), path.join(dir, 'ui/pages/us.lpas'));
  const s2 = await serve(dir);
  same([(await ask(s2, '/')).status, (await ask(s2, '/about')).status, (await ask(s2, '/us')).status], [200, 404, 200], 'after renaming only the new names are there');
  await s2.stop();

  // One of each
  const twice = async (file, source, says, what) => {
    fs.writeFileSync(path.join(dir, file), source);
    const r = await checked(dir);
    fs.rmSync(path.join(dir, file));
    check(!r.ok && says.every(w => r.out.includes(w)), what, r.out);
  };
  await twice('ui/components/Card.lynpa', view('Card', '', '  Result := (<p>x</p>);'), ['Card.lynpa', 'Card.lpas'], 'one component in two files is an error that names both');
  await twice('ui/pages/Layout.lynpa', view('Layout2', '', `  Result := (<div>{props['children']}</div>);`, '// @Layout'), ['Layout.lynpa', 'Layout.lpas', 'layout'], 'so are two layouts in one folder');
  await twice('ui/pages/Lost.lynpa', view('Lost2', '', '  Result := (<p>x</p>);', '// @NotFound'), ['Lost.lynpa', '404.lpas', '404 page'], 'and two 404 pages');
  await twice('ui/pages/us.lynpa', view('Us2', '', '  Result := (<p>x</p>);'), ['us.lynpa', 'us.lpas', '/us'], 'and two pages with one address');
  same((await checked(dir)).ok, true, 'without them all is well');
}

// ---- lyn.json with mistakes, and older names ----
{
  const index = { 'ui/pages/Index.lynpa': page('Index', '/', '<p>x</p>') };
  for (const [name, cfg, says] of [
    ['a number for a folder', { public: 5 }, /"public" in lyn\.json must be text, not a number/],
    ['a list for the cache', { cache: [] }, /"cache" in lyn\.json must be text, not a list/],
    ['an ending that isn\'t one', { extension: 'pas' }, /"extension" in lyn\.json must be "lynpa" or "lpas"/],
    ['a port that isn\'t one', { port: 'x' }, /"port" in lyn\.json/],
    ['a port too high', { port: 70000 }, /"port" in lyn\.json/],
    ['navigation', { navigation: 'fast' }, /"navigation" in lyn\.json/],
    ['a service without an address', { services: { billing: 7 } }, /"services": "billing" in lyn\.json must be an address/],
    ['sources', { sources: 'ui' }, /"sources" in lyn\.json must be a list/],
    ['a folder of sources that isn\'t there', { sources: ['ui', 'more'] }, /there is no folder more/],
    ['an app\'s start that isn\'t there', { bootstrap: 'app/start.pas' }, /there is no app\/start\.pas/],
    ['no text at all', { database: null }, /"database" in lyn\.json must be text, not null/],
  ]) {
    const r = await run(['check', app('mistake', index, cfg)]);
    check(r.code !== 0 && says.test(r.out) && /lyn\.json/.test(r.out), `lyn.json: ${name}`, r.out);
  }
  const broken = app('mistake', index);
  fs.writeFileSync(path.join(broken, 'lyn.json'), '{"name": ');
  const r = await run(['check', broken]);
  check(r.code !== 0 && /lyn\.json isn't valid JSON/.test(r.out), 'lyn.json that isn\'t JSON', r.out);

  // An app from before: its folders go on working, and it says what they are called now
  const old = app('older', {
    'ui/Pages/Index.lynpa': page('Index', '/', `<p>{DbScalar('SELECT text FROM notes').AsStr}</p>`),
    'bootstrap.pas': "unit bootstrap;\n{$mode objfpc}{$H+}\ninterface\nprocedure BootstrapInit;\nimplementation\nuses lyn_types, lyn_db, lyn_batteries;\nprocedure BootstrapInit;\nbegin\n  DbExec('CREATE TABLE IF NOT EXISTS notes (text TEXT)');\n  DbExec('INSERT INTO notes VALUES (''from before'')');\n  LynStoragePut('a.txt', 'x');\nend;\nend.\n",
    'data/app.sqlite': '', 'data/storage/.keep': '',
  });
  const s = await serve(old);
  check(/from before/.test((await ask(s, '/')).text), 'an app with ui/Pages, bootstrap.pas and data/ works', s.log);
  for (const w of ['ui/Pages is called ui/pages now', 'data/storage is called storage now', 'data/app.sqlite is called database/app.sqlite now', 'bootstrap.pas is called app/boot.pas now']) check(s.log.includes(w), w, s.log);
  await s.stop();
  check(fs.existsSync(path.join(old, 'data/storage/a.txt')) && !fs.existsSync(path.join(old, 'database')), 'and keeps its data where it was', files(old));
}

// ---- Port, .env, and names of environments ----
{
  const port = await freePort();
  const show = page('Index', '/', `<p>[{LynEnv('A', '-')}][{LynEnv('B', '-')}][{LynEnv('C', '-')}][{LynEnv('D', '-')}][{LynEnv('E', '-')}]</p>`);
  const dir = app('port', { 'ui/pages/Index.lynpa': show, '.env': '# a comment\nA=plain # comment\nB="with # and space "\nexport C=\'single $x\'\nD=\nE=from file\n' }, { port });
  const { spawn } = await import('node:child_process');
  const { LYNPA } = await import('./lib.mjs');
  const p = spawn(LYNPA, ['serve', dir], { env: { ...process.env, E: 'from outside' }, stdio: ['ignore', 'pipe', 'pipe'] });
  let log = '', r = null;
  p.stdout.on('data', d => { log += d; }); p.stderr.on('data', d => { log += d; });
  for (let i = 0; i < 600 && !r; i++) { try { r = await ask({ port }, '/'); } catch { await sleep(100); } }
  check(r?.status === 200, 'lynpa serve listens where lyn.json says', log);
  check(r?.text.replace(/<!--.*?-->/g, '').includes('[plain][with # and space ][single $x][-][from outside]'), '.env: comments, quotes, export; what is set outside goes first', r?.text.slice(-400));
  p.kill('SIGTERM');
  await new Promise(done_ => p.on('close', done_));

  // A word that Lyn doesn't know is production: with its checks, without Studio
  const bare = app('env-name', { 'ui/pages/Index.lynpa': page('Index', '/', '<p>x</p>') });
  const none = await run(['serve', bare], { env: { APP_ENV: 'staging', APP_KEY: '' }, timeout: 120000 });
  check(none.code !== 0 && /APP_KEY/.test(none.out) && (none.out.match(/isn't a name that Lyn knows/g) || []).length === 1, 'APP_ENV=staging is production, and it is said once', none.out);
  const key = 'k3y-'.repeat(4) + 'fjw93hf8wh3fg8ow4hf8w';
  for (const [name, status] of [['staging', 404], ['Production', 404], ['prod', 404], ['TEST', 200], ['local', 200], ['dev', 200], ['testing', 200]]) {
    const s = await serve(bare, { env: { APP_ENV: name, APP_KEY: key } });
    same((await ask(s, '/_lyn/studio')).status, status, `Studio with APP_ENV=${name}`);
    await s.stop();
  }
}

// ---- lynpa's makers ----
{
  const dir = app('makers', { 'ui/pages/Index.lpas': page('Index', '/', '<p>x</p>') }, { extension: 'lpas', name: 'Makers' });
  let r = await run(['ui:list', dir]);
  check(r.code === 0 && /KitCard/.test(r.out) && !/in the app/.test(r.out), 'lynpa ui:list', r.out);
  r = await run(['ui:add', 'KitCard', dir]);
  check(r.code === 0 && fs.existsSync(path.join(dir, 'ui/components/KitCard.lpas')), 'lynpa ui:add uses the project\'s ending', r.out + files(dir));
  check(/KitCard +in the app/.test((await run(['ui:list', dir])).out), 'which the list knows');
  r = await run(['ui:add', 'KitCard', dir]);
  check(r.code !== 0 && /already/.test(r.out), 'a second time it is refused', r.out);
  same((await run(['ui:add', 'KitCard', dir, '--force'])).code, 0, 'but for --force');
  same((await run(['ui:add', 'Nothing', dir])).code !== 0, true, 'a component that isn\'t there');
  r = await run(['make:crud', 'Product', dir, '--fields=name:string, price:float, sold:bool']);
  check(r.code === 0 && files(dir).some(f => /ui\/pages\/.*product.*\.lpas$/i.test(f)), 'lynpa make:crud', r.out + files(dir));
  r = await run(['make:crud', 'Product', dir, '--fields=name']);
  check(r.code !== 0 && /hasn't run yet: run it first/.test(r.out), 'nor again while its migration waits', r.out);
  same((await run(['migrate', dir])).code, 0, 'which lynpa migrate runs');
  r = await run(['make:crud', 'Product', dir, '--fields=name']);
  check(r.code !== 0 && /already/.test(r.out), 'not twice', r.out);
  same((await run(['make:model', 'Product', dir])).code, 0, 'lynpa make:model');
  const c = await checked(dir);
  check(c.ok, 'all of it compiles', c.out);
  same((await run(['migrate', dir])).code, 0, 'its migration');
  const url = /Its address: (\S+)/.exec((await run(['make:crud', 'Product', dir, '--fields=name:string, price:float, sold:bool', '--force', '--public'])).out)?.[1];
  const s = await serve(dir);
  same((await ask(s, url || '/none')).status, 200, 'and its page');
  await s.stop();

  // A bundle that another project exported
  const file = path.join(TMP, 'hello.lyn-ui.json');
  const bundle = { schema: 'lyn-ui/v1', name: 'Hello', version: '1.0.0', source: view('Hello', '', '  Result := (<b>hello</b>);') };
  fs.writeFileSync(file, JSON.stringify(bundle));
  r = await run(['ui:install', file, dir]);
  check(r.code === 0 && fs.existsSync(path.join(dir, 'ui/components/Hello.lpas')), 'lynpa ui:install', r.out + files(dir));
  fs.writeFileSync(file, JSON.stringify({ ...bundle, name: '../../Hello' }));
  check((await run(['ui:install', file, dir])).code !== 0 && !fs.existsSync(path.join(TMP, 'Hello.lpas')), 'a name that leads out of the folder is refused');
  check((await run(['ui:install', path.join(TMP, 'none.json'), dir])).code !== 0, 'a file that isn\'t there');
}

done('project');
