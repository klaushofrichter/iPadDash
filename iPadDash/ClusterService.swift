import Foundation

// Cluster metrics for the k3s cluster "skylar-technology", read from Grafana
// Cloud's hosted Prometheus. Alloy in the cluster already ships these series;
// the app only needs a read-only access policy token (scope metrics:read).
// See docs/cluster-metrics-proposal.md for what is available and why.

/// Thresholds for drawing a value in red.
enum ClusterLimits {
    static let usagePct = 85.0                      // CPU, memory, disk
    static let backupAge: TimeInterval = 26 * 3600  // daily backup plus slack
    static let cronJobAge: TimeInterval = 26 * 3600
    static let certDays = 14.0
    static let sampleAge: TimeInterval = 30 * 60    // Alloy stopped reporting

    static func isHigh(_ pct: Double?) -> Bool { return (pct ?? 0) > usagePct }
}

struct ServiceProbe {
    let name: String
    let up: Bool
}

struct CronJobRun {
    let name: String
    let age: TimeInterval
}

/// One refresh worth of cluster data. Fields are nil when a query failed or
/// returned nothing.
struct ClusterSnapshot {
    var cpuPct: Double?
    var memPct: Double?
    var diskPct: Double?
    var load: [Double] = []                 // 1, 5, 15 minutes
    var services: [ServiceProbe] = []
    var backupAge: TimeInterval?
    var certCount = 0
    var certMinDays: Double?
    var certMinName: String?
    var cronJobs: [CronJobRun] = []
    var sampleAge: TimeInterval?
    var cpuHistory: [(Date, Double)] = []
    var memHistory: [(Date, Double)] = []
    /// Queries that failed this time: their alerts are left out rather than read as
    /// "none" or "n/a" (the page shows the fetch error instead).
    var failed: Set<Query> = []
    enum Query { case sampleAge, backup, services }

    var servicesDown: [ServiceProbe] { return services.filter { !$0.up } }
    var lateCronJobs: [CronJobRun] { return cronJobs.filter { $0.age > ClusterLimits.cronJobAge } }
    /// No recent samples; not when that query itself failed.
    var stale: Bool { return !failed.contains(.sampleAge) && (sampleAge ?? .infinity) > ClusterLimits.sampleAge }

    /// Keeps the services last seen when this time's query for them failed, so a
    /// service that is down stays listed.
    mutating func keepServices(from previous: ClusterSnapshot?) {
        if failed.contains(.services), let previous = previous { services = previous.services }
    }

    /// Everything the cluster page draws in red (same limits as the page).
    var attention: [PageAlert] {
        var alerts: [PageAlert] = []
        if stale { alerts.append(PageAlert("Cluster metrics", sampleAge.map { "\(ageText($0)) old" } ?? "none")) }
        alerts += servicesDown.map { PageAlert("Down: \($0.name)") }
        for (name, pct) in [("CPU", cpuPct), ("Memory", memPct), ("Disk", diskPct)] {
            if let pct = pct, ClusterLimits.isHigh(pct) { alerts.append(PageAlert("Cluster \(name)", "\(Int(pct))%")) }
        }
        if let age = backupAge {
            if age > ClusterLimits.backupAge { alerts.append(PageAlert("Backup", "\(ageText(age)) ago")) }
        } else if !failed.contains(.backup) {
            alerts.append(PageAlert("Backup", "n/a"))
        }
        if let days = certMinDays, days < ClusterLimits.certDays {
            alerts.append(PageAlert("Certificate \(certMinName ?? "")", "\(Int(days)) d"))
        }
        alerts += lateCronJobs.map { PageAlert("CronJob \($0.name)", "\(ageText($0.age)) ago") }
        return alerts
    }
}

final class ClusterService {
    private let base = URL(string: "https://prometheus-prod-56-prod-us-east-2.grafana.net/api/prom/api/v1/")!
    private let selector = "cluster=\"skylar-technology\""
    private let auth: String? = {
        guard let user = Secrets.string("GrafanaUser"), let token = Secrets.string("GrafanaToken") else { return nil }
        return "Basic " + Data("\(user):\(token)".utf8).base64EncodedString()
    }()

    /// The 24 h graphs and when they were fetched. Their points are 10 minutes
    /// apart, so they are fetched again only after that.
    private var history: (fetched: Date, cpu: [(Date, Double)], mem: [(Date, Double)])?
    private let historyStep: TimeInterval = 600

    /// Runs all queries in parallel; completes on the main queue with whatever
    /// succeeded, or with the first error if nothing did.
    func fetchSnapshot(completion: @escaping (Result<ClusterSnapshot, Error>) -> Void) {
        guard auth != nil else {
            completion(.failure(ServiceError.missing("Grafana credentials")))
            return
        }
        let c = selector
        var snapshot = ClusterSnapshot()
        let group = FetchGroup()

        func instant(_ promql: String, _ apply: @escaping ([PromSample]) -> Void) {
            query(promql, completion: group.collect(apply))
        }
        /// An instant query whose failure must not look like "no data".
        func tracked(_ which: ClusterSnapshot.Query, _ promql: String, _ apply: @escaping ([PromSample]) -> Void) {
            let collect = group.collect(apply)
            query(promql) { result in
                if case .failure = result { snapshot.failed.insert(which) }
                collect(result)
            }
        }

        func range(_ promql: String, _ apply: @escaping ([(Date, Double)]) -> Void) {
            let end = Date()
            queryRange(promql, start: end.addingTimeInterval(-24 * 3600), end: end, step: historyStep,
                       completion: group.collect(apply))
        }

        let cpu = "100 * (1 - avg(rate(node_cpu_seconds_total{\(c),mode=\"idle\"}[5m])))"
        let mem = "100 * (1 - sum(node_memory_MemAvailable_bytes{\(c)}) / sum(node_memory_MemTotal_bytes{\(c)}))"
        instant(cpu) { snapshot.cpuPct = $0.first?.value }
        instant(mem) { snapshot.memPct = $0.first?.value }
        instant("100 * (1 - sum(node_filesystem_avail_bytes{\(c),mountpoint=\"/\"}) / sum(node_filesystem_size_bytes{\(c),mountpoint=\"/\"}))") {
            snapshot.diskPct = $0.first?.value
        }
        instant("{__name__=~\"node_load1|node_load5|node_load15\",\(c)}") { samples in
            let order = ["node_load1", "node_load5", "node_load15"]
            snapshot.load = order.compactMap { name in samples.first { $0.labels["__name__"] == name }?.value }
        }
        tracked(.services, "app_probe_success{\(c)}") { samples in
            snapshot.services = samples
                .map { ServiceProbe(name: $0.labels["service"] ?? $0.labels["namespace"] ?? "?", up: $0.value >= 1) }
                .sorted { $0.name < $1.name }
        }
        tracked(.backup, "time() - max(velero_backup_last_successful_timestamp{\(c)})") { snapshot.backupAge = $0.first?.value }
        instant("(certmanager_certificate_expiration_timestamp_seconds{\(c)} - time()) / 86400") { samples in
            snapshot.certCount = samples.count
            if let soonest = samples.min(by: { $0.value < $1.value }) {
                snapshot.certMinDays = soonest.value
                snapshot.certMinName = soonest.labels["name"]
            }
        }
        instant("time() - cronjob_last_successful_timestamp_seconds{\(c)}") { samples in
            snapshot.cronJobs = samples
                .map { CronJobRun(name: $0.labels["cronjob"] ?? "?", age: $0.value) }
                .sorted { $0.name < $1.name }
        }
        tracked(.sampleAge, "time() - max(timestamp(up{\(c)}))") { snapshot.sampleAge = $0.first?.value }
        let cached = history.flatMap { Date().timeIntervalSince($0.fetched) < historyStep ? $0 : nil }
        if let cached = cached {
            snapshot.cpuHistory = cached.cpu
            snapshot.memHistory = cached.mem
        } else {
            range(cpu) { snapshot.cpuHistory = $0 }
            range(mem) { snapshot.memHistory = $0 }
        }

        group.notify {
            // Only when both arrived: an empty graph isn't kept for ten minutes.
            if cached == nil, !snapshot.cpuHistory.isEmpty, !snapshot.memHistory.isEmpty {
                self.history = (Date(), snapshot.cpuHistory, snapshot.memHistory)
            }
            if group.successes == 0, let error = group.firstError {
                completion(.failure(error))
            } else {
                completion(.success(snapshot))
            }
        }
    }

    // MARK: - Prometheus HTTP API

    struct PromSample {
        let labels: [String: String]
        let value: Double
    }

    private func query(_ promql: String, completion: @escaping (Result<[PromSample], Error>) -> Void) {
        get("query", ["query": promql]) { result in
            completion(result.flatMap { data -> Result<[PromSample], Error> in
                guard let series = data["result"] as? [[String: Any]] else { return .failure(ServiceError.badResponse) }
                return .success(series.compactMap { item in
                    guard let pair = item["value"] as? [Any], pair.count == 2,
                          let text = pair[1] as? String, let value = Double(text), value.isFinite else { return nil }
                    return PromSample(labels: item["metric"] as? [String: String] ?? [:], value: value)
                })
            })
        }
    }

    private func queryRange(_ promql: String, start: Date, end: Date, step: TimeInterval,
                            completion: @escaping (Result<[(Date, Double)], Error>) -> Void) {
        let params = ["query": promql,
                      "start": String(Int(start.timeIntervalSince1970)),
                      "end": String(Int(end.timeIntervalSince1970)),
                      "step": String(Int(step))]
        get("query_range", params) { result in
            completion(result.flatMap { data -> Result<[(Date, Double)], Error> in
                guard let series = data["result"] as? [[String: Any]] else { return .failure(ServiceError.badResponse) }
                let values = series.first?["values"] as? [[Any]] ?? []
                return .success(values.compactMap { pair in
                    guard pair.count == 2, let t = pair[0] as? Double,
                          let text = pair[1] as? String, let v = Double(text), v.isFinite else { return nil }
                    return (Date(timeIntervalSince1970: t), v)
                })
            })
        }
    }

    private func get(_ endpoint: String, _ params: [String: String],
                     completion: @escaping (Result<[String: Any], Error>) -> Void) {
        var request = URLRequest(url: url(base.appendingPathComponent(endpoint), query: params))
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        fetchJSON(request) { result in
            completion(result.flatMap { json in
                guard json["status"] as? String == "success", let payload = json["data"] as? [String: Any] else {
                    return .failure(ServiceError.badResponse)
                }
                return .success(payload)
            })
        }
    }
}

/// "43 min" / "9 h" / "3 d"
func ageText(_ seconds: TimeInterval) -> String {
    if seconds < 3600 { return "\(max(Int(seconds / 60), 0)) min" }
    if seconds < 2 * 86400 { return "\(Int(seconds / 3600)) h" }
    return "\(Int(seconds / 86400)) d"
}
