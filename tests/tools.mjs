// Lyn Studio and Lyn Admin opened as pages, every tab of them, and the language server spoken to as an editor does.
import { spawn } from 'node:child_process';
import path from 'node:path';
import { example, serve, open, check, same, done, sleep, LYNPA } from './lib.mjs';

const dir = example('kanban');
const s = await serve(dir);

for (const [name, url] of [['Studio', '/_lyn/studio'], ['Admin sign-in', '/_lyn/admin/login']]) {
  const p = await open(s, url);
  await p.idle(300);
  same([p.status, p.errors], [200, []], `${name} opens without an error`);
  if (name === 'Studio') {
    const tabs = p.all('nav button, nav a, [data-tab], [data-view]').filter(e => !/^(https?:|\/)/.test(e.getAttribute('href') || ''));
    check(tabs.length >= 7, 'Studio has its tabs', tabs.length);
    for (const t of tabs) {
      if (!t.isConnected) continue;
      const before = p.errors.length;
      await p.click(t);
      await p.idle(150);
      check(p.errors.length === before, `Studio: ${t.textContent.trim().slice(0, 30)}`, p.errors.slice(before));
    }
    const failed = p.calls.filter(c => c.status >= 400);
    same(failed.map(c => `${c.url} ${c.status}`), [], 'Studio gets what it asks for');
    same(p.calls.some(c => c.url.includes('/api/overview')), true, 'Studio reads the app');
  } else {
    await p.click('.dev-acc');
    await p.until(() => p.jar && Object.keys(p.jar).length, 'the session');
    const a = await open(s, '/_lyn/admin', { jar: p.jar });
    await a.idle(300);
    same([a.status, a.errors], [200, []], 'Admin opens without an error');
    const tabs = a.all('nav button, nav a, [data-tab], [data-view], [data-group]').filter(e => !/^(https?:|\/)/.test(e.getAttribute('href') || ''));
    check(tabs.length >= 3, 'Admin has its tabs', tabs.length);
    for (const t of tabs) {
      if (!t.isConnected) continue;
      const before = a.errors.length;
      await a.click(t);
      await a.idle(150);
      check(a.errors.length === before, `Admin: ${t.textContent.trim().slice(0, 30)}`, a.errors.slice(before));
    }
    same(a.calls.filter(c => c.status >= 400).map(c => `${c.url} ${c.status}`), [], 'Admin gets what it asks for');
    a.close();
  }
  p.close();
}
await s.stop();

// ---- The language server ----
const lsp = spawn(LYNPA, ['lsp'], { stdio: ['pipe', 'pipe', 'inherit'] });
process.on('exit', () => lsp.kill('SIGKILL'));
let buffer = Buffer.alloc(0);
const got = [];
lsp.stdout.on('data', d => {
  buffer = Buffer.concat([buffer, d]);
  for (;;) {
    const m = /^Content-Length: (\d+)\r\n(?:[^\r\n]+\r\n)*\r\n/i.exec(buffer.toString('latin1'));
    if (!m || buffer.length < m[0].length + +m[1]) return;
    got.push(JSON.parse(buffer.subarray(m[0].length, m[0].length + +m[1]).toString()));
    buffer = buffer.subarray(m[0].length + +m[1]);
  }
});
const send = m => { const b = Buffer.from(JSON.stringify({ jsonrpc: '2.0', ...m })); lsp.stdin.write(`Content-Length: ${b.length}\r\n\r\n`); lsp.stdin.write(b); };
const answer = async f => { for (const t = Date.now(); Date.now() - t < 10000; await sleep(10)) { const i = got.findIndex(f); if (i >= 0) return got.splice(i, 1)[0]; } return null; };
let id = 0;
const ask = async (method, params) => { const n = ++id; send({ id: n, method, params }); return (await answer(m => m.id === n))?.result; };
const uri = `file://${path.join(dir, 'ui/pages/Fresh.lynpa')}`;
const page = body => `// @Page('/fresh')\nfunction Fresh(props: TLynVal): TLynNode;\nvar\n  n: TLynVal;\nbegin\n  n := state(0);\n  Result := (${body});\nend;\n`;
const problems = async () => (await answer(m => m.method === 'textDocument/publishDiagnostics'))?.params.diagnostics;

const init = await ask('initialize', { processId: null, rootUri: `file://${dir}`, capabilities: {} });
check(init?.capabilities?.hoverProvider && init.capabilities.documentSymbolProvider && init.capabilities.completionProvider, 'initialize', init);
send({ method: 'initialized', params: {} });
send({ method: 'textDocument/didOpen', params: { textDocument: { uri, languageId: 'lynpa', version: 1, text: page('<p>é {n}</p>') } } });
same(await problems(), [], 'a file that is right');
send({ method: 'textDocument/didChange', params: { textDocument: { uri, version: 2 }, contentChanges: [{ text: page('<p>{n}</b>') }] } });
const bad = await problems();
check(bad?.length === 1 && bad[0].range.start.line === 6 && /p/.test(bad[0].message), 'an error, on its line', bad);
send({ method: 'textDocument/didChange', params: { textDocument: { uri, version: 3 }, contentChanges: [{ text: page('<button onClick={procedure begin m := 1; end}>{n}</button>') }] } });
check((await problems())?.length === 1, 'an error in a handler');
send({ method: 'textDocument/didChange', params: { textDocument: { uri, version: 4 }, contentChanges: [{ text: page('<p>{n}</p>') }] } });
same(await problems(), [], 'and right again');
same((await ask('textDocument/documentSymbol', { textDocument: { uri } }))?.map(x => x.name), ['Fresh'], 'the outline');
check((await ask('textDocument/hover', { textDocument: { uri }, position: { line: 5, character: 9 } }))?.contents?.value?.includes('state'), 'a line about state');
const hover = async (word, was = uri) => (await ask('textDocument/hover', { textDocument: { uri: was }, position: { line: 0, character: 3 } }))?.contents?.value || null;
const loose = 'untitled:Untitled-1';
for (const word of ['context', 'live', 'call', 'navigate', 'is_allowed', 'LynClasses']) {
  send({ method: 'textDocument/didChange', params: { textDocument: { uri: loose, version: 1 }, contentChanges: [{ text: `${word}(` }] } });
  await problems();
  check((await hover(word, loose))?.includes('`' + word), `a line about ${word}`);
}
send({ method: 'textDocument/didChange', params: { textDocument: { uri: loose, version: 2 }, contentChanges: [{ text: 'nothing\n// @Pagge(1)\nfunction A: TLynNode;' }] } });
check(/no \/\/ @Pagge/.test((await problems())?.[0]?.message), 'a note that there isn\'t, in a file without a place');
same([await hover('nothing', loose), await ask('textDocument/documentSymbol', { textDocument: { uri: loose } })], [null, []], 'no line about other words, and no outline of a file that can\'t be read');
send({ method: 'textDocument/didChange', params: { textDocument: { uri: loose, version: 3 }, contentChanges: [] } });
send({ method: 'workspace/unheardOf', params: {} });
send({ id: 'far', method: 'workspace/unheardOf', params: {} });
same((await answer(m => m.id === 'far'))?.error?.code, -32601, 'a question it doesn\'t know');
send([1, 2]);
send({ id: 'odd', method: 'textDocument/hover', params: 7 });
check((await answer(m => m.id === 'odd')) !== null, 'a message that makes no sense is answered');
lsp.stdin.write('Content-Length: 3\r\n\r\n{{{');
const words = await ask('textDocument/completion', { textDocument: { uri }, position: { line: 0, character: 4 } });
check((words?.items || words)?.some(w => w.label === '@Page'), 'words to complete');
await ask('shutdown');
const over = new Promise(r => lsp.on('close', r));
send({ method: 'exit' });
same(await Promise.race([over, sleep(5000).then(() => 'still there')]), 0, 'exit');
done('tools');
