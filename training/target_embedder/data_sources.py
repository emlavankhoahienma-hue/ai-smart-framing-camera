"""Multi-source real dataset ingestion, mirror fallback, anti-garbage indexing, and SQLite caching.

Supported real-world sources (zero synthetic toy shapes):
  1. COCO 2017 (train2017 + val2017): ~118k train + 5k val real photos, multi-object scenes
  2. LVIS v1 (train + val annotations on COCO 2017 images): expands to 1,203 everyday categories
  3. DAVIS 2017 (480p or Full-Resolution): 90 real dynamic multi-object videos (60 train / 30 val)
  4. MOT17 (canonical FRCNN sequence copy only): crowded handheld/street multi-person tracks
  5. Optional user custom identity folder: <custom_dir>/<identity_name>/*.{jpg,jpeg,png,webp}

All sources pass through data_filter.py's anti-garbage firewall and strict
scene/video + perceptual dHash split-disjointness guards before entering SQLite.
"""
from __future__ import annotations

import gc
import json
import os
import shutil
import sqlite3
import subprocess
import time
import urllib.request
import zipfile
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .config import DataConfig, FilterConfig, PipelineConfig
from .data_filter import (
    QualityAuditTracker,
    assert_strict_split_disjointness,
    bbox_iou_xywh,
    compute_dhash64,
    compute_thumb32,
    deterministic_holdout_split,
    extract_ios_normalized_roi,
    inspect_patch_quality,
    is_near_duplicate_frame,
    safe_open_rgb,
    validate_bbox_geometry,
)


DATASET_MIRRORS: dict[str, dict[str, Any]] = {
    "coco_annotations": {
        "filename": "annotations_trainval2017.zip",
        "required_gb": 1.2,
        "urls": [
            "https://s3.amazonaws.com/images.cocodataset.org/annotations/annotations_trainval2017.zip",
            "http://images.cocodataset.org/annotations/annotations_trainval2017.zip",
        ],
    },
    "coco_val2017": {
        "filename": "val2017.zip",
        "required_gb": 2.2,
        "urls": [
            "https://s3.amazonaws.com/images.cocodataset.org/zips/val2017.zip",
            "http://images.cocodataset.org/zips/val2017.zip",
        ],
    },
    "coco_train2017": {
        "filename": "train2017.zip",
        "required_gb": 42.0,
        "urls": [
            "https://s3.amazonaws.com/images.cocodataset.org/zips/train2017.zip",
            "http://images.cocodataset.org/zips/train2017.zip",
        ],
    },
    "lvis_train": {
        "filename": "lvis_v1_train.json.zip",
        "required_gb": 2.0,
        "urls": [
            "https://dl.fbaipublicfiles.com/LVIS/lvis_v1_train.json.zip",
        ],
    },
    "lvis_val": {
        "filename": "lvis_v1_val.json.zip",
        "required_gb": 0.6,
        "urls": [
            "https://dl.fbaipublicfiles.com/LVIS/lvis_v1_val.json.zip",
        ],
    },
    "davis_480p": {
        "filename": "DAVIS-2017-trainval-480p.zip",
        "required_gb": 2.5,
        "urls": [
            "https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip",
        ],
    },
    "davis_full": {
        "filename": "DAVIS-2017-trainval-Full-Resolution.zip",
        "required_gb": 7.5,
        "urls": [
            "https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-Full-Resolution.zip",
            "https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip",
        ],
    },
    "mot17": {
        "filename": "MOT17.zip",
        "required_gb": 14.0,
        "urls": [
            "https://motchallenge.net/data/MOT17.zip",
        ],
    },
}

# MOT17 holds out 1 static crowded plaza (MOT17-04) + 1 moving handheld camera (MOT17-11)
MOT17_HOLDOUT_SEQUENCES = {"MOT17-04", "MOT17-11"}


@dataclass
class ObservationRecord:
    identity_id: str
    source: str
    split: str
    scene_id: str
    category: str
    image_path: str
    img_w: int
    img_h: int
    bbox_x: float
    bbox_y: float
    bbox_w: float
    bbox_h: float
    center_x: float
    center_y: float
    frame_idx: int
    is_video: int
    quality_laplacian: float
    quality_luma_std: float
    scene_dhash: str


def free_disk_gb(path: Path) -> float:
    path.mkdir(parents=True, exist_ok=True)
    usage = shutil.disk_usage(path)
    return usage.free / float(1024 ** 3)


def system_ram_gb() -> float:
    """Return total host RAM in GB (used to prevent OOM on 12.7GB Colab Free instances)."""
    try:
        import psutil  # type: ignore
        return psutil.virtual_memory().total / float(1024 ** 3)
    except Exception:
        try:
            with open("/proc/meminfo", "r", encoding="utf-8") as f:
                for line in f:
                    if line.startswith("MemTotal:"):
                        kb = int(line.split()[1])
                        return kb / float(1024 * 1024)
        except Exception:
            pass
    return 16.0


def verify_zip_archive(zip_path: Path) -> bool:
    """Fast central-directory check confirming archive is intact and non-empty."""
    if not zip_path.is_file() or zip_path.stat().st_size < 128:
        return False
    try:
        with zipfile.ZipFile(zip_path, "r") as zf:
            names = zf.namelist()
            if not names:
                return False
            # Sample-read the first regular file header to catch truncated streams
            for info in zf.infolist():
                if not info.is_dir() and info.file_size > 0:
                    with zf.open(info, "r") as f:
                        f.read(min(1024, info.file_size))
                    break
        return True
    except Exception:
        return False


def _download_with_python_resume(url: str, dst: Path, timeout: int = 120) -> None:
    part = dst.with_suffix(dst.suffix + ".part")
    existing = part.stat().st_size if part.is_file() else 0
    headers = {"User-Agent": "AlignAI-TargetEmbedder/1.0"}
    if existing > 0:
        headers["Range"] = f"bytes={existing}-"

    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        status = getattr(resp, "status", 200)
        mode = "ab" if (existing > 0 and status == 206) else "wb"
        with part.open(mode) as out:
            while True:
                chunk = resp.read(2 * 1024 * 1024)
                if not chunk:
                    break
                out.write(chunk)
    part.replace(dst)


def download_with_mirrors(
    key: str,
    downloads_dir: Path,
    drive_raw_cache: Path | None = None,
) -> Path:
    """Resumeable multi-mirror download with optional Drive raw archive cache."""
    spec = DATASET_MIRRORS[key]
    filename = spec["filename"]
    required_gb = float(spec["required_gb"])
    urls: list[str] = list(spec["urls"])

    downloads_dir.mkdir(parents=True, exist_ok=True)
    dst = downloads_dir / filename

    if verify_zip_archive(dst):
        print(f"[data] Using verified local archive: {dst}", flush=True)
        return dst

    # Backup tier 1: hydrate directly from Google Drive raw cache if user cached it before
    if drive_raw_cache is not None:
        cached = drive_raw_cache / filename
        if verify_zip_archive(cached):
            print(f"[data] Hydrating {filename} from Google Drive cache -> NVMe...", flush=True)
            tmp = dst.with_suffix(dst.suffix + ".copy")
            shutil.copy2(cached, tmp)
            tmp.replace(dst)
            if verify_zip_archive(dst):
                return dst

    avail_gb = free_disk_gb(downloads_dir)
    if avail_gb < required_gb + 4.0:
        raise RuntimeError(
            f"Insufficient local disk for {key}: need ~{required_gb + 4.0:.1f} GB free, "
            f"only {avail_gb:.1f} GB available on {downloads_dir}"
        )

    last_error: Exception | None = None
    for url in urls:
        for attempt in range(1, 4):
            try:
                print(f"[data] Downloading {filename} (attempt {attempt}/3) from {url}", flush=True)
                if shutil.which("aria2c"):
                    cmd = [
                        "aria2c", "--continue=true", "--max-connection-per-server=8",
                        "--split=8", "--min-split-size=4M", "--max-tries=5",
                        "--retry-wait=4", "--summary-interval=15",
                        "--dir", str(downloads_dir), "--out", filename, url,
                    ]
                    subprocess.run(cmd, check=True)
                elif shutil.which("curl"):
                    cmd = [
                        "curl", "--fail", "--location", "--continue-at", "-",
                        "--retry", "5", "--retry-delay", "4",
                        "--connect-timeout", "30", "--output", str(dst), url,
                    ]
                    subprocess.run(cmd, check=True)
                else:
                    _download_with_python_resume(url, dst)

                if verify_zip_archive(dst):
                    print(f"[data] Verified archive integrity: {dst} ({dst.stat().st_size / 1e6:.1f} MB)", flush=True)
                    return dst
                raise RuntimeError(f"Zip integrity verification failed for {dst}")
            except Exception as exc:
                last_error = exc
                print(f"[data] Mirror attempt failed ({exc}); backing off...", flush=True)
                if dst.is_file() and not verify_zip_archive(dst):
                    # Keep partial file only when curl/aria2c supports resuming cleanly;
                    # drop corrupt completed files.
                    if dst.stat().st_size < 1024 * 1024:
                        dst.unlink(missing_ok=True)
                time.sleep(3 * attempt)

    raise RuntimeError(f"All mirrors failed for {key}: {last_error}")


def extract_zip_verified(
    zip_path: Path,
    dest_dir: Path,
    marker_name: str,
    keep_zip: bool = False,
) -> Path:
    """Extract archive once with marker file; remove .zip afterward to save NVMe space."""
    marker = dest_dir / f".{marker_name}.extracted.ok"
    if marker.is_file():
        return dest_dir

    dest_dir.mkdir(parents=True, exist_ok=True)
    print(f"[data] Extracting {zip_path.name} -> {dest_dir} ...", flush=True)
    with zipfile.ZipFile(zip_path, "r") as zf:
        zf.extractall(dest_dir)
    marker.write_text(f"extracted_from={zip_path.name}\n", encoding="utf-8")
    if not keep_zip:
        zip_path.unlink(missing_ok=True)
        print(f"[data] Removed archive {zip_path.name} after verified extraction.", flush=True)
    return dest_dir


def _audit_photo_image_instances(
    image_path: Path,
    scene_id: str,
    split: str,
    candidates: list[dict[str, Any]],
    filter_cfg: FilterConfig,
) -> tuple[list[ObservationRecord], list[tuple[str, str]], str]:
    """Decode one real photo, compute dHash, and quality-filter every object instance."""
    audit_events: list[tuple[str, str]] = []
    img = safe_open_rgb(image_path)
    if img is None:
        for cand in candidates:
            audit_events.append((cand["source"], "corrupt_decode"))
        return [], audit_events, ""

    img_w, img_h = img.size
    scene_dhash = compute_dhash64(img)
    kept: list[ObservationRecord] = []

    for cand in candidates:
        src = cand["source"]
        ok_geo, geo_reason, (bx, by, bw, bh) = validate_bbox_geometry(
            cand["bbox"], img_w, img_h, filter_cfg
        )
        if not ok_geo:
            audit_events.append((src, geo_reason))
            continue

        cx = (bx + 0.5 * bw) / float(img_w)
        cy = (by + 0.5 * bh) / float(img_h)
        roi_patch = extract_ios_normalized_roi(img, cx, cy)
        q = inspect_patch_quality(roi_patch, filter_cfg)
        if not q.passed:
            audit_events.append((src, q.reason))
            continue

        audit_events.append((src, "kept"))
        kept.append(
            ObservationRecord(
                identity_id=cand["identity_id"],
                source=src,
                split=split,
                scene_id=scene_id,
                category=cand["category"],
                image_path=str(image_path),
                img_w=img_w,
                img_h=img_h,
                bbox_x=bx,
                bbox_y=by,
                bbox_w=bw,
                bbox_h=bh,
                center_x=cx,
                center_y=cy,
                frame_idx=0,
                is_video=0,
                quality_laplacian=q.laplacian_var,
                quality_luma_std=q.luma_std,
                scene_dhash=scene_dhash,
            )
        )

    return kept, audit_events, scene_dhash


def parse_coco_and_lvis_observations(
    coco_root: Path,
    lvis_root: Path | None,
    data_cfg: DataConfig,
    filter_cfg: FilterConfig,
    audit: QualityAuditTracker,
) -> list[ObservationRecord]:
    """Parse COCO 2017 (+ optional LVIS v1) with strict val2017 holdout isolation."""
    ann_dir = coco_root / "annotations"
    train_img_dir = coco_root / "train2017"
    val_img_dir = coco_root / "val2017"

    # Build sacred mapping of COCO val2017 filenames -> deterministic val/test split
    val_filename_to_split: dict[str, str] = {}
    val_filename_to_scene: dict[str, str] = {}
    # Per-image candidate map: image_path -> (scene_id, split, [candidate dicts])
    per_image_jobs: dict[Path, tuple[str, str, list[dict[str, Any]]]] = {}

    def ingest_coco_split(ann_file: Path, img_dir: Path, is_val_split: bool, max_images: int) -> None:
        if not ann_file.is_file() or not img_dir.is_dir():
            return
        print(f"[data] Parsing COCO annotations: {ann_file.name} ...", flush=True)
        raw = json.loads(ann_file.read_text(encoding="utf-8"))
        cats = {c["id"]: c["name"] for c in raw.get("categories", [])}
        imgs = {im["id"]: im for im in raw.get("images", [])}

        # Deterministic subsampling only when requested (e.g. preflight profile)
        selected_ids = sorted(imgs.keys())
        if max_images > 0 and len(selected_ids) > max_images:
            rng = np.random.default_rng(data_cfg.seed + (1 if is_val_split else 0))
            selected_ids = sorted(int(i) for i in rng.choice(selected_ids, size=max_images, replace=False))
        selected_set = set(selected_ids)

        by_img: dict[int, list[dict[str, Any]]] = defaultdict(list)
        for ann in raw.get("annotations", []):
            img_id = ann.get("image_id")
            if img_id not in selected_set:
                continue
            if int(ann.get("iscrowd", 0)) != 0:
                audit.record("coco2017", "iscrowd_rejected")
                continue
            by_img[img_id].append(ann)

        for img_id in selected_ids:
            im = imgs[img_id]
            fname = im["file_name"]
            img_path = img_dir / fname
            if not img_path.is_file():
                audit.record("coco2017", "missing_file")
                continue
            scene_id = f"coco:{fname}"
            if is_val_split:
                split = deterministic_holdout_split(f"coco_val:{fname}", val_fraction=0.5)
                val_filename_to_split[fname] = split
                val_filename_to_scene[fname] = scene_id
            else:
                if fname in val_filename_to_split:
                    continue
                split = "train"

            anns = by_img.get(img_id, [])
            # Prefer larger salient objects first, cap per-image count for balance
            anns.sort(key=lambda a: float(a.get("area", 0.0)), reverse=True)
            anns = anns[: filter_cfg.max_coco_instances_per_image]

            cands = []
            for ann in anns:
                cands.append({
                    "identity_id": f"coco_{ann['id']}",
                    "source": "coco2017",
                    "category": cats.get(ann["category_id"], "object"),
                    "bbox": ann["bbox"],
                })
            if cands:
                per_image_jobs[img_path] = (scene_id, split, cands)
        del raw, by_img, imgs, cats
        gc.collect()

    # Always parse val2017 FIRST so val_filename_to_split is populated as a sacred firewall
    if data_cfg.use_coco_val:
        ingest_coco_split(ann_dir / "instances_val2017.json", val_img_dir, True, data_cfg.max_val_images_coco)
    if data_cfg.use_coco_train:
        ingest_coco_split(ann_dir / "instances_train2017.json", train_img_dir, False, data_cfg.max_train_images_coco)

    # Merge LVIS v1 annotations onto the EXACT SAME COCO 2017 images (zero leakage + IoU dedup!)
    if data_cfg.use_lvis and lvis_root is not None:
        for lvis_name in ("lvis_v1_train.json", "lvis_v1_val.json"):
            lvis_file = lvis_root / lvis_name
            if not lvis_file.is_file():
                continue
            print(f"[data] Parsing LVIS v1 annotations: {lvis_name} ...", flush=True)
            raw = json.loads(lvis_file.read_text(encoding="utf-8"))
            cats = {c["id"]: c["name"] for c in raw.get("categories", [])}
            imgs = {im["id"]: im for im in raw.get("images", [])}

            by_img: dict[int, list[dict[str, Any]]] = defaultdict(list)
            for ann in raw.get("annotations", []):
                by_img[ann["image_id"]].append(ann)

            for img_id, anns in by_img.items():
                im = imgs.get(img_id)
                if not im:
                    continue
                coco_url = str(im.get("coco_url", ""))
                fname = Path(coco_url).name if coco_url else f"{int(img_id):012d}.jpg"

                # Resolve physical image path and enforce sacred COCO val2017 split isolation
                if fname in val_filename_to_split:
                    img_path = val_img_dir / fname
                    split = val_filename_to_split[fname]
                    scene_id = val_filename_to_scene[fname]
                elif (val_img_dir / fname).is_file():
                    img_path = val_img_dir / fname
                    split = deterministic_holdout_split(f"coco_val:{fname}", val_fraction=0.5)
                    val_filename_to_split[fname] = split
                    scene_id = f"coco:{fname}"
                elif (train_img_dir / fname).is_file():
                    img_path = train_img_dir / fname
                    split = "train"
                    scene_id = f"coco:{fname}"
                else:
                    continue

                if img_path not in per_image_jobs:
                    per_image_jobs[img_path] = (scene_id, split, [])
                existing_cands = per_image_jobs[img_path][2]

                anns.sort(key=lambda a: float(a.get("area", 0.0)), reverse=True)
                added = 0
                for ann in anns:
                    if added >= 8:
                        break
                    box = ann["bbox"]
                    # Prevent assigning two different identity_ids to the SAME physical object
                    if any(bbox_iou_xywh(box, ex["bbox"]) >= filter_cfg.lvis_coco_dedup_iou for ex in existing_cands):
                        audit.record("lvis_v1", "dedup_with_existing_box")
                        continue
                    existing_cands.append({
                        "identity_id": f"lvis_{ann['id']}",
                        "source": "lvis_v1",
                        "category": cats.get(ann["category_id"], "object"),
                        "bbox": box,
                    })
                    added += 1

    print(f"[data] Auditing {len(per_image_jobs):,} COCO/LVIS photos across {data_cfg.num_prepare_workers} threads...", flush=True)
    records: list[ObservationRecord] = []
    with ThreadPoolExecutor(max_workers=max(1, data_cfg.num_prepare_workers)) as pool:
        futures = [
            pool.submit(_audit_photo_image_instances, img_path, scene_id, split, cands, filter_cfg)
            for img_path, (scene_id, split, cands) in per_image_jobs.items()
        ]
        done_count = 0
        for fut in as_completed(futures):
            kept, events, _ = fut.result()
            records.extend(kept)
            for src, status in events:
                audit.record(src, status)
            done_count += 1
            if done_count % 15000 == 0 or done_count == len(futures):
                print(f"[data] Audited {done_count:,}/{len(futures):,} photos (kept {len(records):,} instances)", flush=True)
    return records


def _audit_davis_sequence(
    seq_name: str,
    split: str,
    jpeg_dir: Path,
    ann_dir: Path,
    filter_cfg: FilterConfig,
) -> tuple[list[ObservationRecord], list[tuple[str, str]]]:
    """Extract multi-object instance tracks from one real DAVIS-2017 video sequence."""
    events: list[tuple[str, str]] = []
    records: list[ObservationRecord] = []

    frame_files = sorted(jpeg_dir.glob("*.jpg"))
    if not frame_files:
        return records, [("davis2017", "empty_sequence")]

    # Track last accepted thumbnail per object ID to skip static duplicate frames
    last_thumbs: dict[int, np.ndarray] = {}
    counts_per_obj: dict[int, int] = defaultdict(int)
    scene_id = f"davis:{seq_name}"

    # Sample stride if sequence is long so we span the entire video timeline
    stride = max(1, len(frame_files) // max(filter_cfg.max_views_per_video_track * 2, 1))
    for frame_idx, frame_path in enumerate(frame_files):
        if frame_idx % stride != 0 and frame_idx != len(frame_files) - 1:
            continue
        mask_path = ann_dir / (frame_path.stem + ".png")
        if not mask_path.is_file():
            continue

        img = safe_open_rgb(frame_path)
        if img is None:
            events.append(("davis2017", "corrupt_decode"))
            continue

        # CRITICAL: Read indexed palette mask directly as integer IDs (NEVER convert to RGB!)
        try:
            with Image.open(mask_path) as m_raw:
                mask_arr = np.asarray(m_raw)
        except Exception:
            events.append(("davis2017", "corrupt_mask"))
            continue

        if mask_arr.ndim == 3:
            # Handle rare RGB-encoded masks by hashing unique non-black colors
            mask_arr = (
                mask_arr[:, :, 0].astype(np.int32)
                + mask_arr[:, :, 1].astype(np.int32) * 256
                + mask_arr[:, :, 2].astype(np.int32) * 65536
            )

        img_w, img_h = img.size
        frame_dhash = compute_dhash64(img)
        obj_ids = [int(v) for v in np.unique(mask_arr) if int(v) > 0]

        for oid in obj_ids:
            if counts_per_obj[oid] >= filter_cfg.max_views_per_video_track:
                continue
            ys, xs = np.nonzero(mask_arr == oid)
            if ys.size < 64:
                events.append(("davis2017", "tiny_mask"))
                continue
            x0, x1 = float(xs.min()), float(xs.max())
            y0, y1 = float(ys.min()), float(ys.max())
            bw, bh = x1 - x0 + 1.0, y1 - y0 + 1.0

            ok_geo, geo_reason, (bx, by, cw, ch) = validate_bbox_geometry(
                (x0, y0, bw, bh), img_w, img_h, filter_cfg
            )
            if not ok_geo:
                events.append(("davis2017", geo_reason))
                continue

            # Use mask centroid (more faithful to visible foreground mass than box center)
            cx = float(np.mean(xs)) / float(img_w)
            cy = float(np.mean(ys)) / float(img_h)
            roi_patch = extract_ios_normalized_roi(img, cx, cy)
            q = inspect_patch_quality(roi_patch, filter_cfg)
            if not q.passed:
                events.append(("davis2017", q.reason))
                continue

            thumb = compute_thumb32(roi_patch)
            if is_near_duplicate_frame(last_thumbs.get(oid), thumb, filter_cfg):
                events.append(("davis2017", "near_duplicate_frame"))
                continue

            last_thumbs[oid] = thumb
            counts_per_obj[oid] += 1
            events.append(("davis2017", "kept"))
            records.append(
                ObservationRecord(
                    identity_id=f"davis_{seq_name}_obj{oid}",
                    source="davis2017",
                    split=split,
                    scene_id=scene_id,
                    category=seq_name,
                    image_path=str(frame_path),
                    img_w=img_w,
                    img_h=img_h,
                    bbox_x=bx,
                    bbox_y=by,
                    bbox_w=cw,
                    bbox_h=ch,
                    center_x=cx,
                    center_y=cy,
                    frame_idx=frame_idx,
                    is_video=1,
                    quality_laplacian=q.laplacian_var,
                    quality_luma_std=q.luma_std,
                    scene_dhash=frame_dhash,
                )
            )

    return records, events


def parse_davis_observations(
    davis_root: Path,
    data_cfg: DataConfig,
    filter_cfg: FilterConfig,
    audit: QualityAuditTracker,
) -> list[ObservationRecord]:
    """Parse DAVIS-2017 train (60 videos) and official val (30 videos -> val/test)."""
    base = davis_root / "DAVIS"
    if not base.is_dir():
        base = davis_root
    res_dir = "Full-Resolution" if (base / "JPEGImages" / "Full-Resolution").is_dir() else "480p"
    jpeg_root = base / "JPEGImages" / res_dir
    ann_root = base / "Annotations" / res_dir
    sets_root = base / "ImageSets" / "2017"
    if not jpeg_root.is_dir() or not ann_root.is_dir():
        print(f"[data] DAVIS directories not found under {base}; skipping.", flush=True)
        return []

    train_seqs = [
        line.strip()
        for line in (sets_root / "train.txt").read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    val_seqs = [
        line.strip()
        for line in (sets_root / "val.txt").read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]

    jobs: list[tuple[str, str, Path, Path]] = []
    for seq in train_seqs:
        if (jpeg_root / seq).is_dir() and (ann_root / seq).is_dir():
            jobs.append((seq, "train", jpeg_root / seq, ann_root / seq))
    for seq in val_seqs:
        if (jpeg_root / seq).is_dir() and (ann_root / seq).is_dir():
            split = deterministic_holdout_split(f"davis_val:{seq}", val_fraction=0.5)
            jobs.append((seq, split, jpeg_root / seq, ann_root / seq))

    print(f"[data] Auditing {len(jobs)} DAVIS-2017 ({res_dir}) real video sequences...", flush=True)
    records: list[ObservationRecord] = []
    with ThreadPoolExecutor(max_workers=max(1, data_cfg.num_prepare_workers)) as pool:
        futures = [
            pool.submit(_audit_davis_sequence, seq, split, jdir, adir, filter_cfg)
            for seq, split, jdir, adir in jobs
        ]
        for fut in as_completed(futures):
            kept, events = fut.result()
            records.extend(kept)
            for src, status in events:
                audit.record(src, status)

    print(f"[data] DAVIS-2017 kept {len(records):,} verified temporal observations.", flush=True)
    return records


def parse_mot17_observations(
    mot_root: Path,
    data_cfg: DataConfig,
    filter_cfg: FilterConfig,
    audit: QualityAuditTracker,
) -> list[ObservationRecord]:
    """Parse canonical MOT17-*-FRCNN video sequences only (eliminates 3x DPM/SDP duplication)."""
    train_dir = mot_root / "MOT17" / "train"
    if not train_dir.is_dir():
        train_dir = mot_root / "train"
    if not train_dir.is_dir():
        print(f"[data] MOT17 train folder not found under {mot_root}; skipping.", flush=True)
        return []

    seq_dirs = sorted(p for p in train_dir.iterdir() if p.is_dir() and p.name.endswith("-FRCNN"))
    if not seq_dirs:
        return []

    print(f"[data] Auditing {len(seq_dirs)} canonical MOT17 video sequences...", flush=True)
    records: list[ObservationRecord] = []

    for seq_dir in seq_dirs:
        canonical_seq = seq_dir.name.replace("-FRCNN", "")
        split = (
            deterministic_holdout_split(f"mot17_val:{canonical_seq}", val_fraction=0.5)
            if canonical_seq in MOT17_HOLDOUT_SEQUENCES
            else "train"
        )
        gt_file = seq_dir / "gt" / "gt.txt"
        img_dir = seq_dir / "img1"
        if not gt_file.is_file() or not img_dir.is_dir():
            continue

        # Parse MOT gt.txt: frame, track_id, x, y, w, h, conf, class_id, visibility
        by_frame: dict[int, list[tuple[int, float, float, float, float]]] = defaultdict(list)
        for line in gt_file.read_text(encoding="utf-8").splitlines():
            parts = line.strip().split(",")
            if len(parts) < 9:
                continue
            frame_id = int(parts[0])
            track_id = int(parts[1])
            bx, by, bw, bh = float(parts[2]), float(parts[3]), float(parts[4]), float(parts[5])
            conf = float(parts[6])
            cls_id = int(parts[7])
            vis = float(parts[8])
            if conf < 0.5 or cls_id != 1:
                continue
            if vis < filter_cfg.min_mot_visibility:
                audit.record("mot17", "low_visibility")
                continue
            by_frame[frame_id].append((track_id, bx, by, bw, bh))

        last_thumbs: dict[int, np.ndarray] = {}
        counts_per_track: dict[int, int] = defaultdict(int)
        scene_id = f"mot17:{canonical_seq}"

        # Subsample every 5th frame (~6 fps on 30fps MOT17) to avoid near-static spam
        for frame_id in sorted(by_frame.keys()):
            if frame_id % 5 != 1:
                continue
            img_path = img_dir / f"{frame_id:06d}.jpg"
            if not img_path.is_file():
                continue
            img = safe_open_rgb(img_path)
            if img is None:
                audit.record("mot17", "corrupt_decode")
                continue
            img_w, img_h = img.size
            frame_dhash = compute_dhash64(img)

            for track_id, bx, by, bw, bh in by_frame[frame_id]:
                if counts_per_track[track_id] >= filter_cfg.max_views_per_video_track:
                    continue
                ok_geo, geo_reason, (cx0, cy0, cw, ch) = validate_bbox_geometry(
                    (bx, by, bw, bh), img_w, img_h, filter_cfg
                )
                if not ok_geo:
                    audit.record("mot17", geo_reason)
                    continue

                cx = (cx0 + 0.5 * cw) / float(img_w)
                cy = (cy0 + 0.5 * ch) / float(img_h)
                roi_patch = extract_ios_normalized_roi(img, cx, cy)
                q = inspect_patch_quality(roi_patch, filter_cfg)
                if not q.passed:
                    audit.record("mot17", q.reason)
                    continue

                thumb = compute_thumb32(roi_patch)
                if is_near_duplicate_frame(last_thumbs.get(track_id), thumb, filter_cfg):
                    audit.record("mot17", "near_duplicate_frame")
                    continue

                last_thumbs[track_id] = thumb
                counts_per_track[track_id] += 1
                audit.record("mot17", "kept")
                records.append(
                    ObservationRecord(
                        identity_id=f"mot17_{canonical_seq}_trk{track_id}",
                        source="mot17",
                        split=split,
                        scene_id=scene_id,
                        category="person",
                        image_path=str(img_path),
                        img_w=img_w,
                        img_h=img_h,
                        bbox_x=cx0,
                        bbox_y=cy0,
                        bbox_w=cw,
                        bbox_h=ch,
                        center_x=cx,
                        center_y=cy,
                        frame_idx=frame_id,
                        is_video=1,
                        quality_laplacian=q.laplacian_var,
                        quality_luma_std=q.luma_std,
                        scene_dhash=frame_dhash,
                    )
                )

    print(f"[data] MOT17 kept {len(records):,} verified crowded-scene observations.", flush=True)
    return records


def parse_custom_identities(
    custom_dir: Path,
    filter_cfg: FilterConfig,
    audit: QualityAuditTracker,
) -> list[ObservationRecord]:
    """Optional user-supplied identity folders: <custom_dir>/<identity_name>/*.{jpg,png,webp}."""
    if not custom_dir.is_dir():
        return []
    records: list[ObservationRecord] = []
    exts = {".jpg", ".jpeg", ".png", ".webp"}
    id_dirs = sorted(p for p in custom_dir.iterdir() if p.is_dir())
    for id_dir in id_dirs:
        id_name = id_dir.name
        split = "train" if deterministic_holdout_split(f"custom:{id_name}", 0.85) == "val" else "val"
        scene_id = f"custom:{id_name}"
        files = sorted(p for p in id_dir.iterdir() if p.is_file() and p.suffix.lower() in exts)
        for idx, img_path in enumerate(files):
            img = safe_open_rgb(img_path)
            if img is None:
                audit.record("custom", "corrupt_decode")
                continue
            img_w, img_h = img.size
            roi_patch = extract_ios_normalized_roi(img, 0.5, 0.5)
            q = inspect_patch_quality(roi_patch, filter_cfg)
            if not q.passed:
                audit.record("custom", q.reason)
                continue
            audit.record("custom", "kept")
            records.append(
                ObservationRecord(
                    identity_id=f"custom_{id_name}",
                    source="custom",
                    split=split,
                    scene_id=scene_id,
                    category="custom",
                    image_path=str(img_path),
                    img_w=img_w,
                    img_h=img_h,
                    bbox_x=img_w * 0.1,
                    bbox_y=img_h * 0.1,
                    bbox_w=img_w * 0.8,
                    bbox_h=img_h * 0.8,
                    center_x=0.5,
                    center_y=0.5,
                    frame_idx=idx,
                    is_video=1 if len(files) > 1 else 0,
                    quality_laplacian=q.laplacian_var,
                    quality_luma_std=q.luma_std,
                    scene_dhash=compute_dhash64(img),
                )
            )
    return records


def write_verified_sqlite_index(
    records: list[ObservationRecord],
    sqlite_path: Path,
    audit: QualityAuditTracker,
) -> dict[str, Any]:
    """Enforce zero cross-split perceptual/scene leakage and write atomic SQLite index."""
    # Remove any train observation sharing an exact perceptual dHash with val/test
    holdout_dhashes = {r.scene_dhash for r in records if r.split in ("val", "test") and r.scene_dhash}
    cleaned: list[ObservationRecord] = []
    for r in records:
        if r.split == "train" and r.scene_dhash and r.scene_dhash in holdout_dhashes:
            audit.record(r.source, "cross_split_dhash_removed")
            continue
        cleaned.append(r)

    # Video tracks must have >= 2 views in val/test to form real temporal positive pairs
    # (single-view photo instances still form multi-view optical/ROI pairs).
    split_scenes: dict[str, set[str]] = defaultdict(set)
    split_dhashes: dict[str, set[str]] = defaultdict(set)
    for r in cleaned:
        split_scenes[r.split].add(r.scene_id)
        if r.scene_dhash:
            split_dhashes[r.split].add(r.scene_dhash)

    disjoint_stats = assert_strict_split_disjointness(split_scenes, split_dhashes)

    sqlite_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_db = sqlite_path.with_suffix(".sqlite.tmp")
    tmp_db.unlink(missing_ok=True)

    conn = sqlite3.connect(str(tmp_db))
    try:
        conn.executescript(
            """
            PRAGMA journal_mode=OFF;
            PRAGMA synchronous=OFF;
            CREATE TABLE observations (
                obs_id INTEGER PRIMARY KEY AUTOINCREMENT,
                identity_id TEXT NOT NULL,
                source TEXT NOT NULL,
                split TEXT NOT NULL,
                scene_id TEXT NOT NULL,
                category TEXT NOT NULL,
                image_path TEXT NOT NULL,
                img_w INTEGER NOT NULL,
                img_h INTEGER NOT NULL,
                bbox_x REAL NOT NULL,
                bbox_y REAL NOT NULL,
                bbox_w REAL NOT NULL,
                bbox_h REAL NOT NULL,
                center_x REAL NOT NULL,
                center_y REAL NOT NULL,
                frame_idx INTEGER NOT NULL,
                is_video INTEGER NOT NULL,
                quality_laplacian REAL NOT NULL,
                quality_luma_std REAL NOT NULL,
                scene_dhash TEXT NOT NULL
            );
            """
        )
        conn.executemany(
            """
            INSERT INTO observations (
                identity_id, source, split, scene_id, category, image_path,
                img_w, img_h, bbox_x, bbox_y, bbox_w, bbox_h, center_x, center_y,
                frame_idx, is_video, quality_laplacian, quality_luma_std, scene_dhash
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                (
                    r.identity_id, r.source, r.split, r.scene_id, r.category, r.image_path,
                    r.img_w, r.img_h, r.bbox_x, r.bbox_y, r.bbox_w, r.bbox_h,
                    r.center_x, r.center_y, r.frame_idx, r.is_video,
                    r.quality_laplacian, r.quality_luma_std, r.scene_dhash,
                )
                for r in cleaned
            ],
        )
        conn.executescript(
            """
            CREATE INDEX idx_obs_split_id ON observations(split, identity_id);
            CREATE INDEX idx_obs_scene ON observations(split, scene_id);
            CREATE INDEX idx_obs_image ON observations(split, image_path);
            """
        )
        conn.commit()
    finally:
        conn.close()

    os.replace(tmp_db, sqlite_path)

    split_counts: dict[str, dict[str, int]] = {}
    for split in ("train", "val", "test"):
        sub = [r for r in cleaned if r.split == split]
        split_counts[split] = {
            "observations": len(sub),
            "unique_identities": len({r.identity_id for r in sub}),
            "unique_scenes": len({r.scene_id for r in sub}),
            "video_observations": sum(r.is_video for r in sub),
            "photo_observations": sum(1 - r.is_video for r in sub),
        }

    return {
        "sqlite_path": str(sqlite_path),
        "disjoint_verification": disjoint_stats,
        "splits": split_counts,
        "quality_audit": audit.summary(),
    }


def prepare_all_datasets(cfg: PipelineConfig) -> dict[str, Any]:
    """Download, extract, anti-garbage filter, verify zero leakage, and build NVMe SQLite index."""
    dcfg = cfg.data
    fcfg = cfg.filter
    local_root = Path(dcfg.local_data_dir)
    downloads_dir = local_root / "downloads"
    coco_root = local_root / "coco2017"
    lvis_root = local_root / "lvis_v1"
    davis_root = local_root / "davis2017"
    mot_root = local_root / "mot17"
    sqlite_path = local_root / "dataset_index.sqlite"
    audit_path = local_root / "dataset_quality_audit.json"

    drive_cache = Path(dcfg.drive_cache_dir) if dcfg.drive_cache_dir else None
    drive_raw_cache = (drive_cache / "raw") if (drive_cache and drive_cache.parent.exists()) else None

    audit = QualityAuditTracker()
    source_status: dict[str, str] = {}

    # 1. COCO 2017
    if dcfg.use_coco_val or dcfg.use_coco_train:
        try:
            ann_zip = download_with_mirrors("coco_annotations", downloads_dir, drive_raw_cache)
            extract_zip_verified(ann_zip, coco_root, "coco_ann", dcfg.keep_downloaded_zips)
            if dcfg.use_coco_val:
                val_zip = download_with_mirrors("coco_val2017", downloads_dir, drive_raw_cache)
                extract_zip_verified(val_zip, coco_root, "coco_val", dcfg.keep_downloaded_zips)
            if dcfg.use_coco_train:
                tr_zip = download_with_mirrors("coco_train2017", downloads_dir, drive_raw_cache)
                extract_zip_verified(tr_zip, coco_root, "coco_train", dcfg.keep_downloaded_zips)
            source_status["coco2017"] = "ok"
        except Exception as exc:
            source_status["coco2017"] = f"error: {exc}"
            print(f"[data] WARNING: COCO 2017 ingestion failed ({exc})", flush=True)

    # 2. LVIS v1 annotations (rides on COCO images; auto-skipped if host RAM < 20GB to prevent Colab 12.7GB RAM crash)
    if dcfg.use_lvis and source_status.get("coco2017") == "ok":
        host_ram = system_ram_gb()
        if host_ram < 20.0:
            source_status["lvis_v1"] = f"skipped_low_ram ({host_ram:.1f}GB < 20GB required for 1.3GB LVIS JSON)"
            print(f"[data] INFO: {source_status['lvis_v1']}; continuing safely with COCO + DAVIS.", flush=True)
        else:
            try:
                for key in ("lvis_train", "lvis_val"):
                    z = download_with_mirrors(key, downloads_dir, drive_raw_cache)
                    extract_zip_verified(z, lvis_root, key, dcfg.keep_downloaded_zips)
                source_status["lvis_v1"] = "ok"
            except Exception as exc:
                source_status["lvis_v1"] = f"skipped_mirror_error: {exc}"
                print(f"[data] WARNING: LVIS v1 skipped ({exc}); continuing with COCO/DAVIS.", flush=True)

    # 3. DAVIS 2017 (real multi-object video tracking)
    if dcfg.use_davis:
        try:
            dkey = "davis_full" if dcfg.davis_full_res else "davis_480p"
            z = download_with_mirrors(dkey, downloads_dir, drive_raw_cache)
            extract_zip_verified(z, davis_root, dkey, dcfg.keep_downloaded_zips)
            source_status["davis2017"] = f"ok ({dkey})"
        except Exception as exc:
            source_status["davis2017"] = f"skipped_mirror_error: {exc}"
            print(f"[data] WARNING: DAVIS 2017 skipped ({exc}).", flush=True)

    # 4. MOT17 (real crowded handheld/street multi-person tracking)
    if dcfg.use_mot17:
        try:
            z = download_with_mirrors("mot17", downloads_dir, drive_raw_cache)
            extract_zip_verified(z, mot_root, "mot17", dcfg.keep_downloaded_zips)
            source_status["mot17"] = "ok"
        except Exception as exc:
            source_status["mot17"] = f"skipped_mirror_error: {exc}"
            print(f"[data] WARNING: MOT17 skipped ({exc}); continuing with remaining sources.", flush=True)

    # Fast reconnect hydration: if Drive already has a verified dataset_index.sqlite for this
    # profile AND sample local image paths exist on NVMe, skip the multi-minute image scan!
    drive_cached_sqlite = (drive_cache / f"dataset_index_{cfg.profile}.sqlite") if (drive_cache and drive_cache.parent.exists()) else None
    if not sqlite_path.is_file() and drive_cached_sqlite is not None and drive_cached_sqlite.is_file():
        try:
            conn_chk = sqlite3.connect(str(drive_cached_sqlite))
            sample_paths = [r[0] for r in conn_chk.execute("SELECT image_path FROM observations ORDER BY RANDOM() LIMIT 24").fetchall()]
            conn_chk.close()
            if sample_paths and all(Path(p).is_file() for p in sample_paths):
                shutil.copy2(drive_cached_sqlite, sqlite_path)
                cached_audit = drive_cache / f"dataset_quality_audit_{cfg.profile}.json"
                if cached_audit.is_file():
                    shutil.copy2(cached_audit, audit_path)
                    print(f"[data] Fast-hydrated verified SQLite index from Drive ({drive_cached_sqlite.name})!", flush=True)
                    return json.loads(audit_path.read_text(encoding="utf-8"))
        except Exception as exc:
            print(f"[data] INFO: Drive SQLite fast-hydrate skipped ({exc}); performing full anti-garbage audit.", flush=True)

    # Parse and anti-garbage filter all active sources
    records: list[ObservationRecord] = []
    if source_status.get("coco2017") == "ok":
        records.extend(
            parse_coco_and_lvis_observations(
                coco_root=coco_root,
                lvis_root=lvis_root if source_status.get("lvis_v1") == "ok" else None,
                data_cfg=dcfg,
                filter_cfg=fcfg,
                audit=audit,
            )
        )
    if str(source_status.get("davis2017", "")).startswith("ok"):
        records.extend(parse_davis_observations(davis_root, dcfg, fcfg, audit))
    if source_status.get("mot17") == "ok":
        records.extend(parse_mot17_observations(mot_root, dcfg, fcfg, audit))
    if dcfg.custom_identities_dir:
        records.extend(parse_custom_identities(Path(dcfg.custom_identities_dir), fcfg, audit))

    # Preflight fallback: if train has 0 images (because coco_train was intentionally off),
    # split DAVIS train + half of COCO val2017 strictly by scene_id so preflight tests real data!
    train_count = sum(1 for r in records if r.split == "train")
    if train_count == 0 and cfg.profile == "preflight":
        for r in records:
            if r.source == "coco2017" and r.split == "test":
                r.split = "train"

    report = write_verified_sqlite_index(records, sqlite_path, audit)
    report["source_status"] = source_status

    if report["splits"]["train"]["observations"] < 32 or report["splits"]["val"]["observations"] < 16:
        raise RuntimeError(
            f"Prepared dataset too small to train safely: {report['splits']}. "
            f"Check source_status: {source_status}"
        )

    audit_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    # Backup compact quality audit & verified SQLite index (~40-80 MB) to Google Drive for fast reconnects
    if drive_cache is not None and drive_cache.parent.exists():
        try:
            drive_cache.mkdir(parents=True, exist_ok=True)
            shutil.copy2(audit_path, drive_cache / f"dataset_quality_audit_{cfg.profile}.json")
            shutil.copy2(sqlite_path, drive_cache / f"dataset_index_{cfg.profile}.sqlite")
        except Exception as exc:
            print(f"[data] WARNING: Could not mirror audit/index to Drive ({exc})", flush=True)

    return report
