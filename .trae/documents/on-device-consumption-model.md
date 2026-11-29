# 能耗评分重构：行程真实数据 + 端上微型模型

## Context

现有能耗"近期实测"算法（`NIOConsumptionLib`，wheater/Model/NIO/NIOVehicleLib.swift L2173-2272）依赖 history 快照 SOC 差值切分 ≥20km 纯行驶段，短途行程全部浪费、且均值不随驾驶风格变化而个性化。用户要求移除现有均值算法的呈现逻辑，改为"行程真实数据 + 端上微型模型"推算，并内置极小模型随使用增量训练。

已确认的关键事实：
- 行程模型 `NIOJourney`（NIOModels.swift L995-1065）解码字段无任何电耗字段，原始 JSON 是否含未解码能耗字段需探测确认（用户已同意先探测）。
- App 只保留最近一次 journey → 历史段无法回溯对齐，样本库采用"渐进积累"：每个新闭合段产生时即采集特征入库，个性化随使用天数提升。
- 项目无 Core ML 依赖；无测试 target。

用户决策：① 先探测原始 JSON；② 选端上微型模型（Accelerate 手写岭回归，不引第三方）。

## 方案总览

- 标签：`NIOConsumptionLib.segments` 的有效段 kWh/100km（真值可靠，保留作回退与基线，不删除）。
- 模型：标准化岭回归闭式解 `(XᵀX+λI)w=Xᵀy`（λ=1e-3，Accelerate vDSP），11 维特征 + 截距。增量训练 = 追加样本 + 全量重训（<1ms）。不用 MLP（几十~几百样本下易过拟合）。
- 冷启动：样本 <8 段回退旧均值/进度条；≥8 显示模型预测，置信度 8~19 低 / 20~59 中 / ≥60 高；trainMAE>3.0 回退均值防脏样本。

## 新文件 `wheater/Model/NIO/NIOConsumptionModel.swift`

```
NIOConsumptionModel (enum 门面)
├── isRawJourneyProbeEnabled        // Phase A 探测开关
├── probeRawResponse(...)           // 原始 JSON 落盘
├── makeFeatures(segment:journeys:history:) -> FeatureVector?
├── train(samples:) -> RidgeWeights?
└── predict(features:weights:) -> Double?

struct FeatureVector         // 11 维 + 标准化
struct TrainingSample: Codable  // 特征 + 标签 + 时间戳
struct SampleStore: Codable     // 环形 ≤300 条 + lastTrainedSegmentEnd，存 consumption_samples.json
struct RidgeWeights: Codable    // mean/std + w/b + trainMAE + sampleCount，存 consumption_model.json
struct Prediction               // kwhPer100Km + sampleCount + confidence + isFallback
```

OSLog：`Logger(subsystem: "com.yumikotoys.wheater", category: "ConsumptionModel")`。

## 特征（11 维）

| # | 特征 | 来源 | 缺失回退 |
|---|---|---|---|
| 1 | 里程加权均速 | journeys | 里程差÷窗口时长 |
| 2 | maxSpeed | journeys | 0 |
| 3 | 急加/减速 次/100km | journeys | 0 |
| 4 | 急变道 次/100km | journeys | 0 |
| 5 | 段内外均温 | 快照时间加权 | — |
| 6 | 内外温差绝对值 | 快照 | — |
| 7 | 起点 SOC ÷10 | 快照 | — |
| 8/9 | 起始小时 sin/cos | 段起始时间 | — |
| 10 | 是否周末 | 同上 | — |
| 11 | 段里程 ÷100 | 快照里程差 | — |

段-行程对齐：窗口 `[anchor.ts, snap.ts]`（毫秒→秒），journey 起止落窗内 ±60s 命中，多条按 tripOdometer 加权；matchedRatio（命中里程÷段里程）作可信度。

## NIOService 改动（wheater/ViewModel/NIOService.swift）

- L138 附近新增 `@Published var consumptionPrediction: Prediction?`
- journeys 环形缓存 `recent_journeys.json`（≤200 条按 tripId 去重）：`fetchTripExtras`（L1862-1899）成功分支 append，`loadPersistedData` 加载
- `updateDerivedMetrics`（L1442-1458）`Task.detached` 块内追加：特征采集 → 样本库更新（`segment.endTime > lastTrainedSegmentEnd` 才追加）→ 重训 → `saveJSONAsync` 持久化 → `MainActor.run` 发布

## 探测（Phase A，随后移除）

`fetchTripExtras` 解码前把两个接口的 `data` 原样写 `probe_journey_merge_raw.json` / `probe_journeys_daily_raw.json` 到 Documents/NIO_Data，appendLog 记录顶层 key 列表。验证结论产出后同一提交内删除探测代码与开关，不留死代码。

## UI 改动（NIOEfficiencyCard，NIODashboardCards.swift L267-425）

- 新增入参 `prediction`；调用点 2 处（IOSNIODashboardView.swift L404、L876）补传 `service.consumptionPrediction`
- 双态：「模型就绪」主值=预测值，Label "模型预测 sparkles"，右侧 `样本 n · 置信度`；「预热中」保持实测均值 + 进度条，文案 `模型预热 x/8 段`（进度 target 由 10 改 8，就绪后隐藏进度条改置信徽标）

## 实施步骤

- **Phase A**：probe 落盘 + 日志 key；构建 + 真机拉取一次查看 probe 文件 → 决策直算 or 模型
- **Phase B**：补全模型文件（特征/SampleStore/岭回归/持久化）；NIOService 接 journeys 缓存与训练钩子，移除 probe
- **Phase C**：NIOEfficiencyCard 双态改造 + 两处调用点传参
- **Phase D**：验证

## 验证

1. `xcodebuild -project YumikoToysRR.xcodeproj -scheme YumikoToysRR -destination 'generic/platform=iOS Simulator' build`
2. 自校验：合成数据 y=2x₁+3x₂+噪声，权重收敛 ±0.1；mock journeys 边界（±60s、跨窗口）走查
3. `#if DEBUG` 设置页隐藏"能耗模型自检"入口：读沙盒 history.json + recent_journeys.json 跑全管线，Logger 输出段数/样本数/trainMAE/逐段"实测 vs 预测"对照
4. 真机跑 2~3 天观察样本积累与置信度升档

## 风险

- history.json 仅 2000 条快照，跨天长段可能截断 → 沿用 24h 上限保护
- 电池容量档位（75/100/150）跳档使旧标签失真 → 环形 300 条天然滚动淘汰
