import XCTest
@testable import iPadDash

/// The pace math and the texts made from numbers and ages.
final class ModelTests: XCTestCase {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }()

    private func time(_ hour: Int, _ minute: Int = 0) -> Date {
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: hour, minute: minute))!
    }

    // MARK: Texts

    func testDurationText() {
        XCTAssertEqual(durationText(-5), "0 minutes")
        XCTAssertEqual(durationText(59), "0 minutes")
        XCTAssertEqual(durationText(60), "1 minute")
        XCTAssertEqual(durationText(25 * 60), "25 minutes")
        XCTAssertEqual(durationText(3600), "1 hour")
        XCTAssertEqual(durationText(8 * 3600 + 120), "8 hours")
        XCTAssertEqual(durationText(24 * 3600), "1 day")
        XCTAssertEqual(durationText(3 * 24 * 3600), "3 days")
    }

    func testAgeText() {
        XCTAssertEqual(ageText(-10), "0 min")
        XCTAssertEqual(ageText(38 * 60), "38 min")
        XCTAssertEqual(ageText(6 * 3600), "6 h")
        XCTAssertEqual(ageText(47 * 3600), "47 h")
        XCTAssertEqual(ageText(2 * 86400), "2 d")
    }

    func testFreshnessText() {
        let now = time(12)
        XCTAssertEqual(freshnessText(since: now.addingTimeInterval(60), now: now), "updated just now")
        XCTAssertEqual(freshnessText(since: now.addingTimeInterval(-4 * 60), now: now), "updated just now")
        XCTAssertEqual(freshnessText(since: now.addingTimeInterval(-12 * 60), now: now), "updated 12 min ago")
        XCTAssertEqual(freshnessText(since: now.addingTimeInterval(-3600), now: now), "updated 1 hour ago")
        XCTAssertEqual(freshnessText(since: now.addingTimeInterval(-3 * 3600), now: now), "updated 3 hours ago")
        XCTAssertEqual(freshnessText(since: now.addingTimeInterval(-6 * 3600), now: now), "DATA IS OUTDATED")
    }

    func testCounted() {
        XCTAssertEqual(counted(0, "PR"), "0 PRs")
        XCTAssertEqual(counted(1, "PR"), "1 PR")
        XCTAssertEqual(counted(2, "open pull request"), "2 open pull requests")
    }

    func testNumbers() {
        XCTAssertEqual(groupedNumber(1314), "1,314")
        XCTAssertEqual(groupedNumber(7), "7")
        XCTAssertEqual(percentText(41), "41")
        XCTAssertEqual(percentText(41.25), "41.2")
    }

    // MARK: Steps

    func testStepsPaceFollowsTheWindow() {
        func pace(_ hour: Int, _ minute: Int = 0) -> Int {
            let now = time(hour, minute)
            return StepsSummary(reading: StepsReading(timestamp: now, steps: 0), now: now, calendar: calendar).pacePct
        }
        XCTAssertEqual(pace(5), 0)          // before 6:00
        XCTAssertEqual(pace(6), 0)
        XCTAssertEqual(pace(13, 30), 50)    // half of 6:00–21:00
        XCTAssertEqual(pace(21), 100)
        XCTAssertEqual(pace(23), 100)       // after the window
    }

    func testStepsStatusAndHero() {
        let now = time(13, 30)   // pace 50 %
        func summary(_ steps: Int) -> StepsSummary {
            return StepsSummary(reading: StepsReading(timestamp: now, steps: steps), now: now, calendar: calendar)
        }
        XCTAssertEqual(summary(5_300).status, "Ahead of pace")
        XCTAssertEqual(summary(5_200).status, "On pace")       // within 2 points
        XCTAssertEqual(summary(4_800).status, "On pace")
        XCTAssertEqual(summary(4_700).status, "Behind pace")
        XCTAssertEqual(summary(4_455).hero, "5,600 to go")     // rounded up to the next 100
        XCTAssertEqual(summary(11_150).hero, "1,200 above")
        XCTAssertEqual(summary(11_150).actualPct, 112)         // not capped here
    }

    func testStepsStaleAfter130Minutes() {
        let now = time(12)
        func stale(_ minutes: Double) -> Bool {
            let reading = StepsReading(timestamp: now.addingTimeInterval(-minutes * 60), steps: 100)
            return StepsSummary(reading: reading, now: now, calendar: calendar).stale
        }
        XCTAssertFalse(stale(130))
        XCTAssertTrue(stale(131))
    }

    // MARK: Claude

    func testUsageWindowVerdicts() {
        let now = time(12)
        func window(actual: Double?, hoursLeft: Double?) -> UsageWindow {
            return UsageWindow(name: "Session", actual: actual,
                               reset: hoursLeft.map { now.addingTimeInterval($0 * 3600) }, windowHours: 5, now: now)
        }
        // 2.5 of 5 hours left: pace 50 %.
        XCTAssertEqual(window(actual: 60, hoursLeft: 2.5).status, "Overuse")
        XCTAssertTrue(window(actual: 60, hoursLeft: 2.5).alert)
        XCTAssertEqual(window(actual: 51, hoursLeft: 2.5).status, "On pace")
        XCTAssertEqual(window(actual: 4, hoursLeft: 2.5).status, "Underuse")
        XCTAssertEqual(window(actual: 4, hoursLeft: 2.5).caption, "pace 50% / actual 4%")
        // The reset instant is still a live window; past it, the window has ended.
        XCTAssertFalse(window(actual: 90, hoursLeft: 0).expired)
        let ended = window(actual: 90, hoursLeft: -1)
        XCTAssertTrue(ended.expired)
        XCTAssertEqual(ended.status, "Expired")
        XCTAssertEqual(ended.caption, "window ended / actual 90%")
        // Nothing reported.
        XCTAssertFalse(window(actual: nil, hoursLeft: 2).available)
        XCTAssertFalse(window(actual: 10, hoursLeft: nil).available)
    }

    func testUsageWindowAlertRules() {
        let now = time(12)
        // A 5-hour session at a given pace.
        func alert(actual: Double?, pace: Double) -> Bool {
            let w = UsageWindow(name: "Session", actual: actual,
                                reset: now.addingTimeInterval(5 * (1 - pace / 100) * 3600), windowHours: 5, now: now)
            if actual != nil { XCTAssertEqual(Double(w.pace), pace, "pace") }
            return w.alert
        }
        // Below 20 % pace: no pace alert, however high the usage (this window has no limit).
        XCTAssertFalse(alert(actual: 90, pace: 10))
        XCTAssertFalse(alert(actual: 90, pace: 19))
        // From 20 % on: red as soon as the usage is above the pace, no tolerance.
        XCTAssertFalse(alert(actual: 20, pace: 20))
        XCTAssertTrue(alert(actual: 21, pace: 20))
        XCTAssertFalse(alert(actual: 50, pace: 50))
        XCTAssertTrue(alert(actual: 50.5, pace: 50))
        XCTAssertFalse(alert(actual: 45, pace: 79))   // early warning not yet
        XCTAssertFalse(alert(actual: 75, pace: 79))
        // From 80 % on: also red within 10 points below the pace.
        XCTAssertTrue(alert(actual: 70, pace: 80))
        XCTAssertFalse(alert(actual: 69, pace: 80))
        XCTAssertTrue(alert(actual: 75, pace: 85))
        XCTAssertFalse(alert(actual: 74, pace: 85))
        XCTAssertTrue(alert(actual: 95, pace: 85))
        XCTAssertTrue(alert(actual: 90, pace: 100))   // the reset instant still counts
        // Ended or unknown windows never alert.
        XCTAssertFalse(UsageWindow(name: "Session", actual: 99, reset: now.addingTimeInterval(-3600),
                                   windowHours: 5, now: now).alert)
        XCTAssertFalse(alert(actual: nil, pace: 90))
        // The weekly window follows the same rules: 168 h, 30 h left = pace 82 %.
        let weekly = UsageWindow(name: "Weekly", actual: 73, reset: now.addingTimeInterval(30 * 3600),
                                 windowHours: 168, now: now)
        XCTAssertEqual(weekly.pace, 82)
        XCTAssertTrue(weekly.alert)
    }

    func testSessionAbove80PercentAlwaysAlerts() {
        let now = time(12)
        // Session: 4.5 of 5 h left = pace 10 %. Weekly: 160 of 168 h left = pace 5 %.
        func alerts(session: Double, weekly: Double) -> [String] {
            let reading = ClaudeReading(timestamp: now, session: session, weekly: weekly,
                                        sessionReset: now.addingTimeInterval(4.5 * 3600),
                                        weeklyReset: now.addingTimeInterval(160 * 3600))
            return ClaudeSummary(reading: reading, now: now).usageAlerts.map { $0.what }
        }
        XCTAssertEqual(alerts(session: 80, weekly: 10), [])
        XCTAssertEqual(alerts(session: 80.5, weekly: 10), ["Claude Session Usage"])
        XCTAssertEqual(alerts(session: 95, weekly: 10), ["Claude Session Usage"])
        // Only the session has the limit: the weekly window waits for 20 % pace.
        XCTAssertEqual(alerts(session: 10, weekly: 90), [])
    }

    func testClaudeHero() {
        let now = time(12)
        func hero(weekly: Double?, hoursLeft: Double) -> String {
            let reading = ClaudeReading(timestamp: now, session: 10, weekly: weekly,
                                        sessionReset: now.addingTimeInterval(3600),
                                        weeklyReset: now.addingTimeInterval(hoursLeft * 3600))
            return ClaudeSummary(reading: reading, now: now).hero
        }
        XCTAssertEqual(hero(weekly: 36, hoursLeft: 84), "14% Underuse")   // pace 50 %
        XCTAssertEqual(hero(weekly: 60, hoursLeft: 84), "10% Overuse")
        XCTAssertEqual(hero(weekly: 80, hoursLeft: -2), "80% used")
        XCTAssertEqual(hero(weekly: nil, hoursLeft: 84), "n/a")
    }

    func testClaudeAlertsNameTheWindow() {
        let now = time(12)
        // Session: 2.5 of 5 h left = pace 50 %. Weekly: 84 of 168 h left = pace 50 %.
        func alerts(session: Double?, weekly: Double?) -> [PageAlert] {
            let reading = ClaudeReading(timestamp: now, session: session, weekly: weekly,
                                        sessionReset: now.addingTimeInterval(2.5 * 3600),
                                        weeklyReset: now.addingTimeInterval(84 * 3600))
            return ClaudeSummary(reading: reading, now: now).usageAlerts
        }
        XCTAssertEqual(alerts(session: 40, weekly: 40), [])
        XCTAssertEqual(alerts(session: 60, weekly: 40), [PageAlert("Claude Session Usage", "60% · pace 50%")])
        XCTAssertEqual(alerts(session: 40, weekly: 72.5), [PageAlert("Claude Weekly Usage", "72.5% · pace 50%")])
        XCTAssertEqual(alerts(session: 60, weekly: 55), [PageAlert("Claude Session Usage", "60% · pace 50%"),
                                                         PageAlert("Claude Weekly Usage", "55% · pace 50%")])
        XCTAssertEqual(alerts(session: nil, weekly: 60).map { $0.what }, ["Claude Weekly Usage"])
    }

    func testSettingsSwipeUpClosesOnlyAtTheEnd() {
        // The content fits: any swipe up closes.
        XCTAssertTrue(AboutViewController.isAtEnd(offset: 0, content: 800, visible: 900))
        // Longer than the screen: first scroll to the end.
        XCTAssertFalse(AboutViewController.isAtEnd(offset: 0, content: 1200, visible: 900))
        XCTAssertFalse(AboutViewController.isAtEnd(offset: 150, content: 1200, visible: 900))
        XCTAssertTrue(AboutViewController.isAtEnd(offset: 300, content: 1200, visible: 900))
    }

    // MARK: Network helpers

    func testKasaScrambleRoundTrip() {
        let plain = Data(#"{"system":{"get_sysinfo":{}}}"#.utf8)
        let scrambled = KasaPlug.scramble(plain)
        XCTAssertNotEqual(scrambled, plain)
        // The first byte is the key 171 XOR "{".
        XCTAssertEqual(scrambled.first, 171 ^ UInt8(ascii: "{"))
        XCTAssertEqual(KasaPlug.unscramble(scrambled), plain)
        XCTAssertEqual(KasaPlug.unscramble(KasaPlug.scramble(Data())), Data())
    }

    func testPlugSettingIsNameOrAddress() {
        XCTAssertTrue(KasaSearch.isAddress("192.168.1.34"))
        XCTAssertFalse(KasaSearch.isAddress("Garland"))
        XCTAssertFalse(KasaSearch.isAddress("Window lights"))
        XCTAssertFalse(KasaSearch.isAddress("192.168.1"))
        XCTAssertFalse(KasaSearch.isAddress("192.168.1.300"))
        XCTAssertFalse(KasaSearch.isAddress("192.168..34"))
        XCTAssertFalse(KasaSearch.isAddress(""))
    }

    func testPlugSearchCoversTheNetworkButNotItself() {
        let hosts = KasaSearch.neighbors(of: "192.168.1.107")
        XCTAssertEqual(hosts.count, 253)
        XCTAssertEqual(hosts.first, "192.168.1.1")
        XCTAssertEqual(hosts.last, "192.168.1.254")
        XCTAssertFalse(hosts.contains("192.168.1.107"))
        XCTAssertTrue(hosts.contains("192.168.1.34"))
        XCTAssertEqual(KasaSearch.neighbors(of: "not an address"), [])
    }

    func testPlugNamesMatchWithoutCaseOrSpaces() {
        XCTAssertTrue(KasaSearch.matches("Garland", "garland "))
        XCTAssertTrue(KasaSearch.matches("Window lights", "window Lights"))
        XCTAssertFalse(KasaSearch.matches("Garland", "Garland 2"))
    }

    func testKasaCommandsAndAnswer() {
        XCTAssertEqual(KasaPlug.relay(true) as NSDictionary, ["system": ["set_relay_state": ["state": 1]]] as NSDictionary)
        XCTAssertEqual(KasaPlug.relay(false) as NSDictionary, ["system": ["set_relay_state": ["state": 0]]] as NSDictionary)
        let answer: [String: Any] = ["system": ["get_sysinfo": ["alias": "Garland", "relay_state": 1]]]
        XCTAssertEqual(KasaPlug.sysinfo(in: answer)?["alias"] as? String, "Garland")
        XCTAssertNil(KasaPlug.sysinfo(in: ["system": ["err_code": -1]]))
        XCTAssertNil(KasaPlug.sysinfo(in: [:]))
    }

    func testResultStoreKeepsTheLastGoodValue() {
        var value: Int?
        var error: Error?
        Result<Int, Error>.success(3).store(in: &value, error: &error)
        XCTAssertEqual(value, 3)
        XCTAssertNil(error)
        Result<Int, Error>.failure(ServiceError.badResponse).store(in: &value, error: &error)
        XCTAssertEqual(value, 3, "a failed fetch keeps the old data")
        XCTAssertNotNil(error)
        Result<Int, Error>.success(4).store(in: &value, error: &error)
        XCTAssertEqual(value, 4)
        XCTAssertNil(error, "a success clears the error")
    }

    func testQueryEncodesPlus() {
        let built = url(URL(string: "https://example.com/api")!, query: ["tz": "+01:00", "a": "x y"])
        XCTAssertEqual(built.absoluteString, "https://example.com/api?a=x%20y&tz=%2B01:00")
    }

    func testAgoText() {
        XCTAssertEqual(agoText(0), "just now")
        XCTAssertEqual(agoText(59), "just now")
        XCTAssertEqual(agoText(60), "one minute ago")
        XCTAssertEqual(agoText(119), "one minute ago")
        XCTAssertEqual(agoText(120), "2 minutes ago")
        XCTAssertEqual(agoText(59 * 60), "59 minutes ago")
        XCTAssertEqual(agoText(3600), "one hour ago")
        XCTAssertEqual(agoText(3 * 3600 + 59), "3 hours ago")
        XCTAssertEqual(agoText(-5), "just now", "a clock that went back")
    }

    func testVersionStatus() {
        XCTAssertEqual(VersionCheck.status(installed: "2026.11.21.1", latest: nil), "not checked yet")
        XCTAssertEqual(VersionCheck.status(installed: "2026.11.21.1", latest: "2026.11.21.1"), "latest release")
        // Right after a deploy: the app checked before deploy.sh made the release.
        // This read "not a release" on the silver iPad.
        XCTAssertEqual(VersionCheck.status(installed: "2026.11.21.1", latest: "2026.11.17.1"),
                       "newer than the latest release")
        XCTAssertEqual(VersionCheck.status(installed: "dev", latest: "2026.11.17.1"), "development build")
    }

    func testVersionComparison() {
        XCTAssertEqual(VersionCheck.version(fromTag: "v2026.11.10.11"), "2026.11.10.11")
        XCTAssertEqual(VersionCheck.version(fromTag: "2026.11.10.11"), "2026.11.10.11")
        XCTAssertTrue(VersionCheck.isNewer("2026.11.10.11", than: "2026.11.10.9"), "11 > 9, not as text")
        XCTAssertTrue(VersionCheck.isNewer("2026.11.11.1", than: "2026.11.10.11"))
        XCTAssertTrue(VersionCheck.isNewer("2026.12.1.1", than: "2026.11.30.4"))
        XCTAssertFalse(VersionCheck.isNewer("2026.11.10.11", than: "2026.11.10.11"))
        XCTAssertFalse(VersionCheck.isNewer("2026.11.10.10", than: "2026.11.10.11"))
        XCTAssertFalse(VersionCheck.isNewer("2026.11.10.11", than: "dev"), "a dev build is never out of date")
        XCTAssertFalse(VersionCheck.isNewer("nonsense", than: "2026.11.10.11"))
    }

    func testTimeoutsAndDropsAreRecognized() {
        XCTAssertTrue(isTimeout(URLError(.timedOut)))
        XCTAssertFalse(isTimeout(URLError(.networkConnectionLost)))
        XCTAssertFalse(isTimeout(ServiceError.badResponse))
        XCTAssertTrue(isDroppedConnection(URLError(.networkConnectionLost)))
        XCTAssertFalse(isDroppedConnection(URLError(.timedOut)))
    }

    func testOfflineErrorsAreMarked() {
        XCTAssertTrue(PageAlert("GitHub", error: URLError(.notConnectedToInternet)).offline)
        XCTAssertTrue(PageAlert("GitHub", error: URLError(.timedOut)).offline)
        XCTAssertTrue(PageAlert("GitHub", error: ServiceError.noResponse("connection dropped")).offline)
        XCTAssertEqual(PageAlert("GitHub", error: ServiceError.noResponse("connection dropped")).detail, "connection dropped")
        XCTAssertFalse(PageAlert("GitHub", error: ServiceError.http(500, nil)).offline)
        XCTAssertEqual(PageAlert("GitHub", error: ServiceError.http(500, "boom")).detail, "HTTP 500: boom")
    }

    func testGitHubOpenPRAlerts() {
        let now = Date()
        func pr(_ repo: String, hours: Double) -> OpenPR {
            return OpenPR(repo: repo, number: 1, title: "t", created: now.addingTimeInterval(-hours * 3600))
        }
        var s = GitHubSnapshot()
        XCTAssertEqual(s.alerts(now: now), [])
        XCTAssertEqual(s.headline(now: now), "No open pull requests")   // read "0 open pull requests"
        s.openPRs = [pr("art", hours: 2)]
        s.openCount = 1
        XCTAssertEqual(s.headline(now: now), "One open pull request")

        // Four young PRs: no alert. Five: one, and the headline says so.
        s.openPRs = (0..<4).map { _ in pr("art", hours: 2) }
        s.openCount = 4
        XCTAssertEqual(s.alerts(now: now), [])
        XCTAssertEqual(s.headline(now: now), "4 open pull requests")
        s.openPRs.append(pr("cams", hours: 3))
        s.openCount = 5
        XCTAssertEqual(s.alerts(now: now), [PageAlert("5 PRs older than 15 minutes")])
        XCTAssertEqual(s.headline(now: now), "5 PRs older than 15 minutes")

        // One PR older than a day is an alert on its own, naming its repository.
        s.openPRs = [pr("art", hours: 49)]
        s.openCount = 1
        XCTAssertEqual(s.alerts(now: now), [PageAlert("1 PR older than 24 hours", "art, 2 days")])
        XCTAssertEqual(s.headline(now: now), "1 PR older than 24 hours")

        // Both: the overdue ones first, on the summary and in the headline.
        s.openPRs = [pr("art", hours: 75), pr("cams", hours: 30)] + (0..<4).map { _ in pr("x", hours: 1) }
        s.openCount = 6
        XCTAssertEqual(s.alerts(now: now), [PageAlert("2 PRs older than 24 hours", "oldest 3 days"),
                                            PageAlert("6 PRs older than 15 minutes")])
        XCTAssertEqual(s.headline(now: now), "2 PRs older than 24 hours")
        XCTAssertEqual(s.overdue(now: now).map { $0.repo }, ["art", "cams"])
    }

    func testGitHubDemoPRsAreOldestFirst() {
        let s = GitHubPageViewController.demo(open: 8, into: GitHubSnapshot())
        XCTAssertEqual(s.openCount, 8)
        XCTAssertEqual(s.openPRs.count, 8)
        XCTAssertEqual(s.openPRs.map { $0.created }, s.openPRs.map { $0.created }.sorted())
    }

    // MARK: - Review fixes (2026-12-01)

    func testVersionRecheckIsSingle() {
        let check = VersionCheck(installed: "2026.12.1.2")
        check.found(latest: "2026.12.1.1")   // installed ahead: one recheck waits
        let first = check.recheckTimer
        XCTAssertNotNil(first)
        check.found(latest: "2026.12.1.1")   // the daily check again: still that one
        XCTAssertTrue(check.recheckTimer === first, "a second check must not start a second chain")
        check.found(latest: "2026.12.1.2")   // released: nothing to wait for
        XCTAssertNil(check.recheckTimer)
        XCTAssertFalse(first!.isValid)
    }

    func testFailedClusterQueriesRaiseNoFalseAlerts() {
        var s = ClusterSnapshot()
        s.backupAge = nil
        s.sampleAge = nil
        XCTAssertEqual(s.attention.map { $0.what }, ["Cluster metrics", "Backup"], "no data at all is red")
        s.failed = [.sampleAge, .backup]
        XCTAssertEqual(s.attention, [], "a failed query is not \"none\" or \"n/a\"")
    }

    func testAutoMoveFallsBackToTheFirstPage() {
        let a = UIView(), b = UIView(), c = UIView(), stray = UIView()
        XCTAssertTrue(RootViewController.nextPage(after: a, in: [a, b, c]) === b)
        XCTAssertTrue(RootViewController.nextPage(after: c, in: [a, b, c]) === a)
        XCTAssertTrue(RootViewController.nextPage(after: stray, in: [a, b, c]) === a, "a page out of the rotation moves on, not stops")
        XCTAssertTrue(RootViewController.nextPage(after: nil, in: [a, b]) === a)
        XCTAssertNil(RootViewController.nextPage(after: a, in: [UIView]()))
    }

    func testStaleDataAlert() {
        XCTAssertEqual(PageAlert("Steps", age: 3 * 3600), PageAlert("Steps data", "3 hours old"))
    }

    func testAmbientBrightnessRange() {
        XCTAssertEqual(AmbientLight.brightness(for: 0), 0.1, accuracy: 0.001)
        XCTAssertEqual(AmbientLight.brightness(for: 1), 0.9, accuracy: 0.001, "switching off leaves this")
    }

    // MARK: - Review fixes (2026-12-22)

    func testFailedClusterQueriesAreNotGoodNews() {
        var before = ClusterSnapshot()
        before.services = [ServiceProbe(name: "cams", up: false)]
        var s = ClusterSnapshot()
        s.failed = [.services, .sampleAge]
        XCTAssertFalse(s.stale, "a failed query is not old data")
        s.keepServices(from: before)
        XCTAssertEqual(s.servicesDown.map { $0.name }, ["cams"], "a service that is down stays listed")
        s = ClusterSnapshot()
        s.keepServices(from: before)
        XCTAssertTrue(s.services.isEmpty, "an answer without services counts")

        let panel = ServicesPanelView()
        panel.configure(with: ClusterSnapshot())
        XCTAssertEqual(panel.freshnessLabel.text, "no data", "read \"all reachable\"")
        panel.configure(with: before)
        XCTAssertEqual(panel.freshnessLabel.text, "1 not reachable")
    }

    func testRejectedStepsTokenIsRed() {
        let error = ServiceError.api("unauthorized")
        let now = time(12)
        func alert(age: TimeInterval?, stale: Bool = false, error: Error?) -> PageAlert? {
            return StepsClaudePageViewController.sourceAlert("Steps", timestamp: age.map { now.addingTimeInterval(-$0) },
                                                             stale: stale, error: error, now: now)
        }
        XCTAssertEqual(alert(age: nil, error: error), PageAlert("Steps", "unauthorized"))
        XCTAssertNil(alert(age: nil, error: nil), "still loading")
        XCTAssertNil(alert(age: 60, error: error), "with a reading, its age turns red instead")
        XCTAssertEqual(alert(age: 3 * 3600, stale: true, error: error), PageAlert("Steps data", "3 hours old"))
    }

    func testMorningBrightnessAfterANightStart() {
        XCTAssertEqual(NightScreen.morningBrightness(saved: 0.5, level: 0.2), 0.5, accuracy: 0.001)
        XCTAssertEqual(NightScreen.morningBrightness(saved: 0, level: 1), 0.9, accuracy: 0.001,
                       "0 is the night's own brightness, left from the last run")
    }

    func testLateReadingAfterSwitchingAmbientLightOff() {
        let before = Settings.ambientInterval
        defer { Settings.ambientInterval = before }
        Settings.ambientInterval = 0
        let light = AmbientLight()
        light.record(lux: 3)
        XCTAssertEqual(light.level, 1, "off means full brightness colors")
        XCTAssertNil(light.lastLux)
    }

    func testPlugRefusalIsAFailure() {
        let command = KasaPlug.relay(false)
        XCTAssertNil(KasaPlug.refusal(of: command, in: ["system": ["set_relay_state": ["err_code": 0]]]))
        XCTAssertNil(KasaPlug.refusal(of: command, in: [:]))
        XCTAssertEqual(KasaPlug.refusal(of: command, in: ["system": ["set_relay_state": ["err_code": -3]]])?.localizedDescription,
                       "plug refused set_relay_state (-3)")
    }
}
