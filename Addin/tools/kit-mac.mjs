#!/usr/bin/env node
// Puts a built panel, the server and the installer for Mac into one archive, for a Mac without the repository:
//   kit-mac.mjs --out DIR [--panel Addin/dist]      makes DIR/SheetSlim-Mac and DIR/SheetSlim-Mac.zip
import { execFileSync } from "node:child_process";
import { copyFileSync, cpSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { LOCAL, MANIFESTS } from "./make-manifests.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const { values } = parseArgs({ options: { out: { type: "string" }, panel: { type: "string", default: resolve(here, "../dist") } } });

function fail(message) {
  console.error("kit-mac.mjs: " + message);
  process.exit(1);
}

if (!values.out) fail("--out DIR");
const kit = join(resolve(values.out), "SheetSlim-Mac");
if (existsSync(kit) || existsSync(kit + ".zip")) fail(`already there: ${kit}`);
const manifest = join(values.panel, "manifest.xml");
if (!existsSync(manifest)) fail(`no built panel in ${values.panel}: run Addin/build.mjs`);
const text = readFileSync(manifest, "utf8");
if (!text.includes(`<Id>${MANIFESTS[1].id}</Id>`) || !text.includes(`"${LOCAL}/index.html"`)) fail(`the panel is not built for ${LOCAL}`);

mkdirSync(kit, { recursive: true });
cpSync(values.panel, join(kit, "page"), { recursive: true });
for (const name of ["serve.mjs", "install-mac.sh"]) copyFileSync(join(here, name), join(kit, name));
copyFileSync(join(here, "mac/README.txt"), join(kit, "README.txt"));
execFileSync("zip", ["-q", "-r", "-X", kit + ".zip", "SheetSlim-Mac"], { cwd: resolve(values.out) });
console.log(`${kit}\n${kit}.zip`);
