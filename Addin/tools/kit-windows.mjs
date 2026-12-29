#!/usr/bin/env node
// Puts a built panel, the server and the installer for Windows into one archive:
//   kit-windows.mjs --out DIR [--panel Addin/dist]      makes DIR/SheetSlim-Windows and DIR/SheetSlim-Windows.zip
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { makeKit } from "./pack-kit.mjs";

const script = fileURLToPath(import.meta.url);
const here = dirname(script);
// Windows PowerShell 5.1 takes a file without the mark for the local code page.
const asWindows = (text) => "\ufeff" + text.replace(/^\ufeff/, "").replace(/\r?\n/g, "\r\n");
const windowsText = (path) => asWindows(readFileSync(join(here, path), "utf8"));
makeKit(script, "SheetSlim-Windows", resolve(here, "../dist"), (kit) => {
  for (const name of ["windows-common.ps1", "install-windows.ps1", "serve-windows.ps1"]) writeFileSync(join(kit, name), windowsText(name));
  writeFileSync(join(kit, "README.txt"), windowsText("windows/README.txt"));
}, asWindows);
