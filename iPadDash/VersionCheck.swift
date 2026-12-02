import Foundation

/// Compares the installed version (set by deploy.sh, e.g. "2026.11.10.11") with the
/// latest GitHub release of this repository, once a day. Public data: no token.
final class VersionCheck {
    static let shared = VersionCheck()
    static let didChange = Notification.Name("VersionCheckDidChange")

    private let latestURL = URL(string: "https://api.github.com/repos/klaushofrichter/iPadDash/releases/latest")!
    private let interval: TimeInterval = 24 * 3600
    private var timer: Timer?
    /// The one recheck waiting while the installed version is ahead of the latest release.
    private(set) var recheckTimer: Timer?

    /// The version this build carries; "dev" for a build that isn't a release.
    let installed: String
    /// The latest release's version, once known.
    private(set) var latest: String?

    init(installed: String = VersionCheck.bundleVersion) {
        self.installed = installed
    }

    static var bundleVersion: String {
        #if DEBUG
        // Test aid: IPADDASH_VERSION=2026.11.1.1 pretends to be an older release.
        if let fake = ProcessInfo.processInfo.environment["IPADDASH_VERSION"] { return fake }
        #endif
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    func start() {
        check()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.check() }
    }

    func check() {
        var request = URLRequest(url: latestURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        fetchJSON(request, errorKey: "message") { result in
            // A failed check changes nothing: the network has its own alerts.
            guard case .success(let json) = result, let tag = json["tag_name"] as? String else { return }
            self.found(latest: VersionCheck.version(fromTag: tag))
        }
    }

    /// Records the latest release. deploy.sh launches the app before it makes the
    /// release, so right after a deploy the installed version is newer than the
    /// latest one: look again soon, with one recheck at a time (the daily check
    /// must not start a second chain of them).
    func found(latest: String) {
        self.latest = latest
        if VersionCheck.isNewer(installed, than: latest) {
            if recheckTimer == nil {
                recheckTimer = Timer.scheduledTimer(withTimeInterval: VersionCheck.recheckAfter, repeats: false) { [weak self] _ in
                    self?.recheckTimer = nil
                    self?.check()
                }
            }
        } else {
            recheckTimer?.invalidate()
            recheckTimer = nil
        }
        NotificationCenter.default.post(name: VersionCheck.didChange, object: nil)
    }

    /// A newer release than the one installed; nil while unknown, up to date, or a dev build.
    var newerRelease: String? {
        guard let latest = latest, VersionCheck.isNewer(latest, than: installed) else { return nil }
        return latest
    }

    /// How soon to look again while the installed version is ahead of the latest release.
    static let recheckAfter: TimeInterval = 5 * 60

    /// The text beside the version on the Network & Battery page (a newer release is
    /// shown in red there instead).
    static func status(installed: String, latest: String?) -> String {
        guard let latest = latest else { return "not checked yet" }
        if latest == installed { return "latest release" }
        if isNewer(installed, than: latest) { return "newer than the latest release" }
        return "development build"
    }

    /// The red item for the summary page.
    var alert: PageAlert? {
        return newerRelease.map { PageAlert("App update", "\($0) available") }
    }

    /// "v2026.11.10.11" → "2026.11.10.11".
    static func version(fromTag tag: String) -> String {
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    /// Compares dotted numbers part by part ("2026.11.10.11" > "2026.11.10.9").
    /// Anything that isn't such a version (a "dev" build) is never older.
    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        func parts(_ v: String) -> [Int]? {
            let p = v.split(separator: ".").map { Int($0) }
            return p.isEmpty || p.contains(where: { $0 == nil }) ? nil : p.compactMap { $0 }
        }
        guard let a = parts(candidate), let b = parts(installed) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
