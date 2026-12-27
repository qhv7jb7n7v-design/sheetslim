/// The numbers a chart keeps of its cells (ECMA-376 Part 1, 21.2.2; MS-ODRAWXML 2.24.3): they may be others only
/// because the cells are.
struct HealChartChange {
    let formula: String
    /// The points that are others, by their number; empty with `count` nil: levels, nobody knows which cell each is.
    let points: [Int]
    let count: Int?
}

enum HealCharts {
    static let namespaces: Set<String> = [
        "http://schemas.openxmlformats.org/drawingml/2006/chart", "http://purl.oclc.org/ooxml/drawingml/chart",
        "http://schemas.microsoft.com/office/drawing/2014/chartex",
    ]
    private static let caches: Set<String> = ["numCache", "strCache", "multiLvlStrCache", "lvl"]

    /// A chart without them.
    static var canonical: HealCanonical {
        HealCanonical(skipsElement: { uri, local in namespaces.contains(uri) && caches.contains(local) })
    }

    private struct Cache {
        let formula: String?
        /// All of it but the points.
        var shell: [UInt8] = []
        /// By level and number.
        var points: [[Int]: [UInt8]] = [:]
        var levels = 0
        var count: Int?
    }

    /// Of two charts that are the same without their caches; nil: another difference than another value.
    static func changes(_ old: ElementTree, _ new: ElementTree) -> [HealChartChange]? {
        guard let before = caches(old), let after = caches(new), before.count == after.count else { return nil }
        var changes: [HealChartChange] = []
        for (old, new) in zip(before, after) where old.shell != new.shell || old.points != new.points {
            // a point that is gone is gone, whatever the cells say
            guard let formula = old.formula, old.shell == new.shell,
                old.points.keys.allSatisfy({ new.points[$0] != nil })
            else { return nil }
            let others = new.points.filter { old.points[$0.key] != $0.value }.keys
            let isLine = old.levels == 1 && old.count != nil
            changes.append(
                HealChartChange(
                    formula: formula, points: isLine ? others.compactMap(\.last).sorted() : [],
                    count: isLine ? old.count : nil))
        }
        return changes
    }

    /// One for every element that has a cache; nil: something is not understood.
    private static func caches(_ tree: ElementTree) -> [Cache]? {
        let canonical = HealCanonical(skipsElement: { uri, local in namespaces.contains(uri) && local == "pt" })
        var found: [Cache] = []
        for node in tree.nodes.indices {
            func isOurs(_ child: Int, _ names: Set<String>) -> Bool {
                names.contains(tree.local(child)) && namespaces.contains(tree.uri(child) ?? "")
            }
            // the levels of a cache go with it
            if isOurs(node, caches) { continue }
            let children = tree.children(node)
            let own = children.filter { isOurs($0, caches) }
            guard !own.isEmpty else { continue }
            let formulas = children.filter { isOurs($0, ["f"]) }
            var cache = Cache(formula: formulas.count == 1 ? tree.text(formulas[0]) : nil)
            for list in own {
                guard let shell = canonical.bytes(of: list, in: tree) else { return nil }
                cache.shell += shell
                let inner = tree.children(list).filter { isOurs($0, ["lvl"]) }
                for level in inner.isEmpty ? [list] : inner {
                    let said = tree.children(level).first { isOurs($0, ["ptCount"]) }
                    cache.count = (tree.attribute(level, "ptCount") ?? said.flatMap { tree.attribute($0, "val") })
                        .flatMap { Int($0) }
                    for point in tree.children(level) where isOurs(point, ["pt"]) {
                        guard let index = tree.attribute(point, "idx").flatMap({ Int($0) }),
                            let bytes = HealCanonical().bytes(of: point, in: tree),
                            cache.points.updateValue(bytes, forKey: [cache.levels, index]) == nil
                        else { return nil }
                    }
                    cache.levels += 1
                }
            }
            found.append(cache)
        }
        return found
    }
}
