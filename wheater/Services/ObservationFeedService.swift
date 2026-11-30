import Foundation
import OSLog

/// 观星 / 观鸟行程数据源自动更新服务。
/// 数据源：so.menglolita.com（GitHub Pages 托管，公开访问，无需鉴权）。
/// 检测策略：HEAD + ETag 比对；ETag 拿不到（代理剥离）时退化为 GET + schema_version 整串比对
/// （版本号是 <base>-YYYYMMDDTHHMM 北京时间后缀，禁止按 semver 数字比较）。
/// 拉取用 ?v=<Unix 秒> 绕过 CDN 10 分钟缓存；失败一律保留本地缓存静默降级。
@MainActor
final class ObservationFeedService: ObservableObject {
    static let shared = ObservationFeedService()

    private let logger = Logger(subsystem: "com.yumikotoys.wheater", category: "ObservationFeed")

    static let feedURL = URL(string: "https://so.menglolita.com/observation_merged.json")!
    static let changelogURL = URL(string: "https://so.menglolita.com/observation_changelog.md")!

    /// 轮询间隔：数据每天只更新 1-2 次，文档明确不要低于 30 分钟
    private static let checkInterval: TimeInterval = 3600

    @Published private(set) var isChecking = false
    @Published private(set) var lastCheckedAt: Date?
    /// 当前数据源版本（schema_version 整串）
    @Published private(set) var feedVersion: String
    /// 更新日志全文（跟随数据更新拉取，纯文本直接展示）
    @Published private(set) var changelogText: String?

    private var monitorTask: Task<Void, Never>?
    private var savedETag: String

    private enum Keys {
        static let etag = "observation_feed_etag"
        static let version = "observation_feed_version"
        static let changelog = "observation_feed_changelog"
        static let lastCheck = "observation_feed_last_check"
    }

    private init() {
        let defaults = UserDefaults.standard
        feedVersion = defaults.string(forKey: Keys.version) ?? ""
        changelogText = defaults.string(forKey: Keys.changelog)
        savedETag = defaults.string(forKey: Keys.etag) ?? ""
        lastCheckedAt = defaults.object(forKey: Keys.lastCheck) as? Date
    }

    /// 前台监控：立即检查一次，之后每小时一次；重复调用安全
    func startMonitoring() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            await self?.checkNow()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.checkInterval))
                guard !Task.isCancelled else { break }
                await self?.checkNow()
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    /// 手动触发一次检查（UI 可直接调用）
    func checkNow() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        lastCheckedAt = Date()
        UserDefaults.standard.set(Date(), forKey: Keys.lastCheck)

        let remoteETag = await fetchETag()
        // 1. ETag 一致 → 无更新，直接用本地缓存
        if let remoteETag, !savedETag.isEmpty, remoteETag == savedETag {
            return
        }
        // 2. 全量拉取（cache-buster 绕过 CDN 缓存）
        guard let rawText = await fetchText(Self.feedURL) else { return } // 网络失败：静默保留缓存

        // 3. 解析版本：缺失视为无效数据，保留缓存
        guard let version = Self.schemaVersion(of: rawText) else {
            logger.warning("数据源 JSON 缺 schema_version，忽略本次内容")
            return
        }
        if version == feedVersion {
            // 内容没变，仅 ETag 漂移：只记住新 ETag
            if let remoteETag {
                savedETag = remoteETag
                UserDefaults.standard.set(remoteETag, forKey: Keys.etag)
            }
            return
        }
        // 4. 入库：走既有智能导入（events 包裹识别、按 event_id 去重合并、缺失字段保留旧档）
        do {
            let count = try StargazingTripStore.shared.importJSON(rawText)
            feedVersion = version
            UserDefaults.standard.set(version, forKey: Keys.version)
            if let remoteETag {
                savedETag = remoteETag
                UserDefaults.standard.set(remoteETag, forKey: Keys.etag)
            }
            logger.info("数据源更新 \(version, privacy: .public)：入库 \(count) 个行程")
            // 6. 端上先验学习：从本次拉取的 JSON 积累 ZHR / Bortle 映射，供后续智能补全
            StargazingLearnedLibrary.shared.learn(fromFeed: rawText)
            // 5. changelog 跟随拉取（可选，失败不影响数据）
            if let log = await fetchText(Self.changelogURL), !log.isEmpty {
                changelogText = log
                UserDefaults.standard.set(log, forKey: Keys.changelog)
            }
        } catch {
            // 解析失败：保留缓存，记录版本不变
            logger.error("数据源 \(version, privacy: .public) 解析入库失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - 网络细节

    /// HEAD 请求取 ETag；拿不到返回 nil（触发 GET 比对回退路径）
    private func fetchETag() async -> String? {
        var request = URLRequest(url: Self.feedURL)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let etag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag")
            return (etag?.isEmpty == false) ? etag : nil
        } catch {
            return nil
        }
    }

    /// GET 文本，URL 自动追加 ?v=<Unix 秒> 作为 cache-buster（服务器忽略该参数）
    private func fetchText(_ base: URL) async -> String? {
        let busted = base.appending(queryItems: [URLQueryItem(name: "v", value: String(Int(Date().timeIntervalSince1970)))])
        var request = URLRequest(url: busted)
        request.timeoutInterval = 30
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            logger.debug("拉取 \(base.lastPathComponent, privacy: .public) 失败（保留缓存）：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// 从 JSON 文本提取顶层 schema_version
    nonisolated static func schemaVersion(of raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = obj["schema_version"] as? String,
              !version.isEmpty else { return nil }
        return version
    }
}
