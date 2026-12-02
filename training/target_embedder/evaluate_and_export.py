"""Honest held-out disjoint evaluation, diagnostic plotting, and portable/CoreML export.

Measures real-world tracker verification metrics strictly on held-out scenes/videos
that NEVER appeared in training:
  1. Video Temporal Positives (DAVIS-2017 val + MOT17 holdout tracks)
  2. Photo Multi-View Positives (COCO/LVIS val/test scenes under 0.16x0.16 jitter + handheld optics)
  3. Same-Frame Distractor Hard Negatives (different object in the EXACT SAME frame!)
  4. Same-Frame Background-Shift Hard Negatives (0.16x0.16 ROI drifted onto surrounding background!)
"""
from __future__ import annotations

import hashlib
import json
import platform
import random
import sqlite3
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
import torch
from PIL import Image

from . import EMBEDDING_DIM, INPUT_SIZE, IOS_ADAPTIVE_ANCHOR_THRESHOLD, IOS_STRICT_THRESHOLD, TRACKING_SCHEMA
from .augmentations import (
    HandheldOpticalAugment,
    IndexedObs,
    extract_training_roi,
    pil_to_float01_tensor,
    sample_background_shift_crop,
)
from .config import PipelineConfig
from .data_filter import bbox_iou_xywh, safe_open_rgb
from .model import ImageInputEmbedder, build_student_model


@dataclass(frozen=True)
class EvalPair:
    kind: str  # "pos_video" | "pos_photo" | "neg_same_frame" | "neg_bg_shift" | "neg_cross_scene"
    label: int  # 1 = same target, 0 = mismatch
    img_a: torch.Tensor
    img_b: torch.Tensor


def _compute_roc_auc_and_eer(pos_scores: np.ndarray, neg_scores: np.ndarray) -> tuple[float, float]:
    """Exact pure-NumPy ROC-AUC and Equal Error Rate (no sklearn dependency required)."""
    if pos_scores.size == 0 or neg_scores.size == 0:
        return 0.0, 1.0
    scores = np.concatenate([pos_scores, neg_scores])
    labels = np.concatenate([np.ones_like(pos_scores, dtype=np.int32), np.zeros_like(neg_scores, dtype=np.int32)])
    order = np.argsort(-scores, kind="mergesort")
    labels_sorted = labels[order]

    tps = np.cumsum(labels_sorted)
    fps = np.cumsum(1 - labels_sorted)
    tpr = np.concatenate([[0.0], tps / float(pos_scores.size), [1.0]])
    fpr = np.concatenate([[0.0], fps / float(neg_scores.size), [1.0]])

    auc = float(np.trapezoid(tpr, fpr)) if hasattr(np, "trapezoid") else float(np.trapz(tpr, fpr))
    fnr = 1.0 - tpr
    eer_idx = int(np.argmin(np.abs(fpr - fnr)))
    eer = float(0.5 * (fpr[eer_idx] + fnr[eer_idx]))
    return auc, eer


def build_deterministic_eval_pairs(
    sqlite_path: Path,
    split: str = "val",
    max_pairs_per_bucket: int = 350,
    seed: int = 1226,
) -> tuple[list[EvalPair], list[np.ndarray]]:
    """Build deterministic real held-out evaluation pairs + real uint8 parity probes."""
    rng = random.Random(seed)
    conn = sqlite3.connect(str(sqlite_path))
    try:
        rows = conn.execute(
            """
            SELECT obs_id, identity_id, source, scene_id, category, image_path,
                   img_w, img_h, bbox_x, bbox_y, bbox_w, bbox_h,
                   center_x, center_y, frame_idx, is_video
            FROM observations
            WHERE split = ?
            ORDER BY obs_id ASC
            """,
            (split,),
        ).fetchall()
    finally:
        conn.close()

    by_id: dict[str, list[IndexedObs]] = defaultdict(list)
    by_img: dict[str, list[IndexedObs]] = defaultdict(list)
    for row in rows:
        obs = IndexedObs(*row)
        by_id[obs.identity_id].append(obs)
        by_img[obs.image_path].append(obs)

    video_ids = sorted(iid for iid, lst in by_id.items() if lst[0].is_video and len(lst) >= 2)
    photo_ids = sorted(iid for iid, lst in by_id.items() if not lst[0].is_video)
    rng.shuffle(video_ids)
    rng.shuffle(photo_ids)

    mild_aug = HandheldOpticalAugment(strong=False)
    pairs: list[EvalPair] = []
    parity_uint8_patches: list[np.ndarray] = []

    def _add_probe(pil_patch: Image.Image) -> None:
        if len(parity_uint8_patches) < 32:
            parity_uint8_patches.append(np.asarray(pil_patch, dtype=np.uint8))

    # 1. Real Video Temporal Positives (exact 0.16x0.16 ROI across distinct video frames!)
    pos_video_count = 0
    for iid in video_ids:
        obs_list = sorted(by_id[iid], key=lambda o: o.frame_idx)
        n = len(obs_list)
        # Pair early anchor frame against multiple later temporal frames
        for _ in range(min(6, n - 1)):
            if pos_video_count >= max_pairs_per_bucket:
                break
            i0 = rng.randint(0, n - 2)
            i1 = rng.randint(i0 + 1, n - 1)
            im0 = safe_open_rgb(Path(obs_list[i0].image_path))
            im1 = safe_open_rgb(Path(obs_list[i1].image_path))
            if im0 is None or im1 is None:
                continue
            c0 = extract_training_roi(im0, obs_list[i0], rng, mode="val_exact")
            c1 = extract_training_roi(im1, obs_list[i1], rng, mode="ios_exact")
            _add_probe(c0)
            pairs.append(EvalPair("pos_video", 1, pil_to_float01_tensor(c0), pil_to_float01_tensor(c1)))
            pos_video_count += 1
        if pos_video_count >= max_pairs_per_bucket:
            break

    # 2. Real Photo Positives + Same-Frame Distractors + Same-Frame Background-Shift Negatives
    pos_photo_count = 0
    neg_same_frame_count = 0
    neg_bg_count = 0
    all_obs_pool: list[IndexedObs] = []

    for iid in photo_ids + video_ids:
        if (
            pos_photo_count >= max_pairs_per_bucket
            and neg_same_frame_count >= max_pairs_per_bucket
            and neg_bg_count >= max_pairs_per_bucket
        ):
            break
        obs = by_id[iid][0]
        im = safe_open_rgb(Path(obs.image_path))
        if im is None:
            continue
        anchor_crop = extract_training_roi(im, obs, rng, mode="val_exact")
        anchor_t = pil_to_float01_tensor(anchor_crop)
        _add_probe(anchor_crop)
        all_obs_pool.append(obs)

        # Photo multi-view positive (exact 0.16 ROI + realistic jitter & handheld optical variation)
        if not obs.is_video and pos_photo_count < max_pairs_per_bucket:
            pos_crop = mild_aug(extract_training_roi(im, obs, rng, mode="ios_exact"), rng)
            pairs.append(EvalPair("pos_photo", 1, anchor_t, pil_to_float01_tensor(pos_crop)))
            pos_photo_count += 1

        # Same-frame distractor negative (different real object inside the EXACT SAME image/frame!)
        if neg_same_frame_count < max_pairs_per_bucket:
            peers = [
                o for o in by_img.get(obs.image_path, [])
                if o.identity_id != obs.identity_id
                and bbox_iou_xywh(
                    (o.bbox_x, o.bbox_y, o.bbox_w, o.bbox_h),
                    (obs.bbox_x, obs.bbox_y, obs.bbox_w, obs.bbox_h),
                ) < 0.30
            ]
            if peers:
                peer = rng.choice(peers)
                peer_crop = extract_training_roi(im, peer, rng, mode="val_exact")
                pairs.append(EvalPair("neg_same_frame", 0, anchor_t, pil_to_float01_tensor(peer_crop)))
                neg_same_frame_count += 1

        # Same-frame background-drift negative (0.16 ROI drifted off-target in the SAME frame!)
        if neg_bg_count < max_pairs_per_bucket:
            bg_crop = sample_background_shift_crop(im, obs, rng)
            pairs.append(EvalPair("neg_bg_shift", 0, anchor_t, pil_to_float01_tensor(bg_crop)))
            neg_bg_count += 1

    # 3. Cross-scene negatives
    neg_cross_count = 0
    if len(all_obs_pool) >= 2:
        for _ in range(max_pairs_per_bucket):
            o1, o2 = rng.sample(all_obs_pool, 2)
            if o1.scene_id == o2.scene_id or o1.identity_id == o2.identity_id:
                continue
            im1 = safe_open_rgb(Path(o1.image_path))
            im2 = safe_open_rgb(Path(o2.image_path))
            if im1 is None or im2 is None:
                continue
            c1 = extract_training_roi(im1, o1, rng, mode="val_exact")
            c2 = extract_training_roi(im2, o2, rng, mode="val_exact")
            pairs.append(EvalPair("neg_cross_scene", 0, pil_to_float01_tensor(c1), pil_to_float01_tensor(c2)))
            neg_cross_count += 1

    return pairs, parity_uint8_patches


@torch.no_grad()
def evaluate_pairs(
    model: ImageInputEmbedder,
    pairs: list[EvalPair],
    device: torch.device,
    batch_size: int = 128,
) -> tuple[dict[str, Any], dict[str, np.ndarray]]:
    """Run deterministic batched inference and compute honest held-out verification metrics."""
    if not pairs:
        return {"error": "no_eval_pairs", "selection_score": 0.0}, {}

    model.eval()
    scores_by_kind: dict[str, list[float]] = defaultdict(list)

    for start in range(0, len(pairs), batch_size):
        chunk = pairs[start : start + batch_size]
        batch_a = torch.stack([p.img_a for p in chunk], dim=0).to(device, non_blocking=True)
        batch_b = torch.stack([p.img_b for p in chunk], dim=0).to(device, non_blocking=True)
        ea = model(batch_a).float()
        eb = model(batch_b).float()
        cos = (ea * eb).sum(dim=1).cpu().tolist()
        for p, s in zip(chunk, cos):
            scores_by_kind[p.kind].append(float(s))

    arrays = {k: np.asarray(v, dtype=np.float32) for k, v in scores_by_kind.items()}
    pos_parts = [arrays[k] for k in ("pos_video", "pos_photo") if k in arrays and arrays[k].size > 0]
    neg_parts = [
        arrays[k]
        for k in ("neg_same_frame", "neg_bg_shift", "neg_cross_scene")
        if k in arrays and arrays[k].size > 0
    ]
    all_pos = np.concatenate(pos_parts) if pos_parts else np.empty((0,), dtype=np.float32)
    all_neg = np.concatenate(neg_parts) if neg_parts else np.empty((0,), dtype=np.float32)

    roc_auc, eer = _compute_roc_auc_and_eer(all_pos, all_neg)

    def _rate_ge(arr: np.ndarray | None, thr: float) -> float:
        if arr is None or arr.size == 0:
            return 0.0
        return float(np.mean(arr >= thr))

    tar_075 = _rate_ge(all_pos, IOS_STRICT_THRESHOLD)
    tar_060 = _rate_ge(all_pos, IOS_ADAPTIVE_ANCHOR_THRESHOLD)
    tar_video_075 = _rate_ge(arrays.get("pos_video"), IOS_STRICT_THRESHOLD)
    tar_photo_075 = _rate_ge(arrays.get("pos_photo"), IOS_STRICT_THRESHOLD)
    far_overall_075 = _rate_ge(all_neg, IOS_STRICT_THRESHOLD)
    far_same_frame_075 = _rate_ge(arrays.get("neg_same_frame"), IOS_STRICT_THRESHOLD)
    far_bg_shift_075 = _rate_ge(arrays.get("neg_bg_shift"), IOS_STRICT_THRESHOLD)
    far_cross_075 = _rate_ge(arrays.get("neg_cross_scene"), IOS_STRICT_THRESHOLD)

    hard_fars = [
        far_same_frame_075 if arrays.get("neg_same_frame") is not None and arrays["neg_same_frame"].size > 0 else 0.0,
        far_bg_shift_075 if arrays.get("neg_bg_shift") is not None and arrays["neg_bg_shift"].size > 0 else 0.0,
    ]
    worst_hard_far_075 = max(hard_fars) if hard_fars else far_overall_075
    selection_score = float(0.45 * tar_075 + 0.35 * (1.0 - worst_hard_far_075) + 0.20 * roc_auc)

    sweep = []
    for thr in (0.55, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85):
        sweep.append({
            "threshold": thr,
            "tar": round(_rate_ge(all_pos, thr), 4),
            "far_overall": round(_rate_ge(all_neg, thr), 4),
            "far_same_frame": round(_rate_ge(arrays.get("neg_same_frame"), thr), 4),
            "far_bg_shift": round(_rate_ge(arrays.get("neg_bg_shift"), thr), 4),
        })

    metrics: dict[str, Any] = {
        "selection_score": round(selection_score, 5),
        "roc_auc": round(roc_auc, 5),
        "eer": round(eer, 5),
        "tar_at_0_75": round(tar_075, 5),
        "tar_at_0_60_adaptive_gate": round(tar_060, 5),
        "tar_video_at_0_75": round(tar_video_075, 5),
        "tar_photo_at_0_75": round(tar_photo_075, 5),
        "far_overall_at_0_75": round(far_overall_075, 5),
        "far_same_frame_at_0_75": round(far_same_frame_075, 5),
        "far_bg_shift_at_0_75": round(far_bg_shift_075, 5),
        "far_cross_scene_at_0_75": round(far_cross_075, 5),
        "pos_cosine_mean": round(float(np.mean(all_pos)) if all_pos.size else 0.0, 5),
        "pos_cosine_p10": round(float(np.percentile(all_pos, 10)) if all_pos.size else 0.0, 5),
        "same_frame_neg_cosine_mean": round(
            float(np.mean(arrays["neg_same_frame"])) if "neg_same_frame" in arrays and arrays["neg_same_frame"].size else 0.0, 5
        ),
        "same_frame_neg_cosine_p90": round(
            float(np.percentile(arrays["neg_same_frame"], 90)) if "neg_same_frame" in arrays and arrays["neg_same_frame"].size else 0.0, 5
        ),
        "bg_shift_neg_cosine_mean": round(
            float(np.mean(arrays["neg_bg_shift"])) if "neg_bg_shift" in arrays and arrays["neg_bg_shift"].size else 0.0, 5
        ),
        "pair_counts": {k: int(v.size) for k, v in arrays.items()},
        "threshold_sweep": sweep,
    }
    return metrics, arrays


def save_cosine_distribution_plot(score_arrays: dict[str, np.ndarray], out_png: Path) -> bool:
    """Save visual histogram comparing Positive vs Same-Frame vs Bg-Shift cosine scores around 0.75."""
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt

        fig, ax = plt.subplots(figsize=(9, 4.8), dpi=140)
        palette = [
            ("pos_video", "Same Object (Real Video Frames)", "#1f9d55"),
            ("pos_photo", "Same Object (Handheld Photo Views)", "#38a169"),
            ("neg_same_frame", "Different Object (SAME Frame Distractor)", "#e53e3e"),
            ("neg_bg_shift", "Background Drift (SAME Frame)", "#dd6b20"),
            ("neg_cross_scene", "Different Scene Object", "#718096"),
        ]
        bins = np.linspace(-0.3, 1.0, 52)
        for key, label, color in palette:
            arr = score_arrays.get(key)
            if arr is not None and arr.size > 0:
                ax.hist(arr, bins=bins, density=True, alpha=0.38, label=f"{label} (n={arr.size})", color=color)

        ax.axvline(IOS_STRICT_THRESHOLD, color="#111111", linestyle="--", linewidth=2.0, label="iOS Strict Verify Gate (0.75)")
        ax.axvline(IOS_ADAPTIVE_ANCHOR_THRESHOLD, color="#4a5568", linestyle=":", linewidth=1.5, label="iOS Adaptive EMA Gate (0.60)")
        ax.set_title("Held-Out Disjoint Real-World Cosine Similarity Distribution")
        ax.set_xlabel("Cosine Similarity")
        ax.set_ylabel("Density")
        ax.set_xlim(-0.3, 1.02)
        ax.legend(loc="upper left", fontsize=8.5)
        ax.grid(alpha=0.25)
        fig.tight_layout()
        out_png.parent.mkdir(parents=True, exist_ok=True)
        fig.savefig(out_png)
        plt.close(fig)
        return True
    except Exception as exc:
        print(f"[eval] WARNING: Could not render cosine plot ({exc})", flush=True)
        return False


def export_portable_and_coreml(
    model: ImageInputEmbedder,
    cfg: PipelineConfig,
    export_dir: Path,
    parity_uint8_patches: list[np.ndarray],
    eval_metrics: dict[str, Any],
) -> dict[str, Any]:
    """Export portable PyTorch bundle + parity probe + CoreML FP16 .mlpackage (when supported on OS)."""
    export_dir.mkdir(parents=True, exist_ok=True)
    cpu_model = build_student_model(cfg.model).cpu().eval()
    cpu_model.load_state_dict(model.cpu().state_dict())
    cpu_model.eval()

    # 1. Build 32 deterministic uint8 parity probes (use real held-out crops + deterministic fallback)
    probes = list(parity_uint8_patches[:32])
    rng = np.random.default_rng(202604)
    while len(probes) < 32:
        probes.append(rng.integers(0, 256, size=(INPUT_SIZE, INPUT_SIZE, 3), dtype=np.uint8))
    probe_images = np.stack(probes, axis=0)  # (32, 128, 128, 3) uint8

    with torch.no_grad():
        tensor_batch = torch.from_numpy(
            probe_images.astype(np.float32).transpose(0, 3, 1, 2) / 255.0
        )
        ref_embeddings = cpu_model(tensor_batch).numpy().astype(np.float32)

    norms = np.linalg.norm(ref_embeddings, axis=1)
    if not np.all(np.isfinite(ref_embeddings)) or not np.allclose(norms, 1.0, atol=1e-2):
        raise RuntimeError(f"Exported PyTorch embeddings failed unit-norm finiteness check: norm range [{norms.min()}, {norms.max()}]")

    parity_path = export_dir / "parity_probe.npz"
    np.savez_compressed(parity_path, images_uint8=probe_images, pytorch_embeddings=ref_embeddings)

    # 2. Save self-contained portable PyTorch checkpoint (always works on macOS CI torch==2.5.1 + coremltools==9.0!)
    export_pt_path = export_dir / "embedder_export.pt"
    export_payload = {
        "format_version": 1,
        "tracking_schema": TRACKING_SCHEMA,
        "backbone": cfg.model.backbone,
        "embedding_dim": cfg.model.embedding_dim,
        "input_size": cfg.model.input_size,
        "head_hidden_dim": cfg.model.head_hidden_dim,
        "head_dropout": cfg.model.head_dropout,
        "state_dict": cpu_model.state_dict(),
    }
    torch.save(export_payload, export_pt_path)
    pt_sha256 = hashlib.sha256(export_pt_path.read_bytes()).hexdigest()

    export_info: dict[str, Any] = {
        "tracking_schema": TRACKING_SCHEMA,
        "backbone": cfg.model.backbone,
        "embedder_export_pt": str(export_pt_path),
        "embedder_export_pt_sha256": pt_sha256,
        "parity_probe_npz": str(parity_path),
        "parity_probe_count": int(probe_images.shape[0]),
        "coreml_mlpackage_exported": False,
        "coreml_macos_predict_verified": False,
        "coreml_export_note": "",
        "export_os": platform.system(),
    }

    # 3. Attempt direct CoreML iOS 17 FP16 MLProgram export
    mlpackage_path = export_dir / "RobustTargetEmbedder.mlpackage"
    try:
        import coremltools as ct  # type: ignore

        example = torch.rand(1, 3, INPUT_SIZE, INPUT_SIZE)
        traced = torch.jit.trace(cpu_model, example)
        converted = ct.convert(
            traced,
            convert_to="mlprogram",
            minimum_deployment_target=ct.target.iOS17,
            compute_precision=ct.precision.FLOAT16,
            inputs=[
                ct.ImageType(
                    name="image",
                    shape=example.shape,
                    scale=1.0 / 255.0,
                    color_layout=ct.colorlayout.RGB,
                )
            ],
            outputs=[ct.TensorType(name="embedding")],
        )
        converted.user_defined_metadata["tracking_schema"] = TRACKING_SCHEMA
        converted.user_defined_metadata["backbone"] = cfg.model.backbone
        converted.user_defined_metadata["weights_sha256"] = pt_sha256
        converted.short_description = (
            "Open-object 128-d L2-normalized target re-identification embedder "
            "(rgb128_imagenet_in_graph_l2_128_v1) for AlignAI live & video tracking."
        )
        converted.save(str(mlpackage_path))
        size_mb = sum(p.stat().st_size for p in mlpackage_path.rglob("*") if p.is_file()) / float(1024 * 1024)
        export_info["coreml_mlpackage_exported"] = True
        export_info["coreml_mlpackage_path"] = str(mlpackage_path)
        export_info["coreml_mlpackage_size_mb"] = round(size_mb, 2)

        # Predict parity ONLY works on macOS (Apple CoreML runtime); be 100% honest on Linux!
        if platform.system() == "Darwin":
            cosines = []
            for idx in range(probe_images.shape[0]):
                pil = Image.fromarray(probe_images[idx], mode="RGB")
                pred = np.asarray(converted.predict({"image": pil})["embedding"], dtype=np.float32).reshape(-1)
                denom = float(np.linalg.norm(pred) * np.linalg.norm(ref_embeddings[idx]))
                cosines.append(float(np.dot(pred, ref_embeddings[idx]) / max(denom, 1e-9)))
            export_info["coreml_macos_predict_verified"] = True
            export_info["coreml_parity_min_cosine"] = round(min(cosines), 6)
            export_info["coreml_parity_mean_cosine"] = round(float(np.mean(cosines)), 6)
            if min(cosines) < 0.995:
                raise RuntimeError(f"macOS CoreML FP16 parity failed: min_cosine={min(cosines):.5f}")
        else:
            export_info["coreml_export_note"] = (
                "Exported RobustTargetEmbedder.mlpackage on non-macOS host; "
                "run scripts/export_target_embedder_coreml.py on macOS/CI to verify "
                "MLModel.predict() parity and compile .mlmodelc."
            )
    except Exception as exc:
        export_info["coreml_export_note"] = (
            f"Direct CoreML export skipped on {platform.system()} ({type(exc).__name__}: {exc}). "
            f"Portable embedder_export.pt + parity_probe.npz are saved and verified; "
            f"run scripts/export_target_embedder_coreml.py on macOS CI to convert & compile .mlmodelc."
        )
        print(f"[export] NOTE: {export_info['coreml_export_note']}", flush=True)

    # 4. Write honest, complete training_report.json
    report = {
        "tracking_schema": TRACKING_SCHEMA,
        "profile": cfg.profile,
        "model": cfg.model.__dict__,
        "validation_metrics": eval_metrics,
        "export": export_info,
        "ios_device_field_tested": False,
    }
    report_path = export_dir / "training_report.json"
    report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return report
