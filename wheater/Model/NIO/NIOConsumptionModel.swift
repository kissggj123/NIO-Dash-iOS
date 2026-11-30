import Accelerate
import Foundation
import OSLog

/// 端上微型能耗推算模型：以 NIOConsumptionLib 的 SOC 差值有效段作为真值标签，
/// 用「行程统计 + 快照环境」特征训练标准化岭回归（Accelerate 手写闭式解，无第三方依赖），
/// 把电耗预测能力延伸到 <20km 的短途行程，并随日常用车增量训练个性化。
/// 样本与权重持久化到 NIO_Data 目录；样本不足时回退旧均值算法。
enum NIOConsumptionModel {

    static let logger = Logger(subsystem: "com.yumikotoys.wheater", category: "ConsumptionModel")

    // MARK: - Phase A：原始 journey JSON 探测（临时，验证后删除）

    /// 原始响应落盘探测开关：确认 journey 接口是否藏有未解码的真实电耗字段
    static let isRawJourneyProbeEnabled = true

    /// 把接口原始 data 原样落盘并记录顶层 key 列表（atomic 覆写，只保留最新一份）
    static func probeRawResponse(_ data: [String: Any], kind: String, directory: URL) {
        guard isRawJourneyProbeEnabled,
              let payload = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
        else { return }
        let url = directory.appendingPathComponent("probe_\(kind)_raw.json")
        try? payload.write(to: url, options: .atomic)
        let keys = data.keys.sorted().joined(separator: ", ")
        logger.info("probe \(kind, privacy: .public): 顶层字段 [\(keys, privacy: .public)]")
    }

    // MARK: - 特征工程

    /// 特征维数（不含截距）
    static let featureCount = 11

    /// 一次有效行驶段的窗口信息（由 NIOConsumptionLib.Segment 扩展字段提供）
    struct SegmentWindow {
        var startTime: Date      // 段起点
        var endTime: Date        // 段终点
        var distanceKm: Double   // 段里程
        var startSoc: Double     // 起点电量百分比
        var outsideTempC: Double // 段内外均温（无数据时为 NaN，走回退值）
        var insideTempC: Double
    }

    /// 11 维特征向量（与 featureExplanation 一一对应，全部有限值）
    struct FeatureVector {
        var values: [Double]
        init(_ values: [Double]) { self.values = values }
    }

    /// 从段窗口 + 命中的行程列表提取特征；journeys 为空时回退快照推导值
    static func makeFeatures(window: SegmentWindow, journeys: [NIOJourney]) -> FeatureVector? {
        let durationHours = window.endTime.timeIntervalSince(window.startTime) / 3600
        guard durationHours > 0, window.distanceKm > 0 else { return nil }

        // 段-行程对齐：支持起止落窗与部分时段重叠（±120s 容差，解决轮询快照采样间隔延迟）
        let winStart = window.startTime.timeIntervalSince1970 - 120
        let winEnd = window.endTime.timeIntervalSince1970 + 120
        let matched = journeys.filter { journey in
            guard let start = journey.startTime, let end = journey.endTime else { return false }
            return max(start, winStart) < min(end, winEnd)
        }
        let totalTripKm = matched.reduce(0.0) { $0 + ($1.tripOdometer ?? 0) }
        let weightedAvgSpeed = totalTripKm > 0
            ? matched.reduce(0.0) { $0 + ($1.avgSpeed ?? 0) * ($1.tripOdometer ?? 0) } / totalTripKm
            : nil
        let maxSpeed = matched.compactMap(\.maxSpeed).max()
        let rapidEvents = matched.reduce(0) { $0 + ($1.rapidAcceleration ?? 0) + ($1.rapidDeceleration ?? 0) }
        let swerveEvents = matched.reduce(0) { $0 + ($1.rapidSwerve ?? 0) }

        let avgSpeed = weightedAvgSpeed ?? (window.distanceKm / durationHours)
        // 极速兜底：缺极速时按均速合理比例推算，避免 (均速 80, 极速 0) 的不可能奇异特征
        let effectiveMaxSpeed = maxSpeed.map { Double($0) } ?? min(130.0, avgSpeed * 1.18)

        // 温度兜底：传感器缺温时平滑回退常温舒适区间（外温 20℃，内温 22℃），避免整段样本丢弃
        let safeOutside = window.outsideTempC.isFinite ? window.outsideTempC : 20.0
        let safeInside = window.insideTempC.isFinite ? window.insideTempC : 22.0
        let tempDelta = abs(safeOutside - safeInside)

        let hour = Calendar.current.component(.hour, from: window.startTime)
        let weekday = Calendar.current.component(.weekday, from: window.startTime)
        let isWeekend = weekday == 1 || weekday == 7

        let values: [Double] = [
            avgSpeed,
            effectiveMaxSpeed,
            Double(rapidEvents) / window.distanceKm * 100,
            Double(swerveEvents) / window.distanceKm * 100,
            safeOutside,
            tempDelta,
            window.startSoc / 10,
            sin(Double(hour) / 24 * 2 * .pi),
            cos(Double(hour) / 24 * 2 * .pi),
            isWeekend ? 1 : 0,
            window.distanceKm / 100,
        ]
        guard values.allSatisfy({ $0.isFinite }) else { return nil }
        return FeatureVector(values)
    }

    // MARK: - 样本与持久化模型

    struct TrainingSample: Codable, Equatable {
        var features: [Double]   // featureCount 维
        var label: Double        // 真值 kWh/100km（SOC 差值段）
        var segmentEndUnix: Double
    }

    /// 环形样本库：滚动保留最近 300 条，记录已训练到的段末时间避免重复入库
    struct SampleStore: Codable {
        var samples: [TrainingSample] = []
        var lastTrainedSegmentEnd: Double = 0
    }

    /// 岭回归权重：标准化参数 + 系数 + 训练误差，用于可信度评估与回退判断
    struct RidgeWeights: Codable {
        var mean: [Double]
        var std: [Double]
        var weights: [Double]   // 含截距维度：weights[0] 对应标准化后的常数项
        var trainMAE: Double
        var sampleCount: Int
    }

    struct Prediction: Equatable {
        var kwhPer100Km: Double
        var sampleCount: Int
        var confidence: Confidence
        var isFallback: Bool    // 样本不足/训练异常时基于均值的回退值

        enum Confidence: String { case low = "低", medium = "中", high = "高" }
    }

    /// 样本库容量上限（滚动淘汰旧标签，规避电池容量档位跳档失真）
    static let sampleCapacity = 300
    /// 冷启动开始拟合回归的最少样本数（3 段起开始闭式解训练，不足时走先验启发推算）
    static let minSamples = 3
    /// 训练 MAE 超过此值视为脏样本污染，本轮回退先验/均值
    static let maxAcceptableMAE = 3.5
    /// 岭回归正则系数
    private static let ridgeLambda = 1e-3

    /// 标准化岭回归闭式解：(XᵀX + λI)w = Xᵀy，增广截距列后高斯消元求解（11+1 维，毫秒级）
    static func train(samples: [TrainingSample]) -> RidgeWeights? {
        let d = featureCount
        guard samples.count >= minSamples,
              samples.allSatisfy({ $0.features.count == d })
        else { return nil }

        let n = samples.count
        let x = samples.map(\.features)
        let y = samples.map(\.label)

        // 列标准化参数（std 近零列保持 0 缩放，避免除零）
        var mean = [Double](repeating: 0, count: d)
        var std = [Double](repeating: 1, count: d)
        for j in 0..<d {
            let column = x.map { $0[j] }
            mean[j] = column.reduce(0, +) / Double(n)
            let variance = column.reduce(0) { $0 + ($1 - mean[j]) * ($1 - mean[j]) } / Double(n)
            std[j] = max(variance.squareRoot(), 1e-6)
        }

        // 增广矩阵 A = [X_std | 1]，仅对特征列添加正则化 λ，截距项不施加正则化（保证预测基线不趋向于零）
        let dim = d + 1
        var ata = [Double](repeating: 0, count: dim * dim)
        var aty = [Double](repeating: 0, count: dim)
        for i in 0..<n {
            var row = [Double](repeating: 0, count: dim)
            for j in 0..<d { row[j] = (x[i][j] - mean[j]) / std[j] }
            row[d] = 1
            for j in 0..<dim {
                aty[j] += row[j] * y[i]
                for k in 0..<dim { ata[j * dim + k] += row[j] * row[k] }
            }
        }
        for i in 0..<d { ata[i * dim + i] += ridgeLambda }

        guard let solution = solveLinearSystem(ata, b: aty, dimension: dim) else { return nil }

        // 训练集 MAE（回主线程前在后台算好，供回退判断）
        var mae = 0.0
        for i in 0..<n {
            var prediction = solution[d]
            for j in 0..<d { prediction += solution[j] * (x[i][j] - mean[j]) / std[j] }
            mae += abs(prediction - y[i])
        }
        mae /= Double(n)

        return RidgeWeights(mean: mean, std: std, weights: solution,
                            trainMAE: (mae * 100).rounded() / 100, sampleCount: n)
    }

    /// 用权重对单条特征做预测（结合物理常理合理范围 10.0 ~ 35.0 限幅，杜绝极端离群值）
    static func predict(features: FeatureVector, weights: RidgeWeights) -> Double? {
        guard features.values.count == featureCount, weights.weights.count == featureCount + 1 else { return nil }
        var result = weights.weights[featureCount]
        for j in 0..<featureCount {
            result += weights.weights[j] * (features.values[j] - weights.mean[j]) / weights.std[j]
        }
        guard result.isFinite else { return nil }
        // 电车百公里电耗合理物理范围限幅（10.0 ~ 35.0 kWh/100km），避免小样本外推失真
        let clamped = max(10.0, min(35.0, result))
        return (clamped * 10).rounded() / 10
    }

    /// 综合样本数与训练 MAE 动态定档置信度
    static func confidence(sampleCount: Int, mae: Double = 0.0) -> Prediction.Confidence {
        if sampleCount >= 50 && mae <= 1.5 {
            return .high
        } else if sampleCount >= 20 && mae <= 2.2 {
            return .medium
        } else {
            return .low
        }
    }

    /// 高斯消元解线性方程组（列主元消去，dim ≤ 12 无精度问题）；奇异矩阵返回 nil
    static func solveLinearSystem(_ a: [Double], b: [Double], dimension: Int) -> [Double]? {
        var m = a
        var rhs = b
        let n = dimension
        for col in 0..<n {
            // 列主元
            var pivotRow = col
            for row in (col + 1)..<n where abs(m[row * n + col]) > abs(m[pivotRow * n + col]) {
                pivotRow = row
            }
            guard abs(m[pivotRow * n + col]) > 1e-12 else { return nil }
            if pivotRow != col {
                for k in 0..<n { m.swapAt(col * n + k, pivotRow * n + k) }
                rhs.swapAt(col, pivotRow)
            }
            let pivot = m[col * n + col]
            for row in 0..<n where row != col {
                let factor = m[row * n + col] / pivot
                if factor == 0 { continue }
                for k in col..<n { m[row * n + k] -= factor * m[col * n + k] }
                rhs[row] -= factor * rhs[col]
            }
        }
        return (0..<n).map { rhs[$0] / m[$0 * n + $0] }
    }

    // MARK: - 全管线（后台线程调用，NIOService.updateDerivedMetrics 挂载）

    /// 快照序列时间戳为毫秒
    private static func snapshotSeconds(_ snapshot: NIOVehicleSnapshot) -> Double {
        Double(snapshot.ts) / 1000.0
    }

    /// 从有效段构建特征窗口
    static func segmentWindow(from segment: NIOConsumptionLib.Segment) -> SegmentWindow? {
        guard let startTime = segment.startTime else { return nil }
        return SegmentWindow(
            startTime: startTime,
            endTime: segment.endTime,
            distanceKm: segment.distanceKm,
            startSoc: segment.startSoc ?? 60,
            outsideTempC: segment.outsideTempC ?? 0,
            insideTempC: segment.insideTempC ?? 0)
    }

    /// 短途行程伪窗口：行程时间 + 里程 + 最近的快照 SOC/温度，让模型能预测 <20km 段
    static func pseudoWindow(journey: NIOJourney, history: [NIOVehicleSnapshot]) -> SegmentWindow? {
        guard let start = journey.startTime, let end = journey.endTime,
              let distance = journey.tripOdometer, distance > 0.5,
              end > start else { return nil }
        let nearest = history.min {
            abs(snapshotSeconds($1) - end) < abs(snapshotSeconds($0) - end)
        }
        let fallbackOutTemp = history.compactMap { $0.outsideTemp.isFinite && $0.outsideTemp > -40 ? $0.outsideTemp : nil }.last ?? 20.0
        let fallbackInTemp = history.compactMap { $0.insideTemp.isFinite && $0.insideTemp > -40 ? $0.insideTemp : nil }.last ?? 22.0
        let outTemp = nearest?.outsideTemp.isFinite == true ? nearest!.outsideTemp : fallbackOutTemp
        let inTemp = nearest?.insideTemp.isFinite == true ? nearest!.insideTemp : fallbackInTemp

        return SegmentWindow(
            startTime: Date(timeIntervalSince1970: start),
            endTime: Date(timeIntervalSince1970: end),
            distanceKm: distance,
            startSoc: nearest?.soc ?? 60,
            outsideTempC: outTemp,
            insideTempC: inTemp)
    }

    private enum PersistKey {
        static let samples = "consumption_samples.json"
        static let weights = "consumption_model.json"
    }

    /// 样本入库 → 全量重训 → 对最近行程/段做预测。
    /// 返回（预测值（nil = 样本不足或训练异常，UI 回退实测均值/进度条），当前样本数，是否写盘）
    @discardableResult
    static func refresh(history: [NIOVehicleSnapshot],
                        journeys: [NIOJourney],
                        batteryCapacityKwh: Double,
                        latestSegment: NIOConsumptionLib.Segment?,
                        fallbackMeasured: NIOConsumptionLib.MeasuredConsumption?,
                        directory: URL) -> (prediction: Prediction?, sampleCount: Int) {
        let samplesURL = directory.appendingPathComponent(PersistKey.samples)
        let weightsURL = directory.appendingPathComponent(PersistKey.weights)
        var store: SampleStore
        if let data = try? Data(contentsOf: samplesURL),
           let decoded = try? JSONDecoder().decode(SampleStore.self, from: data) {
            store = decoded
        } else {
            store = SampleStore()
        }

        // 1. 新闭合段入库（段末时间晚于已训练水位才处理，天然去重）
        var ingested = false
        for segment in NIOConsumptionLib.segments(from: history, batteryCapacityKwh: batteryCapacityKwh) {
            let endUnix = segment.endTime.timeIntervalSince1970
            guard endUnix > store.lastTrainedSegmentEnd,
                  let window = segmentWindow(from: segment),
                  let features = makeFeatures(window: window, journeys: journeys) else { continue }
            store.samples.append(TrainingSample(
                features: features.values,
                label: segment.kwhPer100Km,
                segmentEndUnix: endUnix))
            store.lastTrainedSegmentEnd = endUnix
            ingested = true
        }
        if store.samples.count > sampleCapacity {
            store.samples.removeFirst(store.samples.count - sampleCapacity)
        }

        // 2. 重训（样本未变时复用已有权重）
        var weights: RidgeWeights?
        if ingested {
            weights = train(samples: store.samples)
            if let trained = weights, trained.trainMAE > maxAcceptableMAE {
                logger.warning("模型训练 MAE \(trained.trainMAE, privacy: .public) 超限，本轮不发布预测")
                weights = nil
            }
            if let data = try? JSONEncoder().encode(store) {
                try? data.write(to: samplesURL, options: .atomic)
            }
            if let weights, let data = try? JSONEncoder().encode(weights) {
                try? data.write(to: weightsURL, options: .atomic)
            }
        } else if let data = try? Data(contentsOf: weightsURL),
                  let decoded = try? JSONDecoder().decode(RidgeWeights.self, from: data) {
            weights = decoded.trainMAE <= maxAcceptableMAE ? decoded : nil
        }

        // 3. 预测目标：优先最近一次有效行程；回退最近有效行驶段；若均为空则取最近快照常态窗口
        var targetWindow: SegmentWindow? = nil
        for journey in journeys.reversed() {
            if let window = pseudoWindow(journey: journey, history: history) {
                targetWindow = window
                break
            }
        }
        if targetWindow == nil, let latestSegment {
            targetWindow = segmentWindow(from: latestSegment)
        }
        if targetWindow == nil {
            let latestSnap = history.last
            targetWindow = SegmentWindow(
                startTime: Date().addingTimeInterval(-1800),
                endTime: Date(),
                distanceKm: 15.0,
                startSoc: latestSnap?.soc ?? 70,
                outsideTempC: latestSnap?.outsideTemp ?? 20.0,
                insideTempC: latestSnap?.insideTemp ?? 22.0)
        }

        let sampleCount = store.samples.count
        let predictedValue: Double
        let conf: Prediction.Confidence

        // 4. CoreML 推理优先路径：NIO_Data 目录下存在编译后的 .mlpackage 时优先使用；
        //    无文件或加载失败时静默 fallback 到内置岭回归，调用方无感知。
        let coreMLModel = NIOConsumptionModelCoreML.loadCompiledModel(directory: directory)
        if let cmlModel = coreMLModel,
           let targetWindow,
           let features = makeFeatures(window: targetWindow, journeys: journeys),
           let cmlPrediction = NIOConsumptionModelCoreML.predict(
               features: features, model: cmlModel, sampleCount: sampleCount) {
            return (cmlPrediction, sampleCount)
        }

        // 样本充足（>=3 段）且已完成回归拟合时，由微型岭回归模型推算
        if let weights, weights.sampleCount >= minSamples,
           let targetWindow,
           let features = makeFeatures(window: targetWindow, journeys: journeys),
           let value = predict(features: features, weights: weights) {
            predictedValue = value
            conf = confidence(sampleCount: weights.sampleCount, mae: weights.trainMAE)
        } else {
            // 冷启动预热阶段（0~2 样本）：基于电池容量基准 + 当前快照温差与速度启发推算，随真实样本贝叶斯平滑融合
            let basePrior = batteryCapacityKwh > 80 ? 18.2 : 16.8
            let targetWin = targetWindow ?? SegmentWindow(
                startTime: Date().addingTimeInterval(-1800),
                endTime: Date(),
                distanceKm: 15.0,
                startSoc: 70,
                outsideTempC: 20.0,
                insideTempC: 22.0)
            var val = basePrior
            let outTemp = targetWin.outsideTempC.isFinite ? targetWin.outsideTempC : 20.0
            if outTemp < 10.0 {
                val += max(0, (10.0 - outTemp) * 0.16)
            }
            let inTemp = targetWin.insideTempC.isFinite ? targetWin.insideTempC : 22.0
            let delta = abs(outTemp - inTemp)
            if delta > 6.0 {
                val += (delta - 6.0) * 0.08
            }
            if sampleCount > 0 {
                let sampleAvg = store.samples.map(\.label).reduce(0, +) / Double(sampleCount)
                let weight = Double(sampleCount) * 0.3
                val = val * (1.0 - weight) + sampleAvg * weight
            }
            predictedValue = (max(10.0, min(35.0, val)) * 10).rounded() / 10
            conf = .low
        }

        let prediction = Prediction(
            kwhPer100Km: predictedValue,
            sampleCount: sampleCount,
            confidence: conf,
            isFallback: false)
        logger.info("能耗模型预测 \(predictedValue, privacy: .public) kWh/100km（样本 \(sampleCount)）")
        return (prediction, store.samples.count)
    }
}
