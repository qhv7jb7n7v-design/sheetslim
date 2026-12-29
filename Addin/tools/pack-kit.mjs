// What the kits for a Mac and for Windows share: the panel is checked and the archive is the same every time.
import { execFileSync } from "node:child_process";
import { chmodSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { LOCAL, MANIFESTS } from "./make-manifests.mjs";

/** Any time will do, as long as it is always the same; a zip has none before 1980. */
const WHEN = new Date("2026-01-01T00:00:00Z");

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
/** The licenses of what is inside xlcore.wasm. */
const LICENSES = [
  "Sources/CLibdeflate/COPYING", "Sources/CXMLVendored/Copyright", "Sources/CXMLVendored/src/dict.c", "Sources/CXMLVendored/src/list.c",
  "Sources/CZlibVendored/LICENSE",
  ...["swift", "swift-crypto-notice", "xkcp", "llvm-exception", "musl", "cloudlibc"].map((name) => `Addin/tools/licenses/${name}.txt`),
];

/** NOTICE of the repository and, as a kit has no repository beside it, the texts it speaks of. */
function fullNotice() {
  const read = (path) => readFileSync(join(root, path), "utf8");
  const text = (path) => (path.endsWith(".c") ? /^\/\*([\s\S]*?)\*\//.exec(read(path))[1].replace(/^ \* ?/gm, "") : read(path));
  const line = "=".repeat(78);
  return [read("NOTICE").trimEnd(), ...LICENSES.map((path) => `${line}\n${path}\n${line}\n\n${text(path).trim()}`)].join("\n\n") + "\n";
}

/** What must never leave this computer: a key, a certificate, a hidden file, the name of a folder of its user. */
function leak(path, body) {
  if (/(^|\/)\.|\.(pem|key|cer|crt|csr|der|p12|pfx)$/i.test(path)) return "is not for others";
  const text = body.toString("latin1");
  if (/-----BEGIN [A-Z0-9 ]+-----\s+[A-Za-z0-9+/=]{16}/.test(text)) return "holds a key or a certificate";
  if (/\/Users\/\w|\/private\/(tmp|var\/folders)\/|\/home\/runner\/|\/__w\//.test(text)) return "names a folder of the machine it was built on";
  return null;
}

/** A kit without its files: `fill(folder)` puts them beside `page`; `asText` is how its system likes a text.
 * Prints the folder and the archive. */
export function makeKit(script, name, defaultPanel, fill, asText = (text) => text) {
  const fail = (message) => {
    console.error(`${basename(script)}: ${message}`);
    process.exit(1);
  };
  const { values } = parseArgs({ options: { out: { type: "string" }, panel: { type: "string", default: defaultPanel } } });
  if (!values.out) fail("--out DIR");
  const kit = join(resolve(values.out), name);
  if (existsSync(kit) || existsSync(kit + ".zip")) fail(`already there: ${kit}`);
  const manifest = join(values.panel, "manifest.xml");
  if (!existsSync(manifest)) fail(`no built panel in ${values.panel}: run Addin/build.mjs`);
  const text = readFileSync(manifest, "utf8");
  if (!text.includes(`<Id>${MANIFESTS[1].id}</Id>`) || !text.includes(`"${LOCAL}/index.html"`)) fail(`the panel is not built for ${LOCAL}`);

  mkdirSync(kit, { recursive: true });
  try {
    cpSync(values.panel, join(kit, "page"), { recursive: true });
    fill(kit);
    writeFileSync(join(kit, "LICENSE"), asText(readFileSync(join(root, "LICENSE"), "utf8")));
    writeFileSync(join(kit, "NOTICE"), asText(fullNotice()));
    const inside = [name, ...readdirSync(kit, { recursive: true }).map((path) => join(name, path))].sort();
    for (const path of inside.toReversed()) {
      const full = join(dirname(kit), path);
      const bad = statSync(full).isDirectory() ? null : leak(path.slice(name.length + 1), readFileSync(full));
      if (bad) throw new Error(`${path} ${bad}`);
      chmodSync(full, statSync(full).isDirectory() || path.endsWith(".sh") ? 0o755 : 0o644);
      utimesSync(full, WHEN, WHEN);
    }
    // -X: no owner; -D: no folders of their own; the names in one order; the time as in UTC.
    execFileSync("zip", ["-q", "-X", "-D", kit + ".zip", "-@"], { cwd: dirname(kit), input: inside.join("\n") + "\n", env: { ...process.env, TZ: "UTC" } });
  } catch (error) {
    rmSync(kit, { recursive: true, force: true });
    rmSync(kit + ".zip", { force: true });
    fail(error.message);
  }
  console.log(`${kit}\n${kit}.zip`);
}
