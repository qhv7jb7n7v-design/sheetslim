// What the kits for a Mac and for Windows share: the panel is checked and the archive is the same every time.
import { execFileSync } from "node:child_process";
import { chmodSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, utimesSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { LOCAL, MANIFESTS } from "./make-manifests.mjs";

/** Any time will do, as long as it is always the same; a zip has none before 1980. */
const WHEN = new Date("2026-01-01T00:00:00Z");

/** A kit without its files: `fill(folder)` puts them beside `page`. Prints the folder and the archive. */
export function makeKit(script, name, defaultPanel, fill) {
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
    const inside = [name, ...readdirSync(kit, { recursive: true }).map((path) => join(name, path))].sort();
    for (const path of inside.toReversed()) {
      const full = join(dirname(kit), path);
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
