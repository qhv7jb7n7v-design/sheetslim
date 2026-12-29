// Tools/package-release.sh and the module of the panel: --release believes only the run of the CI. A repository, a GitHub
// and a compiler of its own, all made up; nothing is built or sent. Run: node --test Addin/tools/release.test.mjs
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const scratch = mkdtempSync(join(tmpdir(), "sheetslim-release-"));
after(() => rmSync(scratch, { recursive: true, force: true }));

const repo = join(scratch, "repo");
const bin = join(scratch, "bin");
const put = (path, text) => {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, text);
};
const git = (...args) => execFileSync("git", ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.org", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" });
const program = (name, text) => {
  put(join(bin, name), `#!/usr/bin/env bash\n${text}\n`);
  chmodSync(join(bin, name), 0o755);
};

mkdirSync(join(repo, "Tools"), { recursive: true });
copyFileSync(join(root, "Tools/package-release.sh"), join(repo, "Tools/package-release.sh"));
put(join(repo, "Sources/XLReport/Version.swift"), 'public let xloptVersion = "9.8.7"\n');
put(join(repo, "App/SheetSlim.xcodeproj/project.pbxproj"), "\t\tMARKETING_VERSION = 9.8.7;\n");
const setPanel = (version) => put(join(repo, "Addin/tools/make-manifests.mjs"), `export const VERSION = "${version}";\n`);
setPanel("9.8.7.0");
// What comes after the check of the module; it only says that it was reached.
put(join(repo, "Addin/build.mjs"), 'console.log("the panel is built");\nprocess.exit(3);\n');
execFileSync("git", ["init", "-q", "--bare", join(scratch, "origin.git")]);
execFileSync("git", ["init", "-q", "-b", "main", repo]);
git("remote", "add", "origin", join(scratch, "origin.git"));
git("add", "-A");
git("commit", "-q", "-m", "one");
git("push", "-q", "origin", "main");

program("swift", "echo swift was called; exit 3");
// The made-up GitHub writes down what it was asked and gives the artifact that lies in $ARTIFACT.
program("gh", `echo "$*" >>"$ASKED"
case "$1 $2" in
  api\\ *) printf 'completed\\t%s\\thttps://example.org/run\\t4711\\n' "$RESULT" ;;
  "run download") [[ -n "$ARTIFACT" ]] || { echo "no valid artifacts found" >&2; exit 1; }
    while [[ $# -gt 0 ]]; do [[ "$1" == --dir ]] && dir=$2; shift; done
    mkdir -p "$dir" && cp "$ARTIFACT" "$dir/xlcore.wasm" ;;
  *) exit 9 ;;
esac`);
const module = join(scratch, "xlcore.wasm");
const another = join(scratch, "another.wasm");
writeFileSync(module, "module");
writeFileSync(another, "modulE");

const asked = join(scratch, "asked");
function run(args, { artifact = module, result = "success" } = {}) {
  rmSync(asked, { force: true });
  const env = { ...process.env, PATH: `${bin}:${process.env.PATH}`, ASKED: asked, ARTIFACT: artifact, RESULT: result };
  const done = spawnSync("bash", [join(repo, "Tools/package-release.sh"), ...args], { encoding: "utf8", env });
  return { status: done.status, text: done.stdout + done.stderr, asked: existsSync(asked) ? readFileSync(asked, "utf8") : "" };
}

test("a release needs the module, before anything is asked or built", () => {
  const without = run(["--release"]);
  assert.equal(without.status, 64);
  assert.match(without.text, /--release needs --module/);
  assert.equal(without.asked, "");
  assert.match(run(["--release", "--module", join(scratch, "nowhere")]).text, /no such module/);
});

test("a release takes only the module which the run of this very commit has built", () => {
  const good = run(["--release", "--module", module]);
  assert.match(good.text, /the module is the one of that run[\s\S]*the panel is built/);
  assert.equal(good.status, 3);
  assert.ok(good.asked.includes(`head_sha=${git("rev-parse", "HEAD").trim()}&`), good.asked);
  assert.match(good.asked, /^run download 4711 --name xlcore-wasm /m);

  for (const [options, words] of [
    [{ artifact: another }, /is not the module that run has built/],
    [{ artifact: "" }, /cannot get xlcore-wasm of that run/],
    [{ result: "failure" }, /is not green/],
  ]) {
    const bad = run(["--release", "--module", module], options);
    assert.equal(bad.status, 1, bad.text);
    assert.match(bad.text, words);
    assert.doesNotMatch(bad.text, /panel is built|swift was called/);
  }
});

test("without --release there is no need for the panel or for GitHub", () => {
  const plain = run([]);
  assert.match(plain.text, /swift was called/);
  assert.doesNotMatch(plain.text, /panel/);
  assert.match(run(["--module", another]).text, /the panel is built/);
  assert.equal(plain.asked, "");
});

test("a release of a panel with another version than the app stops", () => {
  setPanel("9.9.0.0");
  git("commit", "-qam", "two");
  git("push", "-q", "origin", "main");
  assert.match(run(["--release", "--module", module]).text, /the panel is 9\.9\.0, the app 9\.8\.7/);
});
