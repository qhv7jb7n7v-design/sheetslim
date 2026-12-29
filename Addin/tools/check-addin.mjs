// What the pane may ask of Excel and of the page, against Addin/office-allowlist.json (design 9.1, section 9; ADR-0016).
// Usage: Tools/check-addin.sh [folder with src/ and office-allowlist.json]
//
// It reads words, not meaning: a guard against a slip and against a change nobody noticed, not against somebody who
// hides a call on purpose. In the files that hold objects of Excel every name after a dot has to be on the list.
import { readFileSync, readdirSync } from 'node:fs';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

/** After these words a slash begins a pattern, after any other word it divides. */
const BEFORE_VALUE = new Set('return typeof case in of do else void delete throw new await yield instanceof'.split(' '));
const PUNCTUATION = ['>>>=', '...', '===', '!==', '**=', '<<=', '>>=', '>>>', '&&=', '||=', '??=', '=>', '==', '!=', '<=', '>=', '&&', '||', '??', '?.',
  '++', '--', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '**', '<<', '>>'];
const ASSIGNS = new Set(['=', '+=', '-=', '*=', '/=', '%=', '**=', '&&=', '||=', '??=', '&=', '|=', '^=', '<<=', '>>=', '>>>=', '++', '--']);
const DECLARES = new Set(['const', 'let', 'var']);
/** Read before the names: a call through any of these is a call of a name nobody sees. */
const ROUNDABOUT = new Set(['call', 'apply', 'bind']);
/** The window under its names: what is taken from it by a key, or handed on whole, is taken unseen. */
const WINDOWS = new Set(['globalThis', 'window', 'self', 'defaultView', 'document']);
const HANDED_ON = new Set(['globalThis', 'window', 'self', 'defaultView']);
/** Other windows, as names of their own. */
const OTHERS = new Set(['top', 'parent', 'frames', 'opener']);
/** Ends of a line for JavaScript that an editor or a review may not show as such. */
const HIDDEN_END = /\r(?!\n)|[\u2028\u2029]/;
/** Elements and attributes that load something or lead somewhere. */
const LEADING = /^(?:iframe|frame|frameset|object|embed|portal|meta|base|form|script|link)$/i;
const HARMLESS = /^(?:aria-[a-z]+|class|data-theme|lang|value)$/;

/** @returns {{kind: 'name' | 'text' | 'number' | 'sign' | 'pattern', text: string, line: number}[]} without comments */
export function tokens(source) {
  const found = [];
  let at = 0;
  let line = 1;
  const add = (kind, text) => found.push({ kind, text, line });
  const fail = (what) => { throw new Error(`line ${line}: ${what}`); };
  const move = (to) => {
    for (; at < to; at += 1) if (source[at] === '\n') line += 1;
  };
  const template = () => { // after the opening mark or after the `}` of a value
    let text = '';
    for (;;) {
      if (at >= source.length) fail('a template without an end');
      if (source[at] === '\\') { text += source.slice(at, at + 2); move(at + 2); } else if (source[at] === '`') { add('text', text); move(at + 1); return; } else if (source.startsWith('${', at)) {
        add('text', text);
        text = '';
        add('sign', '(');
        move(at + 2);
        until('}');
        add('sign', ')');
      } else { text += source[at]; move(at + 1); }
    }
  };
  const until = (end) => {
    let depth = 0;
    while (at < source.length) {
      const sign = source[at];
      if (end !== null && depth === 0 && sign === end) { move(at + 1); return; }
      if (/\s/.test(sign)) { move(at + 1); continue; }
      if (source.startsWith('//', at)) { const stop = source.indexOf('\n', at); move(stop < 0 ? source.length : stop); continue; }
      if (source.startsWith('/*', at)) { const stop = source.indexOf('*/', at + 2); if (stop < 0) fail('a comment without an end'); move(stop + 2); continue; }
      if (sign === '`') { move(at + 1); template(); continue; }
      if (sign === '"' || sign === "'") {
        let stop = at + 1;
        while (source[stop] !== sign) {
          if (stop >= source.length || source[stop] === '\n') fail('a text without an end');
          stop += source[stop] === '\\' ? 2 : 1;
        }
        const raw = source.slice(at + 1, stop);
        add('text', raw.replace(/\\(?:u\{([0-9a-f]+)\}|u([0-9a-f]{4})|x([0-9a-f]{2}))/gi, (_, a, b, c) => String.fromCodePoint(parseInt(a ?? b ?? c, 16))));
        move(stop + 1);
        continue;
      }
      const name = /^[#\p{ID_Start}$_\\][\p{ID_Continue}$_\\{}]*/u.exec(source.slice(at, at + 200));
      if (name && /[\p{ID_Start}$_#\\]/u.test(sign)) {
        const word = /^#?[\p{ID_Start}$_][\p{ID_Continue}$]*/u.exec(name[0]);
        // `v\u0061lues` is `values`: nobody writes so without a reason
        if (word === null || source[at + word[0].length] === '\\') fail('a name written with escapes');
        add('name', word[0]);
        move(at + word[0].length);
        continue;
      }
      const number = /^(?:0[xb][0-9a-f_]+|\d[\d_]*(?:\.\d+)?(?:e[+-]?\d+)?)n?/i.exec(source.slice(at, at + 80));
      if (number) { add('number', number[0]); move(at + number[0].length); continue; }
      const last = found.at(-1);
      if (sign === '/' && (last === undefined || (last.kind === 'sign' && (![')', ']'].includes(last.text) || isCondition(found))) || (last.kind === 'name' && BEFORE_VALUE.has(last.text)))) {
        let stop = at + 1;
        for (let isSet = false; source[stop] !== '/' || isSet; stop += 1) {
          if (stop >= source.length || source[stop] === '\n') fail('a pattern without an end');
          if (source[stop] === '\\') stop += 1;
          else if (source[stop] === '[') isSet = true;
          else if (source[stop] === ']') isSet = false;
        }
        const flags = /^[a-z]*/.exec(source.slice(stop + 1))[0];
        add('pattern', source.slice(at, stop + 1));
        move(stop + 1 + flags.length);
        continue;
      }
      const mark = PUNCTUATION.find((one) => source.startsWith(one, at)) ?? sign;
      if (end !== null && mark === '{') depth += 1;
      if (end !== null && mark === '}') depth -= 1;
      add('sign', mark);
      move(at + mark.length);
    }
    if (end !== null) fail(`no ${end}`);
  };
  until(null);
  return found;
}

/** Does the bracket that ends at the last token hold the condition of an `if`? After it a slash begins a pattern. */
function isCondition(list) {
  return list.at(-1).text === ')' && ['if', 'while', 'for', 'with'].includes(list[opening(list, list.length - 1) - 1]?.text);
}

/** The texts of the tokens from `at` to the bracket that closes the one at `at`. */
function bracket(list, at) {
  const words = [];
  for (let depth = 0, i = at; i < list.length; i += 1) {
    if (list[i].kind === 'sign' && '([{'.includes(list[i].text)) depth += 1;
    if (list[i].kind === 'sign' && ')]}'.includes(list[i].text)) depth -= 1;
    words.push(list[i].kind === 'text' ? `'${list[i].text}'` : list[i].text);
    if (depth === 0) break;
  }
  return words.join('');
}

const ADDRESS = /^\s*(?:[a-z][a-z0-9+.-]*:)?\/\/|^\s*(?:data|javascript|file|blob):|(?:https?|wss?):\/\//i;

/** @returns {string[]} what is wrong with one file of code */
export function checkCode(file, source, rules) {
  const wrong = [];
  let list;
  if (HIDDEN_END.test(source)) return [`${file}: an end of a line that is not one for everybody`];
  try { list = tokens(source); } catch (error) { return [`${file}: cannot be read: ${error.message}`]; }
  const say = (token, what) => wrong.push(`${file}:${token.line}: ${what}`);
  const own = rules.files[file] ?? {};
  const isExcel = own.excel !== undefined;
  const isPane = file.startsWith('src/pane/'); // the Worker has nothing of Excel, whatever it is handed
  const names = new Set(isExcel ? [...rules.language, ...own.excel, ...own.own] : []);
  const loads = new Set(own.loads ?? []);
  const writes = new Set([...rules.writes, ...(own.writes ?? [])]);
  const except = new Set(own.except ?? []);
  const neverGlobal = new Set(rules.never.anywhere);
  const neverMember = new Set(rules.never.afterDot);
  const addresses = new Set([...(own.addresses ?? [])]);
  const changes = new Map(Object.entries(own.changes ?? {}).map(([call, times]) => [call, { times, seen: 0 }]));
  const changing = new Set(rules.changing);
  const exact = new Set(own.exact ?? []);

  list.forEach((token, i) => {
    const [before, next, after] = [list[i - 1], list[i + 1], list[i + 2]];
    const isMember = before?.kind === 'sign' && ['.', '?.'].includes(before.text);
    if (token.kind === 'text') {
      if (ADDRESS.test(token.text) && !addresses.has(token.text)) say(token, `an address that is not on the list: ${token.text.slice(0, 80)}`);
      // `book['save']()` and a key put together by hand
      const isKey = before?.text === '[' && next?.text === ']' && /^[\p{ID_Start}$_][\p{ID_Continue}$]*$/u.test(token.text)
        && list[i - 2] !== undefined && (list[i - 2].kind === 'name' ? !BEFORE_VALUE.has(list[i - 2].text) : [')', ']', '?.'].includes(list[i - 2].text));
      if (isKey) say(token, `a name in brackets: ['${token.text}']`);
      return;
    }
    if (token.kind === 'name') {
      const word = token.text;
      if (neverGlobal.has(word) && !except.has(word)) say(token, `${word} is never used in the pane`);
      if (isMember && neverMember.has(word) && !except.has(word)) say(token, `.${word} is never used in the pane`);
      if (['Office', 'Excel'].includes(word) && !isExcel) say(token, `${word}: this file has nothing to ask of Excel`);
      if (word === 'import' && next?.text === '(') say(token, 'import() of code');
      if (word === 'open' && !isMember) {
        const isKey = next?.text === ':' && ['{', ','].includes(before?.text);
        const isKnown = next?.text === '(' ? before?.text === 'function' || exact.has(`open${bracket(list, i + 1)}`) : isKey || except.has('open');
        if (!isKnown) say(token, 'open: a window with an address of its own');
      }
      if (word === 'open' && isMember && !except.has('.open')) say(token, '.open: a window with an address of its own');
      if (WINDOWS.has(word) && ['[', '?.['].includes(`${next?.text}${next?.text === '?.' ? after?.text : ''}`) && !except.has(`${word}[]`)) say(token, `${word}[…]: something of the window is taken by a key`);
      if (HANDED_ON.has(word) && !['.', '?.', '['].includes(next?.text) && !except.has(word)) say(token, `${word} is handed on whole`);
      if (OTHERS.has(word) && !isMember && ['.', '?.', '['].includes(next?.text) && !except.has(word)) say(token, `${word}: another window`);
      if (word === 'for') {
        // `for (range.values of …)` writes at every turn
        const start = next?.text === 'await' ? i + 3 : i + 2;
        const first = list[start];
        if (first?.kind === 'name' && !DECLARES.has(first.text) && ['.', '?.', '['].includes(list[start + 1]?.text) && list.slice(start, closing(list, start - 1)).some(({ kind, text }) => kind === 'name' && ['of', 'in'].includes(text))) say(token, 'for: a property is written at every turn');
      }
      if (rules.exact.includes(word)) {
        const call = next?.text === '(' ? `${chain(list, i)}${bracket(list, i + 1)}` : null;
        if (call === null ? !['{', ','].includes(before?.text) || ![',', '}'].includes(next?.text) : !exact.has(call)) say(token, `${call ?? word}: an address goes out only in the calls of the list`);
      }
      if (word === 'href' && !isMember && ['{', ','].includes(before?.text) && ['}', ','].includes(next?.text)) say(token, '{ href }: only the addresses of the list');
      if (word === 'href' && (ASSIGNS.has(next?.text) || next?.text === ':')) {
        const value = list.slice(i + 2, list.findIndex((one, at) => at > i && one.kind === 'sign' && [';', ',', '}'].includes(one.text))).map(({ text }) => text).join('');
        if (next.text !== '=' || !exact.has(`href=${value}`)) say(token, `href ${next.text} ${value}: only the addresses of the list`);
      }
      if (['createElement', 'el'].includes(word) && next?.text === '(' && before?.text !== 'function') {
        if (after?.kind === 'text' ? LEADING.test(after.text) || ![')', ','].includes(list[i + 3]?.text) : word === 'createElement' && !except.has(word)) say(token, `${word}: an element that may lead elsewhere`);
      }
      if (word === 'setAttribute' && !except.has(word) && !(after?.kind === 'text' && HARMLESS.test(after.text) && list[i + 3]?.text === ',')) say(token, 'setAttribute: not one of the harmless attributes');
      if (isMember && !word.startsWith('#')) {
        if (ROUNDABOUT.has(word) && !except.has(`.${word}`)) say(token, `.${word}: a call that hides what is called`);
        if (isExcel && !names.has(word) && !changing.has(word)) say(token, `.${word} is not on the list`);
        if (ASSIGNS.has(next?.text) && list[i - 2]?.text !== 'this' && word !== 'href' && !writes.has(word) && !exact.has(written(list, i))) say(token, `.${word} ${next.text}: a property is written`);
        if (['++', '--'].includes(list[startOf(list, i) - 1]?.text) && list[i - 2]?.text !== 'this' && !writes.has(word)) say(token, `.${word}: a property is written`);
        if (word === 'assign' && isExcel && (next?.text !== '(' || !['this', '{', 'new'].includes(after?.text))) say(token, 'Object.assign writes the properties of something that may be of Excel');
        if (word === 'load' && isExcel && next?.text === '(') {
          if (after?.kind !== 'text' || list[i + 3]?.text !== ')') say(token, 'load: the names must stand in one plain text');
          else for (const path of after.text.split(',')) if (!loads.has(path.trim())) say(token, `load of ${path.trim()} is not on the list`);
        }
        if (isPane && changing.has(word)) {
          const call = `${chain(list, i)}${next?.text === '(' ? bracket(list, i + 1) : ''}`;
          const known = changes.get(call);
          if (known) known.seen += 1;
          else if (!(own.sets ?? []).includes(call)) say(token, `${call}: only the calls on the list change anything`);
        }
      }
      return;
    }
    if (token.text === ']' && ASSIGNS.has(next?.text) && !except.has('[]=') && !exact.has(written(list, i))) {
      // `const [a, b] = …` takes apart, it does not write
      if (!['const', 'let', 'var', ',', '('].includes(list[opening(list, i) - 1]?.text)) say(token, 'a property is written by a key');
    }
    // `({ a: range.values } = other)`, `([range.values] = other)`, `for ([range.values] of others)` write too
    if (token.kind === 'sign' && [']', '}'].includes(token.text) && ['=', 'of', 'in'].includes(next?.text) && isPattern(list, opening(list, i)) && writesApart(list, opening(list, i))) {
      say(token, 'a property is written by taking apart');
    }
    if (isExcel && token.text === ']' && ['(', '?.'].includes(next?.text) && !except.has('[]()')) say(token, 'a call by a key');
    if (isExcel && token.kind === 'sign' && token.text === '{' && isTakingApart(list, i)) {
      for (const key of keysOf(list, i)) {
        const word = key.text;
        if (key.kind === 'sign') say(key, 'something is taken by a key');
        else if (word === 'assign' || changing.has(word) || (neverMember.has(word) && !except.has(word))) say(key, `{ ${word} } is never taken out`);
        else if (!names.has(word)) say(key, `{ ${word} } is not on the list`);
      }
    }
  });
  for (const [call, { times, seen }] of changes) if (seen !== times) wrong.push(`${file}: ${call}: ${seen} times, the list says ${times}`);
  return wrong;
}

/** `style.delete`, `asked.range.clear`: back over plain names and dots. */
function startOf(list, i) {
  let from = i;
  while (from >= 2 && ['.', '?.'].includes(list[from - 1].text) && list[from - 2].kind === 'name') from -= 2;
  return from;
}
const chain = (list, i) => list.slice(startOf(list, i), i + 1).map(({ text }) => text).join('');

/** `bytes[at]=value`, `book.isDirty=true`: what is written, where and with what, up to the end of the statement. */
function written(list, i) {
  const from = list[i].text === ']' ? opening(list, i) - 1 : i;
  let to = i + 1;
  for (let depth = 0; to < list.length; to += 1) {
    if (list[to].kind !== 'sign') continue;
    if (depth === 0 && (list[to].text === ';' || ')]}'.includes(list[to].text))) break;
    if ('([{'.includes(list[to].text)) depth += 1;
    if (')]}'.includes(list[to].text)) depth -= 1;
  }
  return list.slice(startOf(list, from), to).map(({ kind, text }) => (kind === 'text' ? `'${text}'` : text)).join('');
}

/** `a[b] = …` names one property by a key: that is no pattern. */
function isPattern(list, i) {
  const before = list[i - 1];
  return list[i].text === '{' || !(before?.kind === 'name' ? !DECLARES.has(before.text) && !BEFORE_VALUE.has(before.text) : [')', ']', '?.'].includes(before?.text));
}

/** Does the pattern that begins at `i` put anything into a property? `[a.b]`, `{ c: a.b }`, `[...a[0]]`; a default is only read. */
function writesApart(list, i) {
  const end = closing(list, i);
  for (let at = i + 1; at < end; at += 1) {
    const sign = list[at - 1];
    if (list[at].text === '=' && list[at].kind === 'sign') { // over the default
      while (at < end && list[at].text !== ',') at = '([{'.includes(list[at].text) && list[at].kind === 'sign' ? closing(list, at) + 1 : at + 1;
      continue;
    }
    if (sign.kind !== 'sign' || !['[', ',', ':', '...'].includes(sign.text)) continue;
    const isOwn = list[at].text === 'this' && list[at + 2]?.text.startsWith('#') && !['.', '?.', '['].includes(list[at + 3]?.text);
    if (list[at].kind === 'name' && !isOwn && ['.', '?.', '['].includes(list[at + 1]?.text)) return true;
    if (list[at].kind === 'sign' && '[{'.includes(list[at].text) && [',', ':', '...', '['].includes(sign.text) && writesApart(list, at)) return true;
  }
  return false;
}

function closing(list, i) {
  for (let depth = 0, at = i; at < list.length; at += 1) {
    if (list[at].kind === 'sign' && '([{'.includes(list[at].text)) depth += 1;
    if (list[at].kind === 'sign' && ')]}'.includes(list[at].text)) depth -= 1;
    if (depth === 0) return at;
  }
  return list.length - 1;
}

/** `const { a } = b`, `for (const { a } of b)`, `({ a }) => …`, `function f({ a }) {…}`: is this brace the beginning of one? */
function isTakingApart(list, i) {
  if (['const', 'let', 'var'].includes(list[i - 1]?.text) || list[closing(list, i) + 1]?.text === '=') return true;
  // among the parameters, maybe inside of another pattern
  for (let at = i - 1, depth = 0; at >= 0; at -= 1) {
    if (list[at].kind !== 'sign') continue;
    if (')]}'.includes(list[at].text)) depth += 1;
    else if ('[{'.includes(list[at].text) && depth === 0) return false;
    else if ('([{'.includes(list[at].text)) {
      if (depth > 0) { depth -= 1; continue; }
      return !['if', 'while', 'switch'].includes(list[at - 1]?.text) && ['=>', '{'].includes(list[closing(list, at) + 1]?.text);
    }
  }
  return false;
}

/** The names a pattern takes, its inner patterns too; for `[key]:` the bracket. */
function keysOf(list, i) {
  const keys = [];
  const end = closing(list, i);
  for (let at = i + 1; at < end; at += 1) {
    const isFirst = [',', '{'].includes(list[at - 1].text) && list[at - 1].kind === 'sign';
    if (isFirst && (list[at].kind !== 'sign' || list[at].text === '[')) keys.push(list[at]);
    if (list[at].kind !== 'sign') continue;
    // a default value may be anything: only the pattern itself is read
    if ('(['.includes(list[at].text) || (list[at].text === '{' && list[at - 1].text === '=')) at = closing(list, at);
    else if (list[at].text === '{') { keys.push(...keysOf(list, at)); at = closing(list, at); }
  }
  return keys;
}

function opening(list, i) {
  for (let depth = 0, at = i; at >= 0; at -= 1) {
    if (list[at].kind === 'sign' && ')]}'.includes(list[at].text)) depth += 1;
    if (list[at].kind === 'sign' && '([{'.includes(list[at].text)) depth -= 1;
    if (depth === 0) return at;
  }
  return 0;
}

/** The page: its policy word for word, scripts and styles only from files, nothing inline. */
export function checkPage(file, source, rules) {
  const wrong = [];
  // Where a comment ends, a browser and a pattern may disagree about these.
  if (/<!--(?:-?>|(?:(?!-->)[\s\S])*(?:--!>|<!--))/.test(source)) wrong.push(`${file}: a comment that ends in an unusual way`);
  const text = source.replace(/<!--[\s\S]*?-->/g, '');
  const policy = /<meta\s+http-equiv="Content-Security-Policy"\s+content="([^"]*)"/i.exec(text)?.[1];
  if (policy !== rules.policy) wrong.push(`${file}: the policy is not the one of the list`);
  for (const [, head, body] of text.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi)) {
    const address = /\bsrc="([^"]*)"/i.exec(head)?.[1];
    if (address === undefined || body.trim() !== '') wrong.push(`${file}: a script in the page`);
    else if (!rules.scripts.includes(address)) wrong.push(`${file}: a script that is not on the list: ${address}`);
  }
  if (/<script\b/gi[Symbol.match](text)?.length !== rules.scripts.length) wrong.push(`${file}: another number of scripts`);
  if (/<style\b|<[^>]*\s(?:style|on[a-z]+)\s*=/i.test(text)) wrong.push(`${file}: a style or a handler in the page`);
  if (/<meta\b[^>]*http-equiv/gi[Symbol.match](text)?.length !== 1) wrong.push(`${file}: a meta that is an order to the browser`);
  if (/\shref\s*=\s*["']?\s*(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(text)) wrong.push(`${file}: an address of another site`);
  if (/<(?:iframe|object|embed|base|form)\b/i.test(text)) wrong.push(`${file}: an element that brings in something else`);
  return wrong;
}

export function checkStyle(file, source) {
  return /@import|(?:url|src|image|image-set)\s*\(|\/\/|\\/i.test(source.replace(/\/\*[\s\S]*?\*\//g, '')) ? [`${file}: a style that loads something`] : [];
}

export function checkFolder(folder) {
  const rules = JSON.parse(readFileSync(join(folder, 'office-allowlist.json'), 'utf8'));
  const wrong = [];
  const seen = new Set();
  for (const entry of readdirSync(join(folder, 'src'), { recursive: true, withFileTypes: true })) {
    if (!entry.isFile()) continue;
    const path = join(entry.parentPath, entry.name);
    const file = relative(folder, path).split('\\').join('/');
    seen.add(file);
    const source = readFileSync(path, 'utf8');
    if (/\.m?js$/.test(file)) wrong.push(...checkCode(file, source, rules));
    else if (file.endsWith('.html')) wrong.push(...checkPage(file, source, rules));
    else if (file.endsWith('.css')) wrong.push(...checkStyle(file, source));
    else wrong.push(`${file}: a kind of file nobody checks`);
  }
  for (const file of Object.keys(rules.files)) if (!seen.has(file)) wrong.push(`${file} is on the list, but there is no such file`);
  return wrong;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const wrong = checkFolder(process.argv[2]);
  for (const line of wrong) console.log(line);
  if (wrong.length > 0) process.exit(1);
  console.log('The pane asks Excel only for what is on the list (ADR-0016).');
}
