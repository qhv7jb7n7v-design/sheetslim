// The only place that makes elements. Texts become text nodes: there is no way here to pass markup, a style or a
// handler as a string.

const ATTRIBUTES = new Set([
  'aria-current', 'aria-disabled', 'aria-hidden', 'aria-label', 'class', 'data-line', 'data-place', 'hidden', 'lang', 'max', 'open', 'role', 'tabindex', 'type', 'value',
]);

/** Characters that draw nothing and may turn the text around them over: control and bidirectional ones, breaks of a line. */
const UNSEEN = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u206f\ufeff\u{e0001}]/gu;
const LONGEST = 300;

/** A text of the workbook or of the core as the pane shows it: one paragraph of a bearable length. */
export function shown(text, longest = LONGEST) {
  // Cut roughly first: a text may be megabytes long.
  const clean = text.slice(0, longest * 4).replace(/[\t\n\r]+/g, ' ').replace(UNSEEN, '');
  const letters = Array.from(clean);
  return letters.length <= longest && text.length <= longest * 4 ? clean : `${letters.slice(0, longest).join('')}…`;
}

/** @param {Document} document */
export function maker(document) {
  /** `el('p', { class: 'dim' }, 'text', node, null)` */
  return function el(tag, attributes = {}, ...children) {
    const node = document.createElement(tag);
    for (const [name, value] of Object.entries(attributes)) {
      if (!ATTRIBUTES.has(name)) throw new TypeError(`no such attribute here: ${name}`);
      if (value === true) node.setAttribute(name, '');
      else if (value !== false && value !== null && value !== undefined) node.setAttribute(name, String(value));
    }
    for (const child of children.flat()) {
      if (child !== null && child !== undefined) node.append(child);
    }
    return node;
  };
}

/** What the screens are built of. `send` takes an event of `state.js`. */
export function kit({ document, words, send }) {
  const el = maker(document);
  const t = words.text;
  const p = (text, name) => el('p', { class: name }, text);
  const button = (text, event, { name = '', spoken, ...rest } = {}) => {
    const node = el('button', { type: 'button', class: `btn ${name}`.trim(), 'aria-label': spoken, ...rest }, text);
    node.addEventListener('click', () => {
      if (!node.disabled && node.getAttribute('aria-disabled') !== 'true') send(typeof event === 'string' ? { type: event } : event);
    });
    return node;
  };
  /** A line that opens when its text is clicked. `number` stands at the right. */
  const details = (title, inside, { open = false, name, number = null, unseen = null } = {}) =>
    el('details', { class: name, open }, el('summary', {},
      number === null ? null : el('span', { class: 'n' }, words.number(number)), title,
      unseen === null ? null : el('span', { class: 'sr' }, `: ${unseen}`)), el('div', { class: 'in' }, inside));
  const group = (title, ...rows) => el('section', { class: 'group' }, el('h2', {}, title), ...rows);
  /** Empty until there is something to say; then a screen reader reads it by itself. */
  const answer = () => el('p', { class: 'said', role: 'status' });
  const hasFocus = (node) => document.activeElement === node;
  return { el, t, p, button, details, group, answer, hasFocus, words, send };
}

/** Changes the text only when it differs, or a screen reader would read it again. */
export function say(node, text, isBad = false) {
  if (node.textContent !== text) node.textContent = text;
  node.setAttribute('class', isBad ? 'said bad' : 'said');
}
