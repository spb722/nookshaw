import Testing
@testable import NookshawKit

@Suite struct StepProgressTests {
    private let all = ["welcome", "folders", "code", "shortcut", "ready"]

    @Test func countsFourStepsWithCode() {
        #expect(StepProgress("folders", all: all, shown: all).text == "Step 1 of 4")
        #expect(StepProgress("code", all: all, shown: all).text == "Step 2 of 4")
        #expect(StepProgress("ready", all: all, shown: all).text == "Step 4 of 4")
    }

    @Test func countsThreeStepsWithoutCode() {
        let shown = all.filter { $0 != "code" }
        #expect(StepProgress("folders", all: all, shown: shown).text == "Step 1 of 3")
        #expect(StepProgress("shortcut", all: all, shown: shown).text == "Step 2 of 3")
        #expect(StepProgress("ready", all: all, shown: shown).text == "Step 3 of 3")
    }

    @Test func countsACodeStepADebugRunOpens() {
        let shown = all.filter { $0 != "code" }
        #expect(StepProgress("code", all: all, shown: shown).text == "Step 2 of 4")
    }

    @Test func welcomeIsNotCounted() {
        let progress = StepProgress("welcome", all: all, shown: all)
        #expect(progress.number == 0)
        #expect(progress.count == 4)
    }
}
