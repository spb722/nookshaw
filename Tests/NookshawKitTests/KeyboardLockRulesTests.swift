import Foundation
import Testing
@testable import NookshawKit

@Suite struct KeyboardLockRulesTests {
    @Test func freshEscCountsAndHeldEscIsOnlySwallowed() {
        #expect(KeyboardLockRules.classify(.keyDown, keyCode: 53) == .escape)
        #expect(KeyboardLockRules.classify(.keyDown, keyCode: 53, autorepeat: true) == .swallow)
        #expect(KeyboardLockRules.classify(.keyDown, keyCode: 7) == .swallow)
        #expect(KeyboardLockRules.classify(.keyUp, keyCode: 53) == .swallow)
        #expect(KeyboardLockRules.classify(.flagsChanged) == .swallow)
    }

    @Test func onlyTheSpecialKeysSystemEventsAreSwallowed() {
        #expect(KeyboardLockRules.classify(.systemDefined, subtype: 8) == .swallow)
        // Other subtypes come from the mouse (7: aux mouse buttons), which keeps working.
        #expect(KeyboardLockRules.classify(.systemDefined, subtype: 7) == .pass)
        #expect(KeyboardLockRules.classify(.systemDefined, subtype: nil) == .pass)
        #expect(KeyboardLockRules.classify(.other) == .pass)
        #expect(KeyboardLockRules.classify(.tapDisabled) == .tapDisabled)
    }

    @Test func storedTimeoutsAreKeptInRange() {
        #expect(KeyboardLockRules.timeout(stored: nil) == 120)
        #expect(KeyboardLockRules.timeout(stored: .nan) == 120)
        #expect(KeyboardLockRules.timeout(stored: 5) == 30)
        #expect(KeyboardLockRules.timeout(stored: 3600) == 600)
        #expect(KeyboardLockRules.timeout(stored: 180) == 180)
    }

    @Test func realTapOnlyInAPlainLaunch() {
        let app = "/Applications/Nookshaw.app/Contents/MacOS/Nookshaw"
        #expect(KeyboardLockRules.realTapAllowed(arguments: [app]))
        #expect(KeyboardLockRules.realTapAllowed(arguments: [app, "-defaultsSuite", "com.example.Other"]))
        #expect(KeyboardLockRules.realTapAllowed(arguments: [app, "-hotkey.keyboardLock", "ctrl+opt+cmd+f10"]))
        // Any debug argument refuses it, not only the lock's own hooks, whatever its value.
        for refused in [["-debugOffscreen", "YES"], ["-debugOffscreen", "NO"], ["-debugTerminal", "lock"],
                        ["-debugHotkeys", "keyboardLock"], ["-debugMenu", "YES"], ["-debugLockSimulate", "esc"],
                        ["-defaultsSuite", "com.spb722.Nookshaw.dev.fixlock"],
                        ["-defaultsSuite", "com.spb722.Nookshaw.dev"]] {
            #expect(!KeyboardLockRules.realTapAllowed(arguments: [app] + refused), "\(refused)")
        }
        // The executable's own path isn't an argument.
        #expect(KeyboardLockRules.realTapAllowed(arguments: ["-debugSomething"]))
    }
}
