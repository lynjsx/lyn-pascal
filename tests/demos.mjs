// The examples: every page as in development, some of what one does there, and what is open to whom in production.
import { example, serve, open, ask, rpc, check, same, done, sleep } from './lib.mjs';

const only = process.argv.slice(2);
const wanted = name => !only.length || only.includes(name);
const jarOf = r => Object.fromEntries((r.cookie || '').split('; ').filter(Boolean).map(c => [c.slice(0, c.indexOf('=')), c.slice(c.indexOf('=') + 1)]));
const PRODUCTION = { APP_ENV: 'production', APP_KEY: 'zq8f3nVx0LwT7pRk2HsYb5JcEu9GmDa1', DEMO_PASSWORD: 'only-for-this-test' };

/** Every page answers with what is said, without an error in the browser */
async function pages(s, urls, jar = {}) {
  for (const [u, wants = 200] of urls.map(x => [].concat(x))) {
    const p = await open(s, u, { jar });
    check(p.status === wants && p.errors.length === 0, `${s.name}: ${u} (${wants})`, `${p.status} ${p.errors.map(e => e.slice(0, 300)).join('\n')}`);
    p.close();
  }
}
async function start(name, options) {
  const s = await serve(example(name), options);
  s.name = name;
  return s;
}
/** The panels that the example gives Lyn Admin: they answer somebody who may, nobody else, and tell no secrets */
async function panels(s, count, cookie = '') {
  const A = '/_lyn/admin/api/', headers = { 'X-Lyn-Admin': '1', 'Content-Type': 'application/json' };
  const post = (what, body, as = cookie) => ask(s, A + what, { method: 'POST', headers, body: JSON.stringify(body), cookie: as });
  if (!cookie) cookie = (await post('dev-login', { id: 1 })).cookie;
  const { json } = await ask(s, A + 'schema', { headers, cookie });
  const own = (json?.items || []).filter(p => p.discovery === 'attribute' && !['form', 'action'].includes(p.type) && p.params.every(x => !x.required));
  check(own.length >= count, `${s.name}: ${count} panels in Lyn Admin`, `${json?.error} ${JSON.stringify(json?.items?.map(p => [p.title, p.type, p.discovery, p.params.filter(x => x.required).map(x => x.name)]))}`);
  for (const p of own) {
    const r = await post('invoke', { id: p.id, args: {} });
    check(r.status === 200 && r.json?.ok !== false && !/pbkdf2|password_hash":"[^"*]/.test(r.text), `${s.name}: the panel ${p.title || p.id}`, `${r.status} ${r.text.slice(0, 300)}`);
    // (the roster's accounts aren't in a table that Lyn Admin knows: while developing it is then open on this computer)
    if (s.name !== 'roster') same((await post('invoke', { id: p.id, args: {} }, 'none=1')).status, 401, `${s.name}: the panel ${p.title || p.id} for nobody`);
  }
}
const refused = async (s, fn, args, status, what, cookie = '') => { const r = await rpc(s, fn, args, { cookie }); check(r.status === status, `${s.name}: ${what}`, `${r.status} ${r.text.slice(0, 200)}`); return r; };

if (wanted('board')) {
  const s = await start('board');
  await pages(s, ['/']);
  const p = await open(s, '/');
  const titles = () => p.all('.card .title').map(x => x.textContent.trim());
  const before = titles();
  await p.click(p.all('.toolbar button')[2]);
  check(titles().join() !== before.join() && [...titles()].sort().join() === [...before].sort().join(), 'board: the cards in another order', titles());
  const pill = p.text('.pill.plain');
  await p.click('.card input[type=checkbox]');
  check(p.text('.pill.plain') !== pill, 'board: a card is ticked off', p.text('.pill.plain'));
  same(p.errors, [], 'board: no error');
  p.close();
  await s.stop();
}
if (wanted('site')) {
  const s = await start('site');
  await pages(s, ['/', '/about', '/products', ['/nowhere', 404]]);
  await s.stop();
}
if (wanted('app')) {
  const s = await serve('examples/app.lynpa');
  s.name = 'app.lynpa';
  await pages(s, ['/']);
  await s.stop();
}

if (wanted('kanban')) {
  let s = await start('kanban');
  await pages(s, ['/', '/sprints', '/team', '/insights', '/jobs', '/login']);
  const jar = {};
  const p = await open(s, '/', { jar });
  const cards = p.all('.task-card').length;
  await p.click('.kanban-col [title="Quick-add task"]');
  await p.type('.quick-input', 'A task from the test');
  await p.submit('.quick-form');
  await p.until(() => p.all('.task-card').length === cards + 1, 'one card more');
  await p.click('.task-card');
  await p.until(() => p.find('.drawer-panel'), 'the drawer of a card');
  same(p.errors, [], 'kanban: no error');
  p.close();
  const n = await open(s, '/insights', { jar });
  // The component that every language's Kanban has: a server function, and an if that follows its answer
  const press = t => n.click(n.all('button').find(b => b.textContent.trim() === t));
  await press('More');
  await press('Check the size');
  await n.until(() => n.text('main').includes('Fits in one sprint') && !n.text('main').includes('Task size:'), 'the answer in place of the form');
  await press('Change');
  for (let i = 0; i < 6; i++) await press('More');
  await press('Check the size');
  await n.until(() => n.text('main').includes('Split this task'), 'another answer for 8 points');
  same(n.errors, [], 'kanban: the size of a task');
  n.close();
  await panels(s, 5);
  await s.stop();
  s = await start('kanban', { env: PRODUCTION });
  for (const u of ['/', '/team', '/insights']) check([302, 401].includes((await ask(s, u)).status), `kanban: ${u} asks for a sign-in in production`);
  for (const u of ['/api/board', '/api/tasks', '/api/export.csv', '/api/admin/users', '/api/attachments/1/download']) same((await ask(s, u)).status, 401, `kanban: ${u} without a sign-in`);
  await refused(s, 'switchUser', [1], 403, 'nobody signs in without a password in production');
  const known = await rpc(s, 'signInUser', ['maya@sprintflow.io', 'demo1234']);
  check(known.json?.result?.ok === false && !known.cookie, 'kanban: the password that everybody knows is none in production', known.text);
  await refused(s, 'loadKanbanBoard', ['SFL'], 401, 'the board without a sign-in');
  const maya = await refused(s, 'signInUser', ['maya@sprintflow.io', PRODUCTION.DEMO_PASSWORD], 200, 'DEMO_PASSWORD is');
  const lucas = await refused(s, 'signInUser', ['lucas@sprintflow.io', PRODUCTION.DEMO_PASSWORD], 200, 'a member');
  same((await ask(s, '/api/admin/users', { cookie: lucas.cookie })).status, 403, 'kanban: the list of accounts isn\'t for a member');
  const users = await ask(s, '/api/admin/users', { cookie: maya.cookie });
  check(users.status === 200 && !/password|pbkdf2/.test(users.text), 'kanban: for an admin, without the passwords', users.text.slice(0, 200));
  await refused(s, 'adminCreateMember', ['Eve', 'eve@example.com', 'admin', 'x'], 403, 'a member makes no accounts', lucas.cookie);
  await refused(s, 'deleteKanbanTask', [1], 401, 'nor a guest deletes a task');
  await s.stop();
}

// A public demo: DEMO_LOGIN=on shows the accounts and their password in production too, and only then
if (wanted('open')) {
  const env = { ...PRODUCTION, DEMO_LOGIN: 'on' };
  for (const [name, fn, arg, word] of [['kanban', 'switchUser', 1, '[type=password]'], ['roster', 'switch_persona', 1, '[type=password]'], ['coop', 'coopSwitchDemo', 'elena@coop.local', '.demo-grid']]) {
    const s = await start(name, { env });
    const p = await open(s, '/login', { jar: {} });
    if (name === 'coop') await p.click(p.all('.demo-btn')[0]);
    check(p.all('.demo-btn').length > 3 && p.find('[type=password]').value === env.DEMO_PASSWORD && p.find(word), `${name}: a public demo shows its accounts`, p.find('[type=password]')?.value);
    await p.submit('form');
    await sleep(300);
    same(p.errors.filter(e => !/navigation/i.test(String(e))), [], `${name}: no error at the sign-in`);
    p.close();
    const taken = await refused(s, fn, [arg], 200, 'one press takes an account of a public demo');
    same((await ask(s, '/', { cookie: taken.cookie })).status, 200, `${name}: and it is signed in`);
    same((await ask(s, '/', {})).status === 200 && name !== 'site' ? 'open' : 'asks', 'asks', `${name}: nobody is signed in unasked`);
    await s.stop();
    const closed = await start(name, { env: PRODUCTION });
    const q = await open(closed, '/login', { jar: {} });
    check(q.all('.demo-btn').length === 0 && q.find('[type=password]').value === '' && !(await ask(closed, '/login')).text.includes(PRODUCTION.DEMO_PASSWORD), `${name}: without DEMO_LOGIN the page shows neither`);
    q.close();
    await closed.stop();
  }
}

if (wanted('roster')) {
  let s = await start('roster');
  await pages(s, ['/', '/requests', '/staff', '/analytics', '/jobs', '/login']);
  await panels(s, 4, (await rpc(s, 'switch_persona', [1])).cookie);
  await s.stop();
  s = await start('roster', { env: PRODUCTION });
  await refused(s, 'switch_persona', [1], 403, 'nobody signs in without a password in production');
  for (const fn of ['list_week_roster', 'get_analytics']) await refused(s, fn, [''], 401, `${fn} without a sign-in`);
  for (const fn of ['list_staff_directory', 'list_requests']) await refused(s, fn, [], 401, `${fn} without a sign-in`);
  same((await ask(s, '/api/payroll.csv')).status, 401, 'roster: the payroll without a sign-in');
  const elena = await refused(s, 'sign_in_employee', ['elena@shiftgrid.io', PRODUCTION.DEMO_PASSWORD], 200, 'the manager signs in');
  const priya = await refused(s, 'sign_in_employee', ['priya@shiftgrid.io', PRODUCTION.DEMO_PASSWORD], 200, 'an employee signs in');
  same((await ask(s, '/api/payroll.csv', { cookie: priya.cookie })).status, 403, 'roster: the payroll isn\'t for an employee');
  same((await ask(s, '/api/payroll.csv', { cookie: elena.cookie })).status, 200, 'roster: but for the manager');
  const seen = async (cookie, fn, args) => (await rpc(s, fn, args, { cookie })).json?.result?.employees || [];
  for (const [fn, args] of [['list_week_roster', ['']], ['list_staff_directory', []]]) {
    const staff = await seen(priya.cookie, fn, args), boss = await seen(elena.cookie, fn, args);
    check(staff.length > 5 && staff.every(e => e.hourly_rate === null && !e.email && !e.password_hash), `roster: ${fn} doesn't tell an employee what others earn`, staff[0]);
    check(boss.length > 5 && boss.some(e => e.hourly_rate > 0) && boss.every(e => !e.password_hash), `roster: ${fn} tells the manager`, boss[0]);
  }
  await refused(s, 'get_analytics', [''], 403, 'the budget isn\'t for an employee', priya.cookie);
  await refused(s, 'publish_week', [''], 403, 'nor does one publish the week', priya.cookie);
  await pages(s, ['/', '/requests', '/staff', ['/analytics', 302]], jarOf(priya));
  await s.stop();
}

if (wanted('coop')) {
  let s = await start('coop');
  await pages(s, ['/', '/savings', '/loans', '/appliances', '/store', '/raffles', '/balances', '/employees', '/approvals', '/board', '/petty-cash', '/login', '/signup']);
  const p = await open(s, '/savings', { jar: {} });
  await p.click(p.all('.tab-btn').find(b => /Withdraw/.test(b.textContent)));
  await p.type('#wdr-amt', '500');
  await p.submit('form');
  await p.until(() => /Withdrawal processed/.test(p.text('body')), 'the withdrawal');
  same(p.errors, [], 'coop: no error');
  p.close();
  await panels(s, 4, (await rpc(s, 'coopSwitchDemo', ['elena@coop.local'])).cookie);
  await s.stop();
  s = await start('coop', { env: PRODUCTION });
  await refused(s, 'coopSwitchDemo', ['member@coop.ph'], 403, 'nobody signs in without a password in production');
  for (const u of ['/api/v1/members', '/api/v1/ledger.csv']) same((await ask(s, u)).status, 401, `coop: ${u} without a sign-in`);
  const ledger = await ask(s, '/export/ledger.csv');
  check(ledger.status !== 200, 'coop: nor the other address of the ledger', String(ledger.status));
  await refused(s, 'loansApply', [1, 1000, 6, 'x', []], 401, 'no loan without a sign-in');
  await refused(s, 'employeesRefresh', [], 401, 'no list of employees either');
  const no = r => r.status >= 400 || r.json?.result?.ok === false;
  const carla = await refused(s, 'coopSignIn', ['carla@coop.local', PRODUCTION.DEMO_PASSWORD], 200, 'a member signs in');
  for (const [fn, args, what] of [['savingsDeposit', [3, 'savings', 5000, 'x'], 'makes herself no money'], ['savingsPostDividends', [5, 5], 'posts no dividends'], ['submitDisburseLoan', [1], 'pays out no loan'],
    ['submitMemberDecision', [7, 'approve'], 'takes in no member'], ['submitReplenish', [1000, 'x'], 'fills no petty cash'], ['submitRaffleDraw', [1, 0], 'draws no raffle'], ['submitStoreOrderStatus', [1, 'completed'], 'completes no order']]) {
    const r = await rpc(s, fn, args, { cookie: carla.cookie });
    check(no(r), `coop: a member ${what}`, r.text.slice(0, 200));
  }
  for (const args of [['savings', -500, 'x'], ['savings', 1e9, 'x'], ['savings', 'NaN', 'x']]) check(no(await rpc(s, 'savingsWithdraw', args, { cookie: carla.cookie })), `coop: withdrawing ${args[1]} isn't possible`);
  const members = await ask(s, '/api/v1/members', { cookie: carla.cookie });
  check(members.status === 200 && !/salary|password|phone|@coop\.local/i.test(members.text), 'coop: a member reads no salaries, addresses or passwords of others', members.text.slice(0, 300));
  await s.stop();
}

if (wanted('forum')) {
  let s = await start('forum');
  await pages(s, ['/', '/tags', '/categories', '/leaderboard', '/search?q=lyn', '/t/1', ['/p/1', 302], '/u/ada', ['/nowhere', 404]]);
  const ada = jarOf(await rpc(s, 'demoSignIn', ['ada', '/']));
  await pages(s, ['/new', '/notifications', '/bookmarks', '/messages', '/settings', '/mod', '/t/1'], ada);
  await panels(s, 4);
  await s.stop();
  s = await start('forum', { env: PRODUCTION });
  await refused(s, 'demoSignIn', ['ada', '/'], 403, 'nobody signs in without a password in production');
  await pages(s, ['/', '/t/1', '/login', '/signup', ['/mod', 302], ['/settings', 302]]);
  const up = await refused(s, 'signUp', ['newcomer', 'New <script>', 'new@example.com', 'a long password'], 200, 'an account');
  await refused(s, 'changeRole', [1, 'admin'], 403, 'a member changes no roles', up.cookie);
  await refused(s, 'findMembers', ['', ''], 403, 'nor reads the list of members', up.cookie);
  const r = await refused(s, 'replyToThread', [1, '[x](javascript:alert(1)) <img src=x onerror=alert(1)> **bold**', 0], 200, 'a reply', up.cookie);
  const page = await open(s, '/t/1', { jar: jarOf(up) });
  const mine = page.all('article').at(-1)?.innerHTML || '';
  check(r.json?.ok && /<strong>bold<\/strong>/.test(mine) && !page.all('article a').some(a => /^javascript:/i.test(a.href)) && !page.find('article img[onerror]'), 'forum: a reply is Markdown, not HTML', mine.slice(0, 500));
  page.close();
  for (const to of ['//other.example', '/\\other.example', 'https://other.example', '/\t/other.example']) {
    const inn = await rpc(s, 'signIn', ['newcomer', 'a long password', to]);
    check(inn.status === 200 && !/other\.example/.test(inn.text), `H-09: after signing in nobody is sent to ${JSON.stringify(to)}`, inn.text.slice(0, 200));
  }
  await s.stop();
}

done('demos');
