// What the tests ask of both kits: the licenses, the text about them, nothing of this computer.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { homedir, userInfo } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const plain = (text) => text.replace(/^\ufeff/, "").replaceAll("\r\n", "\n");

export function assertKit(kit) {
  const read = (name) => plain(readFileSync(join(kit, name), "utf8"));
  assert.equal(read("LICENSE"), readFileSync(join(root, "LICENSE"), "utf8"));
  const notice = read("NOTICE");
  assert.ok(notice.startsWith(readFileSync(join(root, "NOTICE"), "utf8").trimEnd()));
  for (const words of [
    "Copyright 2016 Eric Biggers", "Copyright (C) The Libxml2 Contributors", "Gary Pennington and Daniel Veillard", "Copyright (C) 2003-2012 Daniel Veillard",
    "Mark Adler", "BoringSSL", "fiat-crypto", "The SwiftCrypto Project", "Runtime Library Exception to the Apache 2.0 License", "Brian Gladman",
    "LLVM Exceptions to the Apache 2.0 License", "musl as a whole is licensed", "Copyright (c) 2015-2017 Nuxi",
  ]) assert.ok(notice.includes(words), words);

  // Both languages say first what this is, and what to do so that nothing is lost.
  const [russian, english] = read("README.txt").split(/^={20,}$/m);
  assert.match(russian.split("\n")[0], /ПРОБНАЯ, УСТАНОВКА ВРУЧНУЮ/);
  assert.match(english.trimStart().split("\n")[0], /A TRIAL, INSTALLED BY HAND/);
  for (const words of ["МЕНЯЕТ ОТКРЫТУЮ КНИГУ", "Пробуйте на копиях", "30 дней", "никому не передавайте", "УБРАТЬ", "SheetSlim-Panel-<версия>-"]) assert.ok(russian.includes(words), words);
  for (const words of ["CHANGES THE OPEN WORKBOOK", "Try it on copies", "30 days", "to anyone", "REMOVE", "SheetSlim-Panel-<version>-"]) assert.ok(english.includes(words), words);

  const names = execFileSync("unzip", ["-Z1", kit + ".zip"], { encoding: "utf8" }).trimEnd().split("\n");
  for (const name of names) assert.doesNotMatch(name, /(^|\/)\.|\.(pem|key|cer|crt|csr|der|p12|pfx)$|__MACOSX/i);
  const inside = execFileSync("unzip", ["-p", kit + ".zip"], { maxBuffer: 2 ** 28 }).toString("latin1");
  assert.doesNotMatch(inside, /-----BEGIN [A-Z ]*(PRIVATE KEY|CERTIFICATE)-----\s+[A-Za-z0-9+/=]{16}/);
  for (const path of [homedir(), root]) assert.ok(!inside.includes(Buffer.from(path).toString("latin1")), path);
  assert.doesNotMatch(inside, /\/Users\/\w|\/private\/(tmp|var\/folders)\//);
  if (userInfo().username.length > 5) assert.ok(!inside.includes(userInfo().username));
}
