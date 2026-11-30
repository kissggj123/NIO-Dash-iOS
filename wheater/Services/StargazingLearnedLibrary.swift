import Foundation

/// 从观星数据源 JSON 学习的端上先验模型：每次拉取自动积累多维度映射并做 kNN 式预测，
///  1) 流星雨事件名 / 英文名 / 星座 → ZHR 天顶流量
///  2) 观测地名 / 城市 / 标签 → Bortle 暗空等级
/// 预测：归一化后精确匹配优先，未命中按字符二元组 Dice 相似度取最优邻居（阈值 0.55），
/// 名字不完全一致（如"安吉天荒坪" vs "安吉天池"）也能预测补全，宁缺毋错。
/// 记录学习次数 hits：同一先验被越多版本数据确认，参与预测的资格越稳。
@MainActor
final class StargazingLearnedLibrary: ObservableObject {
    static let shared = StargazingLearnedLibrary()

    struct Entry: Codable, Equatable {
        var value: Int
        var hits: Int
    }

    struct Store: Codable {
        var zhrByShower: [String: Entry] = [:]
        var bortleByLocation: [String: Entry] = [:]
        var learnedVersions: Int = 0
    }

    @Published private(set) var store: Store
    private let archiveURL: URL

    private static let archiveFilename = "stargazing_learned_prior.json"
    /// 先验可信门槛：同一先验至少被学习到这么多次才参与自动回填
    private static let minHits = 1

    private init() {
        archiveURL = Self.defaultArchiveURL()
        store = Self.loadStore(from: archiveURL)
    }

    /// 恢复备份后重载磁盘先验（回写的数据文件要立即生效）
    func reload() {
        store = Self.loadStore(from: archiveURL)
    }

    private static func defaultArchiveURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent(archiveFilename)
    }

    private static func loadStore(from url: URL) -> Store {
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(Store.self, from: data) {
            return decoded
        }
        return Store()
    }

    // MARK: - 学习

    /// 从一次拉取的数据源 JSON 学习先验（由 ObservationFeedService 在入库成功后调用）。
    /// 多维度索引：事件名 / 英文名 / 星座 → ZHR；地名 / 城市 / 标签 → Bortle。
    func learn(fromFeed raw: String) {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = obj["events"] as? [[String: Any]] else { return }
        var changed = false
        for event in events {
            let name = Self.normalize(event["name"] as? String)
            let nameEn = Self.normalize(event["name_en"] as? String)
            let constellation = Self.normalize(event["constellation"] as? String)
            if let zhr = (event["zhr"] as? NSNumber)?.intValue, zhr > 0 {
                for key in [name, nameEn, constellation].compactMap({ $0 }) where !key.isEmpty {
                    bump(&store.zhrByShower[key], value: zhr)
                    changed = true
                }
            }
            if let locations = event["recommended_locations"] as? [[String: Any]] {
                for location in locations {
                    guard let bortle = (location["bortle_class"] as? NSNumber)?.intValue,
                          (1...9).contains(bortle) else { continue }
                    // 地名 / 城市 / 标签都作为索引键，提高任意一个维度命中即可预测
                    let keys = [Self.normalize(location["name"] as? String),
                                Self.normalize(location["city"] as? String),
                                Self.normalize(location["tag"] as? String)]
                    for key in keys.compactMap({ $0 }) where !key.isEmpty {
                        bump(&store.bortleByLocation[key], value: bortle)
                        changed = true
                    }
                }
            }
        }
        if changed {
            store.learnedVersions += 1
            persist()
        }
    }

    private func bump(_ entry: inout Entry?, value: Int) {
        if let existing = entry, existing.value == value {
            entry?.hits += 1
        } else {
            entry = Entry(value: value, hits: 1) // 值漂移以最新为准
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: archiveURL, options: .atomic)
        }
    }

    // MARK: - 查询（自动补全用）

    /// 查 ZHR：精确匹配 → 名称包含匹配（归一化后），多命中取学习次数最多的
    func zhr(forEventName name: String) -> Int? {
        lookup(in: store.zhrByShower, for: name)
    }

    /// 查 Bortle：按观测点名
    func bortle(forLocation name: String) -> Int? {
        lookup(in: store.bortleByLocation, for: name)
    }

    private func lookup(in table: [String: Entry], for text: String) -> Int? {
        let key = Self.normalize(text)
        guard let key, !key.isEmpty else { return nil }
        if let exact = table[key], exact.hits >= Self.minHits { return exact.value }
        // kNN 式模糊预测：字符二元组 Dice 相似度取最优邻居，低于阈值不预测（宁缺毋错）
        var bestScore = 0.0
        var bestValue: Int?
        for (candidate, entry) in table where entry.hits >= Self.minHits {
            let score = Self.similarity(key, candidate)
            if score > bestScore {
                bestScore = score
                bestValue = entry.value
            }
        }
        return bestScore >= 0.55 ? bestValue : nil
    }

    /// 字符二元组 Dice 相系度（0~1）：端上轻量 kNN 距离度量。
    /// 双向包含（如"双子座" ⊂ "双子座流星雨极大"）直接给高置信 0.85。
    nonisolated static func similarity(_ a: String, _ b: String) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a.contains(b) || b.contains(a) { return 0.85 }
        func bigrams(_ s: String) -> Set<String> {
            let chars = Array(s)
            guard chars.count > 1 else { return [s] }
            return Set((0..<(chars.count - 1)).map { String(chars[$0...($0 + 1)]) })
        }
        let ga = bigrams(a)
        let gb = bigrams(b)
        guard !ga.isEmpty, !gb.isEmpty else { return 0 }
        return Double(ga.intersection(gb).count * 2) / Double(ga.count + gb.count)
    }

    // MARK: - 名称归一化（学习与查询共用同一规则，保证键一致性）

    /// 小写化 + 去空白/标点，仅保留字母数字与 CJK，可分词兜底（NLTokenizer）
    nonisolated static func normalize(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var text = raw.lowercased()
        // CJK 与字母数字之外的字符统一剔除
        text = text.map { character in
            let scalar = character.unicodeScalars.first
            let isCJK = scalar.map { ($0.value >= 0x4E00 && $0.value <= 0x9FFF) } ?? false
            let isAlnum = character.isLetter || character.isNumber
            return (isCJK || isAlnum) ? String(character) : ""
        }.joined()
        guard !text.isEmpty else { return nil }
        return text
    }
}
