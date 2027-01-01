#!/usr/bin/env python3
"""Runs `xlopt analyze` over the fixtures and compares the reports with the goldens. macOS, Linux and Windows.

    python3 -I Tools/compare-goldens.py <xlopt> [--reports <new folder>]

--reports also keeps the reports, as they come, of the fixtures and of the public books of Tests/Corpus: JSON with a key
that is always the same, Markdown in both languages, and SHA256SUMS over them. Two systems agree if the folders do.
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
ACCEPTED = {"supported", "analysisOnly", "packageOnly"}
BOOKS = {".xlsx", ".xlsm", ".xlsb", ".xltx", ".xltm", ".xlam", ".xls"}


def run(xlopt, book, *options):
    return subprocess.run([xlopt, "analyze", str(book), *options], capture_output=True, timeout=300)


def normalized(node):
    """The CLI hashes addresses with a new random key on each run (ADR-0007): their values are not compared."""
    if isinstance(node, dict):
        if node.get("sensitivity") == "address":
            return {**node, "value": "<hashed>"}
        return {key: normalized(value) for key, value in node.items() if key != "xloptVersion"}
    if isinstance(node, list):
        return [normalized(item) for item in node]
    return node


def without_topics(report):
    """The goldens hold the report without the topic of a finding, which only the CLI and the app add."""
    findings = report["findings"] + [one for module in report["modules"] for one in module.get("findings", [])]
    topics = [(finding["severity"], finding.pop("topic", None)) for finding in findings]
    return all(topic for severity, topic in topics if severity != "info")


def difference(found, expected, path=""):
    """The first place where two reports differ."""
    if type(found) is not type(expected):
        return f"{path}: {found!r:.80} instead of {expected!r:.80}"
    if isinstance(found, dict):
        for key in sorted(found.keys() | expected.keys()):
            if key not in found or key not in expected:
                return f"{path}/{key}: only in the {'golden' if key in expected else 'report'}"
            if inner := difference(found[key], expected[key], f"{path}/{key}"):
                return inner
        return None
    if isinstance(found, list):
        if len(found) != len(expected):
            return f"{path}: {len(found)} items instead of {len(expected)}"
        for index, pair in enumerate(zip(found, expected)):
            if inner := difference(*pair, f"{path}[{index}]"):
                return inner
        return None
    return None if found == expected else f"{path}: {found!r:.80} instead of {expected!r:.80}"


def check(xlopt, golden):
    fixture = ROOT / "Tests/Fixtures" / golden.parent.name / golden.name.removesuffix(".json")
    name = f"{fixture.parent.name}/{fixture.name}"
    done = run(xlopt, fixture, "--format", "json")
    try:
        report = json.loads(done.stdout)
    except ValueError:
        return [f"{name}: exit {done.returncode}, no JSON, {done.stderr[:200]!r}"]
    failed = []
    expected_exit = 0 if report["summary"]["verdict"] in ACCEPTED else 2
    if done.returncode != expected_exit:
        failed.append(f"{name}: exit {done.returncode}, expected {expected_exit}")
    if not without_topics(report):
        failed.append(f"{name}: a problem without a topic")
    expected = json.loads(golden.read_text(encoding="utf-8"))
    if found := difference(normalized(report), normalized(expected)):
        failed.append(f"{name}: {found}")
    for language in ("ru", "en"):
        text = run(xlopt, fixture, "--lang", language)
        if text.returncode != done.returncode or not text.stdout.strip():
            failed.append(f"{name}: Markdown {language}, exit {text.returncode}")
    return failed


def keep(xlopt, book, base, folder, key):
    """The three reports of one book and the exit codes, as `<name>.<kind>`."""
    name = book.relative_to(base).as_posix().replace("/", "__")
    options = {"json": ("--format", "json", "--corpus", "--key-file", str(key)), "ru.md": ("--lang", "ru"), "en.md": ("--lang", "en")}
    lines = []
    for kind, arguments in options.items():
        done = run(xlopt, book, *arguments)
        # a report that was not made would be the same everywhere
        if done.returncode not in (0, 2) or not done.stdout.strip():
            raise SystemExit(f"{name}.{kind}: exit {done.returncode}, {len(done.stdout)} bytes, {done.stderr[:200]!r}")
        (folder / f"{name}.{kind}").write_bytes(done.stdout)
        lines.append(f"{hashlib.sha256(done.stdout).hexdigest()}  {done.returncode}  {name}.{kind}")
    return lines


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("xlopt", type=pathlib.Path)
    parser.add_argument("--reports", type=pathlib.Path)
    arguments = parser.parse_args()
    xlopt = str(arguments.xlopt.resolve())
    sys.stdout.reconfigure(encoding="utf-8")

    goldens = sorted((ROOT / "Tests/Fixtures/Report/full").glob("*/*.json"))
    with concurrent.futures.ThreadPoolExecutor(min(4, os.cpu_count() or 1)) as pool:
        failed = [line for lines in pool.map(lambda golden: check(xlopt, golden), goldens) for line in lines]
        print(f"checked {len(goldens)} fixtures, {len(failed)} failed")
        print("\n".join(failed))
        if arguments.reports:
            arguments.reports.mkdir(parents=True)
            bases = [ROOT / "Tests/Fixtures", ROOT / "Tests/Corpus/public"]
            books = [(book, base) for base in bases for book in sorted(base.rglob("*"))
                     if book.suffix.lower() in BOOKS and book.is_file()]
            with tempfile.TemporaryDirectory() as temporary:
                key = pathlib.Path(temporary) / "key"
                key.touch(mode=0o600)
                key.write_bytes(bytes(range(32)))
                kept = pool.map(lambda one: keep(xlopt, *one, arguments.reports, key), books)
                lines = sorted(line for lines in kept for line in lines)
            (arguments.reports / "SHA256SUMS").write_bytes(("\n".join(lines) + "\n").encode())
            print(f"kept the reports of {len(books)} books")
    sys.exit(1 if failed or len(goldens) < 100 else 0)


if __name__ == "__main__":
    main()
