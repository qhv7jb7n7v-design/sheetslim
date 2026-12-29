// What can be said about the Windows scripts without Windows: there is no PowerShell here, so
// nothing below runs them. It reads them, tries their patterns in JavaScript and packs a trial
// from a made-up page. Run: node --test Addin/tools/windows.test.mjs
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { assertKit } from "./kit-check.mjs";
import { MANIFESTS, render } from "./make-manifests.mjs";

const tools = dirname(fileURLToPath(import.meta.url));
const scripts = ["windows-common.ps1", "install-windows.ps1", "serve-windows.ps1"];
const source = (name) => readFileSync(join(tools, name), "utf8");
const scratch = mkdtempSync(join(tmpdir(), "sheetslim-d0-"));
after(() => rmSync(scratch, { recursive: true, force: true }));

/** The script without comments and with empty strings; throws when brackets or quotes do not pair. */
function skeleton(text) {
  let i = 0;
  let out = "";
  const code = (closing) => {
    const open = [];
    while (i < text.length) {
      const c = text[i];
      if (c === "#" && /[\s({;]|^$/.test(text[i - 1] ?? "")) {
        while (i < text.length && text[i] !== "\n") i++;
      } else if (c === "`") {
        i += 2;
      } else if (c === "'") {
        for (i++; text[i] !== "'" || text[i + 1] === "'"; i++) {
          assert.ok(i < text.length, "unclosed '");
          if (text[i] === "'") i++;
        }
        i++;
        out += "''";
      } else if (c === '"') {
        i++;
        string();
        out += '""';
      } else {
        if ("([{".includes(c)) open.push(c);
        if (")]}".includes(c)) {
          if (open.length === 0 && c === closing) { i++; return; }
          assert.equal("([{"[")]}".indexOf(c)], open.pop(), `line ${text.slice(0, i).split("\n").length}: ${c}`);
        }
        out += c;
        i++;
      }
    }
    assert.ok(closing === undefined && open.length === 0, "unclosed bracket");
  };
  const string = () => {
    while (text[i] !== '"' || text[i + 1] === '"') {
      assert.ok(i < text.length && text[i] !== "\n", 'unclosed "');
      if (text[i] === "`" || text[i] === '"') i += 2;
      else if (text.startsWith("$(", i)) { i += 2; out += "("; code(")"); out += ")"; }
      else i++;
    }
    i++;
  };
  code();
  return out;
}

for (const name of scripts) {
  test(`${name}: reads as Windows PowerShell 5.1`, () => {
    const text = source(name);
    assert.ok(text.startsWith("\ufeff"), "5.1 takes a file without the mark for the local code page");
    assert.match(text, /Tested on 28\.12\.2026: Windows 11/);
    const bare = skeleton(text.slice(1));
    // Not in 5.1: ?: ?? ?. && || clean{} ; and quotes of a word processor end strings.
    assert.doesNotMatch(bare, /&&|\|\||\?\?|\?\.|\s\?\s|\bclean\s*\{/);
    assert.doesNotMatch(text, /[\u2018-\u201f]/);
    // Every variable that is read has been given a value somewhere, or comes with PowerShell.
    const known = new Set(["true", "false", "null", "_", "psscriptroot", "psversiontable", "executioncontext", "host", "matches",
      "pscmdlet", "whatifpreference", "env", "script", "erroractionpreference"]);
    const all = scripts.map((one) => source(one)).join("\n");
    const given = new Set([...all.matchAll(/\$(?:script:)?([A-Za-z]\w*)\s*(?:\+?=(?!=)|\+\+|\s+in\s)|\[[\w.[\]]+\]\$([A-Za-z]\w*)|(?:function [\w-]+\(|, )\$([A-Za-z]\w*)|param\(\$(\w+)\)/g)]
      .flatMap((match) => match.slice(1)).filter(Boolean).map((one) => one.toLowerCase()));
    for (const [, used] of bare.matchAll(/\$(?:script:)?([A-Za-z]\w*)/g)) {
      assert.ok(known.has(used.toLowerCase()) || given.has(used.toLowerCase()), `$${used}`);
    }
    // Every command of ours that is called exists.
    const defined = new Set([...all.matchAll(/^function ([\w-]+)/gm)].map((match) => match[1]));
    for (const [, used] of bare.matchAll(/\b((?:Stop|Get|Assert|Test)-SheetSlim\w*|(?:Step|Hide|Send|Read|Find|Close|Clear|Save|Invoke)-[A-Z]\w+)/g)) {
      assert.ok(defined.has(used), used);
    }
  });
}

test("the scripts do not get around rules, ask for an administrator or reach out", () => {
  for (const name of scripts) {
    const bare = skeleton(source(name).slice(1));
    const text = source(name).replace(/^\s*#.*$/gm, "");
    assert.doesNotMatch(text, /Bypass|ExecutionPolicy|Unblock-File|RunAs|EncodedCommand|Add-MpPreference|netsh|certutil|sc\.exe/i, name);
    assert.doesNotMatch(bare, /Invoke-Expression|\biex\b|Start-Process|Invoke-WebRequest|WebClient|Import-Certificate|X509Store|-Recurse/i, name);
    // LocalMachine and HKLM are only read.
    for (const line of text.split("\n")) {
      if (/HKLM:|LocalMachine/.test(line)) assert.doesNotMatch(line, /New-|Set-|Remove-/, line);
    }
  }
  const install = source("install-windows.ps1");
  // New-Item -Force on a key that exists wipes it.
  assert.equal(install.match(/New-Item /g).length, 2); // one of them in the comment that says so
  assert.match(install, /if \(-not \(Test-Path -LiteralPath \$developerKey\)\) \{ New-Item -Path \$developerKey -Force/);
  assert.match(source("serve-windows.ps1"), /TcpListener\(\[Net\.IPAddress\]::Loopback, \$Port\)/);
});

// The patterns are taken from the script itself, so they cannot drift from it.
const serve = source("serve-windows.ps1");
const body = (name) => serve.split(`function ${name}(`)[1].split("\n}\n")[0];

test("the journal hides paths, links, other workbooks and names", () => {
  const code = body("Hide-Private");
  const tail = /\$tail = '(.*)'/.exec(code)[1];
  const calls = [...code.matchAll(/Replace\(\$Text, (?:'((?:[^']|'')*)'|"((?:[^"]|"")*)")/g)]
    .map(([, single, double]) => single ?? double.replaceAll('""', '"').replaceAll("$tail", tail));
  assert.equal(calls.length, 5);
  const books = ["trial-d0.xlsx"];
  const book = (name) => (books.includes(name) ? name : "<other book>");
  const hide = (text) => {
    const [url, drive, share, quoted, file] = calls;
    text = text.replace(new RegExp(url, "gi"), "<url>").replace(new RegExp(drive, "g"), "<path>").replace(new RegExp(share, "g"), "<path>");
    text = text.replace(new RegExp(quoted, "g"), (_, a, b, c) => a + book(b) + c);
    return text.replace(new RegExp(file, "gi"), (name) => (name === "book.xlsx" ? name : book(name)));
  };
  const page = (value) => {
    const line = hide(JSON.stringify(value));
    JSON.parse(line); // still JSON
    return line;
  };
  const secret = /Иван|Ivan|Бюджет|budget|corp|1drv|sharepoint/i;
  for (const text of [
    "C:\\Users\\Ivan\\Бюджет 2027.xlsx", 'cannot open "C:\\Users\\Ivan\\a.txt" now', "\\\\corp\\share\\Бюджет.xlsm", "c:/Users/Ivan/x",
    "https://corp.sharepoint.com/personal/ivan/a.xlsx", "https://1drv.ms/x/abc", "Бюджет.xlsb", "file:///C:/Users/Ivan/budget.xlsx",
  ]) {
    assert.doesNotMatch(page({ message: text }), secret, text);
  }
  assert.doesNotMatch(page({ book: "Бюджет" }), secret);
  assert.doesNotMatch(page({ book: 'Бюджет "1"' }), secret);
  // Messages of Windows are plain text; Hide-Message doubles the backslash.
  assert.match(serve, /Hide-Private \(\$Text -replace '\\\\', '\\\\'\)/);
  assert.doesNotMatch(hide("Нет доступа к C:\\Users\\Ivan\\budget\\a.txt.".replaceAll("\\", "\\\\")), secret);
  // And what is needed stays.
  const useful = { cmd: { do: "state", book: "trial-d0.xlsx", id: 1002 }, book: "trial-d0.xlsx", file: "book.xlsx", at: "Range.clear",
    ready: "https://localhost:3000/trial.html?_host_Info=Excel$Win32$16.01$ru-RU", office: "https://officeapis.public.onecdn.static.microsoft/1/office.js" };
  assert.deepEqual(JSON.parse(page(useful)), useful);
});

test("the server gives out plain names only", () => {
  const code = body("Find-File");
  const plain = new RegExp(/-cnotmatch '\\A(.*)\\z'/.exec(code)[1].replace(/^/, "^") + "$");
  const device = new RegExp("^" + /-match '\\A(.*)'\)/.exec(code)[1].replaceAll("\\z", "$"), "i");
  const isGiven = (path) => decodeURIComponent(path).slice(1).split("/").every((name) => plain.test(name) && !device.test(name));
  for (const path of ["/index.html", "/icons/icon-16.png", "/1.5.0/xlcore.wasm.gz", "/console.js"]) assert.ok(isGiven(path), path);
  for (const path of ["/../a.txt", "/%2e%2e/a.txt", "/..%2fa.txt", "/..%5ca.txt", "/%252e%252e/a.txt", "/a//b.js", "/", "/.x.txt", "/a.txt:s",
    "/a.txt::$DATA", "/C:/a.txt", "/%5c%5chost/a.js", "/PROGRA~1.js", "/nul.js", "/COM1.txt", "/con", "/a.js%00.png", "/a .js", "/a.js%20"]) {
    assert.equal(isGiven(path), false, path);
  }
  assert.match(code, /ReparsePoint/);
});

test("an export loses the name of the user and the path of the workbook", () => {
  const code = body("Clear-Workbook");
  const [people, path] = [...code.matchAll(/\$clean = \$(?:text|clean) -replace '([^']*)', '([^']*)'\n/g)]
    .map(([, from, to]) => [new RegExp(from, "gi"), to.replaceAll("${1}", "$1")]);
  assert.equal("<dc:creator>Ivan</dc:creator><cp:lastModifiedBy>Иван</cp:lastModifiedBy><Company>A</Company><dc:title>t</dc:title>".replace(...people),
    "<dc:creator></dc:creator><cp:lastModifiedBy></cp:lastModifiedBy><Company></Company><dc:title>t</dc:title>");
  assert.equal('<x15ac:absPath url="C:\\Users\\Ivan\\" xmlns:x15ac="u"/><sheet name="a"/>'.replace(...path),
    '<x15ac:absPath url="C:\\D0\\" xmlns:x15ac="u"/><sheet name="a"/>');
});

test("a person clicks the sheet before every undo, and rows are named", () => {
  for (const line of readFileSync(join(tools, "d0/steps.txt"), "utf8").split("\n")) {
    if (line.includes("Ctrl+Z")) assert.match(line, /^\? ЩЁЛКНИТЕ ПО ЯЧЕЙКЕ A1/);
    if (/"do":"heal"/.test(line) && !/"only":"(names|styles)"/.test(line)) assert.match(line, /"range":"\d+:\d+"/);
  }
});

test("the steps are ones the server knows, and the answer to each is recognized", () => {
  const lines = readFileSync(join(tools, "d0/steps.txt"), "utf8").split("\n").map((line) => line.trim()).filter((line) => line && line[0] !== "#");
  const answer = new RegExp("^" + /-notmatch '\\A(\\\{"cmd".*?)' -or/.exec(serve)[1]);
  for (const [index, line] of lines.entries()) {
    if (line[0] === "?") continue;
    if (line[0] === "!") {
      assert.match(line, /^! [a-z0-9-]+\.xlsx$/);
      continue;
    }
    assert.ok(JSON.parse(line).book.endsWith(".xlsx"), line);
    const command = `${line.slice(0, -1)},"id":${1000 + index}}`;
    const answered = JSON.stringify({ cmd: JSON.parse(command), book: "b", ms: 1, result: {} });
    assert.equal(Number(answer.exec(answered)?.[1]), 1000 + index);
  }
});

const pack = (page, books, out) => spawnSync("node", [join(tools, "d0/pack.mjs"), "--page", page, "--books", books, "--out", out], { encoding: "utf8" });

/** A package with the one part pack.mjs looks at: 200 rows of data and empty ones up to `last`. */
function workbook(path, last) {
  const folder = mkdtempSync(join(scratch, "book-"));
  mkdirSync(join(folder, "xl/worksheets"), { recursive: true });
  const rows = Array.from({ length: last }, (_, i) => `<row r="${i + 1}"><c r="A${i + 1}">${i < 200 ? "<v>1</v>" : ""}</c></row>`);
  writeFileSync(join(folder, "xl/worksheets/sheet1.xml"), `<worksheet><sheetData>${rows.join("")}</sheetData></worksheet>`);
  rmSync(path, { force: true });
  assert.equal(spawnSync("zip", ["-q", "-r", path, "xl"], { cwd: folder }).status, 0);
}

test("a page of another task is packed for Windows, and nothing else of its folder", () => {
  const page = join(scratch, "page");
  const books = join(scratch, "books");
  const out = join(scratch, "out");
  mkdirSync(join(page, "icons"), { recursive: true });
  mkdirSync(books);
  mkdirSync(out);
  const manifest = (address) => `<OfficeApp><SourceLocation DefaultValue="${address}"/><IconUrl DefaultValue="https://localhost:3000/icons/i.png"/></OfficeApp>`;
  for (const [name, text] of Object.entries({
    "trial.html": '<meta content="%CSP%">', "trial.js": "1", "core.wasm": "\0a/private/tmp/me/p/Sources/a.c\0b", "serve.mjs": "s", "log.txt": "private", "make.py": "p", "icons/i.png": "i",
    "trial.xml": manifest("https://localhost:3000/trial.html"),
  })) writeFileSync(join(page, name), text);
  assert.match(pack(page, books, out).stderr, /needs the workbook/);
  for (const book of ["trial-d0.xlsx", "trial-20mb.xlsx", "trial-names.xlsx", "other.xlsx"]) workbook(join(books, book), 700);

  workbook(join(books, "trial-d0.xlsx"), 600);
  assert.match(pack(page, books, out).stderr, /empty rows/);
  workbook(join(books, "trial-d0.xlsx"), 700);

  writeFileSync(join(page, "trial.js"), "/Users/me/a");
  assert.match(pack(page, books, out).stderr, /trial\.js names a folder/);
  writeFileSync(join(page, "trial.js"), "1");

  const done = pack(page, books, out);
  assert.equal(done.status, 0, done.stderr);
  const kit = join(out, "SheetSlim-D0");
  assert.deepEqual(readdirSync(kit, { recursive: true }).sort(), ["README.txt", "books", "books/trial-20mb.xlsx", "books/trial-d0.xlsx", "books/trial-names.xlsx",
    "install-windows.ps1", "page", "page/core.wasm", "page/icons", "page/icons/i.png", "page/manifest.xml", "page/trial.html", "page/trial.js",
    "serve-windows.ps1", "steps.txt", "windows-common.ps1"]);
  assert.equal(readFileSync(join(kit, "page/core.wasm"), "utf8"), "\0a/xxxxxxxxxxxxxxxx/Sources/a.c\0b");
  assert.match(readFileSync(join(kit, "page/trial.html"), "utf8"), /default-src 'none'.*worker-src blob:/);
  for (const name of [...scripts, "README.txt", "steps.txt"]) {
    const text = readFileSync(join(kit, name), "utf8");
    assert.match(text, /^\ufeff[^\ufeff]/);
    assert.doesNotMatch(text, /[^\r]\n/);
  }
  assert.ok(existsSync(kit + ".zip"));
  assert.match(pack(page, books, out).stderr, /already there/);

  const elsewhere = join(scratch, "elsewhere");
  mkdirSync(elsewhere);
  writeFileSync(join(page, "trial.xml"), manifest("https://example.org/trial.html"));
  assert.match(pack(page, books, elsewhere).stderr, /another site/);
  assert.deepEqual(readdirSync(elsewhere), []);
});

test("to remove, the script needs no manifest and looks into every store", () => {
  const install = source("install-windows.ps1");
  const ids = /^\$ids = (.*)$/m.exec(install)[1];
  assert.deepEqual([...ids.matchAll(/'([^']*)'/g)].map((match) => match[1]), MANIFESTS.map(({ id }) => id));
  const removal = install.slice(install.indexOf("if ($Remove) {\n    $failed"), install.indexOf("# --- Rules of the computer"));
  assert.doesNotMatch(removal.replaceAll("if ($failed) { Stop-SheetSlim", ""), /Stop-SheetSlim|return \$|\bthrow\b/, "nothing stops it half-way");
  assert.match(install, /if \(\$Remove\) \{ Write-Warning \$said \} else \{ Stop-SheetSlim \$said \}/);
  assert.match(removal, /\$stores = @\('Root', 'My', 'CA'\)/);
  assert.match(removal, /Get-ChildItem -Path 'Cert:\\CurrentUser' \|/);
});

test("a manifest is taken only when it is ours and every address in it is", () => {
  const install = source("install-windows.ps1");
  assert.ok(install.indexOf("$known -notcontains $one.Id") < install.indexOf("if ($Remove) {\n    $failed"), "asked before anything is removed");
  assert.match(install, /foreach \(\$id in \$known\)/);
  assert.match(install, /^\} elseif \(\$Remove\) \{\n {4}\$files = @\(\)\n/m, "the manifest beside is not asked for an id");
  // The pattern of the script over what the parser of Windows would give: attributes but xmlns, and texts.
  const pattern = new RegExp(/^\$ownAddress = '(.*)'$/m.exec(install)[1].replace("\\A", "^").replace("\\z", "$"), "i");
  const foreign = (text) => [...text.matchAll(/\s(?!xmlns)[\w:]+="([^"]*)"|>([^<]+)</g)].map(([, value, words]) => value ?? words)
    .filter((value) => value.includes("//") && !pattern.test(value));
  const text = readFileSync(join(tools, "../manifest.dev.xml"), "utf8");
  assert.deepEqual(foreign(text), []);
  for (const address of ["https://example.org/index.html", "//example.org/", "https://localhost.example.org/", "https://localhost:3000@example.org/", "https://localhost:3000/ https://example.org/", "https://github.com/qhv7jb7n7v-design/sheetslim.example.org"]) {
    assert.deepEqual(foreign(text.replace(/(Page" DefaultValue=")[^"]*/, `$1${address}`)), [address]);
  }
});

test("the kit for Windows: its files, its line ends, the same archive every time", () => {
  const out = mkdtempSync(join(scratch, "kit "));
  const folder = mkdtempSync(join(scratch, "panel "));
  mkdirSync(join(folder, "1.5.0"));
  writeFileSync(join(folder, "index.html"), "page\n");
  writeFileSync(join(folder, "1.5.0/xlcore.wasm"), "module");
  const put = (which) => writeFileSync(join(folder, "manifest.xml"), render(readFileSync(join(tools, "../manifest.template.xml"), "utf8"), MANIFESTS[which]));
  const make = () => spawnSync("node", [join(tools, "kit-windows.mjs"), "--out", out, "--panel", folder], { encoding: "utf8" });
  put(0);
  assert.match(make().stderr, /not built for/);
  assert.deepEqual(readdirSync(out), []);
  put(1);
  const made = make();
  assert.equal(made.status, 0, made.stderr);
  const kit = join(out, "SheetSlim-Windows");
  const files = ["LICENSE", "NOTICE", "README.txt", "install-windows.ps1", "page/1.5.0/xlcore.wasm", "page/index.html", "page/manifest.xml", "serve-windows.ps1", "windows-common.ps1"];
  const listed = execFileSync("unzip", ["-Z1", kit + ".zip"], { encoding: "utf8" }).trimEnd().split("\n");
  assert.deepEqual(listed, files.map((name) => `SheetSlim-Windows/${name}`));
  for (const name of [...scripts, "LICENSE", "NOTICE", "README.txt"]) {
    const text = readFileSync(join(kit, name), "utf8");
    assert.match(text, /^\ufeff[^\ufeff]/);
    assert.doesNotMatch(text, /[^\r]\n/);
    if (scripts.includes(name)) assert.equal(text.replaceAll("\r\n", "\n"), source(name));
  }
  assert.equal(readFileSync(join(kit, "page/index.html"), "utf8"), "page\n", "the page goes as it was built");
  assert.match(make().stderr, /already there/);

  assertKit(kit);
  assert.doesNotMatch(readFileSync(join(kit, "README.txt"), "utf8"), /bypass|Set-ExecutionPolicy|Unblock-File/i, "no way round a ban");

  // What the text tells to type and to click is there.
  const text = readFileSync(join(kit, "README.txt"), "utf8");
  for (const [, name] of text.matchAll(/\.\\([\w-]+\.ps1)/g)) assert.ok(existsSync(join(kit, name)), name);
  assert.ok(text.includes(`«${MANIFESTS[1].name}»`) && text.includes("sheetslim-localhost.cer"));
  for (const word of ["ПОСТАВИТЬ", "ОБНОВИТЬ", "УБРАТЬ", "-Remove"]) assert.ok(text.includes(word), word);

  const first = readFileSync(kit + ".zip");
  rmSync(out, { recursive: true });
  mkdirSync(out);
  assert.equal(make().status, 0);
  assert.ok(first.equals(readFileSync(kit + ".zip")));
});
