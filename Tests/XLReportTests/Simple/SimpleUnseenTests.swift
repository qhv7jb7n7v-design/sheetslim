import Testing
import XLCore
import XLReport

@Suite struct SimpleUnseenTests {
    private func unseen(
        _ warnings: Set<String>, grants: Set<WriteConfirmation> = [.definedNameRemoval, .externalLinkRemoval],
        hasMacros: Bool = false
    ) -> [SimpleUnseen] {
        SimpleQuestion(
            id: "names", kind: .names, opportunities: [], grants: grants, savedBytes: nil, isRequired: false,
            fixesOpening: false, warnings: warnings
        ).unseen(hasMacros: hasMacros)
    }

    @Test func whatIsSaidOfANameAndALink() {
        #expect(unseen([]).isEmpty)
        #expect(unseen([], hasMacros: true) == [.namesInMacros, .linksInMacros])
        #expect(unseen([], grants: [.definedNameRemoval], hasMacros: true) == [.namesInMacros])
        #expect(unseen([], grants: [.namedStyleMerge], hasMacros: true).isEmpty)
        #expect(unseen(["LINK-001.vba"]) == [.linksInMacros])
        // of macros that were read in part the worse is said
        #expect(unseen(["NAME-001.vba", "NAME-001.vbaUnreadable"], hasMacros: true) == [.macros])
        #expect(
            unseen(["NAME-001.activeXBinary", "LINK-001.powerQuery", "NAME-001.indirect", "NAME-001.powerQuery"])
                == [.namesInFormulas, .namesInQueries, .namesInControls])
    }
}
