/// "Step 2 of 4" for a run of steps where the first (a welcome) isn't counted and some steps may be left out. The
/// current step always counts, even one the run would leave out (a debug run can open it anyway).
public struct StepProgress: Equatable, Sendable {
    /// 1-based; 0 on the uncounted first step.
    public let number: Int
    public let count: Int
    public var text: String { "Step \(number) of \(count)" }

    /// `all` in order, `shown` the ones this run gets; the first of `all` is the uncounted one.
    public init<Step: Equatable>(_ current: Step, all: [Step], shown: [Step]) {
        let counted = all.filter { shown.contains($0) || $0 == current }.dropFirst()
        number = counted.firstIndex(of: current).map { $0 - counted.startIndex + 1 } ?? 0
        count = counted.count
    }
}
