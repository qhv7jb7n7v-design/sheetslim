#!/usr/bin/env node
// Puts together the folder of the trial D0 for the owner's Windows machine, on a Mac:
//   pack.mjs --page DIR --books DIR --out DIR      makes DIR/SheetSlim-D0 and DIR/SheetSlim-D0.zip
// The page: html, js, css, wasm, icons/ and one manifest that leads to https://localhost:3000.
// How the page and the server talk: Addin/README.md, "Windows trial".
import { execFileSync } from "node:child_process";
import { copyFileSync, existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, extname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

const here = dirname(fileURLToPath(import.meta.url));
const SITE = "https://localhost:3000";
const OFFICE = "https://officeapis.public.onecdn.static.microsoft";
// Design 9.1, section 9. A page may leave the place for it: %CSP%.
const POLICY = `default-src 'none'; script-src 'self' 'wasm-unsafe-eval' ${OFFICE}; style-src 'self'; img-src 'self'; `
  + "connect-src 'self'; worker-src blob:; base-uri 'none'; form-action 'none'";

function fail(message) {
  throw new Error(message);
}
process.on("uncaughtException", (error) => {
  console.error("pack.mjs: " + error.message);
  process.exit(1);
});

const { values } = parseArgs({ options: { page: { type: "string" }, books: { type: "string" }, out: { type: "string" } } });
if (!values.page || !values.books || !values.out) fail("--page DIR --books DIR --out DIR");
const kit = join(resolve(values.out), "SheetSlim-D0");
if (existsSync(kit) || existsSync(kit + ".zip")) fail(`already there: ${kit}`);

const files = (folder) => readdirSync(folder).filter((name) => lstatSync(join(folder, name)).isFile());
const windowsText = (text) => "\ufeff" + text.replace(/^\ufeff/, "").replace(/\r?\n/g, "\r\n");

// The compiler leaves the build folder in the names of source files that messages carry. It is replaced
// with as many other characters, so that nothing in the module moves.
const withoutFolders = (bytes) => Buffer.from(bytes.toString("latin1")
  .replace(/\/(?:Users|private\/tmp|private\/var\/folders)\/[^\0]*?(?=\/Sources\/)/g, (folder) => "/" + "x".repeat(folder.length - 1)), "latin1");

const steps = readFileSync(join(here, "steps.txt"), "utf8");
const books = new Set([...steps.matchAll(/^\{.*"book":"([^"]+)"/gm)].map((match) => match[1]));
for (const book of books) if (!existsSync(join(values.books, book))) fail(`steps.txt needs the workbook ${book}`);

// The rows a step cleans must be the empty ones of the very workbook that goes into the kit.
for (const [line, range] of steps.matchAll(/^\{"do":"heal".*"range":"([^"]+)".*\}$/gm)) {
  const sheet = execFileSync("unzip", ["-p", join(values.books, JSON.parse(line).book), "xl/worksheets/sheet1.xml"],
    { encoding: "utf8", maxBuffer: 1 << 28 });
  const empty = [...sheet.matchAll(/<row r="(\d+)"[^>]*>(.*?)<\/row>/gs)].filter(([, , cells]) => !/<(v|f|is)\b/.test(cells)).map(([, row]) => Number(row));
  const isWhole = empty.every((row, i) => row === empty[0] + i);
  if (!isWhole || range !== `${empty[0]}:${empty.at(-1)}`) fail(`${line}: the empty rows are ${empty[0]}:${empty.at(-1)}`);
}

const manifests = files(values.page).filter((name) => extname(name) === ".xml"
  && readFileSync(join(values.page, name), "utf8").includes("<OfficeApp"));
if (manifests.length !== 1) fail(`one manifest is needed in ${values.page}, found ${manifests.length}`);
const manifest = readFileSync(join(values.page, manifests[0]), "utf8");

mkdirSync(join(kit, "page", "icons"), { recursive: true });
mkdirSync(join(kit, "books"));
try {
  for (const name of files(values.page)) {
    if (![".html", ".js", ".css", ".wasm", ".gz"].includes(extname(name))) continue;
    const target = join(kit, "page", name);
    if (extname(name) === ".html") {
      writeFileSync(target, readFileSync(join(values.page, name), "utf8").replaceAll("%CSP%", POLICY));
    } else if (extname(name) === ".wasm") {
      writeFileSync(target, withoutFolders(readFileSync(join(values.page, name))));
    } else copyFileSync(join(values.page, name), target);
    if (/\/Users\/|\/private\/(tmp|var\/folders)\//.test(readFileSync(target, "latin1"))) fail(`${name} names a folder of this Mac`);
  }
  for (const name of files(join(values.page, "icons"))) {
    if (extname(name) === ".png") copyFileSync(join(values.page, "icons", name), join(kit, "page", "icons", name));
  }
  writeFileSync(join(kit, "page", "manifest.xml"), manifest);
  for (const [, address] of manifest.matchAll(/"(https:\/\/[^"]+)"/g)) {
    if (!address.startsWith(SITE + "/")) fail(`the manifest leads to another site: ${address}`);
    const path = new URL(address).pathname;
    if (!existsSync(join(kit, "page", path))) fail(`the manifest names a file that is not there: ${path}`);
  }
  for (const book of books) copyFileSync(join(values.books, book), join(kit, "books", book));
  for (const name of ["windows-common.ps1", "install-windows.ps1", "serve-windows.ps1"]) {
    writeFileSync(join(kit, name), windowsText(readFileSync(join(here, "..", name), "utf8")));
  }
  writeFileSync(join(kit, "steps.txt"), windowsText(steps));
  writeFileSync(join(kit, "README.txt"), windowsText(readFileSync(join(here, "README.txt"), "utf8")));
  execFileSync("zip", ["-q", "-r", "-X", kit + ".zip", "SheetSlim-D0"], { cwd: resolve(values.out) });
} catch (error) {
  rmSync(kit, { recursive: true, force: true });
  throw error;
}
console.log(`${kit}\n${kit}.zip`);
