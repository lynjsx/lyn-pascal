// The guides. Every Pascal sample names its file in its first line; a guide's samples together are an app, which is
// compiled and served, and every page of it is opened. After that, what the guide says about them is tried.
import fs from 'node:fs';
import path from 'node:path';
import { app, serve, open, rpc, ask, run, check, same, done, sleep, ROOT } from './lib.mjs';

const only = process.argv[2];
const GUIDES = ['README.md', ...fs.readdirSync(path.join(ROOT, 'docs')).filter(f => f.endsWith('.md')).map(f => `docs/${f}`)].filter(f => !only || path.basename(f) === `${only}.md`);
const pages = ['README.md', 'SECURITY.md', 'llms.txt', ...fs.readdirSync(path.join(ROOT, 'docs')).filter(f => f.endsWith('.md')).map(f => `docs/${f}`)];
const read = f => fs.readFileSync(path.join(ROOT, f), 'utf8');

const TESTS = {
  async README(s) { await TESTS['getting-started'](s); },
  async 'getting-started'(s) {
    const p = await open(s, '/');
    const [less, more, order] = p.all('button');
    await p.click(more);
    same([p.text('b'), p.text('p')], ['3', 'Total: 75'], 'the page follows its state');
    await p.click(order);
    await p.idle(50);
    check(p.document.body.textContent.includes('Ordered: 3'), 'a function of the server answers');
    for (let i = 0; i < 3; i++) await p.click(less);
    check(less.disabled, 'a button is disabled by a condition');
    p.close();
  },
  async components(s) {
    const home = await ask(s, '/');
    check(home.text.includes('Hello, Ada!') && home.text.includes('Welcome back.') && home.text.includes('Hello, World!'), 'props and children', home.text);
    const p = await open(s, '/notes');
    const out = () => p.all('.counter output').map(e => e.textContent);
    same(out(), ['1 x 5 = 5', '10 x 5 = 50'], 'state starts with the props');
    await p.click(p.all('.counter button')[1]);
    same(out(), ['1 x 5 = 5', '11 x 5 = 55'], 'each use has its own, and what is worked out follows');
    same(p.all('section li').map(e => [e.className, e.textContent.replace(/\s+/g, ' ').trim()]), [['card is-urgent', '1. Water the plants urgent'], ['card', '2. Read a book']], 'a list with a condition');
    const box = p.find('input[type=checkbox]');
    box.checked = true;
    box.dispatchEvent(new p.window.Event('change', { bubbles: true }));
    await p.idle();
    same(p.all('section li').length, 1, 'filter follows state');
    await p.type('form input', ' <Milk> ');
    await p.submit('form');
    await p.idle(50);
    same([p.text('ol'), p.find('form input').value], ['<Milk>', ''], 'a handler waits for the server');
    await p.submit('form');
    await p.idle(50);
    same(p.text('.problem'), 'A note needs a text.', 'what the server refuses is caught');
    p.close();
  },
  async 'browser-stdlib'(s) {
    const p = await open(s, '/');
    const texts = () => ['a', 'b', 'c', 'd', 'e'].map(id => p.text('#' + id));
    same(texts(), ['Ada has 3 letters', '3 1 3.5 7,000.00', '#new #sale', 'no address', 'Ada: 7'], 'drawn by the server');
    await p.click('button');
    same(texts(), ['Grace has 5 letters', '3 0 3 6,000.00', '#new #sale', 'no address', 'grace: 6'], 'for, case and let in a handler');
    await p.click('button'); await p.click('button');
    same(texts()[0], 'Ada has 3 letters', 'else in a case');
    p.close();
  },
  async database(s, dir) {
    const p = await open(s, '/');
    same([p.text('#total'), p.all('li').map(e => e.textContent)], ['51.00', ['Ada: 50.00', 'Grace: 1.00']], 'a list from the database');
    await p.click('button');
    await p.idle(50);
    same(p.all('li').map(e => e.textContent), ['Ada: 40.00', 'Grace: 11.00'], 'money moves');
    p.close();
    same([(await rpc(s, 'send', [1, 2, 999999])).status, (await rpc(s, 'send', [1, 99, 100])).status], [422, 404], 'or it doesn\'t');
    same((await rpc(s, 'send', [2, 1, 1000])).json.result.map(a => a.cents), [5000, 100], 'and nothing is lost');
  },
  async 'auth-and-middleware'(s) {
    const p = await open(s, '/login');
    await p.type('input[type=email]', 'ada@example.com');
    await p.type('input[type=password]', 'wrong');
    await p.submit('form');
    await p.until(() => p.text('.problem') !== '', 'the refusal');
    same(p.text('.problem'), 'Wrong address or password.', 'a wrong password');
    p.close();
    const signIn = async (email, password) => ({ cookie: (await rpc(s, 'sign_in', [email, password])).cookie });
    const ada = await signIn('ada@example.com', 'ada password'), bo = await signIn('bo@example.com', 'bo password');
    const page = async (who, headers) => ask(s, '/account', { cookie: who?.cookie, headers });
    check((await page()).headers.location === '/login', 'the page asks for it');
    check((await page(ada)).text.includes('<button') && !(await page(bo)).text.includes('<button'), 'a button for a permission');
    same((await page(ada, { 'X-Closed': '1' })).status, 503, 'middleware');
    same([(await rpc(s, 'delete_post', [1], ada)).status, (await rpc(s, 'delete_post', [1], bo)).status, (await rpc(s, 'delete_post', [1])).status], [200, 403, 401], '@Permission');
    same([(await rpc(s, 'edit_post', [1, 'x'], ada)).status, (await rpc(s, 'edit_post', [1, 'x'], bo)).status], [200, 403], 'a gate');
    const again = await signIn('ada@example.com', 'ada password');
    same((await rpc(s, 'change_password', ['ada password', 'a new password'], ada)).status, 200, 'a new password');
    same([(await page(ada)).status, (await page(again)).status], [200, 302], 'ends the other sessions');
    const add = body => ask(s, '/api/people', { method: 'POST', body: JSON.stringify(body), headers: { 'Content-Type': 'application/json' } });
    same((await add({ email: 'x@example.com', age: '20', plan: 'pro', role: 'admin' })).json, { email: 'x@example.com', age: 20, plan: 'pro' }, 'LynValidate keeps what has a rule');
    const bad = await add({ email: 'x', age: 17, plan: 'gold' });
    check(bad.status === 422 && ['email', 'age', 'plan'].every(k => bad.text.includes(`"${k}"`)), 'and says what is wrong', bad.text);
  },
  async 'queue-and-schedule'(s, dir) {
    same((await rpc(s, 'start_export', [5])).status, 401, 'a job needs a sign-in');
    const r = await run(['schedule:run', dir]);
    check(r.code === 0, 'the schedule', r.out);
  },
  async cache(s) {
    const n = async () => /<p>(\d+)<\/p>/.exec((await ask(s, '/')).text)[1];
    const a = await n();
    same(await n(), a, 'the answer is kept');
    await rpc(s, 'forget_answer');
    check(await n() !== a, 'until it is forgotten');
  },
  async 'uploads-and-storage'(s) {
    const png = '\x89PNG\r\n\x1a\n' + 'x'.repeat(50);
    const send = (name, bytes) => ask(s, '/api/pictures', { method: 'POST', headers: { 'Content-Type': 'multipart/form-data; boundary=b' }, body: Buffer.from(`--b\r\nContent-Disposition: form-data; name="picture"; filename="${name}"\r\nContent-Type: image/png\r\n\r\n${bytes}\r\n--b--\r\n`, 'latin1') });
    const ok = await send('../../me.png', png);
    check(ok.status === 201 && /^[0-9a-f]+\.png$/.test(ok.json.name), 'a picture', ok.text);
    const back = await ask(s, `/pictures/${ok.json.name}`);
    same([back.status, back.headers['content-type'], back.headers['content-security-policy']], [200, 'image/png', "default-src 'none'; sandbox"], 'and back');
    same((await send('me.png', '<html><script>1</script></html>')).status, 422, 'a page that is called a picture');
    same((await ask(s, '/pictures/..%2f..%2flyn.json')).status, 400, 'nothing outside');
  },
  async admin(s) {
    const post = (url, body, cookie = '') => ask(s, url, { method: 'POST', body: JSON.stringify(body), cookie, headers: { 'Content-Type': 'application/json', 'X-Lyn-Admin': '1' } });
    same((await rpc(s, 'latest_orders')).status, 401, 'a function of the console needs its guard');
    const wrong = await post('/_lyn/admin/api/login', { email: 'admin', password: 'no' });
    const ok = await post('/_lyn/admin/api/login', { email: 'admin', password: 'docs admin' });
    same([wrong.status, ok.status], [401, 200], 'LYN_ADMIN_PASSWORD');
    const schema = await ask(s, '/_lyn/admin/api/schema', { cookie: ok.cookie, headers: { 'X-Lyn-Admin': '1' } });
    check(schema.text.includes('Latest orders') && schema.text.includes('Cancel this order?'), 'what is there', schema.text.slice(0, 400));
    const a = await post('/_lyn/admin/api/invoke', { id: 'rpc:cancel_order', args: { id: 5, reason: 'x' } }, ok.cookie);
    check(a.status === 200 && a.text.includes('"cancelled":5'), 'an action', a.text);
  },
  async 'ui-components'(s) {
    const p = await open(s, '/');
    same(p.find('main').className, 'page', 'classes');
    await p.click('button');
    same([p.find('main').className, p.find('.menu').style.zIndex, p.find('button').getAttribute('aria-expanded')], ['page has-menu', '101', 'true'], 'a condition and a layer');
    check(p.find('.lyn-badge-success') && p.all('nav a').some(e => /page=3/.test(e.getAttribute('href')) && /q=tea/.test(e.getAttribute('href'))), 'LynUiBadge, LynUiPagination', p.html.slice(0, 1500));
    p.close();
  },
  async microservices(s) {
    const token = async () => (await ask(s, '/try')).text;
    const charge = (token, body) => ask(s, '/internal/charge', { method: 'POST', body, headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` } });
    same((await charge(await token(), '{"member":7,"cents":5000}')).status, 401, 'another body');
    const one = await token();
    same((await charge(one, '{"member":7,"cents":500}')).json, { charged: 500 }, 'the token counts');
    same((await charge(one, '{"member":7,"cents":500}')).status, 401, 'once');
  },
  async pages(s) {
    const item = await ask(s, '/shop/7?sort=price&id=9');
    check(item.text.includes('<title>Item 7</title>') && item.text.includes('<h1>Item 7</h1>') && item.text.includes('Sorted by price') && item.text.includes('name="description"') && item.text.includes('class="site"') && item.text.includes('/style.css'), 'parts of the address, the head, the layout', item.text);
    same([(await ask(s, '/shop/seven')).status, (await ask(s, '/shop/101')).status, (await ask(s, '/shop/a%2Fb')).status], [404, 404, 400], 'what is not there');
    check((await ask(s, '/shop/x')).text.includes('There is nothing at /shop/x.'), 'the page that says so');
    check((await ask(s, '/blog/hello')).text.includes('<h1>hello</h1>'), 'a page by its file');
    check(/^nav/m.test((await ask(s, '/style.css')).text), 'a file');
    same([(await ask(s, '/account')).status, (await ask(s, '/reports')).status], [401, 401], 'pages with a guard');
  },
  async endpoints(s) {
    const p = await open(s, '/');
    await p.click('button');
    await p.idle(50);
    same(p.text('main p'), '3 tickets, 75 in all', 'a handler gets the answer');
    p.close();
    same((await rpc(s, 'order_tickets', [21, 'x'])).json.error, 'Order between 1 and 20 tickets.', 'LynThrow');
    same([(await rpc(s, 'order_tickets', ['x', 'x'])).status, (await rpc(s, 'order_tickets', [1.5, 'x'])).status, (await rpc(s, 'order_tickets', ['2', 'x'])).status, (await rpc(s, 'order_tickets', [1, 'x', 1])).status, (await rpc(s, 'order_tickets', [1])).status], [422, 422, 200, 422, 200], 'arguments');
    same((await rpc(s, 'close_sale')).status, 401, '@Auth');
    same((await ask(s, '/api/items/7?q=x')).json, { id: 7, q: 'x' }, 'a route');
    same([(await ask(s, '/api/items/101')).status, (await ask(s, '/api/items', { method: 'POST', body: '{}', headers: { 'Content-Type': 'application/json' } })).status], [404, 401], 'a route that says no');
    const feed = await ask(s, '/feed.xml');
    check(/rss/.test(feed.headers['content-type']) && /max-age=300/.test(feed.headers['cache-control']), 'its headers', feed.headers);
  },
  async context(s) {
    const p = await open(s, '/');
    await p.click(p.all('main > button')[0]);
    await p.click(p.all('main > button')[1]);
    same(p.text('.badge'), 'Cart (2)', 'every component with it follows');
    await p.click('a[href="/cart"]');
    await p.until(() => p.find('ul'), 'the next page');
    await p.idle(50);
    same(p.all('li').map(e => e.textContent), ['Tea', 'Cake'], 'it stays when the page changes');
    p.close();
  },
  async live(s) {
    const a = await open(s, '/orders'), b = await open(s, '/orders');
    await a.click('button');
    for (const w of [a, b]) await w.until(() => w.all('li').length === 1, 'every page that shows it follows');
    same([b.text('h1'), b.text('li')], ['1 orders', 'Ada'], 'live()');
    a.close(); b.close();
    const w = await open(s, '/weather');
    await w.until(() => w.find('.answer'), 'call() answers');
    same(w.text('.answer'), 'Oslo: 4 degrees', 'call() when the page is ready');
    await w.type('input', 'Reykjavik');
    await w.click('button');
    await w.until(() => /Reykjavik/.test(w.text('.answer')), 'refetch()');
    await w.type('input', '');
    await w.click('button');
    await w.until(() => w.find('.error'), 'an error');
    same(w.text('.error'), 'Which city?', 'its text');
    w.close();
  },
};

for (const guide of GUIDES) {
  const name = path.basename(guide, '.md');
  const text = read(guide);
  const files = {};
  let first = '';
  for (const [, lang, code] of text.matchAll(/```(\w+)\n(.*?)```/gs)) {
    const at = /^(?:\/\/|--|\{|\/\*) ([\w./[\]:-]+\.(?:lynpa|pas|lpr|sql|css))( \(continued\)| [^\n]*\*\/)?\s*\}?\n/.exec(code);
    if (lang === 'pascal' && !at) { check(false, `${guide}: a sample that names no file`, code.slice(0, 200)); continue; }
    if (!at) continue;
    if (/\.lynpa$|\.pas$/.test(at[1])) first ||= at[1];
    files[at[1]] = (at[2] ? files[at[1]] + '\n' : '') + code.slice(at[0].length);
  }
  if (!first) continue;
  const dir = app(name, files, { database: 'database/app.sqlite' });
  if (files['tests/app.lpr']) fs.mkdirSync(path.join(dir, 'tests'), { recursive: true });
  const c = await run(['check', dir]);
  if (!check(c.code === 0 && / 0 problems/.test(c.out), `${guide}: its samples compile`, c.out.slice(0, 1500))) continue;
  if (Object.keys(files).some(f => f.endsWith('.sql'))) {
    const m = await run(['migrate', dir]);
    check(m.code === 0, `${guide}: its migrations`, m.out);
  }
  const s = await serve(dir, { env: { APP_DEBUG: 'true', LYN_ADMIN_PASSWORD: 'docs admin', BILLING_SECRET: `${'k'.repeat(16)}example-only-1234` } });
  try {
    for (const p of JSON.parse((await run(['list', dir, '--json'])).out)) {
      if (p.kind !== 'page' || /[:[{]/.test(p.route)) continue;
      const w = await open(s, p.route);
      check((w.status < 400 || w.status === 401 || w.status === 403) && w.errors.length === 0, `${guide}: ${p.route}`, [w.status, ...w.errors, s.log.slice(-600)]);
      w.close();
    }
    await TESTS[name]?.(s, dir);
  } catch (e) {
    check(false, `${guide}: ${e.message}`, `${e.stack}\n${s.log.slice(-800)}`);
  }
  await s.stop();
}

// What the pages say about each other, the command line and the settings
if (!only) {
  const anchors = f => [...read(f).matchAll(/^#+ (.*)$/gm)].map(m => m[1].toLowerCase().replace(/[^\w\- ]/g, '').replace(/ /g, '-'));
  for (const f of pages) {
    const text = read(f);
    for (const [, to] of text.replace(/```.*?```/gs, '').matchAll(/\]\(([^)\s]+)\)/g)) {
      if (/^(https?|mailto):/.test(to)) continue;
      const [file, part] = to.split('#');
      const at = file ? path.join(path.dirname(f), file) : f;
      check(fs.existsSync(path.join(ROOT, at)) && (!part || anchors(at).includes(part)), `${f}: the link ${to}`);
    }
    for (const [, file] of text.matchAll(/`((?:src|tests|runtime|docs|examples|editors)\/[\w./-]+)`/g)) check(fs.existsSync(path.join(ROOT, file)), `${f}: ${file} exists`);
    check(!/phpeir|zero-dependency|100%|full parity|\bparity\b/i.test(text), `${f}: no claims from elsewhere`);
  }
  const code = fs.readdirSync(path.join(ROOT, 'src'), { recursive: true }).filter(f => /\.(pas|lpr)$/.test(f)).map(f => read(`src/${f}`)).join('\n');
  const known = new Set([...code.matchAll(/\b(?:LynEnv|GetEnvironmentVariable)\('([A-Z_]+)'/g)].map(m => m[1]));
  const told = new Set([...read('docs/cli.md').matchAll(/`([A-Z][A-Z_]{3,})`/g)].map(m => m[1]));
  for (const k of known) check(told.has(k) || ['HOME', 'PATH'].includes(k), `docs/cli.md tells about ${k}`);
  const examples = fs.readdirSync(path.join(ROOT, 'examples'), { recursive: true }).filter(f => /\.(pas|lynpa)$/.test(f) && !f.includes('.lyn-cache')).map(f => read(`examples/${f}`)).join('\n');
  for (const k of told) check(known.has(k) || examples.includes(`LynEnv('${k}'`), `docs/cli.md: ${k} is read somewhere`);
  // Every name of Lyn's in a guide is in the code
  const names = new Set([...code.matchAll(/\b[A-Za-z_]\w*/g)].map(m => m[0].toLowerCase()));
  for (const f of pages) for (const [n] of read(f).matchAll(/\b(?:T?Lyn|ELyn)[A-Z]\w+/g)) check(names.has(n.toLowerCase()), `${f}: ${n} is in the code`);
  const help = (await run(['help'])).out;
  for (const [, cmd] of help.matchAll(/^ {2}([a-z][\w:]+)/gm)) check(read('docs/cli.md').includes(`\`${cmd}`), `docs/cli.md: lynpa ${cmd}`);
  const VERSION = 'incubating: early, not security-reviewed, may change';
  for (const f of ['README.md', 'docs/limits.md', 'docs/getting-started.md', 'SECURITY.md', 'llms.txt']) check(read(f).includes(VERSION), `${f}: "${VERSION}"`);
  check(help.includes(VERSION), 'lynpa help says it too');
}
done('docs');
