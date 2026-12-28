// The only place that makes elements. Texts become text nodes: there is no way here to pass markup, a style or a
// handler as a string.

const ATTRIBUTES = new Set([
  'aria-current', 'aria-disabled', 'aria-hidden', 'aria-label', 'class', 'data-line', 'data-place', 'hidden', 'lang', 'max', 'open', 'role', 'tabindex', 'type', 'value',
]);

/**
 * Characters that draw nothing or turn the text around them over. Two names that differ by one of them would look the
 * same, so each is shown as a sign. Not where it belongs to the writing: a joiner inside an emoji or between letters that
 * change their shape with it, and the colour of an emoji.
 */
const UNSEEN = /[\p{Cc}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}\ufff9-\ufffb]/gu;
const JOINED = [
  /(?:\p{Extended_Pictographic}|\p{Emoji_Modifier}|\ufe0f)\u200d$/u, /\p{Extended_Pictographic}\ufe0f$/u, /[0-9#*]\ufe0f$/u,
  /[\p{Script=Arabic}\p{Script=Syriac}\p{Script=Devanagari}\p{Script=Bengali}\p{Script=Tamil}\p{Script=Malayalam}\p{Script=Sinhala}][\u200c\u200d]$/u,
];
const FOLLOWED = [/^\p{Extended_Pictographic}/u, /^/, /^\u20e3/, /^\p{L}/u];
const SIGN = '\ufffd';
const seen = (sign, at, text) => {
  const [before, after] = [text.slice(Math.max(0, at - 2), at + sign.length), text.slice(at + sign.length, at + sign.length + 2)];
  return JOINED.some((joined, i) => joined.test(before) && FOLLOWED[i].test(after)) ? sign : SIGN;
};
const LONGEST = 300;

/** A text of the workbook or of the core as the pane shows it: one paragraph of a bearable length. */
export function shown(text, longest = LONGEST) {
  // Cut roughly first: a text may be megabytes long.
  const clean = text.slice(0, longest * 4).replace(/[\t\n\r]+/g, ' ').replace(UNSEEN, seen);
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
