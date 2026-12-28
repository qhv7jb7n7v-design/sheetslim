#!/usr/bin/env node
// HTTPS server for the panel of the add-in during development. Node only, no packages.
// Listens on 127.0.0.1 and gives out files of one folder: "page" beside this script, else Addin/dist. The
// certificate is created with openssl outside the repository; this script does NOT make
// the system trust it: that is a step for the owner (Addin/README.md).
import { execFileSync } from "node:child_process";
import { X509Certificate } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:https";
import { homedir } from "node:os";
import { dirname, extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

const ADDRESS = "127.0.0.1";
const DAYS = 30;
const here = dirname(fileURLToPath(import.meta.url));
const isKit = existsSync(join(here, "page")); // tools/kit-mac.mjs
const panel = isKit ? join(here, "page") : resolve(here, "../dist");
const repository = isKit ? here : resolve(here, "../..");
const settings = process.platform === "win32"
  ? process.env.LOCALAPPDATA ?? homedir()
  : join(homedir(), "Library", "Application Support");

const USAGE = `Usage: serve.mjs [--root DIR] [--port 3000] [--cert-dir DIR] [--openssl PATH] [--cert-only]`;

// Anything else is not given out, whatever lies in the folder.
const TYPES = new Map([
  [".html", "text/html; charset=utf-8"],
  [".js", "text/javascript; charset=utf-8"],
  [".mjs", "text/javascript; charset=utf-8"],
  [".css", "text/css; charset=utf-8"],
  [".json", "application/json; charset=utf-8"],
  [".txt", "text/plain; charset=utf-8"],
  [".png", "image/png"],
  [".svg", "image/svg+xml"],
  [".wasm", "application/wasm"],
  [".gz", "application/gzip"],
]);

function fail(message, code = 1) {
  console.error("serve.mjs: " + message);
  process.exit(code);
}

function options() {
  try {
    return parseArgs({
      options: {
        root: { type: "string", default: panel },
        "cert-dir": { type: "string", default: join(settings, "SheetSlim-addin-dev") },
        port: { type: "string", default: "3000" }, // 0: any free one
        openssl: { type: "string", default: "openssl" },
        "cert-only": { type: "boolean", default: false },
      },
    }).values;
  } catch (error) {
    return fail(`${error.message}\n${USAGE}`, 64);
  }
}

/** The file for a request target, or undefined. `root` must be a real path. */
function find(root, target) {
  let path;
  try {
    path = decodeURIComponent(target.split("?")[0]); // Office adds its own parameters
  } catch {
    return undefined;
  }
  if (!path.startsWith("/")) return undefined;
  if (path === "/") path = "/index.html";
  const names = path.slice(1).split("/");
  // Plain names only: no "..", no hidden files, no "\", ":" or "%" left after decoding.
  if (!names.every((name) => /^[A-Za-z0-9_-][A-Za-z0-9._-]*$/.test(name))) return undefined;
  const type = TYPES.get(extname(path));
  if (!type) return undefined;
  const file = join(root, ...names);
  try {
    // A link anywhere on the way, or a name in another letter case, gives another real path.
    if (realpathSync.native(file) !== file || !file.startsWith(root + sep)) return undefined;
    if (!statSync(file).isFile()) return undefined;
    return { type, body: readFileSync(file) };
  } catch {
    return undefined;
  }
}

function handler(root, hosts) {
  return (request, response) => {
    let status = 200;
    let found;
    // A page of another site cannot reach the server under a name of its own.
    if (!hosts.has(request.headers.host)) status = 421;
    else if (request.method !== "GET" && request.method !== "HEAD") status = 405;
    else if (!(found = find(root, request.url))) status = 404;

    console.log(`${status} ${request.method} ${JSON.stringify(request.url.split("?")[0])}`);
    if (!found) {
      response.writeHead(status, { "Content-Type": "text/plain; charset=utf-8" });
      response.end(String(status));
      return;
    }
    response.writeHead(200, {
      "Content-Type": found.type,
      "Content-Length": found.body.length,
      "X-Content-Type-Options": "nosniff",
      // Office may fail to show ribbon icons sent with no-store.
      "Cache-Control": found.type === "image/png" ? "max-age=600" : "no-store",
    });
    response.end(request.method === "HEAD" ? undefined : found.body);
  };
}

/** The real path of a folder that may not exist yet. */
function realPath(folder) {
  let existing = folder;
  while (!existsSync(existing)) existing = dirname(existing);
  return join(realpathSync.native(existing), relative(existing, folder));
}

function certificate(folder, openssl) {
  const inside = relative(realpathSync.native(repository), realPath(folder));
  if (!inside.startsWith("..") && !isAbsolute(inside)) fail("the certificate must not lie in the repository or in the kit");
  process.umask(0o077);
  mkdirSync(folder, { recursive: true, mode: 0o700 });

  const certPath = join(folder, "localhost-cert.pem");
  const keyPath = join(folder, "localhost-key.pem");
  if (existsSync(certPath) !== existsSync(keyPath)) fail(`only one of the two .pem files is in ${folder}: remove it`);
  if (existsSync(certPath)) {
    const current = new X509Certificate(readFileSync(certPath));
    if (current.ca || current.subjectAltName !== "DNS:localhost") {
      fail(`not our certificate in ${folder}: choose another folder with --cert-dir`);
    }
    if (new Date(current.validTo).getTime() - Date.now() > 24 * 3600 * 1000) {
      return { certPath, keyPath, validTo: current.validTo, created: false };
    }
    rmSync(certPath);
    rmSync(keyPath);
    console.log(`The certificate ran out. Delete the old one from the keychain: localhost, valid until ${current.validTo}`);
  }
  const configPath = join(folder, "openssl.cnf");
  writeFileSync(configPath, [
    "[req]", "distinguished_name = dn", "x509_extensions = ext", "prompt = no",
    "[dn]", "CN = localhost", "O = SheetSlim", // the name by which a person finds it among the others
    "[ext]",
    "basicConstraints = critical, CA:FALSE",
    "keyUsage = critical, digitalSignature, keyEncipherment",
    "extendedKeyUsage = serverAuth",
    "subjectAltName = DNS:localhost",
    "",
  ].join("\n"));
  try {
    execFileSync(openssl, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
      "-days", String(DAYS), "-config", configPath, "-keyout", keyPath, "-out", certPath], { stdio: "pipe" });
  } catch (error) {
    rmSync(certPath, { force: true });
    rmSync(keyPath, { force: true });
    fail(`openssl failed: ${error.stderr?.toString().trim() || error.message}`);
  }
  chmodSync(keyPath, 0o600);
  return { certPath, keyPath, validTo: new X509Certificate(readFileSync(certPath)).validTo, created: true };
}

const values = options();
const wanted = Number(values.port);
if (!/^[0-9]+$/.test(values.port) || wanted > 65535) fail("wrong port", 64);

const { certPath, keyPath, validTo, created } = certificate(resolve(values["cert-dir"]), values.openssl);
console.log(`${created ? "Created" : "Using"} the certificate ${certPath}, valid until ${validTo}`);
if (created) console.log("Excel opens the panel only after you make this certificate trusted by hand: see README.");
if (values["cert-only"]) process.exit(0);

const rootPath = resolve(values.root);
if (!existsSync(join(rootPath, "index.html"))) fail(`no index.html in ${rootPath}: build the panel (Addin/build.mjs) or give --root`);
const root = realpathSync.native(rootPath);

const hosts = new Set();
const server = createServer({ cert: readFileSync(certPath), key: readFileSync(keyPath) }, handler(root, hosts));
server.on("error", (error) => fail(`cannot listen on ${ADDRESS}:${wanted}: ${error.code}`));
server.listen(wanted, ADDRESS, () => {
  const { port } = server.address();
  hosts.add(`localhost:${port}`);
  if (port === 443) hosts.add("localhost");
  console.log(`Serving ${root}`);
  console.log(`https://localhost:${port}/index.html (${ADDRESS} only, Ctrl+C to stop)`);
});
