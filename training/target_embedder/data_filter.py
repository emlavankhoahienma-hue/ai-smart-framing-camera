"""Strict anti-garbage visual quality filter and leakage-proof split guards.

Every single candidate image, bounding box, video track frame, and 0.16x0.16
iOS-geometry patch passes through deterministic quality checks before entering
the training/validation SQLite index. All rejection reasons are counted honestly
and persisted into dataset_quality_audit.json.
"""
from __future__ import annotations

import hashlib
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Sequence

import numpy as np
from PIL import Image, ImageOps

from . import INPUT_SIZE, IOS_ROI_SIZE
from .config import FilterConfig


@dataclass(frozen=True)
class PatchQualityResult:
    passed: bool
    reason: str
    luma_std: float = 0.0
    center_luma_std: float = 0.0
    mean_luma: float = 0.0
    clipped_frac: float = 0.0
    laplacian_var: float = 0.0


def safe_open_rgb(image_path: Path) -> Image.Image | None:
    """Decode an image with EXIF orientation normalization; return None if corrupt."""
    try:
        with Image.open(image_path) as raw:
            raw.load()
            img = ImageOps.exif_transpose(raw)
            if img.mode != "RGB":
                img = img.convert("RGB")
            w, h = img.size
            if w < 64 or h < 64:
                return None
            return img
    except Exception:
        return None


def compute_dhash64(img: Image.Image) -> str:
    """64-bit perceptual difference hash (dHash) for near-duplicate scene detection."""
    small = img.convert("L").resize((9, 8), Image.Resampling.BILINEAR)
    arr = np.asarray(small, dtype=np.int16)
    diff = arr[:, 1:] > arr[:, :-1]
    bits = 0
    for bit in diff.reshape(-1):
        bits = (bits << 1) | int(bool(bit))
    return f"{bits:016x}"


def extract_ios_normalized_roi(
    img: Image.Image,
    center_x_norm: float,
    center_y_norm: float,
    roi_size_norm: float = IOS_ROI_SIZE,
    out_size: int = INPUT_SIZE,
) -> Image.Image:
    """Exact mirror of NeuralTargetTracker.swift lines 106-112.

    Clamps center to [half, 1 - half], extracts the normalized square ROI in
    image-relative coordinates (width=roi_size*W, height=roi_size*H), and scales
    via .scaleFill (direct resize to out_size x out_size without letterbox).
    Note: Vision's y-axis is bottom-up, whereas PIL/top-left image coordinates
    are top-down; both correspond to the exact same physical center (cx, cy).
    """
    w, h = img.size
    half = min(0.49, max(0.02, roi_size_norm * 0.5))
    cx = min(1.0 - half, max(half, float(center_x_norm)))
    cy = min(1.0 - half, max(half, float(center_y_norm)))

    x0 = int(round((cx - half) * w))
    y0 = int(round((cy - half) * h))
    x1 = int(round((cx + half) * w))
    y1 = int(round((cy + half) * h))

    x0 = max(0, min(w - 2, x0))
    y0 = max(0, min(h - 2, y0))
    x1 = max(x0 + 2, min(w, x1))
    y1 = max(y0 + 2, min(h, y1))

    crop = img.crop((x0, y0, x1, y1))
    return crop.resize((out_size, out_size), Image.Resampling.BILINEAR)


def validate_bbox_geometry(
    bbox_xywh: Sequence[float],
    img_w: int,
    img_h: int,
    cfg: FilterConfig,
) -> tuple[bool, str, tuple[float, float, float, float]]:
    """Reject tiny, degenerate, extreme-aspect, out-of-frame, or full-frame boxes."""
    if img_w < 64 or img_h < 64:
        return False, "tiny_image", (0.0, 0.0, 0.0, 0.0)
    x, y, bw, bh = [float(v) for v in bbox_xywh]
    if not all(np.isfinite([x, y, bw, bh])):
        return False, "non_finite_bbox", (0.0, 0.0, 0.0, 0.0)

    x0 = max(0.0, min(float(img_w), x))
    y0 = max(0.0, min(float(img_h), y))
    x1 = max(0.0, min(float(img_w), x + bw))
    y1 = max(0.0, min(float(img_h), y + bh))
    cw = x1 - x0
    ch = y1 - y0
    if cw < cfg.min_bbox_side_px or ch < cfg.min_bbox_side_px:
        return False, "tiny_bbox", (x0, y0, cw, ch)

    aspect = max(cw / max(ch, 1e-6), ch / max(cw, 1e-6))
    if aspect > cfg.max_aspect_ratio:
        return False, "extreme_aspect", (x0, y0, cw, ch)

    area_frac = (cw * ch) / float(img_w * img_h)
    if area_frac < cfg.min_area_frac:
        return False, "area_too_small", (x0, y0, cw, ch)
    if area_frac > cfg.max_area_frac:
        return False, "area_too_large", (x0, y0, cw, ch)

    return True, "ok", (x0, y0, cw, ch)


def _laplacian_variance(luma: np.ndarray) -> float:
    """Fast pure-NumPy 4-neighbor Laplacian variance (no cv2 dependency required)."""
    if luma.shape[0] < 3 or luma.shape[1] < 3:
        return 0.0
    lap = (
        luma[:-2, 1:-1]
        + luma[2:, 1:-1]
        + luma[1:-1, :-2]
        + luma[1:-1, 2:]
        - 4.0 * luma[1:-1, 1:-1]
    )
    return float(np.var(lap))


def inspect_patch_quality(patch_rgb: Image.Image | np.ndarray, cfg: FilterConfig) -> PatchQualityResult:
    """Reject blank, clipped, dead-center, or severely blurred garbage patches."""
    if isinstance(patch_rgb, Image.Image):
        arr = np.asarray(patch_rgb, dtype=np.float32)
    else:
        arr = np.asarray(patch_rgb, dtype=np.float32)

    if arr.ndim != 3 or arr.shape[2] != 3 or arr.shape[0] < 16 or arr.shape[1] < 16:
        return PatchQualityResult(False, "invalid_patch_shape")
    if not np.isfinite(arr).all():
        return PatchQualityResult(False, "non_finite_pixels")

    # Rec.709 luma in [0, 255]
    luma = 0.2126 * arr[:, :, 0] + 0.7152 * arr[:, :, 1] + 0.0722 * arr[:, :, 2]
    mean_luma = float(np.mean(luma))
    luma_std = float(np.std(luma))
    clipped_frac = float(np.mean((luma <= 4.0) | (luma >= 251.0)))

    h, w = luma.shape
    cy0, cy1 = h // 4, max(h // 4 + 4, (3 * h) // 4)
    cx0, cx1 = w // 4, max(w // 4 + 4, (3 * w) // 4)
    center_luma_std = float(np.std(luma[cy0:cy1, cx0:cx1]))
    lap_var = _laplacian_variance(luma)

    if mean_luma < cfg.min_mean_luma:
        return PatchQualityResult(False, "underexposed_black", luma_std, center_luma_std, mean_luma, clipped_frac, lap_var)
    if mean_luma > cfg.max_mean_luma:
        return PatchQualityResult(False, "overexposed_white", luma_std, center_luma_std, mean_luma, clipped_frac, lap_var)
    if clipped_frac > cfg.max_clipped_frac:
        return PatchQualityResult(False, "exposure_clipped", luma_std, center_luma_std, mean_luma, clipped_frac, lap_var)
    if luma_std < cfg.min_luma_std:
        return PatchQualityResult(False, "flat_low_texture", luma_std, center_luma_std, mean_luma, clipped_frac, lap_var)
    if center_luma_std < cfg.min_center_luma_std:
        return PatchQualityResult(False, "empty_center_patch", luma_std, center_luma_std, mean_luma, clipped_frac, lap_var)
    if lap_var < cfg.min_laplacian_var:
        return PatchQualityResult(False, "severe_blur", luma_std, center_luma_std, mean_luma, clipped_frac, lap_var)

    return PatchQualityResult(True, "ok", luma_std, center_luma_std, mean_luma, clipped_frac, lap_var)


def compute_thumb32(patch_rgb: Image.Image) -> np.ndarray:
    """Compact 32x32 grayscale array for fast near-duplicate temporal frame pruning."""
    return np.asarray(
        patch_rgb.convert("L").resize((32, 32), Image.Resampling.BILINEAR),
        dtype=np.float32,
    )


def is_near_duplicate_frame(prev_thumb: np.ndarray | None, curr_thumb: np.ndarray, cfg: FilterConfig) -> bool:
    """True when consecutive video frames are virtually static (L1 diff below threshold)."""
    if prev_thumb is None:
        return False
    diff = float(np.mean(np.abs(curr_thumb - prev_thumb)))
    return diff < cfg.min_temporal_l1_diff


def bbox_iou_xywh(a: Sequence[float], b: Sequence[float]) -> float:
    ax0, ay0, aw, ah = a
    bx0, by0, bw, bh = b
    ax1, ay1 = ax0 + aw, ay0 + ah
    bx1, by1 = bx0 + bw, by0 + bh
    ix0, iy0 = max(ax0, bx0), max(ay0, by0)
    ix1, iy1 = min(ax1, bx1), min(ay1, by1)
    iw, ih = max(0.0, ix1 - ix0), max(0.0, iy1 - iy0)
    inter = iw * ih
    if inter <= 0.0:
        return 0.0
    union = aw * ah + bw * bh - inter
    return float(inter / max(union, 1e-9))


def deterministic_holdout_split(key: str, val_fraction: float = 0.5) -> str:
    """Deterministically partition held-out scenes into 'val' vs 'test' by SHA-256."""
    digest = hashlib.sha256(key.encode("utf-8")).digest()
    bucket = int.from_bytes(digest[:8], "big") / float(1 << 64)
    return "val" if bucket < val_fraction else "test"


def assert_strict_split_disjointness(
    split_to_scenes: dict[str, Iterable[str]],
    split_to_dhashes: dict[str, Iterable[str]] | None = None,
) -> dict[str, int]:
    """Fail loudly if ANY scene ID or perceptual dHash leaks across train/val/test."""
    sets = {split: set(items) for split, items in split_to_scenes.items()}
    pairs = [("train", "val"), ("train", "test"), ("val", "test")]
    for a, b in pairs:
        overlap = sets.get(a, set()) & sets.get(b, set())
        if overlap:
            sample = sorted(overlap)[:5]
            raise RuntimeError(
                f"DATA LEAKAGE DETECTED: {len(overlap)} scene_ids shared between {a!r} and {b!r}: {sample}"
            )

    dhash_overlaps = 0
    if split_to_dhashes is not None:
        hsets = {split: {h for h in items if h} for split, items in split_to_dhashes.items()}
        for a, b in [("train", "val"), ("train", "test")]:
            overlap = hsets.get(a, set()) & hsets.get(b, set())
            if overlap:
                dhash_overlaps += len(overlap)
                sample = sorted(overlap)[:5]
                raise RuntimeError(
                    f"PERCEPTUAL DUPLICATE LEAKAGE DETECTED: {len(overlap)} identical image dHashes "
                    f"shared between {a!r} and {b!r}: {sample}"
                )

    return {
        "train_scenes": len(sets.get("train", set())),
        "val_scenes": len(sets.get("val", set())),
        "test_scenes": len(sets.get("test", set())),
        "dhash_overlaps": dhash_overlaps,
    }


class QualityAuditTracker:
    """Thread-safe-mergeable audit log tracking kept vs rejected counts per source."""

    def __init__(self) -> None:
        self.counts: dict[str, Counter[str]] = {}

    def record(self, source: str, status: str) -> None:
        if source not in self.counts:
            self.counts[source] = Counter()
        self.counts[source][status] += 1

    def merge(self, other: "QualityAuditTracker") -> None:
        for src, counter in other.counts.items():
            if src not in self.counts:
                self.counts[src] = Counter()
            self.counts[src].update(counter)

    def summary(self) -> dict[str, dict[str, int]]:
        return {src: dict(sorted(c.items())) for src, c in sorted(self.counts.items())}
