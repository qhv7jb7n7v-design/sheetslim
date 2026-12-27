// The import table of WASI preview 1 for the core, over the files in memory (design 9.1, section 4).
// The module works on a workbook nobody has checked, so what it passes is not trusted: every pointer and length
// is compared with the memory of the module before anything is done, and the view of the memory is taken anew
// after it grows. A call that is not supported returns ENOSYS and is counted: the tests require that none happens.
import { Errno, Folder, FsError, OutputFile } from './memfs.js';

const NAMESPACE = 'wasi_snapshot_preview1';

/** All of preview 1. The names without a function below are answered with ENOSYS. */
const PREVIEW1 = [
  'args_get', 'args_sizes_get', 'environ_get', 'environ_sizes_get', 'clock_res_get', 'clock_time_get',
  'fd_advise', 'fd_allocate', 'fd_close', 'fd_datasync', 'fd_fdstat_get', 'fd_fdstat_set_flags',
  'fd_fdstat_set_rights', 'fd_filestat_get', 'fd_filestat_set_size', 'fd_filestat_set_times', 'fd_pread',
  'fd_prestat_get', 'fd_prestat_dir_name', 'fd_pwrite', 'fd_read', 'fd_readdir', 'fd_renumber', 'fd_seek',
  'fd_sync', 'fd_tell', 'fd_write', 'path_create_directory', 'path_filestat_get', 'path_filestat_set_times',
  'path_link', 'path_open', 'path_readlink', 'path_remove_directory', 'path_rename', 'path_symlink',
  'path_unlink_file', 'poll_oneoff', 'proc_exit', 'proc_raise', 'sched_yield', 'random_get', 'sock_accept',
  'sock_recv', 'sock_send', 'sock_shutdown',
];

const FileType = { characterDevice: 2, directory: 3, regularFile: 4 };
const Rights = {
  read: 1n << 1n, seek: 1n << 2n, sync: 1n << 4n, tell: 1n << 5n, write: 1n << 6n, allocate: 1n << 8n,
  statFile: 1n << 21n, setSize: 1n << 22n, all: (1n << 29n) - 1n,
};
const OpenFlags = { create: 1, directory: 2, exclusive: 4, truncate: 8 };
const APPEND = 1;

const OPEN_LIMIT = 256; // descriptors
const VECTOR_LIMIT = 1024; // buffers in one call, IOV_MAX
const PATH_LIMIT = 4096; // bytes
const TRANSFER_LIMIT = 0x7fffffff; // bytes in one call: the count must fit `ssize_t` of the module
const STREAM_PIECE = 1 << 20; // more in one call is a short write, so a wrong length copies little
const RANDOM_PIECE = 65536; // the limit of `getRandomValues`
const MAX_OFFSET = (1n << 63n) - 1n;

/** Leaves `_start` when the module calls `proc_exit`; the stack of the module is not run any further. */
class ProcessExit extends Error {
  constructor(code) {
    super(`exit ${code}`);
    this.name = 'ProcessExit';
    this.code = code;
  }
}

/**
 * @typedef {object} Descriptor
 * @property {'stream' | 'node'} kind
 * @property {((bytes: Uint8Array) => void) | null} [sink] of a stream; null: only reads, always at the end
 * @property {import('./memfs.js').InputFile | OutputFile | Folder} [node]
 * @property {bigint} [position]
 * @property {boolean} [read]
 * @property {boolean} [write]
 * @property {number} [flags]
 * @property {string} [preopened] the path of a folder open from the start
 */

/**
 * One run of one module. A second run needs a new instance and a new table.
 * @param {object} options
 * @param {import('./memfs.js').MemFs} options.fs
 * @param {string[]} [options.args] the first one is the name of the program
 * @param {(bytes: Uint8Array) => void} [options.stdout] gets copies, in the pieces the module writes
 * @param {(bytes: Uint8Array) => void} [options.stderr]
 */
export function createWasi({ fs, args = ['xlcore'], stdout = () => {}, stderr = () => {} }) {
  /** @type {WebAssembly.Memory | null} */ let memory = null;
  /** @type {DataView | null} */ let cachedView = null;
  let started = false;
  /** @type {Map<string, number>} */ const unsupported = new Map();
  const encodedArguments = args.map((text) => {
    if (text.includes('\0')) throw new TypeError('an argument must not hold NUL');
    return new TextEncoder().encode(`${text}\0`);
  });

  /** @type {Map<number, Descriptor>} */
  const descriptors = new Map([
    [0, { kind: 'stream', sink: null }],
    [1, { kind: 'stream', sink: stdout }],
    [2, { kind: 'stream', sink: stderr }],
  ]);
  fs.folders.forEach((folder, index) => {
    descriptors.set(3 + index, { kind: 'node', node: folder, flags: 0, preopened: folder.path });
  });

  // MARK: the memory of the module

  function view() {
    if (memory === null) throw new Error('the module is not running');
    // growing the memory detaches the old buffer
    if (cachedView === null || cachedView.buffer !== memory.buffer) cachedView = new DataView(memory.buffer);
    return cachedView;
  }

  /** Checks a range and returns its start. An i32 comes signed: addresses above 2 GB are negative. */
  function range(pointer, length) {
    const start = pointer >>> 0;
    if (start + length > view().byteLength) throw new FsError('fault'); // two numbers below 2^33: exact
    return start;
  }

  function bytes(pointer, length) {
    const count = length >>> 0;
    const start = range(pointer, count);
    return new Uint8Array(view().buffer, start, count);
  }

  /** The buffers of a call, all checked before the first is used. */
  function vectors(pointer, count) {
    const total = count >>> 0;
    if (total > VECTOR_LIMIT) throw new FsError('inval');
    const start = range(pointer, total * 8);
    const buffers = [];
    let length = 0;
    for (let index = 0; index < total; index += 1) {
      const at = start + index * 8;
      const buffer = bytes(view().getUint32(at, true), view().getUint32(at + 4, true));
      length += buffer.length;
      if (length > TRANSFER_LIMIT) throw new FsError('inval');
      buffers.push(buffer);
    }
    return buffers;
  }

  function text(pointer, length) {
    if (length >>> 0 > PATH_LIMIT) throw new FsError('nametoolong');
    try {
      return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes(pointer, length));
    } catch (error) {
      if (error instanceof FsError) throw error;
      throw new FsError('ilseq');
    }
  }

  // MARK: descriptors

  function descriptor(fd) {
    const found = descriptors.get(fd >>> 0);
    if (!found) throw new FsError('badf');
    return found;
  }

  function folder(fd) {
    const { node } = descriptor(fd);
    if (!(node instanceof Folder)) throw new FsError('notdir');
    return node;
  }

  /** An open file with a position; `right` is what the call needs. */
  function file(fd, right) {
    const found = descriptor(fd);
    if (found.kind === 'stream') throw new FsError('spipe');
    if (found.node instanceof Folder) throw new FsError(right === 'read' ? 'isdir' : 'badf');
    if (right && !found[right]) throw new FsError('badf');
    return found;
  }

  function freeNumber() {
    for (let fd = 0; fd < OPEN_LIMIT; fd += 1) if (!descriptors.has(fd)) return fd;
    throw new FsError('mfile');
  }

  function typeOf({ kind, node }) {
    if (kind === 'stream') return FileType.characterDevice;
    return node instanceof Folder ? FileType.directory : FileType.regularFile;
  }

  function putFileStatus(at, type, node) {
    bytes(at, 64).fill(0);
    const target = view();
    target.setBigUint64(at, 1n, true); // device
    target.setBigUint64(at + 8, node?.inode ?? 0n, true);
    target.setUint8(at + 16, type);
    target.setBigUint64(at + 24, node?.links ?? 1n, true);
    target.setBigUint64(at + 32, node?.size ?? 0n, true);
  }

  // MARK: transfers. The place for the count is checked first: a refused call must have done nothing.

  function readInto(open, offset, buffers, countAt) {
    let done = 0;
    for (const buffer of buffers) {
      const count = open.node.read(offset + BigInt(done), buffer);
      done += count;
      if (count < buffer.length) break;
    }
    view().setUint32(countAt, done, true);
    return done;
  }

  function writeStream(sink, buffers, countAt) {
    let done = 0;
    for (const buffer of buffers) {
      const piece = buffer.slice(0, STREAM_PIECE - done);
      if (piece.length > 0) sink(piece);
      done += piece.length;
      if (done === STREAM_PIECE) break;
    }
    view().setUint32(countAt, done, true);
  }

  function seek(fd, delta, whence, resultAt) {
    const open = file(fd);
    const at = range(resultAt, 8);
    let base;
    if (whence === 0) base = 0n;
    else if (whence === 1) base = open.position;
    else if (whence === 2) base = open.node.size;
    else throw new FsError('inval');
    const position = base + delta;
    if (position < 0n) throw new FsError('inval');
    if (position > MAX_OFFSET) throw new FsError('overflow');
    open.position = position;
    view().setBigUint64(at, position, true);
  }

  /** A `filesize`: unsigned, but it comes as a signed bigint. */
  function fileSize(value) {
    const size = BigInt.asUintN(64, value);
    if (size > MAX_OFFSET) throw new FsError('inval');
    return size;
  }

  function putStrings(list, pointersAt, textAt) {
    const pointers = range(pointersAt, list.length * 4);
    let at = range(textAt, list.reduce((sum, item) => sum + item.length, 0));
    list.forEach((item, index) => {
      view().setUint32(pointers + index * 4, at, true);
      bytes(at, item.length).set(item);
      at += item.length;
    });
  }

  function putSizes(list, countAt, lengthAt) {
    const count = range(countAt, 4);
    const length = range(lengthAt, 4);
    view().setUint32(count, list.length, true);
    view().setUint32(length, list.reduce((sum, item) => sum + item.length, 0), true);
  }

  const calls = {
    args_get: (pointersAt, textAt) => putStrings(encodedArguments, pointersAt, textAt),
    args_sizes_get: (countAt, lengthAt) => putSizes(encodedArguments, countAt, lengthAt),
    environ_get: (pointersAt, textAt) => putStrings([], pointersAt, textAt),
    environ_sizes_get: (countAt, lengthAt) => putSizes([], countAt, lengthAt),

    clock_res_get(id, resultAt) {
      const at = range(resultAt, 8);
      if (id !== 0 && id !== 1) throw new FsError('inval');
      view().setBigUint64(at, 1_000_000n, true);
    },
    clock_time_get(id, _precision, resultAt) {
      const at = range(resultAt, 8);
      if (id !== 0 && id !== 1) throw new FsError('inval');
      const milliseconds = id === 0 ? Date.now() : performance.now();
      view().setBigUint64(at, BigInt(Math.max(0, Math.round(milliseconds * 1e6))), true);
    },
    random_get(pointer, length) {
      const target = bytes(pointer, length);
      for (let at = 0; at < target.length; at += RANDOM_PIECE) {
        crypto.getRandomValues(target.subarray(at, at + RANDOM_PIECE));
      }
    },

    fd_prestat_get(fd, resultAt) {
      const { preopened } = descriptor(fd);
      if (preopened === undefined) throw new FsError('badf');
      const at = range(resultAt, 8);
      view().setUint32(at, 0, true); // a folder
      view().setUint32(at + 4, new TextEncoder().encode(preopened).length, true);
    },
    fd_prestat_dir_name(fd, pointer, length) {
      const { preopened } = descriptor(fd);
      if (preopened === undefined) throw new FsError('badf');
      const name = new TextEncoder().encode(preopened);
      const target = bytes(pointer, length);
      if (target.length < name.length) throw new FsError('nametoolong');
      target.set(name);
    },
    fd_fdstat_get(fd, resultAt) {
      const open = descriptor(fd);
      const at = range(resultAt, 24);
      let rights = Rights.all;
      if (open.kind === 'stream') {
        rights = open.sink ? Rights.write : Rights.read;
      } else if (!(open.node instanceof Folder)) {
        rights = Rights.seek | Rights.sync | Rights.tell | Rights.statFile;
        if (open.read) rights |= Rights.read;
        if (open.write) rights |= Rights.write | Rights.allocate | Rights.setSize;
      }
      bytes(at, 24).fill(0);
      view().setUint8(at, typeOf(open));
      view().setUint16(at + 2, open.flags ?? 0, true);
      view().setBigUint64(at + 8, rights, true);
      // a folder passes everything on; what may be written is decided when a file is opened
      view().setBigUint64(at + 16, open.node instanceof Folder ? Rights.all : 0n, true);
    },
    fd_filestat_get(fd, resultAt) {
      const open = descriptor(fd);
      putFileStatus(range(resultAt, 64), typeOf(open), open.node);
    },
    fd_filestat_set_size: (fd, size) => file(fd, 'write').node.truncate(fileSize(size)),
    fd_sync(fd) { descriptor(fd); },
    fd_close(fd) {
      const { node } = descriptor(fd);
      descriptors.delete(fd >>> 0);
      if (node instanceof OutputFile) node.release();
    },

    fd_read(fd, vectorsAt, count, countAt) {
      const open = descriptor(fd);
      const at = range(countAt, 4);
      const buffers = vectors(vectorsAt, count);
      if (open.kind === 'stream') {
        if (open.sink) throw new FsError('badf');
        view().setUint32(at, 0, true);
        return;
      }
      const { position } = file(fd, 'read');
      open.position = position + BigInt(readInto(open, position, buffers, at));
    },
    fd_pread(fd, vectorsAt, count, offset, countAt) {
      const open = file(fd, 'read');
      const at = range(countAt, 4);
      readInto(open, fileSize(offset), vectors(vectorsAt, count), at);
    },
    fd_write(fd, vectorsAt, count, countAt) {
      const open = descriptor(fd);
      const at = range(countAt, 4);
      const buffers = vectors(vectorsAt, count);
      if (open.kind === 'stream') {
        if (!open.sink) throw new FsError('badf');
        writeStream(open.sink, buffers, at);
        return;
      }
      file(fd, 'write');
      const offset = open.flags & APPEND ? open.node.size : open.position;
      const done = open.node.write(offset, buffers);
      open.position = offset + BigInt(done);
      view().setUint32(at, done, true);
    },
    fd_pwrite(fd, vectorsAt, count, offset, countAt) {
      const open = file(fd, 'write');
      const at = range(countAt, 4);
      const done = open.node.write(fileSize(offset), vectors(vectorsAt, count));
      view().setUint32(at, done, true);
    },
    fd_seek: (fd, delta, whence, resultAt) => seek(fd, delta, whence, resultAt),
    fd_tell: (fd, resultAt) => seek(fd, 0n, 1, resultAt),

    path_open(fd, _lookup, pathAt, pathLength, openFlags, rights, _inheriting, flags, resultAt) {
      const parent = folder(fd);
      const path = text(pathAt, pathLength);
      const at = range(resultAt, 4);
      const number = freeNumber();
      const write = (rights & (Rights.write | Rights.allocate | Rights.setSize)) !== 0n;
      const node = fs.open(parent, path, {
        write,
        create: (openFlags & OpenFlags.create) !== 0,
        exclusive: (openFlags & OpenFlags.exclusive) !== 0,
        truncate: (openFlags & OpenFlags.truncate) !== 0,
        directory: (openFlags & OpenFlags.directory) !== 0,
      });
      if (node instanceof OutputFile) node.retain();
      const read = (rights & Rights.read) !== 0n;
      descriptors.set(number, { kind: 'node', node, position: 0n, read, write, flags: flags & APPEND });
      view().setUint32(at, number, true);
    },
    path_filestat_get(fd, _lookup, pathAt, pathLength, resultAt) {
      const node = folder(fd).find(text(pathAt, pathLength));
      putFileStatus(range(resultAt, 64), typeOf({ kind: 'node', node }), node);
    },
    path_rename(fromFd, fromAt, fromLength, toFd, toAt, toLength) {
      fs.rename(folder(fromFd), text(fromAt, fromLength), folder(toFd), text(toAt, toLength));
    },
    path_unlink_file: (fd, pathAt, pathLength) => fs.unlink(folder(fd), text(pathAt, pathLength)),
  };

  /** @type {Record<string, (...values: (number | bigint)[]) => number>} */
  const table = {};
  for (const name of PREVIEW1) {
    const call = calls[name];
    table[name] = call
      ? (...values) => {
          try {
            call(...values);
            return Errno.success;
          } catch (error) {
            if (error instanceof FsError) return error.errno;
            throw error; // a mistake of ours or of a sink: the run fails, it does not go on with wrong data
          }
        }
      : () => {
          unsupported.set(name, (unsupported.get(name) ?? 0) + 1);
          return Errno.nosys;
        };
  }
  table.proc_exit = (code) => { throw new ProcessExit(code >>> 0); };

  return {
    /** For `WebAssembly.instantiate`. */
    imports: { [NAMESPACE]: table },

    /** The calls answered with ENOSYS and how many times. */
    unsupported,

    /**
     * Runs `_start` to the end.
     * @param {WebAssembly.Instance} instance
     * @returns {number} the exit code; a trap of the module is thrown as it is
     */
    start(instance) {
      if (started) throw new Error('one table serves one run');
      const { memory: exported, _start: run } = instance.exports;
      if (!(exported instanceof WebAssembly.Memory) || typeof run !== 'function') {
        throw new TypeError('not a WASI command');
      }
      started = true;
      memory = exported;
      try {
        run();
        return 0;
      } catch (error) {
        if (error instanceof ProcessExit) return error.code;
        throw error;
      }
    },
  };
}
