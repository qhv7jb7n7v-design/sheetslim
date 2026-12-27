// As much of a page as the screens of the pane use. What the policy of the page forbids does not exist here: markup from
// a string, styles and handlers in attributes.

class Node {
  constructor() { this.parent = null; }
}

class Text extends Node {
  constructor(data) { super(); this.data = String(data); }
  get textContent() { return this.data; }
}

export class Element extends Node {
  #attributes = new Map();
  #handlers = new Map();
  #children = [];

  constructor(document, tag) {
    super();
    this.document = document;
    this.tag = tag;
    this.disabled = false;
    this.checked = false;
  }

  get children() { return this.#children.filter((node) => node instanceof Element); }
  get textContent() { return this.#children.map((node) => node.textContent).join(''); }
  set textContent(text) { this.replaceChildren(...(text === '' ? [] : [text])); }
  get hidden() { return this.#attributes.has('hidden'); }
  set hidden(value) { if (value) this.#attributes.set('hidden', ''); else this.#attributes.delete('hidden'); }
  set innerHTML(_) { throw new Error('innerHTML'); }
  set outerHTML(_) { throw new Error('outerHTML'); }
  insertAdjacentHTML() { throw new Error('insertAdjacentHTML'); }
  get style() { throw new Error('style'); }

  setAttribute(name, value) {
    if (name === 'style' || name.startsWith('on')) throw new Error(`the policy refuses ${name}`);
    this.#attributes.set(name, String(value));
  }
  getAttribute(name) { return this.#attributes.get(name) ?? null; }
  removeAttribute(name) { this.#attributes.delete(name); }

  append(...items) {
    for (const item of items) {
      const node = item instanceof Node ? item : new Text(item);
      node.parent = this;
      this.#children.push(node);
    }
  }
  replaceChildren(...items) {
    this.#children = [];
    this.append(...items);
  }

  addEventListener(type, handler) { this.#handlers.set(type, [...(this.#handlers.get(type) ?? []), handler]); }
  fire(type, event = {}) { for (const handler of this.#handlers.get(type) ?? []) handler({ type, ...event }); }
  remove() { this.parent?.replaceChildren(...this.parent.children.filter((node) => node !== this)); }
  focus() { this.document.activeElement = this; }
  click() {
    if (this.disabled) return;
    if (this.tag === 'a') this.document.saved.push({ name: this.download, url: this.href });
    else if (this.tag === 'input') {
      this.checked = !this.checked;
      this.fire('change');
    } else this.fire('click');
  }

  /** Every element inside that `fits`. */
  all(fits) { return this.children.flatMap((node) => [...(fits(node) ? [node] : []), ...node.all(fits)]); }
  /** The text a person can get to: opened lines and closed ones, but nothing hidden. */
  get visibleText() {
    return this.hidden ? '' : this.#children.map((node) => (node instanceof Element ? node.visibleText : node.data)).join('\n');
  }
}

export class Page extends Element {
  constructor() {
    super(null, 'document');
    this.document = this;
    this.activeElement = null;
    this.defaultView = Object.assign(new Element(this, 'window'), { scrollTo() {} });
    this.documentElement = new Element(this, 'html');
    this.body = new Element(this, 'body');
    /** What the save window was asked for. */
    this.saved = [];
    this.byId = { pane: new Element(this, 'div'), live: new Element(this, 'div') };
  }
  createElement(tag) { return new Element(this, tag); }
  getElementById(id) { return this.byId[id] ?? null; }
}
