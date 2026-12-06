import Testing
@testable import NookshawKit

/// `AIPowerRules` (behind `PowerPolicy.aiBlocker(interactive:)`): a request the user waits for warns when the Mac is
/// warm or in Low Power Mode and is refused when it's very hot, never minding the battery; a batch pauses like the
/// backfill.
@Suite struct AIPowerRulesTests {
    func rule(_ interactive: Bool, _ thermal: Thermal = .nominal, lowPower: Bool = false, ac: Bool = true,
              indexOnBattery: Bool = true) -> AIPowerBlock? {
        AIPowerRules.blocker(interactive: interactive, thermal: thermal, lowPowerMode: lowPower, onACPower: ac,
                             indexOnBattery: indexOnBattery)
    }

    @Test func aSingleRequest() {
        #expect(rule(true) == nil)
        #expect(rule(true, .fair) == nil)
        #expect(rule(true, .serious) == .warn("Mac is warm"))
        #expect(rule(true, .critical) == .refuse("Mac is very hot"))
        #expect(rule(true, lowPower: true) == .warn("Low Power Mode"))
        #expect(rule(true, .critical, lowPower: true) == .refuse("Mac is very hot"))
        #expect(rule(true, ac: false, indexOnBattery: false) == nil)   // never waits for a charger
    }

    @Test func aBatch() {
        #expect(rule(false) == nil)
        #expect(rule(false, .fair) == nil)
        #expect(rule(false, .serious) == .pause("Mac is warm"))
        #expect(rule(false, .critical) == .pause("Mac is warm"))
        #expect(rule(false, lowPower: true) == .pause("Low Power Mode"))
        #expect(rule(false, ac: false, indexOnBattery: false) == .pause("on battery"))
        #expect(rule(false, ac: false, indexOnBattery: true) == nil)
        #expect(rule(false, ac: true, indexOnBattery: false) == nil)
    }

    @Test func theMessages() {
        #expect(AIPowerRules.message(.warn("Mac is warm"), cloudAvailable: false).hasSuffix("Continue anyway?"))
        #expect(AIPowerRules.message(.refuse("Mac is very hot"), cloudAvailable: true).contains("cloud provider"))
        #expect(!AIPowerRules.message(.refuse("Mac is very hot"), cloudAvailable: false).contains("cloud"))
        #expect(AIPowerRules.message(.pause("on battery"), cloudAvailable: false).contains("(on battery)"))
    }
}
