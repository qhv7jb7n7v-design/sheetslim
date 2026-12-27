// The files of one run of the core, all in memory (design 9.1, sections 3 and 4): `/in` is what the pane gives,
// read only; `/out` is what the module writes. The two folders are flat. The workbook stays the list of chunks
// Excel handed over: it is never joined, and nothing here reaches a disk, a storage or the network.

/** The errno values of WASI preview 1 that are used here. */
export const Errno = Object.freeze({
  success: 0, badf: 8, exist: 20, fault: 21, fbig: 22, ilseq: 25, inval: 28, io: 29, isdir: 31, mfile: 33,
  nametoolong: 37, noent: 44, nomem: 48, nospc: 51, nosys: 52, notdir: 54, overflow: 61, rofs: 69, spipe: 70,
  notcapable: 76,
});

/** A refusal the module sees as an errno. */
export class FsError extends Error {
  /** @param {keyof typeof Errno} name */
  constructor(name) {
    super(name);
    this.name = 'FsError';
    this.errno = Errno[name];
  }
}

const OUTPUT_CHUNK = 4 << 20;
const DEFAULT_OUTPUT_LIMIT = 512 << 20;
const OUTPUT_FILES = 256;
const NAME_LIMIT = 255;

let lastInode = 0n;

/**
 * Bytes of a chunk as Excel or a test gives it. A plain array of numbers is accepted (Office.js may return one),
 * but only of whole bytes: `Uint8Array.from` would wrap anything else without a word.
 * @param {Uint8Array | ArrayBuffer | number[]} chunk
 * @returns {Uint8Array}
 */
function asBytes(chunk) {
  if (chunk instanceof Uint8Array) return chunk;
  if (chunk instanceof ArrayBuffer) return new Uint8Array(chunk);
  if (!Array.isArray(chunk)) throw new TypeError('a chunk must be bytes');
  const bytes = new Uint8Array(chunk.length);
  for (let index = 0; index < chunk.length; index += 1) {
    const value = chunk[index];
    if (!Number.isInteger(value) || value < 0 || value > 255) throw new TypeError('a chunk must be bytes');
    bytes[index] = value;
  }
  return bytes;
}

/** A read-only file over the chunks it came in, of any sizes. Chunks are kept, not copied. */
export class InputFile {
  inode = (lastInode += 1n);
  links = 1n;
  writable = false;
  /** @type {Uint8Array[]} */ #chunks = [];
  /** @type {number[]} */ #starts = [];
  #size = 0;
  #sealed = false;
  #last = 0;

  /** The number of bytes, a bigint as everywhere at the border of the module. */
  get size() { return BigInt(this.#size); }

  /** Adds the next chunk. Not after the module has opened the file: its size must not change under a reader. */
  append(chunk) {
    if (this.#sealed) throw new Error('the file is already being read');
    const bytes = asBytes(chunk);
    if (bytes.length === 0) return;
    this.#chunks.push(bytes);
    this.#starts.push(this.#size);
    this.#size += bytes.length;
  }

  seal() { this.#sealed = true; }

  /**
   * Fills `target` from `offset`, as far as the file goes.
   * @param {bigint} offset
   * @param {Uint8Array} target
   * @returns {number} bytes copied; 0 at the end of the file and past it
   */
  read(offset, target) {
    if (offset < 0n) throw new FsError('inval');
    if (offset >= this.size) return 0;
    let position = Number(offset); // below the size, so exact
    const count = Math.min(target.length, this.#size - position);
    let done = 0;
    let index = this.#find(position);
    while (done < count) {
      const chunk = this.#chunks[index];
      const start = this.#starts[index];
      const end = index + 1 < this.#starts.length ? this.#starts[index + 1] : this.#size;
      // a chunk whose buffer was transferred away is empty now: an error, not zeros
      if (chunk.length !== end - start) throw new FsError('io');
      const from = position - start;
      const length = Math.min(count - done, end - position);
      target.set(chunk.subarray(from, from + length), done);
      done += length;
      position += length;
      this.#last = index;
      index += 1;
    }
    return done;
  }

  /** The chunk that holds `position`. Reads go mostly forward, so the last one and the next are tried first. */
  #find(position) {
    const starts = this.#starts;
    for (let index = this.#last; index < Math.min(this.#last + 2, starts.length); index += 1) {
      if (starts[index] <= position && (index + 1 === starts.length || position < starts[index + 1])) return index;
    }
    let low = 0;
    let high = starts.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >>> 1;
      if (starts[middle] <= position) low = middle;
      else high = middle - 1;
    }
    return low;
  }
}

/** What all written files may take together. */
class Budget {
  #left;
  constructor(limit) { this.#left = limit; }
  take(bytes) {
    if (bytes > this.#left) throw new FsError('nospc');
    this.#left -= bytes;
  }
  give(bytes) { this.#left += bytes; }
}

/** A file the module writes: equal chunks of 4 MB, so that growing copies nothing. */
export class OutputFile {
  inode = (lastInode += 1n);
  links = 1n;
  writable = true;
  /** @type {Uint8Array[]} */ #chunks = [];
  #size = 0;
  #budget;
  #handles = 0;

  /** @param {Budget} budget */
  constructor(budget) { this.#budget = budget; }

  get size() { return BigInt(this.#size); }

  /** @param {bigint} offset @param {Uint8Array} target @returns {number} */
  read(offset, target) {
    if (offset < 0n) throw new FsError('inval');
    if (offset >= this.size) return 0;
    const start = Number(offset);
    const count = Math.min(target.length, this.#size - start);
    this.#each(start, count, (part, done) => target.set(part, done));
    return count;
  }

  /**
   * Writes all of `parts` one after another from `offset`, or nothing. A gap before `offset` reads as zeros.
   * @param {bigint} offset
   * @param {Uint8Array[]} parts
   * @returns {number}
   */
  write(offset, parts) {
    if (offset < 0n) throw new FsError('inval');
    const count = parts.reduce((sum, part) => sum + part.length, 0);
    if (count === 0) return 0;
    const end = this.#reserve(offset + BigInt(count));
    let position = Number(offset);
    for (const bytes of parts) {
      this.#each(position, bytes.length, (part, done) => part.set(bytes.subarray(done, done + part.length)));
      position += bytes.length;
    }
    this.#size = Math.max(this.#size, end);
    return count;
  }

  /** @param {bigint} length */
  truncate(length) {
    if (length < 0n) throw new FsError('inval');
    if (length >= this.size) {
      this.#size = this.#reserve(length);
      return;
    }
    const kept = Number(length);
    const chunks = Math.ceil(kept / OUTPUT_CHUNK);
    // what is cut off must read as zeros if the file grows again
    if (kept % OUTPUT_CHUNK !== 0) this.#chunks[chunks - 1].fill(0, kept % OUTPUT_CHUNK);
    this.#budget.give((this.#chunks.length - chunks) * OUTPUT_CHUNK);
    this.#chunks.length = chunks;
    this.#size = kept;
  }

  /** The content for the host: views of the chunks, not copies. */
  chunks() {
    const parts = [];
    this.#each(0, this.#size, (part) => parts.push(part));
    return parts;
  }

  retain() { this.#handles += 1; }
  release() {
    this.#handles -= 1;
    this.#dropIfGone();
  }
  unlinked() {
    this.links = 0n;
    this.#dropIfGone();
  }

  /** As on a disk: a file without a name lives while it is open. */
  #dropIfGone() {
    if (this.links === 0n && this.#handles === 0) this.truncate(0n);
  }

  /** Takes room up to `end`. All or nothing: a refusal leaves the file as it was. */
  #reserve(end) {
    if (end > BigInt(Number.MAX_SAFE_INTEGER)) throw new FsError('fbig');
    const length = Number(end);
    const missing = Math.ceil(length / OUTPUT_CHUNK) - this.#chunks.length;
    if (missing <= 0) return length;
    this.#budget.take(missing * OUTPUT_CHUNK);
    const fresh = [];
    try {
      for (let index = 0; index < missing; index += 1) fresh.push(new Uint8Array(OUTPUT_CHUNK));
    } catch {
      this.#budget.give(missing * OUTPUT_CHUNK);
      throw new FsError('nomem');
    }
    for (const chunk of fresh) this.#chunks.push(chunk);
    return length;
  }

  /** Calls `body(view, done)` for every piece of the range, which must lie in the reserved chunks. */
  #each(start, count, body) {
    let done = 0;
    while (done < count) {
      const position = start + done;
      const from = position % OUTPUT_CHUNK;
      const length = Math.min(count - done, OUTPUT_CHUNK - from);
      body(this.#chunks[Math.floor(position / OUTPUT_CHUNK)].subarray(from, from + length), done);
      done += length;
    }
  }
}

/** A flat folder the module finds open at the start. */
export class Folder {
  inode = (lastInode += 1n);
  links = 1n;
  size = 0n;
  /** @type {Map<string, InputFile | OutputFile>} */ files = new Map();

  /** @param {string} path @param {boolean} writable */
  constructor(path, writable) {
    this.path = path;
    this.writable = writable;
  }

  /**
   * The name a relative path of the module means here, or null for the folder itself. There are no folders
   * inside, so nothing can lead further down, and `..` leads out.
   * @param {string} path
   * @returns {string | null}
   */
  resolve(path) {
    if (path === '') throw new FsError('noent');
    if (path.includes('\0')) throw new FsError('inval');
    const names = path.split('/').filter((name) => name !== '' && name !== '.');
    if (path.startsWith('/') || names[0] === '..') throw new FsError('notcapable');
    if (names.length === 0) return null;
    if (names[0].length > NAME_LIMIT) throw new FsError('nametoolong');
    if (names.length > 1 || /\/\.?$/.test(path)) throw new FsError(this.files.has(names[0]) ? 'notdir' : 'noent');
    return names[0];
  }

  /** @param {string} path @returns {InputFile | OutputFile | Folder} */
  find(path) {
    const name = this.resolve(path);
    if (name === null) return this;
    const file = this.files.get(name);
    if (!file) throw new FsError('noent');
    return file;
  }
}

export class MemFs {
  input = new Folder('/in', false);
  output = new Folder('/out', true);
  #budget;

  /** @param {{outputLimit?: number}} [options] bytes all written files may take together */
  constructor({ outputLimit = DEFAULT_OUTPUT_LIMIT } = {}) {
    this.#budget = new Budget(outputLimit);
  }

  /** The folders in the order of their descriptors, from 3 on. */
  get folders() { return [this.input, this.output]; }

  /**
   * Puts a file into `/in`; chunks may also be appended later, until the module opens it.
   * @param {string} name
   * @param {Iterable<Uint8Array | ArrayBuffer | number[]>} [chunks]
   */
  addInput(name, chunks = []) {
    if (this.input.resolve(name) !== name) throw new TypeError('a plain name is needed');
    if (this.input.files.has(name)) throw new Error('there is such a file already');
    const file = new InputFile();
    for (const chunk of chunks) file.append(chunk);
    this.input.files.set(name, file);
    return file;
  }

  /** What the module left in `/out` under this name, in chunks; null if there is no such file. */
  outputChunks(name) {
    const file = this.output.files.get(name);
    return file instanceof OutputFile ? file.chunks() : null;
  }

  /**
   * @param {Folder} folder
   * @param {string} path
   * @param {{write?: boolean, create?: boolean, exclusive?: boolean, truncate?: boolean, directory?: boolean}} how
   * @returns {InputFile | OutputFile | Folder}
   */
  open(folder, path, how) {
    const name = folder.resolve(path);
    if (name === null) {
      if (how.create && how.exclusive) throw new FsError('exist');
      if (how.write || how.truncate) throw new FsError('isdir');
      return folder;
    }
    let file = folder.files.get(name);
    if (file) {
      if (how.create && how.exclusive) throw new FsError('exist');
      if (how.directory) throw new FsError('notdir');
      if ((how.write || how.truncate) && !file.writable) throw new FsError('rofs');
      if (how.truncate && !how.write) throw new FsError('inval');
      if (how.truncate) file.truncate(0n);
    } else {
      if (!how.create) throw new FsError('noent');
      if (!folder.writable) throw new FsError('rofs');
      if (how.directory) throw new FsError('inval');
      if (folder.files.size >= OUTPUT_FILES) throw new FsError('nospc');
      file = new OutputFile(this.#budget);
      folder.files.set(name, file);
    }
    if (file instanceof InputFile) file.seal();
    return file;
  }

  /** `rename(2)`: the target, if there is one, is replaced in one step. */
  rename(fromFolder, fromPath, toFolder, toPath) {
    const from = fromFolder.resolve(fromPath);
    const to = toFolder.resolve(toPath);
    if (from === null || to === null) throw new FsError('isdir');
    if (!fromFolder.writable || !toFolder.writable) throw new FsError('rofs');
    const file = fromFolder.files.get(from);
    if (!file) throw new FsError('noent');
    const replaced = toFolder.files.get(to);
    if (replaced === file) return;
    toFolder.files.set(to, file);
    fromFolder.files.delete(from);
    replaced?.unlinked();
  }

  unlink(folder, path) {
    const name = folder.resolve(path);
    if (name === null) throw new FsError('isdir');
    const file = folder.files.get(name);
    if (!file) throw new FsError('noent');
    if (!folder.writable) throw new FsError('rofs');
    folder.files.delete(name);
    file.unlinked();
  }
}
