import Foundation
import Testing

@testable import XLCore
@testable import XLModules

/// Judges a list by the copy that the same plan has written: `zipfile` and `ElementTree` say what the copy has no
/// longer, and none of the program's code is asked.
enum HealOracle {
    struct Job: Encodable {
        let source: String
        let copy: String
        let tasks: HealTasks
        let leftOut: HealLeftOut
    }

    struct Answer: Decodable {
        /// Empty: the list and what it leaves out are exactly what the copy has lost.
        let problems: [String]
        /// Listed rows under conditional formatting or data validation.
        let ruled: Int
    }

    static let isAvailable = (try? run(["-c", "import zipfile"], input: Data())) != nil

    static func answers(_ jobs: [Job]) throws -> [Answer] {
        let data = try run(["-c", script], input: try JSONEncoder().encode(jobs))
        return try JSONDecoder().decode([Answer].self, from: data)
    }

    private struct Failed: Error {}

    private static func run(_ arguments: [String], input: Data) throws -> Data {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["python3", "-I", "-B"] + arguments
        let (source, output) = (Pipe(), Pipe())
        process.standardInput = source
        process.standardOutput = output
        try process.run()
        try source.fileHandleForWriting.write(contentsOf: input)
        try source.fileHandleForWriting.close()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failed() }
        return data
    }

    private static let script = #"""
        import json, posixpath, re, sys, zipfile
        import xml.etree.ElementTree as T
        from collections import Counter

        local = lambda tag: tag.rsplit("}", 1)[-1] if isinstance(tag, str) else ""
        on = lambda value: value not in (None, "0", "false")

        def shown(text):
            units = re.sub(r"_x([0-9A-Fa-f]{4})_", lambda m: chr(int(m[1], 16)), text)
            return units.encode("utf-16-le", "surrogatepass").decode("utf-16-le", "replace")

        class Book:
            def __init__(self, path):
                self.zip = zipfile.ZipFile(path)
                self.parts = {n.lower().lstrip("/"): n for n in self.zip.namelist()}
                root = self.related("")
                self.main = next(t for k, t in root.values() if k == "officeDocument")
                self.rels = self.related(self.main)
                tree = self.xml(self.main)
                self.names, self.sheets = [], []
                self.locked = any(local(n.tag) == "workbookProtection" and on(n.get("lockStructure")) for n in tree.iter())
                for node in tree.iter():
                    if local(node.tag) == "definedName":
                        self.names.append((node.get("name"), node.get("localSheetId"), on(node.get("hidden"))))
                    if local(node.tag) == "sheet":
                        rid = next((v for k, v in node.attrib.items() if local(k) == "id"), None)
                        self.sheets.append((node.get("name"), self.rels.get(rid, ("", ""))))
                self.styles, self.used = [], set()
                part = next((t for k, t in self.rels.values() if k == "styles"), None)
                if part and part.lower() in self.parts:
                    for group in self.xml(part):
                        if local(group.tag) == "cellStyles":
                            self.styles = [(n.get("name"), int(n.get("xfId", 0)), n.get("builtinId")) for n in group]
                        if local(group.tag) == "cellXfs":
                            self.used = {int(n.get("xfId", 0)) for n in group}

            def open(self, part): return self.zip.open(self.parts[part.lower()])
            def xml(self, part): return T.parse(self.open(part)).getroot()

            def shut(self, part):
                if part.lower() not in self.parts or not part.lower().endswith(".xml"): return False
                found = re.search(rb"<(?:\w+:)?sheetProtection\b[^>]*", self.open(part).read())
                return bool(found and re.search(rb"\ssheet=[\"'](1|true)", found[0]))

            def related(self, part):
                folder, name = posixpath.split(part)
                rels = posixpath.join(folder, "_rels", name + ".rels")
                if rels.lower() not in self.parts: return {}
                found = {}
                for node in self.xml(rels):
                    target = node.get("Target", "")
                    target = target[1:] if target.startswith("/") else posixpath.normpath(posixpath.join(folder, target))
                    found[node.get("Id")] = (node.get("Type", "").rsplit("/", 1)[-1], target)
                return found

            def rows(self, part):
                """Row: (cells, has a look of its own); the last row with data; areas; the columns have a look."""
                rows, last, areas, ruled, column = {}, 0, [], [], False
                data, stack, holder = 0, [], None
                for event, node in T.iterparse(self.open(part), events=("start", "end")):
                    tag = local(node.tag)
                    if event == "start":
                        stack.append(tag)
                        if tag == "sheetData": holder = node
                        continue
                    stack.pop()
                    if tag == "col" and on(node.get("style")): column = True
                    if tag in ("mergeCell", "hyperlink") and node.get("ref"): areas.append(node.get("ref"))
                    if tag in ("conditionalFormatting", "dataValidation"): ruled += node.get("sqref", "").split()
                    if tag == "row" and stack[-1:] == ["sheetData"]:
                        data = int(node.get("r", data + 1))
                        cells = [c for c in node if local(c.tag) == "c"]
                        rows[data] = (len(cells), on(node.get("s")) or on(node.get("customFormat")))
                        if any(local(v.tag) in ("v", "f", "is") for c in cells for v in c): last = data
                        node.clear()
                        if data % 1000 == 0 and holder is not None: holder.clear()
                return rows, last, [span(a) for a in areas], [span(a) for a in ruled], column

        def span(ref):
            numbers = [int(n) for n in re.findall(r"\d+", ref)]
            return (min(numbers), max(numbers)) if numbers else (1, 1048576)

        def covered(spans, numbers):
            spans, numbers, end, at, found = sorted(spans), sorted(numbers), 0, 0, 0
            for n in numbers:
                while at < len(spans) and spans[at][0] <= n: at, end = at + 1, max(end, spans[at][1])
                found += n <= end
            return found

        def gone(before, after):
            """What went from an ordered list, as positions."""
            left, found = iter(after), []
            wanted = next(left, None)
            for position, item in enumerate(before):
                if wanted is not None and item == wanted: wanted = next(left, None)
                else: found.append(position)
            return found if wanted is None else None

        def judge(job):
            old, new = Book(job["source"]), Book(job["copy"])
            tasks, rest, problems, ruled = job["tasks"], job["leftOut"], [], 0
            def expect(condition, text):
                if not condition: problems.append(text)

            # names
            titles = [shown(name) for name, _ in old.sheets]
            lost = gone(old.names, new.names)
            expect(lost is not None, "names were changed")
            seen = [(shown(n), None if s is None else titles[int(s)], h) for n, s, h in
                    (old.names[i] for i in lost or []) if s is None or int(s) < len(titles)]
            seen = Counter(seen)
            alone = Counter((shown(n).lower(), None if s is None else titles[int(s)]) for n, s, _ in old.names
                            if s is None or int(s) < len(titles))
            for task in tasks["names"]:
                key = (task["name"], task.get("sheet"), task["isHidden"])
                expect(seen[key] == 1, "a name that stays or is there twice")
                expect(alone[key[0].lower(), key[1]] == 1, "a name that is not alone")
            expect(len(tasks["names"]) + rest["names"] == len(lost or []), "the number of names")

            # styles
            bare = lambda styles: [s[0] for s in styles]
            lost = gone(bare(old.styles), bare(new.styles))
            expect(lost is not None, "styles were changed")
            places, went = {}, set(lost or [])
            for i, s in enumerate(old.styles): places.setdefault(shown(s[0]).lower(), []).append(i)
            for name in tasks["styles"]:
                same = places.get(name.lower(), [])
                expect(len(same) == 1 and same[0] in went, "a style that stays or is not alone")
                for i in same:
                    expect(old.styles[i][1] not in old.used and old.styles[i][2] is None, "a style in use")
            expect(len(tasks["styles"]) + rest["styles"] == len(lost or []), "the number of styles")

            # rows
            listed, count, total = {}, 0, 0
            for task in tasks["rows"]:
                expect(0 < task["first"] <= task["last"] <= 1048576, "a range")
                own = listed.setdefault(task["sheet"], set())
                numbers = set(range(task["first"], task["last"] + 1))
                expect(not own & numbers, "a row twice")
                own |= numbers
                count += len(numbers)
            if old.locked: expect(not (tasks["names"] or tasks["styles"] or tasks["rows"]), "a locked structure")
            shut = {title for title, (_, (_, part)) in zip(titles, old.sheets) if old.shut(part)} \
                if listed or any(t.get("sheet") for t in tasks["names"]) else set()
            for title in [*listed, *(t.get("sheet") for t in tasks["names"])]:
                expect(title not in shut, "a protected sheet")
            for title in listed: expect(titles.count(title) == 1, "a sheet that is not alone")
            for (name, (kind, part)) in old.sheets:
                own = listed.pop(shown(name), set())
                if kind != "worksheet" or part.lower() not in old.parts:
                    expect(not own, "rows of no worksheet")
                    continue
                if old.open(part).read() == new.open(part).read():
                    expect(not own, "rows of a sheet that stays")
                    continue
                rows, last, areas, rules, column = old.rows(part)
                left = new.rows(part)[0]
                emptied = {n for n, (c, _) in rows.items() if c and n > last and left.get(n, (0,))[0] == 0}
                total += len(emptied)
                expect(own <= emptied, "a row that keeps a cell or has none")
                expect(not any(rows.get(n, (0, False))[1] for n in own), "a row with a look")
                expect(not own or not column, "columns with a look")
                expect(not covered(areas, own), "a merge or a link")
                ruled += covered(rules, own)
            expect(not listed, "rows of no sheet")
            expect(count + rest["rows"] == total, f"the number of rows: {count} + {rest['rows']} != {total}")
            return {"problems": problems, "ruled": ruled}

        json.dump([judge(job) for job in json.load(sys.stdin)], sys.stdout)
        """#
}

/// What the program offers for a book of the three operations the pane has, the whole selection at once.
struct HealPlanned {
    let source: RangeSource
    let selection: Set<OpportunityID>

    init(_ url: URL) async throws {
        source = try await RangeSource(url, optimizers: ModuleCatalog.optimizers05)
        selection = Set(
            source.opportunities.map(\.id).filter { id in
                id.rawValue == "STYLE-003" || id.rawValue == "RANGE-001" || id.rawValue.hasPrefix("NAME-001.")
            })
    }

    func list(_ selection: Set<OpportunityID>? = nil) async throws -> HealList {
        try await HealList.read(try source.plan(selection ?? self.selection), from: source.gate)
    }

    /// Writes the copy the plan stands for; nil: nothing is offered, or no copy may be written.
    func job(in folder: URL) async throws -> HealOracle.Job? {
        guard !selection.isEmpty else { return nil }
        let list = try await list()
        let target = folder.appending(path: UUID().uuidString + "." + source.url.pathExtension)
        do {
            _ = try await source.write(selection, to: target)
        } catch ExecutionError.blocked {
            return nil
        }
        return HealOracle.Job(
            source: source.url.path, copy: target.path, tasks: list.tasks, leftOut: list.leftOut)
    }
}
