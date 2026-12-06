/// How warm the Mac is, as `ProcessInfo.ThermalState` says it (kept apart from it so the rules are plain values).
public enum Thermal: Sendable {
    case nominal, fair, serious, critical
}

/// What the power rules say about running the local model now.
public enum AIPowerBlock: Sendable, Equatable {
    /// A single request: say why and run only if the user chooses to continue.
    case warn(String)
    /// A single request: don't run (try later, or the cloud provider if set up).
    case refuse(String)
    /// A batch: wait, with this reason, until the condition clears.
    case pause(String)

    public var reason: String {
        switch self {
        case .warn(let why), .refuse(let why), .pause(let why): why
        }
    }
}

/// The local model's power rules (the user's: no overheating). A request the user is waiting for warns in Low Power
/// Mode or when the Mac is warm and is refused when it's very hot, but never waits for a charger; a batch follows the
/// backfill's rules (`PowerPolicy.backfillBlocker`): it pauses while the Mac is warm, in Low Power Mode, or on battery
/// when "Index on battery" is off. Cloud requests don't heat the Mac and skip these.
public enum AIPowerRules {
    public static let tooHot = "Mac is very hot"
    public static let warm = "Mac is warm"
    public static let lowPower = "Low Power Mode"
    public static let onBattery = "on battery"

    public static func blocker(interactive: Bool, thermal: Thermal, lowPowerMode: Bool, onACPower: Bool,
                               indexOnBattery: Bool) -> AIPowerBlock? {
        if interactive {
            if thermal == .critical { return .refuse(tooHot) }
            if thermal == .serious { return .warn(warm) }
            if lowPowerMode { return .warn(lowPower) }
            return nil
        }
        if lowPowerMode { return .pause(lowPower) }
        if thermal == .serious || thermal == .critical { return .pause(warm) }
        if !indexOnBattery, !onACPower { return .pause(onBattery) }
        return nil
    }

    /// The words the warn-and-confirm prompt and the refusal use.
    public static func message(_ block: AIPowerBlock, cloudAvailable: Bool) -> String {
        switch block {
        case .warn(let why):
            "\(why): running the local model now makes the Mac work harder. Continue anyway?"
        case .refuse(let why):
            "\(why), so the local model won't run now. Try again when it has cooled down"
                + (cloudAvailable ? ", or use the cloud provider." : ".")
        case .pause(let why):
            "Paused (\(why)). It continues by itself when that changes."
        }
    }
}
