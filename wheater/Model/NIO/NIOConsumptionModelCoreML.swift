import CoreML
import Foundation
import OSLog

/// Core ML 推理桥：编译后的 .mlmodel 存放于 NIO_Data 目录时优先用 CoreML 推理，
/// 否则无缝 fallback 到内置岭回归实现，调用方零感知。
///
/// 工作流程
/// --------
/// 1. （开发者）从设备/模拟器沙盒导出 consumption_model.json
/// 2. 运行 `python3 tools/export_coreml.py --input consumption_model.json`
/// 3. 把生成的 NIOConsumptionModel.mlpackage 复制回设备 NIO_Data 目录
///    （模拟器可直接拖入 Finder 对应的 Documents/NIO_Data/）
/// 4. App 下次启动后 refreshWithCoreML() 自动检测并加载
///
/// 权重导出（供 Python 工具读取）
/// --------------------------------
/// 调用 NIOConsumptionModelCoreML.exportWeightsForPython(directory:)
/// 把 coreml_export.json 写到 NIO_Data 目录，Python 工具即可直接读取。
enum NIOConsumptionModelCoreML {

    private static let logger = Logger(
        subsystem: "com.yumikotoys.wheater", category: "ConsumptionModelCoreML")

    // MARK: - 文件名约定

    /// Python 工具生成的编译前 mlpackage（放到 NIO_Data 后 App 自动编译）
    static let mlpackageName = "NIOConsumptionModel.mlpackage"
    /// App 编译后的 .mlmodelc（由 compiledModelURL 管理）
    static let compiledName  = "NIOConsumptionModel.mlmodelc"
    /// Python 工具读取的权重导出文件
    static let exportName    = "coreml_export.json"

    // MARK: - 编译 & 加载

    /// 尝试编译 NIO_Data 中的 .mlpackage 并返回可用的 MLModel；
    /// 编译结果缓存为 .mlmodelc，避免重复编译。
    /// - Returns: MLModel 实例，如文件不存在或编译失败则返回 nil（静默 fallback）
    static func loadCompiledModel(directory: URL) -> MLModel? {
        let packageURL  = directory.appendingPathComponent(mlpackageName)
        let compiledURL = directory.appendingPathComponent(compiledName)

        // 如果 .mlpackage 不存在直接跳过，不输出错误（正常使用路径）
        guard FileManager.default.fileExists(atPath: packageURL.path) else {
            return nil
        }

        // 检查是否需要重新编译（.mlpackage 比 .mlmodelc 新时重编译）
        let needsCompile: Bool
        if FileManager.default.fileExists(atPath: compiledURL.path),
           let packageDate  = modificationDate(of: packageURL),
           let compiledDate = modificationDate(of: compiledURL) {
            needsCompile = packageDate > compiledDate
        } else {
            needsCompile = true
        }

        let targetURL: URL
        if needsCompile {
            do {
                let tempURL = try MLModel.compileModel(at: packageURL)
                // compileModel 把产物写到系统临时目录，移到 NIO_Data 旁边
                if FileManager.default.fileExists(atPath: compiledURL.path) {
                    try FileManager.default.removeItem(at: compiledURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: compiledURL)
                logger.info("CoreML 模型编译完成 → \(compiledURL.lastPathComponent, privacy: .public)")
                targetURL = compiledURL
            } catch {
                logger.error("CoreML 编译失败：\(error.localizedDescription, privacy: .public)")
                return nil
            }
        } else {
            targetURL = compiledURL
        }

        do {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly  // 线性回归用 CPU 足够，避免 GPU 调度延迟
            let model = try MLModel(contentsOf: targetURL, configuration: config)
            logger.info("CoreML 推理模型已加载（\(mlpackageName, privacy: .public)）")
            return model
        } catch {
            logger.error("CoreML 加载失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - CoreML 推理

    /// 用 CoreML 模型预测，特征顺序与 NIOConsumptionModel.makeFeatures() 一致
    static func predict(features: NIOConsumptionModel.FeatureVector,
                        model: MLModel,
                        sampleCount: Int) -> NIOConsumptionModel.Prediction? {
        guard features.values.count == NIOConsumptionModel.featureCount else { return nil }

        let featureNames = [
            "avg_speed", "max_speed", "rapid_events_per100", "swerve_per100",
            "outside_temp", "temp_delta", "start_soc_div10",
            "time_sin", "time_cos", "is_weekend", "distance_div100",
        ]
        var dict = [String: MLFeatureValue]()
        for (name, value) in zip(featureNames, features.values) {
            dict[name] = MLFeatureValue(double: value)
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: dict),
              let result   = try? model.prediction(from: provider),
              let rawValue = result.featureValue(for: "kwhPer100Km")?.doubleValue,
              rawValue.isFinite else {
            return nil
        }

        let clamped = max(10.0, min(35.0, rawValue))
        let rounded = (clamped * 10).rounded() / 10
        let conf    = NIOConsumptionModel.confidence(sampleCount: sampleCount)
        logger.info("CoreML 预测 \(rounded, privacy: .public) kWh/100km（样本 \(sampleCount)）")

        return NIOConsumptionModel.Prediction(
            kwhPer100Km: rounded,
            sampleCount: sampleCount,
            confidence:  conf,
            isFallback:  false)
    }

    // MARK: - 权重导出（供 Python 工具）

    /// 把当前 consumption_model.json 的权重以 Python 工具期望的格式
    /// 附加元数据后写到 coreml_export.json，同目录下 Python 脚本直接可用。
    static func exportWeightsForPython(directory: URL) {
        let weightsURL = directory.appendingPathComponent("consumption_model.json")
        let exportURL  = directory.appendingPathComponent(exportName)

        guard let data    = try? Data(contentsOf: weightsURL),
              var weights = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            logger.warning("exportWeightsForPython: 找不到 consumption_model.json")
            return
        }

        weights["featureNames"] = [
            "avg_speed", "max_speed", "rapid_events_per100", "swerve_per100",
            "outside_temp", "temp_delta", "start_soc_div10",
            "time_sin", "time_cos", "is_weekend", "distance_div100",
        ]
        weights["outputName"]  = "kwhPer100Km"
        weights["exportedAt"]  = ISO8601DateFormatter().string(from: Date())

        guard let out = try? JSONSerialization.data(
            withJSONObject: weights, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? out.write(to: exportURL, options: .atomic)
        logger.info("权重已导出至 \(exportURL.path, privacy: .public)")
    }

    // MARK: - Helpers

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
