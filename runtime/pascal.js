// What Pascal's operators and functions do, for the browser: __pe.pas. A page gets only the functions its
// components use (runtime/dist/pascal.json, made by build.mjs). Each one gives what its namesake in
// src/Runtime/lyn_builtins.pas or the operator in lyn_types.pas gives on the server: tests/test_same_on_both_sides.mjs
// compares them. Texts are counted in bytes, as AnsiString counts them.
(({ php }) => {
  function isMap(v) {
    return v !== null && typeof v === 'object' && !Array.isArray(v) && !(typeof Node === 'function' && v instanceof Node);
  }
  function toArr(v) {
    if (Array.isArray(v)) return v;
    return isMap(v) ? php.ownKeys(v).map((k) => v[k]) : [];
  }
  function toStr(v) {
    if (v === null || v === undefined) return '';
    if (typeof v === 'string') return v;
    if (typeof v === 'number') return Number.isFinite(v) ? String(v === 0 ? 0 : v) : '';
    if (typeof v === 'boolean') return v ? 'true' : 'false';
    if (v instanceof Error) return v.message;
    return typeof v === 'object' ? php.json(v) : String(v);
  }
  function readNum(v) {
    if (typeof v === 'number') return Number.isFinite(v) ? v : null;
    if (typeof v === 'boolean') return v ? 1 : 0;
    if (typeof v !== 'string') return null;
    const t = v.replace(/^[\x00-\x20]+|[\x00-\x20]+$/g, '');
    return /^[-+]?(\d+\.?\d*|\.\d+)(e[-+]?\d+)?$/i.test(t) && Number.isFinite(Number(t)) ? Number(t) : null;
  }
  function toNum(v, d) {
    const n = readNum(v);
    return n === null ? (d === undefined ? 0 : d) : n;
  }
  function toInt(v, d) {
    const n = readNum(v);
    return n === null ? (d === undefined ? 0 : d) : (Math.trunc(n) || 0);
  }
  function isAscii(s) {
    return !/[^\x00-\x7f]/.test(s);
  }
  function bytes(s) {
    return new TextEncoder().encode(s);
  }
  function lowAscii(s) {
    return s.replace(/[A-Z]+/g, (m) => m.toLowerCase());
  }
  function cmpText(a, b) {
    if (a === b) return 0;
    if (isAscii(a) && isAscii(b)) return a < b ? -1 : 1;
    const x = bytes(a);
    const y = bytes(b);
    for (let i = 0; i < x.length && i < y.length; i++) if (x[i] !== y[i]) return x[i] < y[i] ? -1 : 1;
    return x.length < y.length ? -1 : 1;
  }
  function cmp(a, b) {
    if (typeof a === 'string' && typeof b === 'string') return cmpText(a, b);
    const x = toNum(a);
    const y = toNum(b);
    return x < y ? -1 : (x > y ? 1 : 0);
  }
  function group(digits) {
    return digits.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  }
  // n with dec digits after the point, rounded as the number is written (1.005 is 1.01), as Pascal's Format does
  function fixed(n, dec) {
    const m = /^(\d+)(?:\.(\d+))?(?:e([-+]\d+))?$/.exec(String(Math.abs(n)));
    let whole = m[1];
    let frac = m[2] || '';
    const e = Number(m[3] || 0);
    if (e > 0) {
      frac = frac.padEnd(e, '0');
      whole += frac.slice(0, e);
      frac = frac.slice(e);
    } else if (e < 0) {
      frac = whole.padStart(-e + 1, '0').slice(-(-e)) + frac;
      whole = '0';
    }
    const up = frac.length > dec && frac.charCodeAt(dec) >= 53;
    let all = whole + frac.slice(0, dec).padEnd(dec, '0');
    if (up) all = String(BigInt(all) + 1n).padStart(all.length, '0');
    const out = dec > 0 ? all.slice(0, all.length - dec) + '.' + all.slice(all.length - dec) : all;
    return (n < 0 && /[1-9]/.test(out) ? '-' : '') + out;
  }
  function layers() {
    return (window.__LYN_Z__ = window.__LYN_Z__ || {});
  }
  const pas = {
    // Reading a value
    at(o, k) {
      if (o === null || o === undefined) return null;
      if (typeof o === 'string') return null;
      if (Array.isArray(o)) {
        const i = typeof k === 'number' ? k : readNum(k);
        return i !== null && i >= 0 && i < o.length && o[i] !== undefined ? o[i] : null;
      }
      return Object.prototype.hasOwnProperty.call(o, k) && o[k] !== undefined ? o[k] : null;
    },
    elem(o, i) {
      const list = toArr(o);
      return i >= 0 && i < list.length && list[i] !== undefined ? list[i] : null;
    },
    put(o, k, v) {
      if (o === null || typeof o !== 'object') throw new Error('Only a list or a map can get a value under a key');
      if (Array.isArray(o)) {
        const i = readNum(k);
        if (i === null || i < 0 || i > o.length + 100000) throw new Error('A list has no place "' + k + '"');
        while (o.length < i) o.push(null);
        o[i] = v;
      } else php.setKey(o, k, v);
    },
    // Arithmetic and comparison, as TLynVal's operators
    add(a, b) {
      if (typeof a === 'number' && typeof b === 'number') return a + b;
      if (typeof a === 'string' || typeof b === 'string' || (a !== null && typeof a === 'object') || (b !== null && typeof b === 'object')) return toStr(a) + toStr(b);
      return toNum(a) + toNum(b);
    },
    sub(a, b) { return toNum(a) - toNum(b); },
    mul(a, b) { return toNum(a) * toNum(b); },
    div(a, b) { const d = toNum(b); return d === 0 ? 0 : toNum(a) / d; },
    idiv(a, b) { const d = toInt(b); return d === 0 ? 0 : (Math.trunc(toInt(a) / d) || 0); },
    mod(a, b) { const d = toInt(b); return d === 0 ? 0 : (toInt(a) % d || 0); },
    neg(a) { return 0 - toNum(a); },
    eq(a, b) {
      const na = a === null || a === undefined;
      const nb = b === null || b === undefined;
      if (na || nb) return na && nb;
      if (typeof a === 'boolean' || typeof b === 'boolean') return php.bool(a) === php.bool(b);
      if (typeof a === 'number' && typeof b === 'number') return a === b;
      return toStr(a) === toStr(b);
    },
    lt(a, b) { return cmp(a, b) < 0; },
    gt(a, b) { return cmp(a, b) > 0; },
    le(a, b) { return cmp(a, b) <= 0; },
    ge(a, b) { return cmp(a, b) >= 0; },
    isin(item, list) { return toArr(list).some((x) => pas.eq(x, item)); },
    nullor(a, b) { return a === null || a === undefined ? b() : a; },
    bool(v) { return php.bool(v); },
    // A value as markup shows it: a number as text is written the same way everywhere
    show(v) { return typeof v === 'number' ? toStr(v) : v; },
    // Conversions
    truthy(v) { return php.bool(v); },
    str(v) { return toStr(v); },
    num(v, d) { return toNum(v, d); },
    asint(v, d) { return v === null || v === undefined ? (d === undefined ? 0 : d) : toInt(v, d); },
    asstr(v, d) { return v === null || v === undefined ? (d === undefined ? '' : d) : toStr(v); },
    inttostr(v) { return toStr(toInt(v)); },
    strtoint(v) { return toInt(v); },
    strtointdef(v, d) { return toInt(v, d); },
    floattostr(v) {
      const n = Number(toNum(v).toPrecision(15));
      const a = Math.abs(n);
      if (a === 0 || (a >= 0.0001 && a < 1e15)) return toStr(n);
      return n.toExponential().replace('e+', 'E').replace('e', 'E');
    },
    strtofloat(v) { return toNum(v); },
    strtofloatdef(v, d) { return toNum(v, d); },
    booltostr(v) { return php.bool(v) ? 'true' : 'false'; },
    coalesce(a, b) { return a === null || a === undefined || a === '' ? b : a; },
    // Texts
    length(v) {
      if (v === null || v === undefined) return 0;
      if (typeof v === 'string') return isAscii(v) ? v.length : bytes(v).length;
      return typeof v === 'object' ? toArr(v).length : 0;
    },
    count(v) { return pas.length(v); },
    copy(s, from, len) {
      const t = toStr(s);
      const at = toInt(from, 1);
      const start = Math.max(at, 1) - 1;
      const n = len === undefined ? Infinity : Math.max(0, toInt(len));
      if (isAscii(t)) return t.slice(start, start + n);
      return new TextDecoder().decode(bytes(t).slice(start, start + n));
    },
    pos(sub, s) {
      const t = toStr(s);
      const x = toStr(sub);
      const i = x === '' ? -1 : t.indexOf(x);
      return i < 0 ? 0 : pas.length(t.slice(0, i)) + 1;
    },
    lowercase(s) { return lowAscii(toStr(s)); },
    lower(s) { return lowAscii(toStr(s)); },
    uppercase(s) { return toStr(s).replace(/[a-z]+/g, (m) => m.toUpperCase()); },
    upper(s) { return pas.uppercase(s); },
    trim(s) { return toStr(s).replace(/^[\x00-\x20]+|[\x00-\x20]+$/g, ''); },
    trimstr(s) { return pas.trim(s); },
    trimleft(s) { return toStr(s).replace(/^[\x00-\x20]+/, ''); },
    trimright(s) { return toStr(s).replace(/[\x00-\x20]+$/, ''); },
    stringreplace(s, from, to, how) {
      const f = toStr(from);
      if (f === '') return toStr(s);
      const h = how === undefined ? 'all' : toStr(how);
      // Letters of any case: a to z only, as in Pascal
      const find = f.replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/[a-z]/gi, (c) => (h.includes('case') ? `[${c.toLowerCase()}${c.toUpperCase()}]` : c));
      return toStr(s).replace(new RegExp(find, h.includes('all') ? 'g' : ''), () => toStr(to));
    },
    splitstring(s, sep) {
      const t = toStr(s);
      const by = sep === undefined ? ',' : toStr(sep);
      return t === '' ? [] : (by === '' ? [t] : t.split(by));
    },
    join(arr, sep) { return toArr(arr).map(toStr).join(sep === undefined ? ',' : toStr(sep)); },
    containsstr(s, sub) { return toStr(sub) !== '' && toStr(s).includes(toStr(sub)); },
    containstext(s, sub) { return toStr(sub) !== '' && lowAscii(toStr(s)).includes(lowAscii(toStr(sub))); },
    startswith(s, x) { return toStr(s).startsWith(toStr(x)); },
    endswith(s, x) { return toStr(s).endsWith(toStr(x)); },
    // FormatFloat's patterns: 0, 0.00, 0.##, #,##0.00, with text before and after
    formatfloat(fmt, v) {
      const m = /^([^#0.,]*)([#0.,]+)([^]*)$/.exec(toStr(fmt).split(';')[0]);
      const n = toNum(v);
      if (!m) return toStr(fmt);
      const dot = m[2].indexOf('.');
      const intPart = dot < 0 ? m[2] : m[2].slice(0, dot);
      const decPart = (dot < 0 ? '' : m[2].slice(dot + 1)).replace(/,/g, '');
      const least = decPart.lastIndexOf('0') + 1;
      let [whole, frac = ''] = fixed(Math.abs(n), decPart.length).split('.');
      while (frac.length > least && frac.endsWith('0')) frac = frac.slice(0, -1);
      whole = whole.padStart(intPart.replace(/[^0]/g, '').length, '0');
      if (whole === '0' && !intPart.includes('0')) whole = '';
      if (intPart.includes(',')) whole = group(whole);
      return (n < 0 && /[1-9]/.test(whole + frac) ? '-' : '') + m[1].replace(/["']/g, '') + whole + (frac === '' ? '' : '.' + frac) + m[3].replace(/["']/g, '');
    },
    formatmoney(v) { return pas.formatfloat('#,##0.00', v); },
    // Format: %s %d %u %f %n %x and %%, with a width, - and .precision
    format(fmt, args) {
      const list = toArr(args);
      let i = 0;
      return toStr(fmt).replace(/%(?:(%)|(-?)(\d*)(?:\.(\d+))?([sdufnx]))/gi, (all, percent, left, width, prec, type) => {
        if (percent) return '%';
        const v = i < list.length ? list[i++] : null;
        const t = type.toLowerCase();
        let out;
        if (t === 's') out = prec === undefined ? toStr(v) : pas.copy(v, 1, Number(prec));
        else if (t === 'd' || t === 'u') {
          const n = toInt(v);
          out = String(Math.abs(n));
          if (prec !== undefined) out = out.padStart(Number(prec), '0');
          if (n < 0) out = '-' + out;
        } else if (t === 'x') out = toInt(v).toString(16).toUpperCase().padStart(Number(prec || 0), '0');
        else {
          out = fixed(toNum(v), prec === undefined ? 2 : Number(prec));
          if (t === 'n') {
            const [w, f] = out.replace('-', '').split('.');
            out = (out.startsWith('-') ? '-' : '') + group(w) + (f === undefined ? '' : '.' + f);
          }
        }
        const size = Number(width || 0) - pas.length(out);
        return size <= 0 ? out : (left ? out + ' '.repeat(size) : ' '.repeat(size) + out);
      });
    },
    urlencode(s) { return encodeURIComponent(toStr(s).toWellFormed ? toStr(s).toWellFormed() : toStr(s)).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase()); },
    encodeuricomponent(s) { return pas.urlencode(s); },
    // Numbers
    round(v) {
      const n = toNum(v);
      const f = Math.floor(n);
      const d = n - f;
      return (d === 0.5 ? (f % 2 === 0 ? f : f + 1) : (d < 0.5 ? f : f + 1)) || 0;
    },
    trunc(v) { return Math.trunc(toNum(v)) || 0; },
    abs(v) { return Math.abs(toNum(v)); },
    ceil(v) { return Math.ceil(toNum(v)) || 0; },
    floor(v) { return Math.floor(toNum(v)) || 0; },
    min(a, b) { return Math.min(toNum(a), toNum(b)); },
    max(a, b) { return Math.max(toNum(a), toNum(b)); },
    sum(v) { return toArr(v).reduce((n, x) => n + toNum(x), 0); },
    // Lists and maps
    get(o, k, d) {
      const v = pas.at(o, k);
      return isMap(o) && !Object.prototype.hasOwnProperty.call(o, k) ? (d === undefined ? null : d) : v;
    },
    haskey(o, k) { return isMap(o) && Object.prototype.hasOwnProperty.call(o, k); },
    keys(o) { return isMap(o) ? php.ownKeys(o) : []; },
    values(o) { return [...toArr(o)]; },
    entries(o) { return isMap(o) ? php.ownKeys(o).map((k) => ({ key: k, value: o[k] })) : []; },
    merge(a, b) {
      const out = {};
      for (const from of [a, b]) if (isMap(from)) for (const k of php.ownKeys(from)) php.setKey(out, k, from[k]);
      return out;
    },
    map(arr, fn) { return toArr(arr).map((x, i) => fn(x, i)); },
    filter(arr, fn) { return toArr(arr).filter((x, i) => php.bool(fn(x, i))); },
    find(arr, fn) { const r = toArr(arr).find((x, i) => php.bool(fn(x, i))); return r === undefined ? null : r; },
    some(arr, fn) { return toArr(arr).some((x, i) => php.bool(fn(x, i))); },
    every(arr, fn) { return toArr(arr).every((x, i) => php.bool(fn(x, i))); },
    sort(arr, fn) { return [...toArr(arr)].sort(fn ? (a, b) => { const n = fn(a, b); return typeof n === 'boolean' ? (n ? -1 : (fn(b, a) ? 1 : 0)) : toNum(n); } : cmp); },
    reverse(arr) { return [...toArr(arr)].reverse(); },
    push(arr, item) { return [...(Array.isArray(arr) ? arr : []), item]; },
    slice(arr, s, e) {
      const list = toArr(arr);
      const from = toInt(s);
      const to = e === undefined ? -1 : toInt(e);
      return list.slice(from < 0 ? Math.max(0, list.length + from) : from, to < 0 ? list.length : to);
    },
    concat(a, b) { return [...toArr(a), ...toArr(b)]; },
    includes(o, item) {
      if (typeof o === 'string') return pas.containsstr(o, item);
      return Array.isArray(o) && o.some((x) => pas.eq(x, item));
    },
    range(a, b) {
      const out = [];
      for (let i = toInt(a), to = Math.min(toInt(b), i + 99999); i <= to; i++) out.push(i);
      return out;
    },
    json_encode(v) { return php.json(v === undefined ? null : v); },
    json_decode(s) { try { return php.parseJson(toStr(s)); } catch { return null; } },
    // Class names: texts, lists of them, and maps whose value says whether the name counts
    classes(...parts) {
      const out = [];
      const more = (x) => {
        if (!php.bool(x)) return;
        if (x === true) return;
        // ['is-open', open]: a name and its condition
        if (Array.isArray(x)) { if (x.length === 2 && typeof x[0] === 'string' && (x[1] == null || /^(boolean|number)$/.test(typeof x[1]))) { if (php.bool(x[1])) more(x[0]); } else x.forEach(more); }
        else if (isMap(x)) { for (const k of php.ownKeys(x)) if (php.bool(x[k])) more(k); }
        else if (pas.trim(x) !== '') out.push(pas.trim(x));
      };
      parts.forEach(more);
      return out.join(' ');
    },
    // Layers that open on top of each other (menus, dialogs)
    z_index(layer) {
      return { base: 0, dropdown: 100, sticky: 200, drawer: 300, modal: 400, popover: 500, toast: 600, tooltip: 700 }[layer === undefined ? 'modal' : layer] ?? 400;
    },
    z_index_next(layer) {
      const at = layer === undefined ? 'modal' : layer;
      const all = layers();
      return (all[at] = (all[at] || pas.z_index(at)) + 1);
    },
    z_index_current(layer) { return layers()[layer === undefined ? 'modal' : layer] || pas.z_index(layer); },
    z_index_release(layer) {
      const at = layer === undefined ? 'modal' : layer;
      const all = layers();
      if (all[at] > pas.z_index(at)) all[at]--;
      return pas.z_index_current(at);
    },
    // Events
    e_value(e) { return e && e.target && e.target.value !== undefined ? e.target.value : ''; },
    e_checked(e) { return Boolean(e && e.target && e.target.checked); },
    e_prevent(e) { if (e && typeof e.preventDefault === 'function') e.preventDefault(); return null; },
    e_key(e) { return (e && e.key) || ''; },
    // A call of something that may not be there: a handler given as a prop, a method
    call(fn, self, ...args) { return typeof fn === 'function' ? fn.apply(self, args) : null; },
    // The server's markup number n of an island (id): shown where it is, or taken from its <template>
    keep(id, n) {
      const all = (window.__LYN_KEEP__ = window.__LYN_KEEP__ || new Map());
      const name = id + '.' + n;
      let el = all.get(name);
      const own = document.querySelector('[data-lyn-k="' + name + '"]');
      if (own && own !== el) {
        el = own;
        if (own.tagName === 'TEMPLATE') {
          el = own.content.firstElementChild;
          own.remove();
          queueMicrotask(() => __lyn.hydrateAll());
        }
        all.set(name, el);
      }
      return el || null;
    },
  };
  return pas;
});
