import argparse
import json
import math
import re
import sys
from datetime import datetime
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

DEFAULT_COLOR_TOLERANCE = 56.0
DEFAULT_ALPHA_CUTOFF = 8
DEFAULT_COMPONENT_OUTPUT_WIDTH = 400
DEFAULT_COMPONENT_OUTPUT_HEIGHT = 400
DEFAULT_SOFT_START_DISTANCE = 15.0
DEFAULT_SOFT_END_DISTANCE = 180.0
KEY_DOMINANCE_THRESHOLD = 12.0
KEY_DISTANCE_THRESHOLD = 28.0


def parse_args():
    parser = argparse.ArgumentParser(
        description="纯色背景抠图工具：自动采样边缘背景色，输出透明 PNG 和参数结果。"
    )
    parser.add_argument("--input", required=True, help="输入图片路径")
    parser.add_argument(
        "--output-name",
        help="输出文件基名，默认使用输入文件名",
    )
    parser.add_argument(
        "--output-dir",
        help="输出目录，默认在输入图片同级目录下创建 output 文件夹",
    )
    parser.add_argument(
        "--transparent-output",
        help="整图透明输出文件路径；提供后会覆盖默认透明图命名",
    )
    parser.add_argument(
        "--json-output",
        help="结果 JSON 输出文件路径；提供后会覆盖默认 JSON 命名",
    )
    parser.add_argument(
        "--cropped-output",
        help="裁切结果输出文件路径；提供后会覆盖默认 cropped 命名",
    )
    parser.add_argument(
        "--edge-sample-width",
        type=int,
        help="边缘采样宽度（像素），默认按图片短边自动估算",
    )
    parser.add_argument(
        "--color-tolerance",
        type=float,
        default=DEFAULT_COLOR_TOLERANCE,
        help="背景颜色容差，数值越大越容易把接近背景色的像素视为背景，默认 56",
    )
    parser.add_argument(
        "--feather",
        type=int,
        default=2,
        help="alpha 羽化半径（像素），默认 2",
    )
    parser.add_argument(
        "--edge-tighten",
        type=int,
        default=2,
        help="alpha 收边像素，默认 2；会轻微向内压缩轮廓以去除脏边",
    )
    parser.add_argument(
        "--soft-start-distance",
        type=float,
        default=DEFAULT_SOFT_START_DISTANCE,
        help="软抠图起始色差距离，默认 15",
    )
    parser.add_argument(
        "--soft-end-distance",
        type=float,
        default=DEFAULT_SOFT_END_DISTANCE,
        help="软抠图结束色差距离，默认 180",
    )
    parser.add_argument(
        "--target-width-ratio",
        type=float,
        help="目标主体宽度占最终图片宽度的比例，范围 (0, 1]",
    )
    parser.add_argument(
        "--target-height-ratio",
        type=float,
        help="目标主体高度占最终图片高度的比例，范围 (0, 1]",
    )
    parser.add_argument(
        "--export-components",
        action="store_true",
        help="检测到多个主体时，分别导出每个主体的固定尺寸透明图片",
    )
    parser.add_argument(
        "--component-specs-json",
        help="按主体编号分别指定输出规格的 JSON 文件路径",
    )
    parser.add_argument(
        "--subject-width-ratio",
        type=float,
        help="单主体导出时，主体宽度占输出图宽度的比例，范围 (0, 1]",
    )
    parser.add_argument(
        "--subject-height-ratio",
        type=float,
        help="单主体导出时，主体高度占输出图高度的比例，范围 (0, 1]",
    )
    parser.add_argument(
        "--output-width",
        type=int,
        default=DEFAULT_COMPONENT_OUTPUT_WIDTH,
        help="单主体导出图片宽度，默认 400",
    )
    parser.add_argument(
        "--output-height",
        type=int,
        default=DEFAULT_COMPONENT_OUTPUT_HEIGHT,
        help="单主体导出图片高度，默认 400",
    )
    return parser.parse_args()


def validate_args(args):
    paired = (
        args.target_width_ratio is None and args.target_height_ratio is None
    ) or (
        args.target_width_ratio is not None and args.target_height_ratio is not None
    )
    if not paired:
        raise ValueError("`--target-width-ratio` 和 `--target-height-ratio` 必须同时提供。")

    for field_name in ("target_width_ratio", "target_height_ratio"):
        value = getattr(args, field_name)
        if value is not None and not (0.0 < value <= 1.0):
            raise ValueError(f"`--{field_name.replace('_', '-')}` 必须在 (0, 1] 范围内。")

    component_paired = (
        args.subject_width_ratio is None and args.subject_height_ratio is None
    ) or (
        args.subject_width_ratio is not None and args.subject_height_ratio is not None
    )
    if not component_paired:
        raise ValueError("`--subject-width-ratio` 和 `--subject-height-ratio` 必须同时提供。")

    for field_name in ("subject_width_ratio", "subject_height_ratio"):
        value = getattr(args, field_name)
        if value is not None and not (0.0 < value <= 1.0):
            raise ValueError(f"`--{field_name.replace('_', '-')}` 必须在 (0, 1] 范围内。")

    if args.edge_sample_width is not None and args.edge_sample_width < 1:
        raise ValueError("`--edge-sample-width` 必须大于等于 1。")
    if args.color_tolerance <= 0:
        raise ValueError("`--color-tolerance` 必须大于 0。")
    if args.feather < 0:
        raise ValueError("`--feather` 不能小于 0。")
    if args.edge_tighten < 0 or args.edge_tighten > 16:
        raise ValueError("`--edge-tighten` 必须在 [0, 16] 范围内。")
    if args.output_width < 1 or args.output_height < 1:
        raise ValueError("`--output-width` 和 `--output-height` 必须大于等于 1。")
    if args.soft_start_distance < 0 or args.soft_end_distance <= args.soft_start_distance:
        raise ValueError("软抠图距离范围无效：`--soft-end-distance` 必须大于 `--soft-start-distance`。")
    if args.export_components and args.component_specs_json is None and (
        args.subject_width_ratio is None or args.subject_height_ratio is None
    ):
        raise ValueError(
            "启用 `--export-components` 时，必须提供统一主体占比参数，或通过 `--component-specs-json` 提供按主体规格。"
        )


def load_image(image_path):
    image = Image.open(image_path).convert("RGB")
    return np.array(image)


def save_rgba(array, output_path):
    Image.fromarray(array, mode="RGBA").save(output_path)


def resize_rgba(array, width, height):
    resized = Image.fromarray(array, mode="RGBA").resize((width, height), Image.Resampling.LANCZOS)
    return np.array(resized)


def default_edge_sample_width(height, width):
    short_side = min(height, width)
    return max(4, min(short_side // 8, int(round(short_side * 0.03)) or 4))


def collect_edge_samples(image_rgb, sample_width):
    height, width = image_rgb.shape[:2]
    sample_width = max(1, min(sample_width, max(1, min(height, width) // 2)))
    top = image_rgb[:sample_width, :, :]
    bottom = image_rgb[-sample_width:, :, :]
    left = image_rgb[:, :sample_width, :]
    right = image_rgb[:, -sample_width:, :]
    pixels = np.concatenate(
        [
            top.reshape(-1, 3),
            bottom.reshape(-1, 3),
            left.reshape(-1, 3),
            right.reshape(-1, 3),
        ],
        axis=0,
    )
    return pixels


def estimate_background_color(image_rgb, sample_width):
    edge_pixels = collect_edge_samples(image_rgb, sample_width)
    edge_pixels_u8 = edge_pixels.astype(np.uint8)
    edge_pixels_lab = cv2.cvtColor(edge_pixels_u8.reshape(-1, 1, 3), cv2.COLOR_RGB2LAB).reshape(-1, 3)

    background_rgb = np.median(edge_pixels, axis=0)
    background_lab = np.median(edge_pixels_lab, axis=0)
    lab_distances = np.linalg.norm(edge_pixels_lab - background_lab, axis=1)

    variance_summary = {
        "edge_lab_distance_mean": float(np.mean(lab_distances)),
        "edge_lab_distance_std": float(np.std(lab_distances)),
        "edge_lab_distance_p95": float(np.percentile(lab_distances, 95)),
    }
    return background_rgb, variance_summary


def build_foreground_mask(image_rgb, background_rgb, tolerance):
    image_lab = cv2.cvtColor(image_rgb, cv2.COLOR_RGB2LAB).astype(np.float32)
    background_lab = cv2.cvtColor(
        np.uint8([[np.round(background_rgb).astype(np.uint8)]]),
        cv2.COLOR_RGB2LAB,
    ).astype(np.float32)[0, 0]

    distance_map = np.linalg.norm(image_lab - background_lab, axis=2)
    mask = (distance_map > tolerance).astype(np.uint8) * 255

    kernel = np.ones((3, 3), np.uint8)
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, kernel, iterations=1)
    mask = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, kernel, iterations=2)
    return mask, distance_map


def collect_foreground_subjects(mask):
    count, labels, stats, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
    if count <= 1:
        return None

    height, width = mask.shape[:2]
    min_area = max(100, int(height * width * 0.001))

    kept_labels = []
    total_area = 0
    for label in range(1, count):
        area = int(stats[label, cv2.CC_STAT_AREA])
        if area >= min_area:
            kept_labels.append(label)
            total_area += area

    if not kept_labels:
        return None

    label_mask = np.isin(labels, kept_labels)
    subject_mask = np.where(label_mask, 255, 0).astype(np.uint8)
    points = cv2.findNonZero(subject_mask)
    if points is None:
        return None
    x, y, w, h = cv2.boundingRect(points)

    components = []
    for label in kept_labels:
        x_i = int(stats[label, cv2.CC_STAT_LEFT])
        y_i = int(stats[label, cv2.CC_STAT_TOP])
        w_i = int(stats[label, cv2.CC_STAT_WIDTH])
        h_i = int(stats[label, cv2.CC_STAT_HEIGHT])
        area_i = int(stats[label, cv2.CC_STAT_AREA])
        component_mask = np.where(labels == label, 255, 0).astype(np.uint8)
        components.append(
            {
                "component_id": label,
                "bbox": {"x": x_i, "y": y_i, "w": w_i, "h": h_i},
                "mask": component_mask,
                "area": area_i,
                "bbox_area": w_i * h_i,
                "center_x": x_i + w_i / 2.0,
                "center_y": y_i + h_i / 2.0,
            }
        )

    return {
        "bbox": {"x": x, "y": y, "w": w, "h": h},
        "mask": subject_mask,
        "area": int(total_area),
        "bbox_area": w * h,
        "component_count": len(kept_labels),
        "components": components,
    }


def build_fitted_alpha_curve(alpha_points, degree=3):
    alpha_points = np.asarray(alpha_points, dtype=np.float32)
    if alpha_points.ndim != 1 or alpha_points.size < 2:
        raise ValueError("alpha_points 必须是一维数组，且至少包含两个点。")

    sample_x = np.linspace(0.0, 1.0, num=alpha_points.size, dtype=np.float32)
    normalized_alpha = np.clip(alpha_points / 255.0, 0.0, 1.0)
    fit_degree = max(1, min(int(degree), alpha_points.size - 1))
    coefficients = np.polyfit(sample_x, normalized_alpha, deg=fit_degree)
    return coefficients


def distance_to_soft_alpha(distance_map, start_distance, end_distance):
    alpha_points = np.array([0.0, 40.0, 128.0, 215.0, 255.0], dtype=np.float32)
    coefficients = build_fitted_alpha_curve(alpha_points=alpha_points, degree=3)
    normalized_distance = (distance_map.astype(np.float32) - float(start_distance)) / max(
        float(end_distance) - float(start_distance),
        1e-6,
    )
    normalized_distance = np.clip(normalized_distance, 0.0, 1.0)
    normalized_alpha = np.polyval(coefficients, normalized_distance)
    normalized_alpha = np.clip(normalized_alpha, 0.0, 1.0)
    alpha = normalized_alpha * 255.0
    return np.clip(alpha, 0.0, 255.0).astype(np.uint8)


def get_spill_channels(background_rgb):
    channels = np.asarray(background_rgb, dtype=np.float32).reshape(-1)
    if channels.size != 3:
        return []
    key_max = float(np.max(channels))
    if key_max < 128.0:
        return []
    return [
        index
        for index, value in enumerate(channels.tolist())
        if value >= key_max - 16.0 and value >= 128.0
    ]


def key_channel_dominance(image_rgb, spill_channels):
    if not spill_channels:
        return np.zeros(image_rgb.shape[:2], dtype=np.float32)

    image_float = image_rgb.astype(np.float32)
    non_spill = [idx for idx in range(3) if idx not in spill_channels]
    if len(spill_channels) > 1:
        key_strength = np.min(image_float[:, :, spill_channels], axis=2)
    else:
        key_strength = image_float[:, :, spill_channels[0]]

    if non_spill:
        non_key_strength = np.max(image_float[:, :, non_spill], axis=2)
    else:
        non_key_strength = np.zeros(image_rgb.shape[:2], dtype=np.float32)
    return key_strength - non_key_strength


def dominance_alpha(image_rgb, background_rgb, spill_channels):
    if not spill_channels:
        return np.full(image_rgb.shape[:2], 255, dtype=np.uint8)

    image_float = image_rgb.astype(np.float32)
    non_spill = [idx for idx in range(3) if idx not in spill_channels]
    if len(spill_channels) > 1:
        key_strength = np.min(image_float[:, :, spill_channels], axis=2)
    else:
        key_strength = image_float[:, :, spill_channels[0]]

    if non_spill:
        non_key_strength = np.max(image_float[:, :, non_spill], axis=2)
    else:
        non_key_strength = np.zeros(image_rgb.shape[:2], dtype=np.float32)

    dominance = key_strength - non_key_strength
    denominator = np.maximum(
        1.0,
        float(np.max(np.asarray(background_rgb, dtype=np.float32))) - non_key_strength,
    )
    normalized = 1.0 - np.minimum(1.0, np.maximum(0.0, dominance) / denominator)
    alpha = np.where(dominance <= 0.0, 255.0, normalized * 255.0)
    return np.clip(alpha, 0.0, 255.0).astype(np.uint8)


def looks_key_colored(distance_map, image_rgb, background_rgb, spill_channels):
    if not spill_channels:
        return np.ones(image_rgb.shape[:2], dtype=bool)

    dominance = key_channel_dominance(image_rgb, spill_channels)
    return (distance_map <= KEY_DISTANCE_THRESHOLD) | (dominance >= KEY_DOMINANCE_THRESHOLD)


def cleanup_spill(image_rgb, alpha, spill_channels):
    if not spill_channels:
        return image_rgb

    corrected = image_rgb.astype(np.float32).copy()
    non_spill = [idx for idx in range(3) if idx not in spill_channels]
    if not non_spill:
        return corrected.astype(np.uint8)

    # Clean only partially transparent edge pixels; fully opaque interiors keep original shading.
    partial_mask = (alpha > 0) & (alpha < 252)
    if not np.any(partial_mask):
        return corrected.astype(np.uint8)

    anchor = np.max(corrected[:, :, non_spill], axis=2)
    cap = np.maximum(0.0, anchor - 1.0)
    for channel in spill_channels:
        corrected[:, :, channel] = np.where(
            partial_mask & (corrected[:, :, channel] > cap),
            cap,
            corrected[:, :, channel],
        )

    return np.clip(corrected, 0.0, 255.0).astype(np.uint8)


def compose_alpha(image_rgb, background_rgb, distance_map, start_distance, end_distance):
    soft_alpha = distance_to_soft_alpha(
        distance_map,
        start_distance=start_distance,
        end_distance=end_distance,
    )
    spill_channels = get_spill_channels(background_rgb)
    if not spill_channels:
        return soft_alpha

    key_like = looks_key_colored(distance_map, image_rgb, background_rgb, spill_channels)
    dominance_alpha_map = dominance_alpha(image_rgb, background_rgb, spill_channels)
    opaque_alpha = np.full_like(soft_alpha, 255, dtype=np.uint8)
    return np.where(
        key_like,
        np.minimum(soft_alpha, dominance_alpha_map),
        opaque_alpha,
    ).astype(np.uint8)


def decontaminate_foreground(image_rgb, alpha, background_rgb):
    alpha_norm = np.clip(alpha.astype(np.float32) / 255.0, 1e-6, 1.0)
    background = background_rgb.astype(np.float32).reshape(1, 1, 3)
    observed = image_rgb.astype(np.float32)

    corrected = (observed - (1.0 - alpha_norm[..., None]) * background) / alpha_norm[..., None]
    corrected = np.where(alpha_norm[..., None] > 0.0, corrected, 0.0)
    edge_mask = (alpha > 0) & (alpha < 255)
    if np.any(edge_mask):
        mix_strength = (alpha.astype(np.float32) / 255.0)[..., None]
        softened = observed * (mix_strength * 0.12) + corrected * (1.0 - mix_strength * 0.12)
        corrected = np.where(edge_mask[..., None], softened, corrected)
    corrected[alpha == 0] = 0
    corrected = np.clip(corrected, 0.0, 255.0).astype(np.uint8)
    spill_channels = get_spill_channels(background_rgb)
    return cleanup_spill(corrected, alpha, spill_channels)


def polish_alpha_edges(alpha, tighten_pixels, feather_radius):
    matte = np.clip(alpha, 0, 255).astype(np.uint8)

    if tighten_pixels > 0:
        kernel_size = tighten_pixels * 2 + 1
        kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (kernel_size, kernel_size))
        matte = cv2.erode(matte, kernel, iterations=1)

    if feather_radius > 0:
        blur_size = max(3, feather_radius * 4 + 1)
        if blur_size % 2 == 0:
            blur_size += 1
        sigma = max(0.5, feather_radius * 0.6)
        matte = cv2.GaussianBlur(
            matte,
            (blur_size, blur_size),
            sigmaX=sigma,
            sigmaY=sigma,
            borderType=cv2.BORDER_REPLICATE,
        )

    matte[(matte > 0) & (matte < DEFAULT_ALPHA_CUTOFF)] = 0
    return matte.astype(np.uint8)


def compose_rgba(image_rgb, alpha):
    alpha_channel = np.clip(alpha, 0, 255).astype(np.uint8)
    return np.dstack((image_rgb, alpha_channel))


def sort_components_for_export(components):
    if not components:
        return []

    median_height = float(np.median([component["bbox"]["h"] for component in components]))
    row_tolerance = max(10.0, median_height * 0.5)
    by_y = sorted(components, key=lambda item: (item["center_y"], item["center_x"]))

    rows = []
    for component in by_y:
        placed = False
        for row in rows:
            if abs(component["center_y"] - row["anchor_y"]) <= row_tolerance:
                row["items"].append(component)
                row["anchor_y"] = float(np.mean([item["center_y"] for item in row["items"]]))
                placed = True
                break
        if not placed:
            rows.append({"anchor_y": component["center_y"], "items": [component]})

    sorted_components = []
    for row in rows:
        row_items = sorted(row["items"], key=lambda item: item["center_x"])
        sorted_components.extend(row_items)
    return sorted_components


def make_component_output_name(index):
    return f"subject_{index:02d}"


def load_component_specs(spec_path):
    spec_file = Path(spec_path).expanduser().resolve()
    if not spec_file.exists():
        raise FileNotFoundError(f"主体输出规格文件不存在: {spec_file}")

    raw_specs = json.loads(spec_file.read_text(encoding="utf-8"))
    if not isinstance(raw_specs, list) or not raw_specs:
        raise ValueError("主体输出规格文件必须是非空 JSON 数组。")

    normalized_specs = []
    for index, raw_spec in enumerate(raw_specs, start=1):
        if not isinstance(raw_spec, dict):
            raise ValueError(f"主体输出规格第 {index} 项必须是对象。")

        subjects = raw_spec.get("subjects", raw_spec.get("subjectNames", raw_spec.get("subject")))
        if isinstance(subjects, str):
            subjects = [subjects]
        if not isinstance(subjects, list) or not subjects:
            raise ValueError(f"主体输出规格第 {index} 项必须提供非空 `subjects` 列表。")

        output_width = raw_spec.get("outputWidth", raw_spec.get("output_width"))
        output_height = raw_spec.get("outputHeight", raw_spec.get("output_height"))
        subject_width_ratio = raw_spec.get("subjectWidthRatio", raw_spec.get("subject_width_ratio"))
        subject_height_ratio = raw_spec.get("subjectHeightRatio", raw_spec.get("subject_height_ratio"))
        fit_mode = str(raw_spec.get("fitMode", raw_spec.get("fit_mode", "contain")) or "contain").strip().lower()
        if output_width is None or output_height is None or subject_width_ratio is None or subject_height_ratio is None:
            raise ValueError(
                f"主体输出规格第 {index} 项必须同时提供 `outputWidth`、`outputHeight`、`subjectWidthRatio`、`subjectHeightRatio`。"
            )

        output_width = int(output_width)
        output_height = int(output_height)
        subject_width_ratio = float(subject_width_ratio)
        subject_height_ratio = float(subject_height_ratio)
        if output_width < 1 or output_height < 1:
            raise ValueError(f"主体输出规格第 {index} 项的输出宽高必须大于等于 1。")
        if not (0.0 < subject_width_ratio <= 1.0 and 0.0 < subject_height_ratio <= 1.0):
            raise ValueError(f"主体输出规格第 {index} 项的主体宽高占比必须在 (0, 1] 范围内。")
        if fit_mode not in {"contain", "stretch"}:
            raise ValueError(f"主体输出规格第 {index} 项的 `fitMode` 只能是 `contain` 或 `stretch`。")

        name_suffix = str(
            raw_spec.get("nameSuffix", raw_spec.get("name_suffix", f"{output_width}x{output_height}"))
        ).strip()
        normalized_specs.append(
            {
                "spec_index": index,
                "subjects": [str(subject_name).strip() for subject_name in subjects if str(subject_name).strip()],
                "output_width": output_width,
                "output_height": output_height,
                "subject_width_ratio": subject_width_ratio,
                "subject_height_ratio": subject_height_ratio,
                "fit_mode": fit_mode,
                "name_suffix": name_suffix or f"{output_width}x{output_height}",
            }
        )

    return spec_file, normalized_specs


def extract_component_rgba(rgba, component):
    bbox = component["bbox"]
    x0, y0, width, height = bbox["x"], bbox["y"], bbox["w"], bbox["h"]
    rgba_crop = rgba[y0 : y0 + height, x0 : x0 + width].copy()
    component_mask_crop = component["mask"][y0 : y0 + height, x0 : x0 + width]
    rgba_crop[:, :, 3] = np.where(component_mask_crop > 0, rgba_crop[:, :, 3], 0)
    return rgba_crop


def render_component_to_canvas(
    component_rgba,
    output_width,
    output_height,
    target_width_ratio,
    target_height_ratio,
    fit_mode="contain",
):
    source_height, source_width = component_rgba.shape[:2]
    target_width_px = max(1.0, output_width * target_width_ratio)
    target_height_px = max(1.0, output_height * target_height_ratio)
    scale_x = target_width_px / source_width
    scale_y = target_height_px / source_height
    scale_factor = min(scale_x, scale_y)

    if fit_mode == "stretch":
        resized_width = max(1, int(round(target_width_px)))
        resized_height = max(1, int(round(target_height_px)))
    else:
        resized_width = max(1, int(round(source_width * scale_factor)))
        resized_height = max(1, int(round(source_height * scale_factor)))
    resized_rgba = resize_rgba(component_rgba, resized_width, resized_height)

    canvas = np.zeros((output_height, output_width, 4), dtype=np.uint8)
    offset_x = (output_width - resized_width) // 2
    offset_y = (output_height - resized_height) // 2
    canvas[offset_y : offset_y + resized_height, offset_x : offset_x + resized_width] = resized_rgba

    return {
        "canvas": canvas,
        "fit_mode": fit_mode,
        "scale_factor": round(scale_factor, 6),
        "scale_x": round(scale_x, 6),
        "scale_y": round(scale_y, 6),
        "actual_width_ratio": round(resized_width / output_width, 6),
        "actual_height_ratio": round(resized_height / output_height, 6),
    }


def build_component_output_path(base_dir, output_name, component_name, spec_index=None, name_suffix=None):
    if spec_index is None:
        return base_dir / f"{output_name}_{component_name}.png"
    safe_suffix = (name_suffix or "").strip().replace(" ", "_")
    if safe_suffix:
        return base_dir / f"{output_name}_{component_name}_spec_{spec_index:02d}_{safe_suffix}.png"
    return base_dir / f"{output_name}_{component_name}_spec_{spec_index:02d}.png"


def clamp_crop_rect(x0, y0, crop_width, crop_height, image_width, image_height):
    crop_width = min(crop_width, image_width)
    crop_height = min(crop_height, image_height)

    x0 = max(0, min(x0, image_width - crop_width))
    y0 = max(0, min(y0, image_height - crop_height))

    return {
        "x": int(x0),
        "y": int(y0),
        "w": int(crop_width),
        "h": int(crop_height),
    }


def compute_crop_rect(bbox, image_width, image_height, target_width_ratio, target_height_ratio):
    raw_crop_width = int(math.ceil(bbox["w"] / target_width_ratio))
    raw_crop_height = int(math.ceil(bbox["h"] / target_height_ratio))

    clamped_by_bounds = raw_crop_width > image_width or raw_crop_height > image_height

    center_x = bbox["x"] + bbox["w"] / 2.0
    center_y = bbox["y"] + bbox["h"] / 2.0

    x0 = int(round(center_x - raw_crop_width / 2.0))
    y0 = int(round(center_y - raw_crop_height / 2.0))

    crop_rect = clamp_crop_rect(
        x0=x0,
        y0=y0,
        crop_width=raw_crop_width,
        crop_height=raw_crop_height,
        image_width=image_width,
        image_height=image_height,
    )
    return crop_rect, clamped_by_bounds


def crop_rgba(rgba, crop_rect):
    x0, y0, width, height = (
        crop_rect["x"],
        crop_rect["y"],
        crop_rect["w"],
        crop_rect["h"],
    )
    return rgba[y0 : y0 + height, x0 : x0 + width]


def compute_bbox_ratios(bbox, canvas_width, canvas_height):
    return {
        "width_ratio": round(bbox["w"] / canvas_width, 6),
        "height_ratio": round(bbox["h"] / canvas_height, 6),
    }


def relative_bbox_to_crop(bbox, crop_rect):
    return {
        "x": bbox["x"] - crop_rect["x"],
        "y": bbox["y"] - crop_rect["y"],
        "w": bbox["w"],
        "h": bbox["h"],
    }


def build_output_name(input_path, output_name, transparent_output):
    if output_name:
        return output_name
    if transparent_output:
        transparent_stem = Path(transparent_output).stem
        transparent_stem = re.sub(r"[-_](transparent|cropped|result|report)$", "", transparent_stem, flags=re.IGNORECASE)
        return transparent_stem or Path(input_path).stem
    return Path(input_path).stem


def ensure_parent_dir(file_path):
    file_path.parent.mkdir(parents=True, exist_ok=True)


def sanitize_path_fragment(value):
    safe = re.sub(r'[<>:"/\\|?*\x00-\x1F]+', "-", str(value)).strip()
    safe = re.sub(r"\s+", "-", safe).strip(".- ")
    return safe or "job"


def build_session_output_dir(output_root, output_name):
    timestamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    session_dir = output_root / f"{sanitize_path_fragment(output_name)}-{timestamp}"
    session_dir.mkdir(parents=True, exist_ok=True)
    return session_dir


def make_output_paths(
    input_path,
    output_name,
    with_crop,
    output_dir=None,
    transparent_output=None,
    json_output=None,
    cropped_output=None,
):
    session_dir = None
    if transparent_output:
        transparent_path = Path(transparent_output)
    else:
        base_output_root = Path(output_dir) if output_dir else (input_path.parent / "output")
        session_dir = build_session_output_dir(base_output_root, output_name)
        transparent_path = session_dir / f"{output_name}_transparent.png"

    if json_output:
        json_path = Path(json_output)
    else:
        json_path = transparent_path.parent / f"{output_name}_result.json"

    paths = {
        "transparent": transparent_path,
        "json": json_path,
        "session_dir": session_dir or transparent_path.parent,
    }
    if with_crop:
        if cropped_output:
            paths["cropped"] = Path(cropped_output)
        else:
            paths["cropped"] = transparent_path.parent / f"{output_name}_cropped.png"

    ensure_parent_dir(paths["transparent"])
    ensure_parent_dir(paths["json"])
    if "cropped" in paths:
        ensure_parent_dir(paths["cropped"])

    return paths


def write_json(data, output_path):
    output_path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def main():
    args = parse_args()
    validate_args(args)

    input_path = Path(args.input).expanduser().resolve()
    if not input_path.exists():
        raise FileNotFoundError(f"输入图片不存在: {input_path}")

    image_rgb = load_image(input_path)
    image_height, image_width = image_rgb.shape[:2]

    sample_width = args.edge_sample_width or default_edge_sample_width(image_height, image_width)
    background_rgb, variance_summary = estimate_background_color(image_rgb, sample_width)
    initial_mask, distance_map = build_foreground_mask(image_rgb, background_rgb, args.color_tolerance)
    subject = collect_foreground_subjects(initial_mask)
    if subject is None:
        raise RuntimeError("未检测到足够明显的主体，请检查图片是否为纯色背景，或适当调大 `--color-tolerance`。")

    alpha = compose_alpha(
        image_rgb=image_rgb,
        background_rgb=background_rgb,
        distance_map=distance_map,
        start_distance=args.soft_start_distance,
        end_distance=args.soft_end_distance,
    )
    alpha = polish_alpha_edges(
        alpha,
        tighten_pixels=args.edge_tighten,
        feather_radius=args.feather,
    )
    corrected_rgb = decontaminate_foreground(image_rgb, alpha, background_rgb)
    rgba = compose_rgba(corrected_rgb, alpha)

    detected_ratios = compute_bbox_ratios(subject["bbox"], image_width, image_height)
    warnings = []
    if variance_summary["edge_lab_distance_p95"] > args.color_tolerance:
        warnings.append("Edge background variance is high; the background may not be pure.")

    has_target_crop = args.target_width_ratio is not None and args.target_height_ratio is not None
    component_specs_file = None
    component_specs = []
    if args.component_specs_json:
        component_specs_file, component_specs = load_component_specs(args.component_specs_json)

    export_components = (args.export_components and args.subject_width_ratio is not None and args.subject_height_ratio is not None) or bool(component_specs)
    output_name = build_output_name(input_path, args.output_name, args.transparent_output)
    output_paths = make_output_paths(
        input_path=input_path,
        output_name=output_name,
        with_crop=has_target_crop,
        output_dir=args.output_dir,
        transparent_output=args.transparent_output,
        json_output=args.json_output,
        cropped_output=args.cropped_output,
    )

    save_rgba(rgba, output_paths["transparent"])

    result = {
        "input": {
            "path": str(input_path),
            "image_width": image_width,
            "image_height": image_height,
        },
        "session_output_dir": str(output_paths["session_dir"]),
        "estimated_background_rgb": [int(round(channel)) for channel in background_rgb.tolist()],
        "edge_sample_width": sample_width,
        "color_tolerance": args.color_tolerance,
        "feather": args.feather,
        "edge_tighten": args.edge_tighten,
        "soft_start_distance": args.soft_start_distance,
        "soft_end_distance": args.soft_end_distance,
        "warnings": warnings,
        "background_quality": variance_summary,
        "subject": {
            "bbox": subject["bbox"],
            "area": subject["area"],
            "bbox_area": subject["bbox_area"],
            "component_count": subject["component_count"],
            "distance_map_mean": round(float(np.mean(distance_map)), 6),
        },
        "transparent_output": {
            "path": str(output_paths["transparent"]),
            "canvas_width": image_width,
            "canvas_height": image_height,
            "detected_subject_width_ratio": detected_ratios["width_ratio"],
            "detected_subject_height_ratio": detected_ratios["height_ratio"],
            "final_width_param": detected_ratios["width_ratio"],
            "final_height_param": detected_ratios["height_ratio"],
        },
    }

    if export_components:
        sorted_components = sort_components_for_export(subject["components"])
        components_by_name = {}
        for index, component in enumerate(sorted_components, start=1):
            component_name = make_component_output_name(index)
            components_by_name[component_name] = {
                "component": component,
                "sort_index": index,
                "name": component_name,
            }
        component_results = []
        if component_specs:
            result["component_specs"] = {
                "path": str(component_specs_file),
                "spec_count": len(component_specs),
            }
            for spec in component_specs:
                for subject_name in spec["subjects"]:
                    component_entry = components_by_name.get(subject_name)
                    if component_entry is None:
                        raise RuntimeError(f"主体输出规格引用了不存在的主体编号: {subject_name}")

                    component = component_entry["component"]
                    component_rgba = extract_component_rgba(rgba, component)
                    rendered = render_component_to_canvas(
                        component_rgba=component_rgba,
                        output_width=spec["output_width"],
                        output_height=spec["output_height"],
                        target_width_ratio=spec["subject_width_ratio"],
                        target_height_ratio=spec["subject_height_ratio"],
                        fit_mode=spec["fit_mode"],
                    )
                    component_output_path = build_component_output_path(
                        base_dir=output_paths["transparent"].parent,
                        output_name=output_name,
                        component_name=subject_name,
                        spec_index=spec["spec_index"],
                        name_suffix=spec["name_suffix"],
                    )
                    save_rgba(rendered["canvas"], component_output_path)
                    component_results.append(
                        {
                            "component_id": component["component_id"],
                            "sort_index": component_entry["sort_index"],
                            "name": subject_name,
                            "bbox": component["bbox"],
                            "area": component["area"],
                            "center": {
                                "x": round(component["center_x"], 3),
                                "y": round(component["center_y"], 3),
                            },
                            "output_path": str(component_output_path),
                            "output_width": spec["output_width"],
                            "output_height": spec["output_height"],
                            "target_width_ratio": spec["subject_width_ratio"],
                            "target_height_ratio": spec["subject_height_ratio"],
                            "fit_mode": rendered["fit_mode"],
                            "actual_width_ratio": rendered["actual_width_ratio"],
                            "actual_height_ratio": rendered["actual_height_ratio"],
                            "scale_factor": rendered["scale_factor"],
                            "scale_x": rendered["scale_x"],
                            "scale_y": rendered["scale_y"],
                            "export_spec_index": spec["spec_index"],
                            "export_spec_name": spec["name_suffix"],
                        }
                    )
        else:
            for index, component in enumerate(sorted_components, start=1):
                component_name = make_component_output_name(index)
                component_rgba = extract_component_rgba(rgba, component)
                rendered = render_component_to_canvas(
                    component_rgba=component_rgba,
                    output_width=args.output_width,
                    output_height=args.output_height,
                    target_width_ratio=args.subject_width_ratio,
                    target_height_ratio=args.subject_height_ratio,
                )
                component_output_path = build_component_output_path(
                    base_dir=output_paths["transparent"].parent,
                    output_name=output_name,
                    component_name=component_name,
                )
                save_rgba(rendered["canvas"], component_output_path)
                component_results.append(
                    {
                        "component_id": component["component_id"],
                        "sort_index": index,
                        "name": component_name,
                        "bbox": component["bbox"],
                        "area": component["area"],
                        "center": {
                            "x": round(component["center_x"], 3),
                            "y": round(component["center_y"], 3),
                        },
                        "output_path": str(component_output_path),
                        "output_width": args.output_width,
                        "output_height": args.output_height,
                        "target_width_ratio": args.subject_width_ratio,
                        "target_height_ratio": args.subject_height_ratio,
                        "fit_mode": rendered["fit_mode"],
                        "actual_width_ratio": rendered["actual_width_ratio"],
                        "actual_height_ratio": rendered["actual_height_ratio"],
                        "scale_factor": rendered["scale_factor"],
                        "scale_x": rendered["scale_x"],
                        "scale_y": rendered["scale_y"],
                    }
                )
        result["components"] = component_results

    if has_target_crop:
        crop_rect, clamped_by_bounds = compute_crop_rect(
            bbox=subject["bbox"],
            image_width=image_width,
            image_height=image_height,
            target_width_ratio=args.target_width_ratio,
            target_height_ratio=args.target_height_ratio,
        )
        cropped_rgba = crop_rgba(rgba, crop_rect)
        save_rgba(cropped_rgba, output_paths["cropped"])

        cropped_bbox = relative_bbox_to_crop(subject["bbox"], crop_rect)
        cropped_ratios = compute_bbox_ratios(cropped_bbox, crop_rect["w"], crop_rect["h"])
        result["crop_output"] = {
            "path": str(output_paths["cropped"]),
            "crop_rect": crop_rect,
            "crop_bbox": cropped_bbox,
            "target_width_ratio": args.target_width_ratio,
            "target_height_ratio": args.target_height_ratio,
            "detected_subject_width_ratio": cropped_ratios["width_ratio"],
            "detected_subject_height_ratio": cropped_ratios["height_ratio"],
            "final_width_param": cropped_ratios["width_ratio"],
            "final_height_param": cropped_ratios["height_ratio"],
            "clamped_by_image_bounds": clamped_by_bounds,
        }

    write_json(result, output_paths["json"])

    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"错误: {exc}", file=sys.stderr)
        sys.exit(1)
