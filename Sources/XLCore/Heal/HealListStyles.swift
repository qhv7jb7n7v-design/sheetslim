import XLPackage

/// The named styles of a plan as `styles.getItem` finds them.
enum HealListStyles {
    /// Excel deletes a style for good, so the plan is not taken at its word: the cut is applied in memory, and the check
    /// that a written copy has to pass (L2, design 5.2, 4.4) says whether anything in the workbook is on these styles or
    /// calls them. It reads both versions by code of its own and asks neither the module nor the plan.
    static func read(
        _ edit: StyleSheetEdit, _ outcome: StyleOutcome, in part: PartName, of package: ZipPackage,
        _ workbook: PartName, _ context: AnalysisContext
    ) async throws(HealListError) -> (names: [String], leftOut: Int) {
        let limits = context.limits
        guard let cut = edit.names, let own = try? L2Styles.part(graph: context.graph, mainPart: workbook),
            own.asciiLowercased == part.asciiLowercased
        else { throw .unreadable(part) }

        let sheet: L2StyleSheet
        let removal: L2StyleRemoval?
        do {
            let patches = try StyleSheetCutter.locate(edit, in: package.stream(part), limits: limits).patches
            sheet = try L2StyleSheet.read(package.stream(part), limits: limits)
            let edited = try L2StyleSheet.read(PatchedSource(package.stream(part), patches: patches), limits: limits)
            removal = sheet.removal(in: edited)
        } catch {
            throw Task.isCancelled ? .cancelled : .unreadable(part)
        }
        guard cut.total == sheet.names.count, cut.indices.allSatisfy({ $0 < sheet.names.count }) else {
            throw .countsDiffer(part)
        }
        guard let removal, removal.matches(outcome), removal.names == cut.indices.count, removal.moved == 0 else {
            throw .stylesInUse
        }
        // of two names alike the comparison may take one for the other: each is looked at by its number too
        let used = Set(sheet.formats)
        guard
            cut.indices.allSatisfy({ index in
                let name = sheet.names[Int(index)]
                return !name.isBuiltIn && name.sample != 0 && !used.contains(name.sample)
            })
        else { throw .stylesInUse }
        let mentions = L2StyleMentions(package, contentTypes: context.graph.contentTypes, limits: limits)
        let answer: L2StyleMentions.Answer
        do {
            answer = try await mentions.search(for: removal)
        } catch {
            throw .cancelled
        }
        guard !answer.isUsed, answer.unreadable.isEmpty else { throw .stylesInUse }

        var sole = SoleNames<Bool>()
        for name in sheet.names { for text in texts(of: name) { sole.add(text, in: true) } }
        var found: (names: [String], leftOut: Int) = ([], 0)
        for index in cut.indices {
            guard let written = sheet.names[Int(index)].text.spellings.first, let shown = ExcelText.shown(written),
                !shown.isEmpty, sole.isSole(shown, in: true)
            else {
                found.leftOut += 1
                continue
            }
            found.names.append(shown)
        }
        return found
    }

    /// As it is written and as Excel shows it, once each.
    private static func texts(of name: L2StyleSheet.Name) -> [String] {
        guard let written = name.text.spellings.first else { return [] }
        guard let shown = ExcelText.shown(written), shown != written else { return [written] }
        return [written, shown]
    }
}
