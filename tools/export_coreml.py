#!/usr/bin/env python3
"""
export_coreml.py — 能耗模型离线训练 / 转换工具（两个方面一起训练）

两个训练来源：
  1) 端上权重  coreml_export.json     —— 端上岭回归已学到的知识（App「导出 CoreML 权重」生成）
  2) 端上样本  consumption_samples.json —— 原始特征+标签样本库（App「导出 CoreML 权重」同目录自动就位）

联合训练策略：
  * 只有权重           → 直接转换为 Core ML Linear Regressor（原行为）
  * 只有样本           → RidgeCV(alpha 网格 + 5 折交叉验证) 离线重训，产出更优权重
  * 两者都给（推荐）   → 样本重训 + 端上权重在样本集上评估，MAE 择优输出；
                         端上权重另作 warm 参考：若重训更差则保留端上知识不覆盖

产物：
  * NIOConsumptionModel.mlpackage           —— Core ML 模型（Xcode 可直接查看）
  * consumption_model_refit.json（重训更优时）—— 可导回 App NIO_Data 目录覆盖 consumption_model.json

用法
----
# 1. 安装依赖（一次性）
pip install coremltools scikit-learn numpy

# 2. 从 App 沙盒 NIO_Data 目录取 coreml_export.json 与 consumption_samples.json
#    （模拟器：~/Library/Developer/CoreSimulator/Devices/<UUID>/data/Containers/Data/Application/<UUID>/Documents/NIO_Data/）

# 3. 联合训练（推荐）
python3 tools/export_coreml.py --input coreml_export.json --samples consumption_samples.json

# 4. 仅转换 / 仅重训
python3 tools/export_coreml.py --input coreml_export.json
python3 tools/export_coreml.py --samples consumption_samples.json

依赖版本（已验证）：coremltools >= 7.0、scikit-learn >= 1.3
"""

import argparse
import json
import sys
from pathlib import Path

try:
    import numpy as np
    import coremltools as ct
    from sklearn.linear_model import Ridge, RidgeCV
except ImportError as e:
    print(f"[ERROR] 缺少依赖：{e}")
    print("请先运行：pip install coremltools scikit-learn numpy")
    sys.exit(1)


FEATURE_NAMES = [
    "avg_speed",           # 平均速度 (km/h)
    "max_speed",           # 最高速度 (km/h)
    "rapid_events_per100", # 急加减速密度 (次/100km)
    "swerve_per100",       # 急转向密度 (次/100km)
    "outside_temp",        # 外部气温 (℃)
    "temp_delta",          # 内外温差 |ΔT| (℃)
    "start_soc_div10",     # 起点 SOC / 10
    "time_sin",            # 时刻 sin(2π·h/24)
    "time_cos",            # 时刻 cos(2π·h/24)
    "is_weekend",          # 是否周末 (0/1)
    "distance_div100",     # 段里程 / 100
]

OUTPUT_NAME = "kwhPer100Km"
ALPHAS = [1e-4, 1e-3, 1e-2, 1e-1, 1.0, 10.0]


def load_json(path: Path) -> dict:
    with open(path) as f:
        return json.load(f)


def load_weights(path: Path) -> dict:
    data = load_json(path)
    required = {"mean", "std", "weights", "trainMAE", "sampleCount"}
    missing = required - data.keys()
    if missing:
        print(f"[ERROR] 权重 JSON 缺少字段：{missing}")
        sys.exit(1)
    return data


def load_samples(path: Path) -> tuple[np.ndarray, np.ndarray]:
    data = load_json(path)
    samples = data.get("samples", [])
    if not samples:
        print("[ERROR] 样本库为空（samples: []）")
        sys.exit(1)
    X = np.array([s["features"] for s in samples], dtype=float)
    y = np.array([s["label"] for s in samples], dtype=float)
    if X.shape[1] != len(FEATURE_NAMES):
        print(f"[ERROR] 特征维数不符：样本 {X.shape[1]} 维，工具期望 {len(FEATURE_NAMES)} 维")
        sys.exit(1)
    return X, y


def weights_to_raw(weights: dict) -> tuple[np.ndarray, float]:
    """标准化空间权重还原为原始特征空间系数与截距。"""
    mean = np.array(weights["mean"])
    std  = np.array(weights["std"])
    w    = np.array(weights["weights"])
    coef = w[:11] / std
    intercept = float(w[11] - np.sum(w[:11] * mean / std))
    return coef, intercept


def raw_to_weights(coef: np.ndarray, intercept: float,
                   mean: np.ndarray, std: np.ndarray, mae: float, n: int) -> dict:
    """原始空间系数 → 端上同构的标准化权重 JSON（可直接覆盖 consumption_model.json）。"""
    w = coef * std
    return {
        "mean": mean.tolist(),
        "std": std.tolist(),
        "weights": w.tolist() + [float(intercept + np.sum(coef * mean))],
        "trainMAE": round(float(mae), 3),
        "sampleCount": int(n),
    }


def eval_weights(weights: dict, X: np.ndarray, y: np.ndarray) -> float:
    coef, intercept = weights_to_raw(weights)
    pred = X @ coef + intercept
    return float(np.mean(np.abs(pred - y)))


def train_on_samples(X: np.ndarray, y: np.ndarray) -> tuple[dict, Ridge, float]:
    """RidgeCV 自动选 alpha + 5 折交叉验证；返回（端上同构权重、模型、CV MAE）。"""
    mean = X.mean(axis=0)
    std = np.maximum(X.std(axis=0), 1e-6)
    Xn = (X - mean) / std
    Xn_aug = np.hstack([Xn, np.ones((Xn.shape[0], 1))])
    cv = RidgeCV(alphas=ALPHAS)
    cv.fit(Xn_aug, y)
    # 5 折 CV MAE（在增广标准化空间用所选 alpha 评估）
    model = Ridge(alpha=cv.alpha_)
    mae = _cv_mae(model, Xn_aug, y)
    # 还原到原始空间，构造与端上同构的权重
    coef_aug = cv.coef_
    coef = coef_aug[:11] / std
    intercept = float(coef_aug[11] - np.sum(coef_aug[:11] * mean / std))
    weights = raw_to_weights(coef, intercept, mean, std, mae, len(y))
    print(f"[训练] RidgeCV alpha={cv.alpha_} · 样本 {len(y)} · 5 折 CV MAE {mae:.3f} kWh/100km")
    return weights, cv, mae


def _cv_mae(model: Ridge, X: np.ndarray, y: np.ndarray, folds: int = 5) -> float:
    n = len(y)
    idx = np.arange(n)
    errors = []
    for fold in range(folds):
        val = idx[fold::folds]
        train = idx[np.isin(idx, val, invert=True)]
        if len(train) < 8 or len(val) == 0:
            continue
        m = Ridge(alpha=model.alpha).fit(X[train], y[train])
        errors.append(np.abs(m.predict(X[val]) - y[val]))
    return float(np.mean(np.concatenate(errors))) if errors else float("inf")


def build_sklearn_model(weights: dict) -> Ridge:
    coef, intercept = weights_to_raw(weights)
    model = Ridge()
    model.coef_ = coef
    model.intercept_ = np.array([intercept])
    model.feature_names_in_ = np.array(FEATURE_NAMES)
    model.n_features_in_ = 11
    return model


def convert_to_coreml(weights: dict, output_path: Path, note: str) -> None:
    sklearn_model = build_sklearn_model(weights)
    cml = ct.converters.sklearn.convert(
        sklearn_model,
        input_features=FEATURE_NAMES,
        output_feature_names=OUTPUT_NAME,
    )
    spec = cml.get_spec()
    desc = spec.description
    desc.metadata.shortDescription = f"NIO 端上微型能耗模型 — 岭回归 (11 维 → kWh/100km) · {note}"
    desc.metadata.author  = "YumikoToysRR-Weather"
    # coremltools 9.x 移除了 version 字段，版本放 userDefined
    desc.metadata.userDefined["version"]   = "1"
    desc.metadata.userDefined["trainMAE"]    = str(weights["trainMAE"])
    desc.metadata.userDefined["sampleCount"] = str(weights["sampleCount"])
    unit_map = {
        "avg_speed": "km/h", "max_speed": "km/h",
        "rapid_events_per100": "次/100km", "swerve_per100": "次/100km",
        "outside_temp": "℃", "temp_delta": "℃", "start_soc_div10": "SOC/10",
        "time_sin": "sin(2π·h/24)", "time_cos": "cos(2π·h/24)",
        "is_weekend": "0/1", "distance_div100": "km/100",
    }
    for inp in desc.input:
        inp.shortDescription = unit_map.get(inp.name, "")
    for out in desc.output:
        if out.name == OUTPUT_NAME:
            out.shortDescription = "预测百公里电耗 (kWh/100km)"
    cml = ct.models.MLModel(spec)
    cml.save(str(output_path))
    print(f"[OK] 已生成 {output_path}")
    print(f"     样本数: {weights['sampleCount']}  MAE: {weights['trainMAE']} kWh/100km")


def main():
    parser = argparse.ArgumentParser(description="能耗模型联合训练 / Core ML 转换")
    parser.add_argument("--input", "-i", default=None,
                        help="coreml_export.json（端上权重）路径")
    parser.add_argument("--samples", "-s", default=None,
                        help="consumption_samples.json（端上样本库）路径")
    parser.add_argument("--output", "-o", default=None,
                        help="输出 .mlpackage 路径（默认与输入同目录）")
    args = parser.parse_args()

    if not args.input and not args.samples:
        parser.error("至少提供 --input 或 --samples 之一")

    weights_path = Path(args.input).expanduser().resolve() if args.input else None
    samples_path = Path(args.samples).expanduser().resolve() if args.samples else None
    out_dir = (weights_path or samples_path).parent
    output_path = Path(args.output).expanduser().resolve() if args.output else \
        out_dir / "NIOConsumptionModel.mlpackage"

    device_weights = load_weights(weights_path) if weights_path else None
    X = y = None
    if samples_path:
        if not samples_path.exists():
            print(f"[ERROR] 找不到文件：{samples_path}")
            sys.exit(1)
        X, y = load_samples(samples_path)
        print(f"[读取] {samples_path}（{len(y)} 条样本）")

    chosen = device_weights
    note = "on-device weights"
    refit_path = None

    if X is not None:
        refit_weights, _, cv_mae = train_on_samples(X, y)
        if device_weights is not None:
            device_mae = eval_weights(device_weights, X, y)
            print(f"[对比] 端上权重在样本集 MAE {device_mae:.3f} vs 离线重训 CV MAE {cv_mae:.3f}")
            if cv_mae < device_mae:
                chosen = refit_weights
                note = f"offline refit (CV MAE {cv_mae:.3f} < device {device_mae:.3f})"
                # 重训更优：写回端上同构权重，可覆盖 App NIO_Data/consumption_model.json
                refit_path = out_dir / "consumption_model_refit.json"
                with open(refit_path, "w") as f:
                    json.dump(refit_weights, f, ensure_ascii=False, indent=2)
                print(f"[OK] 重训更优，已写 {refit_path}")
                print("     → 拷贝回 App 沙盒 NIO_Data 目录覆盖 consumption_model.json 即可生效")
            else:
                note = f"on-device weights kept (MAE {device_mae:.3f} <= refit {cv_mae:.3f})"
                print("[保留] 端上权重已更优，不覆盖")
        else:
            chosen = refit_weights
            note = f"offline refit (CV MAE {cv_mae:.3f})"
            refit_path = out_dir / "consumption_model_refit.json"
            with open(refit_path, "w") as f:
                json.dump(refit_weights, f, ensure_ascii=False, indent=2)
            print(f"[OK] 已写 {refit_path}")
    elif weights_path and not weights_path.exists():
        print(f"[ERROR] 找不到文件：{weights_path}")
        sys.exit(1)
    else:
        print("[读取] 仅权重转换模式（未提供样本，不做重训）")

    if chosen is None:
        print("[ERROR] 没有可用的权重")
        sys.exit(1)
    convert_to_coreml(chosen, output_path, note)
    if refit_path:
        print(f"     附产物：{refit_path.name}（端上同构权重）")


if __name__ == "__main__":
    main()
