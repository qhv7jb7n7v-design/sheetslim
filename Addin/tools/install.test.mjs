// Manifests, icons, the Mac installer and the local server, all on folders of their own:
// nothing is installed. Run: node --test Addin/tools/install.test.mjs (openssl and bash).
import assert from "node:assert/strict";
import { execFileSync, spawn, spawnSync } from "node:child_process";
import {
  existsSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync,
} from "node:fs";
import { X509Certificate } from "node:crypto";
import { request } from "node:https";
import { connect } from "node:net";
import { networkInterfaces, tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { assertKit } from "./kit-check.mjs";
import { ICON_SIZES, MANIFESTS, render } from "./make-manifests.mjs";

const tools = dirname(fileURLToPath(import.meta.url));
const addin = resolve(tools, "..");
const PROBE_IDS = [
  "2ea97eb3-8b57-4af5-90fd-ffc18c5c6a7c",
  "76963aa6-6bc0-4dde-b83d-49d6ff90d97d",
  "9a5b7c24-e2b4-48c1-86ff-d65e9b9cdbb0",
];
const scratch = mkdtempSync(join(tmpdir(), "sheetslim-addin-"));
after(() => rmSync(scratch, { recursive: true, force: true }));

const manifest = (name) => readFileSync(join(addin, name), "utf8");
const all = (text, pattern) => [...text.matchAll(pattern)].map((match) => match[1]);

test("manifests on disk are the generated ones", () => {
  execFileSync("node", [join(tools, "make-manifests.mjs"), "--check"]);
});

test("ids are different, valid and not those of the probe", () => {
  const ids = MANIFESTS.map(({ file }) => all(manifest(file), /<Id>([^<]*)<\/Id>/g)).flat();
  assert.equal(ids.length, 2);
  assert.equal(new Set([...ids, ...PROBE_IDS]).size, ids.length + PROBE_IDS.length);
  for (const id of ids) assert.match(id, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
});

for (const { file, site } of MANIFESTS) {
  test(`${file}: rights, addresses, references, lengths`, () => {
    const text = manifest(file);
    if (spawnSync("xmllint", ["--version"]).status === 0) execFileSync("xmllint", ["--noout", join(addin, file)]);
    assert.deepEqual(all(text, /<Permissions>([^<]*)</g), ["ReadWriteDocument"]);
    // Below this the panel cannot even go to a cell. Healing asks for 1.14 when it runs (design 9.1, section 7).
    assert.deepEqual(all(text, /<Sets DefaultMinVersion="([^"]*)">\s*<Set Name="ExcelApi"\/>\s*<\/Sets>/g), ["1.7"]);
    assert.ok(text.indexOf("</Hosts>") < text.indexOf("<Requirements>") && text.indexOf("</Requirements>") < text.indexOf("<DefaultSettings>"));
    assert.doesNotMatch(text, /@[A-Z]+@|Excel Optimizer|AutoShowTaskpaneWithDocument|(не меняет|does not change)/);

    const links = all(text, /"(https?:\/\/[^"]*)"/g).filter((link) => !link.startsWith("http://"));
    const own = links.filter((link) => link.startsWith(site + "/"));
    const others = links.filter((link) => !own.includes(link));
    assert.deepEqual(others, ["https://github.com/qhv7jb7n7v-design/sheetslim"]);
    for (const path of new Set(own.map((link) => link.slice(site.length + 1)))) {
      if (path === "index.html") continue; // written by the build of the panel
      const size = Number(/^icons\/icon-([0-9]+)\.png$/.exec(path)?.[1]);
      const png = readFileSync(join(addin, path));
      assert.equal(png.toString("latin1", 1, 4), "PNG");
      assert.deepEqual([png.readUInt32BE(16), png.readUInt32BE(20)], [size, size], path);
      assert.equal(png[25], 6, `${path}: RGBA`);
    }
    assert.match(text, /<IconUrl DefaultValue="[^"]*icon-32\.png"/);
    assert.match(text, /<HighResolutionIconUrl DefaultValue="[^"]*icon-64\.png"/);
    for (const size of ICON_SIZES) {
      assert.equal(all(text, new RegExp(`(<bt:Image size="${size}" resid="SheetSlim.Icon${size}"/>)`, "g")).length, 2);
    }

    const defined = all(text, /<bt:(?:Image|Url|String) id="([^"]*)"/g);
    assert.equal(new Set(defined).size, defined.length);
    assert.deepEqual(new Set(all(text, /resid="([^"]*)"/g)), new Set(defined));
    for (const id of defined) assert.ok(id.length <= 32, id);
    for (const words of all(text, /(?:DefaultValue|Value)="([^"]*)"/g)) assert.ok(words.length <= 250, words);
    for (const block of ["Description", "bt:LongStrings"]) {
      assert.match(text.split(`<${block}`)[1].split(`</${block}>`)[0], /Locale="ru-RU"/);
    }
  });
}

test("a wrong address is refused", () => {
  for (const site of ["http://a.b", "https://a.b/", "https://a.b/?x", 'https://a.b"', "https://a.b/x&y", "https://a.b\n"]) {
    assert.throws(() => render("@SITE@", { id: "", name: "", site }), site);
  }
  assert.equal(render("@SITE@", { id: "", name: "", site: "https://a.b/c-d" }), "https://a.b/c-d");
});

// The home folder is a made-up one too, so that a mistake here cannot reach Excel.
const install = (home, ...args) => {
  const { status, stdout, stderr } = spawnSync("bash", [join(tools, "install-mac.sh"), ...args], {
    encoding: "utf8", env: { ...process.env, HOME: home },
  });
  return { status, output: stdout + stderr };
};
/** What Addin/build.mjs leaves, without the pages. */
const panel = (which, site = MANIFESTS[which].site) => {
  const folder = mkdtempSync(join(scratch, "panel "));
  writeFileSync(join(folder, "index.html"), "page");
  writeFileSync(join(folder, "manifest.xml"), render(manifest("manifest.template.xml"), { ...MANIFESTS[which], site }));
  return folder;
};
const newHome = () => {
  const home = mkdtempSync(join(scratch, "home "));
  const documents = join(home, "Library/Containers/com.microsoft.Excel/Data/Documents");
  return { home, documents, wef: join(documents, "wef") };
};

test("install, install again, another address, remove", () => {
  const { home, documents, wef } = newHome();
  const local = "https://localhost:3000";
  const [working, trial] = [panel(0, local), panel(1)];
  assert.equal(install(home, "--panel", working).status, 1, "no Excel yet");
  mkdirSync(documents, { recursive: true });

  assert.equal(install(home, "--panel", working, "--dry-run").status, 0);
  assert.equal(existsSync(wef), false);

  const target = join(wef, "sheetslim-manifest.xml");
  const first = install(home, "--panel", working);
  assert.equal(first.status, 0, first.output);
  for (const part of [target, MANIFESTS[0].id, "ReadWriteDocument", `${local}/index.html`]) {
    assert.ok(first.output.includes(part), part);
  }
  assert.equal(readFileSync(target, "utf8"), render(manifest("manifest.template.xml"), { ...MANIFESTS[0], site: local }));

  assert.equal(install(home, "--panel", panel(0, "https://localhost:3001/panel")).status, 0);
  const changed = readFileSync(target, "utf8");
  assert.equal(changed, render(manifest("manifest.template.xml"), { ...MANIFESTS[0], site: "https://localhost:3001/panel" }));

  assert.equal(install(home, "--panel", trial).status, 0);
  writeFileSync(join(wef, "other.xml"), "other");
  assert.deepEqual(readdirSync(wef).sort(), ["other.xml", "sheetslim-manifest.dev.xml", "sheetslim-manifest.xml"]);

  assert.equal(install(home, "--remove", "--dry-run").status, 0);
  assert.equal(readdirSync(wef).length, 3);
  assert.equal(install(home, "--remove").status, 0);
  assert.deepEqual(readdirSync(wef), ["other.xml"]);
  assert.equal(install(home, "--remove").status, 0, "nothing left to remove");
});

test("files that are not ours are left alone", () => {
  const { home, wef } = newHome();
  mkdirSync(wef, { recursive: true });
  const foreign = join(wef, "sheetslim-manifest.xml");
  const link = join(wef, "sheetslim-manifest.dev.xml");
  const behind = join(home, "behind.xml");
  writeFileSync(foreign, "<Id>someone else</Id>");
  writeFileSync(behind, manifest("manifest.dev.xml"));
  symlinkSync(behind, link);

  assert.equal(install(home, "--panel", panel(0, "https://localhost:3000")).status, 1);
  assert.equal(install(home, "--panel", panel(1)).status, 1);
  assert.equal(install(home, "--remove").status, 0);
  assert.equal(readFileSync(foreign, "utf8"), "<Id>someone else</Id>");
  assert.ok(lstatSync(link).isSymbolicLink());
  assert.equal(readFileSync(behind, "utf8"), manifest("manifest.dev.xml"));
});

test("our id with the pages of another site is not installed", () => {
  const { home, wef } = newHome();
  mkdirSync(wef, { recursive: true });
  for (const site of ["https://example.org/panel", "https://localhost:3000@example.org", "https://localhost.example.org", "https://localhost:3000.example.org", "https://localhost@example.org"]) {
    const folder = panel(1);
    writeFileSync(join(folder, "manifest.xml"), manifest("manifest.dev.xml").replaceAll("https://localhost:3000", site));
    const { status, output } = install(home, "--panel", folder);
    assert.equal(status, 1, site);
    assert.match(output, /another/, site);
  }
  // The page Excel loads is named in a second place, and another domain may be let in.
  for (const [from, to] of [['Page" DefaultValue="https://localhost:3000/', 'Page" DefaultValue="https://example.org/'],
    ["  <DefaultSettings>", "  <AppDomains><AppDomain>https://example.org</AppDomain></AppDomains>\n  <DefaultSettings>"]]) {
    const folder = panel(1);
    const text = manifest("manifest.dev.xml");
    assert.ok(text.includes(from), from);
    writeFileSync(join(folder, "manifest.xml"), text.replace(from, to));
    assert.match(install(home, "--panel", folder).output, /example\.org/);
  }
  for (const [from, to] of [['Page" DefaultValue="h', 'Page" DefaultValue="&#104;'], ["<OfficeApp ", '<!DOCTYPE OfficeApp [<!ENTITY a "h">]>\n<OfficeApp ']]) {
    const folder = panel(1);
    const text = manifest("manifest.dev.xml");
    assert.ok(text.includes(from), from);
    writeFileSync(join(folder, "manifest.xml"), text.replace(from, to));
    const { status, output } = install(home, "--panel", folder);
    assert.equal(status, 1, to);
    assert.match(output, /unusual writing/);
  }
  assert.deepEqual(readdirSync(wef), []);
});

test("wrong arguments of the installer change nothing", () => {
  const { home, wef } = newHome();
  mkdirSync(wef, { recursive: true });
  const [good, foreign, empty] = [panel(1), panel(1), mkdtempSync(join(scratch, "empty "))];
  writeFileSync(join(foreign, "manifest.xml"), "  <Id>someone else</Id>");
  for (const folder of [foreign, empty, join(scratch, "missing")]) assert.equal(install(home, "--panel", folder).status, 1, folder);
  for (const args of [["--panel"], ["--panel", ""], ["--folder"], ["--what"], ["--remove", "--panel", good]]) {
    assert.equal(install(home, ...args).status, 64, args.join(" "));
  }
  assert.equal(install(home, "--panel", good, "--folder", join(home, "missing")).status, 1);
  assert.deepEqual(readdirSync(wef), []);
  assert.equal(install(home, "--panel", good, "--folder", wef).status, 0, "--folder works");
});

test("the server gives out its folder and nothing else", async (context) => {
  const root = join(scratch, "dist");
  const outside = join(scratch, "dist-secret");
  mkdirSync(join(root, "icons"), { recursive: true });
  mkdirSync(outside);
  writeFileSync(join(root, "index.html"), "page");
  writeFileSync(join(root, "icons/icon-16.png"), "icon");
  writeFileSync(join(root, "xlcore.wasm.gz"), "module");
  writeFileSync(join(root, ".hidden.txt"), "SECRET");
  writeFileSync(join(root, "key.pem"), "SECRET");
  writeFileSync(join(outside, "secret.txt"), "SECRET");
  writeFileSync(join(scratch, "secret.txt"), "SECRET");
  symlinkSync(join(scratch, "secret.txt"), join(root, "link.txt"));
  symlinkSync(outside, join(root, "folder"));

  const certificates = join(scratch, "certificates");
  const child = spawn("node", [join(tools, "serve.mjs"), "--port", "0", "--root", root, "--cert-dir", certificates]);
  context.after(() => child.kill());
  let output = "";
  const port = await new Promise((done, failed) => {
    child.stdout.on("data", (data) => {
      output += data;
      const match = /https:\/\/localhost:([0-9]+)\//.exec(output);
      if (match) done(Number(match[1]));
    });
    child.stderr.on("data", (data) => { output += data; });
    child.on("exit", () => failed(new Error(output)));
  });
  const ca = readFileSync(join(certificates, "localhost-cert.pem"));
  assert.match(new X509Certificate(ca).subject, /^O=SheetSlim$/m, "a person finds it in the keychain");
  assert.equal(statSync(join(certificates, "localhost-key.pem")).mode & 0o777, 0o600);

  // `path` goes out as it is: node:https does not tidy it up. The certificate is checked.
  const ask = (path, { method = "GET", host = `localhost:${port}` } = {}) => new Promise((done, failed) => {
    request({ host: "127.0.0.1", servername: "localhost", port, path, method, ca, headers: { Host: host } }, (response) => {
      let body = "";
      response.on("data", (data) => { body += data; });
      response.on("end", () => done({ status: response.statusCode, headers: response.headers, body }));
    }).on("error", failed).end();
  });

  for (const [path, body] of [["/", "page"], ["/index.html?_host_Info=Excel$Mac", "page"], ["/icons/icon-16.png", "icon"], ["/xlcore.wasm.gz", "module"]]) {
    const answer = await ask(path);
    assert.deepEqual([answer.status, answer.body], [200, body], path);
  }
  assert.equal((await ask("/xlcore.wasm.gz")).headers["content-encoding"], undefined);
  assert.equal((await ask("/index.html", { method: "HEAD" })).body, "");
  assert.equal((await ask("/index.html", { method: "POST" })).status, 405);
  for (const host of [`evil.example:${port}`, `127.0.0.1:${port}`, "localhost"]) {
    assert.equal((await ask("/index.html", { host })).status, 421, host);
  }

  for (const path of [
    "/../secret.txt", "/%2e%2e/secret.txt", "/%2E%2E%2Fsecret.txt", "/..%2fsecret.txt", "/%252e%252e/secret.txt",
    "/icons/../../secret.txt", "/icons/%2e%2e/%2e%2e/secret.txt", "/..%5csecret.txt", "/..\\secret.txt",
    "/../dist-secret/secret.txt", "//secret.txt", "/" + join(scratch, "secret.txt"), join(scratch, "secret.txt"),
    "/link.txt", "/folder/secret.txt", "/folder", "/icons", "/icons/", "/.hidden.txt", "/key.pem",
    "/INDEX.html", "/index.html/", "/index.html%00.png", "/%", "/%ff", "/missing.html", "https://x/index.html",
    "/./index.html", "/..;/secret.txt", "/secret.txt::$DATA",
  ]) {
    const answer = await ask(path);
    assert.deepEqual([answer.status, answer.body], [404, "404"], path);
  }

  const refused = (host) => new Promise((done) => {
    const socket = connect({ host, port }, () => { socket.destroy(); done(false); });
    socket.on("error", () => done(true));
  });
  const elsewhere = Object.values(networkInterfaces()).flat().filter((one) => !one.internal && one.family === "IPv4");
  for (const host of ["::1", ...elsewhere.map((one) => one.address)]) assert.ok(await refused(host), host);
});

test("the installer knows the ids", () => {
  const script = readFileSync(join(tools, "install-mac.sh"), "utf8");
  assert.deepEqual(all(script, /^(?:main|dev)_id="([^"]*)"$/gm), MANIFESTS.map(({ id }) => id));
});

test("the kit for a Mac installs and serves its own page", () => {
  const kits = mkdtempSync(join(scratch, "kits "));
  const pack = (...args) => spawnSync("node", [join(tools, "kit-mac.mjs"), "--out", kits, ...args], { encoding: "utf8" });
  assert.match(pack("--panel", panel(0, "https://example.org")).stderr, /not built for/);
  const made = pack("--panel", panel(1));
  assert.equal(made.status, 0, made.stderr);
  const kit = join(kits, "SheetSlim-Mac");
  assert.deepEqual(readdirSync(kit, { recursive: true }).sort(), ["LICENSE", "NOTICE", "README.txt", "install-mac.sh", "page", "page/index.html", "page/manifest.xml", "serve.mjs"]);
  assertKit(kit);
  // What must not go to others stops the kit, and nothing is left of it.
  const other = mkdtempSync(join(scratch, "bad kit "));
  for (const [name, text] of [
    ["localhost-key.pem", ""], [".DS_Store", ""], ["a.js", "// /Users/somebody/a.js"], ["b.js", `-----BEGIN PRIVATE KEY-----\n${"A".repeat(64)}\n`],
  ]) {
    const folder = panel(1);
    writeFileSync(join(folder, name), text);
    const bad = spawnSync("node", [join(tools, "kit-mac.mjs"), "--out", other, "--panel", folder], { encoding: "utf8" });
    rmSync(join(folder, name));
    assert.equal(bad.status, 1, name);
    assert.ok(bad.stderr.includes(name), bad.stderr);
    assert.deepEqual(readdirSync(other), []);
  }
  const archive = readFileSync(kit + ".zip");
  assert.match(pack("--panel", panel(1)).stderr, /already there/);
  rmSync(kits, { recursive: true });
  mkdirSync(kits);
  assert.equal(pack("--panel", panel(1)).status, 0);
  assert.ok(archive.equals(readFileSync(kit + ".zip")), "two kits are the same");

  const { home, documents, wef } = newHome();
  mkdirSync(documents, { recursive: true });
  const run = (...args) => spawnSync("bash", [join(kit, "install-mac.sh"), ...args], { encoding: "utf8", env: { ...process.env, HOME: home } });
  assert.equal(run().status, 0);
  assert.equal(readFileSync(join(wef, "sheetslim-manifest.dev.xml"), "utf8"), manifest("manifest.dev.xml"));
  assert.equal(run("--remove").status, 0);
  assert.deepEqual(readdirSync(wef), []);

  // The certificate may lie beside the kit, but not in it. The openssl of macOS is enough.
  const serve = (folder, ...args) => spawnSync("node", [join(kit, "serve.mjs"), "--cert-dir", folder, "--cert-only", ...args], { encoding: "utf8" });
  assert.equal(serve(join(kit, "certificates")).status, 1);
  assert.equal(serve(join(kits, "certificates"), ...(process.platform === "darwin" ? ["--openssl", "/usr/bin/openssl"] : [])).status, 0);
});

test("the server refuses a certificate folder in the repository and an empty root", () => {
  const serve = (...args) => spawnSync("node", [join(tools, "serve.mjs"), ...args], { encoding: "utf8", timeout: 20000 });
  const inside = join(addin, "certificates");
  assert.equal(serve("--cert-dir", inside, "--cert-only").status, 1);
  assert.equal(existsSync(inside), false);
  const other = join(scratch, "certificates-2");
  assert.match(serve("--cert-dir", other, "--root", scratch).stderr, /no index\.html/);
  const first = readFileSync(join(other, "localhost-cert.pem"), "utf8");
  assert.equal(serve("--cert-dir", other, "--cert-only", "--openssl", "/nowhere").status, 0, "used again");
  assert.equal(readFileSync(join(other, "localhost-cert.pem"), "utf8"), first);
  assert.equal(serve("--port", "x").status, 64);
  assert.equal(serve("--what").status, 64);
});
