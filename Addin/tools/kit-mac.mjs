#!/usr/bin/env node
// Puts a built panel, the server and the installer for Mac into one archive, for a Mac without the repository:
//   kit-mac.mjs --out DIR [--panel Addin/dist]      makes DIR/SheetSlim-Mac and DIR/SheetSlim-Mac.zip
import { copyFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { makeKit } from "./pack-kit.mjs";

const script = fileURLToPath(import.meta.url);
const here = dirname(script);
makeKit(script, "SheetSlim-Mac", resolve(here, "../dist"), (kit) => {
  for (const name of ["serve.mjs", "install-mac.sh"]) copyFileSync(join(here, name), join(kit, name));
  copyFileSync(join(here, "mac/README.txt"), join(kit, "README.txt"));
});
