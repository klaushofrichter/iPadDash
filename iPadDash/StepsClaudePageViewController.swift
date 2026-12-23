import UIKit

/// A split page: the TRMNL "Steps & Claude" design on top (steps panel |
/// divider | Claude panel). The lower half is reserved.
final class StepsClaudePageViewController: DashboardPageViewController {
    // Pace depends on the clock, so re-evaluate between fetches too.
    override var redrawInterval: TimeInterval? { return 30 }

    private let service = StepsService()
    private var stepsReading: StepsReading?
    private var claudeReading: ClaudeReading?
    private var stepsError: Error?
    private var claudeError: Error?
    private var demoMode = false

    private let stepsPanel = StepsPanelView()
    private let claudePanel = ClaudePanelView()

    override func viewDidLoad() {
        super.viewDidLoad()

        let lower = addSplitPage(left: stepsPanel, right: claudePanel, bar: "Steps & Claude")
        fill(lower, with: ReservedAreaView(text: "Lower half · reserved"))

        #if DEBUG
        // simctl launch ... with SIMCTL_CHILD_IPADDASH_DEMO=1 shows fixed sample data.
        if ProcessInfo.processInfo.environment["IPADDASH_DEMO"] != nil {
            demoMode = true
            let now = Date()
            // IPADDASH_STEPS_AGE=<minutes> sets how old the steps reading is (default 12).
            let stepsAge = ProcessInfo.processInfo.environment["IPADDASH_STEPS_AGE"].flatMap(Double.init) ?? 12
            stepsReading = StepsReading(timestamp: now.addingTimeInterval(-stepsAge * 60), steps: 6_240)
            // IPADDASH_CLAUDE_AGE=<minutes> sets how old the Claude reading is (default 3).
            let claudeAge = ProcessInfo.processInfo.environment["IPADDASH_CLAUDE_AGE"].flatMap(Double.init) ?? 3
            // IPADDASH_CLAUDE_OVERUSE=1 puts both windows well ahead of pace.
            let overuse = ProcessInfo.processInfo.environment["IPADDASH_CLAUDE_OVERUSE"] != nil
            claudeReading = ClaudeReading(timestamp: now.addingTimeInterval(-claudeAge * 60),
                                          session: overuse ? 60 : 41, weekly: overuse ? 55 : 38,
                                          sessionReset: now.addingTimeInterval(3 * 3600),
                                          weeklyReset: now.addingTimeInterval(90 * 3600))
        }
        #endif
        startFetching()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        render()
    }

    override func load(completion: @escaping () -> Void) {
        guard !demoMode else { return completion() }
        let group = DispatchGroup()
        group.enter()
        service.fetchSteps { result in
            result.store(in: &self.stepsReading, error: &self.stepsError)
            group.leave()
        }
        group.enter()
        service.fetchClaude { result in
            result.store(in: &self.claudeReading, error: &self.claudeError)
            group.leave()
        }
        group.notify(queue: .main, execute: completion)
    }

    override func render() {
        let now = Date()
        // Keep showing the last good reading on a failed fetch; its freshness line ages on its own.
        let steps = stepsReading.map { StepsSummary(reading: $0, now: now) }
        if let steps = steps {
            stepsPanel.configure(with: steps)
        } else {
            stepsPanel.showError(stepsError?.localizedDescription ?? "loading…")
        }
        let claude = claudeReading.map { ClaudeSummary(reading: $0, now: now) }
        if let claude = claude {
            claudePanel.configure(with: claude)
        } else {
            claudePanel.showError(claudeError?.localizedDescription ?? "loading…")
        }

        showStatus(error: stepsError ?? claudeError, hasData: stepsReading != nil || claudeReading != nil)
        alerts = [
            StepsClaudePageViewController.sourceAlert("Steps", timestamp: stepsReading?.timestamp,
                                                      stale: steps?.stale ?? false, error: stepsError, now: now),
            StepsClaudePageViewController.sourceAlert("Claude", timestamp: claudeReading?.timestamp,
                                                      stale: claude?.stale ?? false, error: claudeError, now: now),
        ].compactMap { $0 } + (claude?.usageAlerts ?? [])
    }

    /// The red item for a source: its reading is old, or its fetch failed and there is
    /// no reading that could get old.
    static func sourceAlert(_ source: String, timestamp: Date?, stale: Bool, error: Error?, now: Date) -> PageAlert? {
        guard let timestamp = timestamp else { return error.map { PageAlert(source, error: $0) } }
        return stale ? PageAlert(source, age: now.timeIntervalSince(timestamp)) : nil
    }
}
