import Foundation

// MARK: - 蔚来社区推荐帖流（逆向 /n/a/csd_community/app/square/feed）
//
// 官方 App「社区」首页推荐 feed 的端上移植：
//  · 端点：/n/a/csd_community/app/square/feed（6.10.5 iOS 包 strings 逆向）
//  · 网关梯队：app.nio.com → gateway-front-external.nio.com（裸路径 / moat/10086 / moat/1100367）→ cetus.nio.com
//  · 鉴权：复用用户级 access_token（与车控/签到同源），请求头走统一设备指纹
//  · 网络要求：蔚来接口国内直连，Session 强制绕过系统代理
//  · 响应兼容：data.card_list / data.list / data.cards / 裸数组；字段别名容错
//  · 诊断：每轮拉取把命中网关、状态码与卡片数写入诊断日志，便于后续调整端点

struct NIOCommunityPost: Identifiable, Equatable, Codable {
    let id: String
    var title: String
    var summary: String
    var authorName: String
    var avatarURL: URL?
    var coverURL: URL?
    var likeCount: Int
    var commentCount: Int
    var viewCount: Int
    var cardType: String
    var shareLink: String?
    var recommendReason: String
}

@MainActor
final class NIOCommunityService: ObservableObject {
    static let shared = NIOCommunityService()

    @Published private(set) var posts: [NIOCommunityPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var lastFetchedAt: Date?

    /// 最近一次成功命中的网关（跨启动持久化，下次直接优先尝试）
    private static let hitGatewayKey = "nio_community_hit_gateway"
    private static let cacheFile = "community_feed_cache.json"

    /// 网关候选梯队（实测：moat/10086 可达且走 Authorization 校验，与签到接口同体系；
    /// app.nio.com 直连该路径返回 403，仅作兜底）
    private var gatewayCandidates: [String] {
        let base = "/n/a/csd_community/app/square/feed"
        var list: [String] = [
            "https://gateway-front-external.nio.com/moat/10086\(base)",
            "https://app.nio.com\(base)",
            "https://gateway-front-external.nio.com\(base)",
            "https://gateway-front-external.nio.com/moat/1100367\(base)",
            "https://cetus.nio.com\(base)"
        ]
        if let hit = UserDefaults.standard.string(forKey: Self.hitGatewayKey), !hit.isEmpty {
            list.removeAll { $0 == hit }
            list.insert(hit, at: 0)
        }
        return list
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15.0
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.connectionProxyDictionary = [:] // 蔚来接口国内直连，不走系统代理
        return URLSession(configuration: config)
    }()

    private var cacheURL: URL {
        NIOService.ensureSharedDataDirectory()
        return NIOService.shared.dataDirectory.appendingPathComponent(Self.cacheFile)
    }

    init() {
        loadCache()
    }

    // MARK: - 拉取

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let token = NIOService.shared.effectiveCommunityAuth
        for gateway in gatewayCandidates {
            guard var components = URLComponents(string: gateway) else { continue }
            components.queryItems = [
                URLQueryItem(name: "page", value: "1"),
                URLQueryItem(name: "page_size", value: "20"),
                URLQueryItem(name: "lang", value: "zh-CN"),
                URLQueryItem(name: "region", value: "cn")
            ]
            guard let url = components.url else { continue }
            var req = URLRequest(url: url)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("zh-CN,zh-Hans;q=0.9", forHTTPHeaderField: "Accept-Language")
            NIOService.shared.applyDeviceFingerprint(to: &req, url: url)
            if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "Authorization") }

            do {
                let (data, resp) = try await session.data(for: req)
                let http = resp as? HTTPURLResponse
                guard http?.statusCode == 200, let obj = try? JSONSerialization.jsonObject(with: data) else {
                    statusMessage = "网关 \(hostLabel(gateway)) 返回 HTTP \(http?.statusCode ?? 0)"
                    continue
                }
                if let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   parsed["result_code"] as? String == "auth_failed" {
                    statusMessage = "网关 \(hostLabel(gateway)) 鉴权失败：\(parsed["display_msg"] as? String ?? "未知")"
                    continue
                }
                let parsed = Self.parsePosts(from: obj)
                if !parsed.isEmpty {
                    posts = parsed
                    statusMessage = nil
                    lastFetchedAt = Date()
                    UserDefaults.standard.set(gateway, forKey: Self.hitGatewayKey)
                    saveCache()
                    NIOService.shared.appendLog(NIOFetchLogEntry(
                        category: "community_feed", level: "info",
                        message: "社区推荐帖拉取成功",
                        detail: "网关 \(hostLabel(gateway)) · \(parsed.count) 张卡片",
                        timestamp: Date(), requestURL: gateway, requestMethod: "GET",
                        requestBody: nil, responsePreview: String(data: data, encoding: .utf8).map { String($0.prefix(400)) },
                        statusCode: http?.statusCode))
                    return
                }
                statusMessage = "网关 \(hostLabel(gateway)) 响应 200 但未解析出卡片"
            } catch {
                statusMessage = "网关 \(hostLabel(gateway)) 网络错误：\(error.localizedDescription)"
            }
        }
        NIOService.shared.appendLog(NIOFetchLogEntry(
            category: "community_feed", level: "warn",
            message: "社区推荐帖全部网关失败",
            detail: statusMessage,
            timestamp: Date(), requestURL: nil, requestMethod: nil,
            requestBody: nil, responsePreview: nil, statusCode: nil))
    }

    // MARK: - 解析（card_list 字段别名容错）

    static func parsePosts(from obj: Any) -> [NIOCommunityPost] {
        var cards: [[String: Any]] = []
        if let data = obj as? [String: Any] {
            let d = (data["data"] as? [String: Any]) ?? data
            for key in ["card_list", "list", "cards", "items", "feed_list"] {
                if let arr = d[key] as? [[String: Any]] { cards = arr; break }
            }
            if cards.isEmpty, let arr = data["data"] as? [[String: Any]] { cards = arr }
        } else if let arr = obj as? [[String: Any]] {
            cards = arr
        }
        return cards.compactMap { parsePost($0) }
    }

    private static func parsePost(_ card: [String: Any]) -> NIOCommunityPost? {
        // 卡片可能是扁平结构或 card_ext 包裹
        let c = (card["card_ext"] as? [String: Any]).map { card.merging($0) { _, new in new } } ?? card
        let id = str(c, ["card_id", "feed_id", "item_id", "id"])
        guard !id.isEmpty else { return nil }
        return NIOCommunityPost(
            id: id,
            title: str(c, ["card_title", "title", "item_name"]),
            summary: str(c, ["card_summary", "summary", "item_description", "description"]),
            authorName: author(c),
            avatarURL: url(c, ["author_avatar", "avatar", "publisher_avatar"]),
            coverURL: url(c, ["item_cover", "cover", "cover_url", "image_url", "card_image"]),
            likeCount: int(c, ["card_likeCount", "like_count", "likeCount"]),
            commentCount: int(c, ["card_commentCount", "comment_count", "commentCount"]),
            viewCount: int(c, ["card_showViewNumber", "view_count", "viewCount"]),
            cardType: str(c, ["card_type", "card_resourceType", "resource_type", "feed_type"]),
            shareLink: str(c, ["card_share_link_v2", "share_link", "url"]).isEmpty
                ? nil : str(c, ["card_share_link_v2", "share_link", "url"]),
            recommendReason: str(c, ["card_recommendationReason", "recommendation_reason"]))
    }

    private static func str(_ dict: [String: Any], _ keys: [String]) -> String {
        for k in keys {
            if let v = dict[k] as? String, !v.isEmpty { return v }
            if let n = dict[k] as? NSNumber { return n.stringValue }
        }
        return ""
    }

    private static func int(_ dict: [String: Any], _ keys: [String]) -> Int {
        for k in keys {
            if let n = dict[k] as? Int { return n }
            if let n = dict[k] as? NSNumber { return n.intValue }
            if let s = dict[k] as? String, let v = Int(s) { return v }
        }
        return 0
    }

    private static func author(_ dict: [String: Any]) -> String {
        if let pub = dict["card_publisher"] as? [String: Any] {
            return str(pub, ["nickname", "name", "user_name"])
        }
        return str(dict, ["author_name", "nickname", "publisher_name", "user_name"])
    }

    private static func url(_ dict: [String: Any], _ keys: [String]) -> URL? {
        let s = str(dict, keys)
        return s.isEmpty ? nil : URL(string: s)
    }

    // MARK: - 缓存（跨启动保留上次成功 feed，离线也可浏览）

    private func saveCache() {
        struct Cache: Codable { let savedAt: Date; let posts: [NIOCommunityPost] }
        guard let data = try? JSONEncoder().encode(Cache(savedAt: Date(), posts: posts)) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    private func loadCache() {
        struct Cache: Codable { let savedAt: Date; let posts: [NIOCommunityPost] }
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        posts = cache.posts
        lastFetchedAt = cache.savedAt
    }

    private func hostLabel(_ gateway: String) -> String {
        guard let c = URLComponents(string: gateway), let host = c.host else { return gateway }
        let moat = c.path.contains("/moat/") ? " (moat)" : ""
        return host + moat
    }
}
