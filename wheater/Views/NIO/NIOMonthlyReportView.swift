import SwiftUI
import Charts

// MARK: - AI 月报 + 行程成就（移植自官方 App 6.10.5 旅程模块）
//
// 官方实现：旅程首页 AIMonthlyReportButton → AIMonthlyReportPopup（动画弹窗）→
// 月报 H5（rebirth-h5.nio.com/.../journey/monthReport）+ JourneyMilestoneViewController（/api/1/vehicle/journey/milestone）。
// 端上移植策略：月报完全本地生成（基于 journeyHistoryCache / dailyStats / 能耗模型实测均值），
// 成就优先走官方里程碑接口，失败时本地徽章兜底——无 H5 授权依赖，离线可用。

// MARK: - 月度统计计算

struct NIOMonthlyReport: Equatable {
    struct DayDistance: Identifiable, Equatable {
        let day: Int
        let km: Double
        var id: Int { day }
    }

    let year: Int
    let month: Int
    var tripCount: Int = 0
    var totalKm: Double = 0
    var totalMinutes: Int = 0
    var maxSpeed: Double = 0
    var rapidEvents: Int = 0
    var avgSpeed: Double = 0
    var bestTripKm: Double = 0
    var busiestDay: Int?
    var dailyDistances: [DayDistance] = []

    var monthLabel: String { "\(year)年\(month)月" }
    var totalHoursText: String {
        totalMinutes >= 60 ? "\(totalMinutes / 60)小时\(totalMinutes % 60)分钟" : "\(totalMinutes)分钟"
    }
    var avgKmPerTrip: Double { tripCount > 0 ? totalKm / Double(tripCount) : 0 }
}

enum NIOJourneyInsights {
    /// 从环形行程缓存计算指定月份的月报（只统计缓存覆盖到的行程，UI 需说明口径）
    static func monthlyReport(year: Int, month: Int, journeys: [NIOJourney]) -> NIOMonthlyReport {
        let calendar = Calendar.current
        var report = NIOMonthlyReport(year: year, month: month)
        var dayKm: [Int: Double] = [:]

        for journey in journeys {
            guard let start = journey.startTime else { continue }
            let date = Date(timeIntervalSince1970: start)
            let comps = calendar.dateComponents([.year, .month], from: date)
            guard comps.year == year, comps.month == month else { continue }
            let km = (journey.tripOdometer ?? 0) / 1000.0
            report.tripCount += 1
            report.totalKm += km
            report.totalMinutes += journey.durationMinutes ?? 0
            report.maxSpeed = max(report.maxSpeed, journey.maxSpeed ?? 0)
            report.rapidEvents += (journey.rapidAcceleration ?? 0) + (journey.rapidDeceleration ?? 0) + (journey.rapidSwerve ?? 0)
            report.bestTripKm = max(report.bestTripKm, km)
            if km > 0.1 {
                let day = calendar.component(.day, from: date)
                dayKm[day, default: 0] += km
            }
        }
        report.avgSpeed = report.totalMinutes > 0 ? report.totalKm / (Double(report.totalMinutes) / 60.0) : 0
        if let best = dayKm.max(by: { $0.value < $1.value }) { report.busiestDay = best.key }
        let anchor = calendar.date(from: DateComponents(year: year, month: month)) ?? Date()
        let daysInMonth = calendar.range(of: .day, in: .month, for: anchor)?.count ?? 30
        report.dailyDistances = (1...daysInMonth).map { NIOMonthlyReport.DayDistance(day: $0, km: dayKm[$0] ?? 0) }
        return report
    }

    /// 本地成就徽章（官方 JourneyMilestone 同款里程碑梯度，行程里程口径）
    static func localMilestones(totalKm: Double) -> [(name: String, icon: String, target: Double, reached: Bool)] {
        let tiers: [(String, String, Double)] = [
            ("首航", "flag.checkered", 10),
            ("百日同行", "leaf", 100),
            ("千里同行", "1square", 1_000),
            ("万里同行", "10.square", 10_000),
            ("星际旅伴", "moon.stars", 50_000)
        ]
        return tiers.map { (name: $0.0, icon: $0.1, target: $0.2, reached: totalKm >= $0.2) }
    }
}

// MARK: - 月报弹窗视图

struct NIOMonthlyReportView: View {
    @ObservedObject private var service = NIOService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var monthOffset = 0 // 0=当月, -1=上月…
    @State private var milestones: [[String: Any]]?
    @State private var isLoadingMilestones = false

    private var report: NIOMonthlyReport {
        let cal = Calendar.current
        let target = cal.date(byAdding: .month, value: monthOffset, to: Date()) ?? Date()
        let comps = cal.dateComponents([.year, .month], from: target)
        return NIOJourneyInsights.monthlyReport(
            year: comps.year ?? 2026, month: comps.month ?? 1,
            journeys: service.journeysForInsights)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    monthSelector
                    summaryGrid
                    distanceChart
                    if let reason = AIReason.summary(for: report) { aiInsightCard(reason) }
                    milestoneSection
                    Text("口径说明：数据来自端上行程环形缓存（最近 200 条），官方月报为服务端全量口径，本月 trips 不全时数值偏小")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                .padding(16)
            }
            .navigationTitle("AI 月报")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } } }
            .task { await loadMilestones() }
        }
    }

    private var monthSelector: some View {
        HStack {
            Button { monthOffset -= 1 } label: { Image(systemName: "chevron.left") }
            Spacer()
            Text(report.monthLabel).font(.headline)
            Spacer()
            Button { monthOffset += 1 } label: { Image(systemName: "chevron.right") }
                .disabled(monthOffset >= 0)
        }
        .padding(.horizontal, 8)
    }

    private var summaryGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            insightTile("行驶里程", String(format: "%.1f km", report.totalKm), "road.lanes")
            insightTile("出行次数", "\(report.tripCount) 次", "car.fill")
            insightTile("驾驶时长", report.totalHoursText, "clock.fill")
            insightTile("最高车速", String(format: "%.0f km/h", report.maxSpeed), "speedometer")
            insightTile("平均车速", String(format: "%.0f km/h", report.avgSpeed), "gauge.medium")
            insightTile("激烈驾驶", "\(report.rapidEvents) 次", "exclamationmark.triangle.fill")
        }
    }

    private var distanceChart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("每日里程").font(.subheadline.weight(.semibold))
            Chart(report.dailyDistances) { d in
                BarMark(
                    x: .value("日", d.day),
                    y: .value("km", d.km),
                    width: .automatic
                )
                .cornerRadius(2)
                .foregroundStyle(d.km > 0 ? Color.accentColor : Color.secondary.opacity(0.2))
            }
            .frame(height: 130)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func aiInsightCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
            Text(text).font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.accentColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var milestoneSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("行程成就").font(.subheadline.weight(.semibold))
                Spacer()
                if isLoadingMilestones { ProgressView().scaleEffect(0.7) }
                else if milestones != nil {
                    Text("官方里程碑").font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("本地徽章").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let list = milestones, !list.isEmpty {
                ForEach(Array(list.prefix(6).enumerated()), id: \.offset) { _, item in
                    let name = (item["milestone_name"] as? String) ?? (item["name"] as? String) ?? "里程碑"
                    let desc = (item["milestone_desc"] as? String) ?? (item["desc"] as? String) ?? ""
                    HStack {
                        Image(systemName: "medal.fill").foregroundStyle(.yellow)
                        VStack(alignment: .leading) {
                            Text(name).font(.footnote.weight(.medium))
                            if !desc.isEmpty { Text(desc).font(.system(size: 10)).foregroundStyle(.secondary) }
                        }
                        Spacer()
                    }
                }
            } else {
                let total = service.journeysForInsights.reduce(0.0) { $0 + ($1.tripOdometer ?? 0) / 1000.0 }
                let badges = NIOJourneyInsights.localMilestones(totalKm: total)
                Text(String(format: "缓存累计 %.0f km", total))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                        VStack(spacing: 4) {
                            Image(systemName: badge.icon)
                                .font(.system(size: 20))
                                .foregroundStyle(badge.reached ? Color.yellow : Color.secondary.opacity(0.4))
                            Text(badge.name).font(.system(size: 9))
                            Text(badge.reached ? "已达成" : String(format: "%.0f km", badge.target))
                                .font(.system(size: 8))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func insightTile(_ title: String, _ value: String, _ icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(.tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(value).font(.footnote.weight(.semibold))
            }
            Spacer()
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func loadMilestones() async {
        isLoadingMilestones = true
        defer { isLoadingMilestones = false }
        milestones = await service.fetchJourneyMilestones()
    }
}

// MARK: - AI 文案（规则模板生成，本地无网络依赖）

enum AIReason {
    static func summary(for r: NIOMonthlyReport) -> String? {
        guard r.tripCount > 0 else { return "\(r.monthLabel)暂无行程记录，出行后这里会生成专属月度总结。" }
        var parts: [String] = []
        parts.append("\(r.monthLabel)共出行 \(r.tripCount) 次、\(String(format: "%.0f", r.totalKm)) 公里")
        if let day = r.busiestDay { parts.append("\(day) 日最忙碌") }
        if r.avgSpeed > 0 { parts.append(String(format: "平均车速 %.0f km/h", r.avgSpeed)) }
        if r.rapidEvents == 0 { parts.append("全程平稳驾驶，很温柔 👍") }
        else { parts.append("有 \(r.rapidEvents) 次激烈驾驶，注意安全") }
        return parts.joined(separator: "，") + "。"
    }
}
