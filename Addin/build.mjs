#!/usr/bin/env node
// Puts the panel together into a folder a server gives out as it is (design 9.1, section 10). Node only, no packages.
//   build.mjs --module xlcore.wasm [--out Addin/dist] [--site https://localhost:3000]
// The module comes from Tools/build-wasm.sh or from the job `wasm` of the CI. For localhost the manifest is the one for
// testing, "SheetSlim (dev)"; for a site it is the working one. The same sources and module give the same bytes.
//
//   index.html  manifest.xml  icons/
//   1.5.0/      the pane, core.js, worker.js, xlcore.wasm, xlcore.json {version, sha256, bytes}
// The folder of the version keeps the parts of two versions apart in a cache.
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join, posix, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { Script } from "node:vm";
import { LOCAL, MANIFESTS, VERSION, render } from "./tools/make-manifests.mjs";

const addin = dirname(fileURLToPath(import.meta.url));
const version = VERSION.split(".").slice(0, 3).join(".");
const read = (path) => readFileSync(join(addin, path), "utf8");
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

function fail(message) {
  throw new Error(message);
}

/** One place, and exactly one: a source that has changed stops the build instead of giving half a panel. */
function replaceOnce(text, from, to, file) {
  if (text.split(from).length !== 2) fail(`${file}: not exactly one ${JSON.stringify(from)}`);
  return text.replace(from, () => to);
}

/** The files of a Worker as one script: from a `blob:` there are no modules. What is imported stands before. */
export function joinWorker(readFile, start) {
  const parts = [];
  const seen = new Set();
  const add = (path) => {
    if (seen.has(path)) return;
    seen.add(path);
    const source = readFile(path);
    for (const [, from] of source.matchAll(/^import .* from '(\.[^']+)';$/gm)) add(posix.join(posix.dirname(path), from));
    const plain = source.replace(/^import .* from '\.[^']+';$/gm, "").replace(/^export (?=(async |default )?(function|class|const|let)\b)/gm, "");
    if (/^(import|export)\b/m.test(plain)) fail(`${path}: an import or an export the build cannot join`);
    parts.push(plain);
  };
  add(start);
  const script = `"use strict";(()=>{\n${parts.join("\n")}\n})();\n`;
  new Script(script, { filename: "worker.js" }); // two things of one name in two files end here
  return script;
}

/** The loader of the core: the sum of the module is a number in the code, not something the server says later. */
const loader = (sum) => `// Written by Addin/build.mjs.
import { CoreClient, loadCore } from './core-client.js';

let loading = null;

/** The core, loaded once. After a failure the next call tries again. */
export function client() {
  const url = (name) => new URL(name, import.meta.url).href;
  loading ??= loadCore({ moduleURL: url('xlcore.wasm'), moduleSHA256: '${sum}', workerURL: url('worker.js') })
    .then((core) => new CoreClient(core))
    .catch((error) => { loading = null; throw error; });
  return loading;
}
`;

/** @returns {Map<string, Buffer>} the files of the panel by path, in the order of the paths */
export function panel(module, site) {
  if (!WebAssembly.validate(module)) fail("--module is not a WebAssembly module");
  const files = new Map();
  const put = (path, body) => files.set(path, Buffer.from(body));

  const index = replaceOnce(read("src/pane/index.html"), 'href="pane.css"', `href="${version}/pane.css"`, "index.html");
  put("index.html", replaceOnce(index, 'src="screens/main.js"', `src="${version}/screens/main.js"`, "index.html"));
  put("manifest.xml", render(read("manifest.template.xml"), { ...MANIFESTS[site === LOCAL ? 1 : 0], site }));
  for (const name of readdirSync(join(addin, "icons"))) {
    if (/^icon-\d+\.png$/.test(name)) files.set(`icons/${name}`, readFileSync(join(addin, "icons", name)));
  }

  put(`${version}/pane.css`, read("src/pane/pane.css"));
  for (const entry of readdirSync(join(addin, "src/pane"), { recursive: true, withFileTypes: true })) {
    if (!entry.isFile() || !entry.name.endsWith(".js")) continue;
    const path = relative(join(addin, "src/pane"), join(entry.parentPath, entry.name)).replaceAll("\\", "/");
    put(`${version}/${path}`, read(`src/pane/${path}`));
  }
  const main = `${version}/screens/main.js`;
  put(main, "import { client } from '../core.js';\n" + replaceOnce(files.get(main).toString(),
    "open({ Office, Excel: globalThis.Excel, document })", "open({ Office, Excel: globalThis.Excel, document }, { client })", main));
  if (files.has(`${version}/core.js`)) fail("src/pane/core.js: this name belongs to the build");
  const sum = sha256(module);
  put(`${version}/core.js`, loader(sum));
  put(`${version}/worker.js`, joinWorker((path) => read(`src/worker/${path}`), "main.js"));
  files.set(`${version}/xlcore.wasm`, module);
  put(`${version}/xlcore.json`, JSON.stringify({ version, sha256: sum, bytes: module.length }) + "\n");

  for (const [path, body] of files) {
    if (/\/Users\/\w|\/private\/(tmp|var\/folders)\/|\/home\/runner\/|\/__w\//.test(body.toString("latin1"))) fail(`${path} names a folder of the machine it was built on`);
  }
  return new Map([...files].sort(([a], [b]) => (a < b ? -1 : 1)));
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const { values } = parseArgs({ options: {
      module: { type: "string" }, out: { type: "string", default: join(addin, "dist") }, site: { type: "string", default: LOCAL },
    } });
    if (!values.module) fail("--module xlcore.wasm: made by Tools/build-wasm.sh or by the job `wasm` of the CI");
    const out = resolve(values.out);
    const files = panel(readFileSync(values.module), values.site);
    // Only an empty folder or an earlier panel is replaced.
    if (existsSync(out) && readdirSync(out).length > 0) {
      const manifest = join(out, "manifest.xml");
      const isOurs = existsSync(manifest) && MANIFESTS.some(({ id }) => readFileSync(manifest, "utf8").includes(`<Id>${id}</Id>`));
      if (!isOurs || existsSync(join(out, "src"))) fail(`not a folder of the panel, nothing is written: ${out}`);
    }
    // Beside `out`, under a name nobody has: whatever else lies there is not ours to delete.
    mkdirSync(dirname(out), { recursive: true });
    const beside = mkdtempSync(`${out}.`);
    try {
      const fresh = join(beside, "panel");
      for (const [path, body] of files) {
        mkdirSync(dirname(join(fresh, path)), { recursive: true });
        writeFileSync(join(fresh, path), body);
      }
      rmSync(out, { recursive: true, force: true });
      renameSync(fresh, out);
    } finally {
      rmSync(beside, { recursive: true, force: true });
    }
    for (const [path, body] of files) console.log(`${sha256(body)}  ${path}`);
  } catch (error) {
    console.error(`build.mjs: ${error.message}`);
    process.exitCode = 1;
  }
}
