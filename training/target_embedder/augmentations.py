"""iOS 0.16x0.16 ROI geometry, realistic handheld camera degradations, and episodic hard-negative sampling.

Every training batch outputs RGB [0, 1] tensors (N, 3, 128, 128) fed directly
into ImageInputEmbedder so training and CoreML runtime share identical
ImageNet normalization with zero preprocessing skew.
"""
from __future__ import annotations

import io
import math
import random
import sqlite3
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
import torch
from PIL import Image, ImageEnhance, ImageFilter
from torch.utils.data import Dataset

from . import INPUT_SIZE, IOS_ROI_SIZE
from .data_filter import bbox_iou_xywh, extract_ios_normalized_roi, safe_open_rgb

try:
    import cv2  # type: ignore
except Exception:
    cv2 = None


@dataclass(frozen=True)
class IndexedObs:
    obs_id: int
    identity_id: str
    source: str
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


def pil_to_float01_tensor(img: Image.Image) -> torch.Tensor:
    """Convert 128x128 RGB PIL image -> float32 CHW tensor in [0.0, 1.0]."""
    arr = np.asarray(img, dtype=np.float32) * (1.0 / 255.0)
    return torch.from_numpy(np.ascontiguousarray(arr.transpose(2, 0, 1)))


def extract_training_roi(
    img: Image.Image,
    obs: IndexedObs,
    rng: random.Random,
    mode: str | None = None,
) -> Image.Image:
    """Extract a 128x128 crop matching NeuralTargetTracker's 0.16x0.16 runtime geometry.

    Modes:
      - ios_exact:       0.16x0.16 normalized ROI + realistic +-13% tracker drift jitter
      - zoom_multiscale: 0.09..0.28 normalized ROI simulating 0.5x <-> 1x <-> 2x <-> 3x zoom
      - tight_object:    1.0x..1.35x padded object bbox scaled to 128x128
      - val_exact:       zero-jitter exact NeuralTargetTracker.swift:106-112 crop
    """
    if mode is None:
        r = rng.random()
        if r < 0.55:
            mode = "ios_exact"
        elif r < 0.85:
            mode = "zoom_multiscale"
        else:
            mode = "tight_object"

    if mode == "val_exact":
        return extract_ios_normalized_roi(img, obs.center_x, obs.center_y, IOS_ROI_SIZE, INPUT_SIZE)

    if mode == "ios_exact":
        jitter_x = rng.uniform(-0.022, 0.022)  # ~ +-13.7% of 0.16 ROI width
        jitter_y = rng.uniform(-0.022, 0.022)
        roi_sz = IOS_ROI_SIZE * rng.uniform(0.90, 1.12)
        return extract_ios_normalized_roi(img, obs.center_x + jitter_x, obs.center_y + jitter_y, roi_sz, INPUT_SIZE)

    if mode == "zoom_multiscale":
        jitter_x = rng.uniform(-0.025, 0.025)
        jitter_y = rng.uniform(-0.025, 0.025)
        roi_sz = rng.uniform(0.095, 0.28)
        return extract_ios_normalized_roi(img, obs.center_x + jitter_x, obs.center_y + jitter_y, roi_sz, INPUT_SIZE)

    # tight_object: object-centered crop with aspect-preserving or mild .scaleFill stretch
    w, h = img.size
    pad = rng.uniform(1.02, 1.35)
    bw = obs.bbox_w * pad
    bh = obs.bbox_h * pad
    cx = obs.bbox_x + 0.5 * obs.bbox_w + rng.uniform(-0.08, 0.08) * obs.bbox_w
    cy = obs.bbox_y + 0.5 * obs.bbox_h + rng.uniform(-0.08, 0.08) * obs.bbox_h
    x0 = max(0, int(round(cx - 0.5 * bw)))
    y0 = max(0, int(round(cy - 0.5 * bh)))
    x1 = min(w, int(round(cx + 0.5 * bw)))
    y1 = min(h, int(round(cy + 0.5 * bh)))
    if x1 - x0 < 8 or y1 - y0 < 8:
        return extract_ios_normalized_roi(img, obs.center_x, obs.center_y, IOS_ROI_SIZE, INPUT_SIZE)
    return img.crop((x0, y0, x1, y1)).resize((INPUT_SIZE, INPUT_SIZE), Image.Resampling.BILINEAR)


def sample_background_shift_crop(
    img: Image.Image,
    obs: IndexedObs,
    rng: random.Random,
) -> Image.Image:
    """Sample a same-frame 0.16x0.16 background-drift hard negative away from the target."""
    w, h = img.size
    target_box = (obs.bbox_x, obs.bbox_y, obs.bbox_w, obs.bbox_h)
    best_crop: Image.Image | None = None
    best_std = -1.0

    for _ in range(10):
        angle = rng.uniform(0.0, 2.0 * math.pi)
        dist = rng.uniform(0.20, 0.40)
        nx = min(0.92, max(0.08, obs.center_x + math.cos(angle) * dist))
        ny = min(0.92, max(0.08, obs.center_y + math.sin(angle) * dist))
        if math.hypot(nx - obs.center_x, ny - obs.center_y) < 0.16:
            continue

        cand_box = ((nx - 0.08) * w, (ny - 0.08) * h, 0.16 * w, 0.16 * h)
        if bbox_iou_xywh(cand_box, target_box) > 0.12:
            continue

        crop = extract_ios_normalized_roi(img, nx, ny, IOS_ROI_SIZE, INPUT_SIZE)
        arr = np.asarray(crop, dtype=np.float32)
        std = float(np.std(arr))
        if std > best_std:
            best_std = std
            best_crop = crop
        if std >= 14.0:
            return crop

    if best_crop is not None:
        return best_crop

    # Fallback: opposite quadrant in the same frame
    ox = 0.22 if obs.center_x > 0.5 else 0.78
    oy = 0.22 if obs.center_y > 0.5 else 0.78
    return extract_ios_normalized_roi(img, ox, oy, IOS_ROI_SIZE, INPUT_SIZE)


class HandheldOpticalAugment:
    """Realistic iPhone handheld camera optical & sensor degradations.

    Preserves identity semantics while simulating:
      - directional motion blur (hand shake / fast pan)
      - autofocus hunt / mild defocus blur
      - 2500K-9000K white balance + exposure/gamma + directional shadow ramp
      - low-light ISO sensor shot + read noise
      - mild rotation & perspective angle change
      - JPEG/HEVC recompression artifacts
      - edge-only partial occlusion (hand / bystander passing border)
    """

    def __init__(self, strong: bool = True) -> None:
        self.strong = strong

    def _directional_motion_blur(self, arr: np.ndarray, rng: random.Random) -> np.ndarray:
        ksize = rng.choice([3, 5, 7])
        angle = rng.uniform(0.0, 180.0)
        kernel = np.zeros((ksize, ksize), dtype=np.float32)
        center = ksize // 2
        rad = math.radians(angle)
        dx, dy = math.cos(rad), math.sin(rad)
        for t in np.linspace(-center, center, ksize * 2):
            x = int(round(center + t * dx))
            y = int(round(center + t * dy))
            if 0 <= x < ksize and 0 <= y < ksize:
                kernel[y, x] = 1.0
        s = float(kernel.sum())
        if s <= 0:
            return arr
        kernel /= s
        if cv2 is not None:
            return cv2.filter2D(arr, -1, kernel)
        # Pure-PIL fallback blur
        return np.asarray(
            Image.fromarray(arr.astype(np.uint8)).filter(ImageFilter.BoxBlur(radius=1)),
            dtype=np.float32,
        )

    def _color_temp_and_lighting(self, img: Image.Image, rng: random.Random) -> Image.Image:
        if rng.random() < 0.70:
            img = ImageEnhance.Brightness(img).enhance(rng.uniform(0.62, 1.42))
        if rng.random() < 0.65:
            img = ImageEnhance.Contrast(img).enhance(rng.uniform(0.70, 1.40))
        if rng.random() < 0.65:
            img = ImageEnhance.Color(img).enhance(rng.uniform(0.55, 1.45))

        arr = np.asarray(img, dtype=np.float32)
        # White balance 2500K (warm) <-> 9000K (cool)
        if rng.random() < 0.65:
            warm = rng.random() < 0.5
            r_gain = rng.uniform(1.04, 1.24) if warm else rng.uniform(0.78, 0.96)
            g_gain = rng.uniform(0.95, 1.05)
            b_gain = rng.uniform(0.76, 0.95) if warm else rng.uniform(1.05, 1.26)
            arr[:, :, 0] *= r_gain
            arr[:, :, 1] *= g_gain
            arr[:, :, 2] *= b_gain

        # Directional shadow / sun gradient across the frame
        if rng.random() < 0.40:
            h, w, _ = arr.shape
            angle = rng.uniform(0.0, 2.0 * math.pi)
            yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
            xx = (xx / max(w - 1, 1)) - 0.5
            yy = (yy / max(h - 1, 1)) - 0.5
            proj = xx * math.cos(angle) + yy * math.sin(angle)
            lo = rng.uniform(0.48, 0.80)
            hi = rng.uniform(1.02, 1.22)
            ramp = np.clip((proj + 0.5), 0.0, 1.0) * (hi - lo) + lo
            arr *= ramp[:, :, None]

        # Gamma curve shift (HDR tone-mapping variance)
        if rng.random() < 0.35:
            gamma = rng.uniform(0.75, 1.35)
            arr = np.power(np.clip(arr / 255.0, 0.0, 1.0), gamma) * 255.0

        return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))

    def _sensor_noise(self, arr: np.ndarray, rng: random.Random) -> np.ndarray:
        np_rng = np.random.default_rng(rng.randint(0, (1 << 31) - 1))
        sigma = rng.uniform(2.5, 13.0)
        # Signal-dependent shot + read noise approximation
        noise = np_rng.normal(0.0, sigma, size=arr.shape).astype(np.float32)
        shot_scale = np.sqrt(np.clip(arr, 1.0, 255.0) / 255.0)
        return np.clip(arr + noise * (0.45 + 0.55 * shot_scale), 0.0, 255.0)

    def _border_partial_occlusion(self, arr: np.ndarray, rng: random.Random) -> np.ndarray:
        """Occlude only a border strip/corner (never erases the target's core center)."""
        h, w, _ = arr.shape
        side = rng.choice(["left", "right", "top", "bottom"])
        frac = rng.uniform(0.10, 0.24)
        fill_val = np.array([rng.randint(15, 235) for _ in range(3)], dtype=np.float32)
        out = arr.copy()
        if side == "left":
            out[:, : max(4, int(w * frac)), :] = fill_val
        elif side == "right":
            out[:, w - max(4, int(w * frac)) :, :] = fill_val
        elif side == "top":
            out[: max(4, int(h * frac)), :, :] = fill_val
        else:
            out[h - max(4, int(h * frac)) :, :, :] = fill_val
        return out

    def _jpeg_artifacts(self, img: Image.Image, rng: random.Random) -> Image.Image:
        buf = io.BytesIO()
        q = rng.randint(38, 82)
        img.save(buf, format="JPEG", quality=q)
        buf.seek(0)
        return Image.open(buf).convert("RGB")

    def __call__(self, img: Image.Image, rng: random.Random) -> Image.Image:
        out = img
        if rng.random() < 0.45:
            out = out.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
        if rng.random() < 0.45:
            angle = rng.uniform(-14.0, 14.0)
            out = out.rotate(angle, resample=Image.Resampling.BILINEAR, expand=False)

        out = self._color_temp_and_lighting(out, rng)
        arr = np.asarray(out, dtype=np.float32)

        blur_p = 0.35 if self.strong else 0.15
        if rng.random() < blur_p:
            if rng.random() < 0.65:
                arr = self._directional_motion_blur(arr, rng)
            else:
                out = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))
                out = out.filter(ImageFilter.GaussianBlur(radius=rng.uniform(0.4, 1.3)))
                arr = np.asarray(out, dtype=np.float32)

        if rng.random() < (0.35 if self.strong else 0.15):
            arr = self._sensor_noise(arr, rng)

        if self.strong and rng.random() < 0.25:
            arr = self._border_partial_occlusion(arr, rng)

        out = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))
        if rng.random() < 0.28:
            out = self._jpeg_artifacts(out, rng)

        if out.size != (INPUT_SIZE, INPUT_SIZE):
            out = out.resize((INPUT_SIZE, INPUT_SIZE), Image.Resampling.BILINEAR)
        return out


class EpisodicTrackingDataset(Dataset):
    """Balanced video + photo episodic dataset with explicit same-frame & background hard negatives.

    Each __getitem__ returns ONE identity episode:
      - K positive views (multi-frame temporal views for video tracks, or multi-ROI/optical views for photos)
      - 1 same-frame distractor hard negative (different object instance in the SAME scene/frame,
        falling back to a different identity of the SAME category)
      - 1 same-frame background-drift hard negative (shifted 0.16x0.16 crop in the SAME frame)
    """

    def __init__(
        self,
        sqlite_path: Path,
        split: str = "train",
        steps_per_epoch: int = 1200,
        identities_per_batch: int = 64,
        views_per_identity: int = 4,
        hard_negs_per_identity: int = 2,
        video_sample_ratio: float = 0.35,
        seed: int = 2026,
    ) -> None:
        self.sqlite_path = Path(sqlite_path)
        self.split = split
        self.views_per_identity = max(2, views_per_identity)
        self.hard_negs_per_identity = max(0, min(2, hard_negs_per_identity))
        self.video_sample_ratio = video_sample_ratio
        self.seed = seed
        self.epoch = 0
        self.augment = HandheldOpticalAugment(strong=(split == "train"))

        # Load verified split rows into compact memory structures (zero SQLite lock contention in workers)
        self.by_identity: dict[str, list[IndexedObs]] = defaultdict(list)
        self.by_image: dict[str, list[IndexedObs]] = defaultdict(list)
        self.by_category: dict[str, list[str]] = defaultdict(list)

        conn = sqlite3.connect(str(self.sqlite_path))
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

        for row in rows:
            obs = IndexedObs(*row)
            self.by_identity[obs.identity_id].append(obs)
            self.by_image[obs.image_path].append(obs)

        self.video_identities: list[str] = []
        self.photo_identities: list[str] = []
        for iid, obs_list in self.by_identity.items():
            obs_list.sort(key=lambda o: o.frame_idx)
            cat = obs_list[0].category
            self.by_category[cat].append(iid)
            if obs_list[0].is_video and len(obs_list) >= 2:
                self.video_identities.append(iid)
            else:
                self.photo_identities.append(iid)

        self.all_identities = self.video_identities + self.photo_identities
        if not self.all_identities:
            raise RuntimeError(f"No observations found in {sqlite_path} for split={split!r}")

        self.num_episodes = max(1, steps_per_epoch * identities_per_batch)

    def set_epoch(self, epoch: int) -> None:
        self.epoch = int(epoch)

    def __len__(self) -> int:
        return self.num_episodes

    def _pick_identity(self, rng: random.Random) -> str:
        if self.video_identities and self.photo_identities:
            if rng.random() < self.video_sample_ratio:
                return rng.choice(self.video_identities)
            return rng.choice(self.photo_identities)
        return rng.choice(self.all_identities)

    def _pick_same_frame_distractor(self, anchor: IndexedObs, rng: random.Random) -> tuple[IndexedObs | None, bool]:
        """Find another distinct object in the EXACT SAME image/frame, or same-category hard negative."""
        peers = [
            o for o in self.by_image.get(anchor.image_path, [])
            if o.identity_id != anchor.identity_id
            and bbox_iou_xywh(
                (o.bbox_x, o.bbox_y, o.bbox_w, o.bbox_h),
                (anchor.bbox_x, anchor.bbox_y, anchor.bbox_w, anchor.bbox_h),
            ) < 0.35
        ]
        if peers:
            return rng.choice(peers), True

        # Fallback: different identity in the same semantic category (e.g. different bottle / person)
        same_cat_ids = self.by_category.get(anchor.category, [])
        if len(same_cat_ids) >= 2:
            for _ in range(6):
                other_id = rng.choice(same_cat_ids)
                if other_id != anchor.identity_id:
                    return rng.choice(self.by_identity[other_id]), False

        # Last fallback: any distinct identity
        for _ in range(6):
            other_id = rng.choice(self.all_identities)
            if other_id != anchor.identity_id:
                return rng.choice(self.by_identity[other_id]), False
        return None, False

    def __getitem__(self, idx: int) -> dict[str, Any]:
        rng = random.Random(self.seed + self.epoch * 1_000_003 + idx * 7919)

        # Retry up to 5 times if an image on disk became unreadable mid-run
        for _ in range(5):
            iid = self._pick_identity(rng)
            obs_list = self.by_identity[iid]
            anchor_obs = rng.choice(obs_list)
            anchor_img = safe_open_rgb(Path(anchor_obs.image_path))
            if anchor_img is None:
                continue

            # Sample K positive views: for video tracks pick distinct frames across time!
            pos_tensors: list[torch.Tensor] = []
            if len(obs_list) >= self.views_per_identity:
                chosen_obs = rng.sample(obs_list, k=self.views_per_identity)
            elif len(obs_list) > 1:
                chosen_obs = [rng.choice(obs_list) for _ in range(self.views_per_identity)]
                chosen_obs[0] = anchor_obs
                if chosen_obs[1].obs_id == anchor_obs.obs_id:
                    others = [o for o in obs_list if o.obs_id != anchor_obs.obs_id]
                    if others:
                        chosen_obs[1] = rng.choice(others)
            else:
                chosen_obs = [anchor_obs] * self.views_per_identity

            img_cache: dict[str, Image.Image] = {anchor_obs.image_path: anchor_img}
            for k_idx, o in enumerate(chosen_obs):
                im = img_cache.get(o.image_path)
                if im is None:
                    im = safe_open_rgb(Path(o.image_path)) or anchor_img
                    img_cache[o.image_path] = im
                # First view uses exact iOS 0.16 geometry with mild augmentation (simulates Anchor T0)
                mode = "ios_exact" if k_idx == 0 else None
                crop = extract_training_roi(im, o, rng, mode=mode)
                if k_idx > 0 or rng.random() < 0.65:
                    crop = self.augment(crop, rng)
                pos_tensors.append(pil_to_float01_tensor(crop))

            hard_neg_tensors: list[torch.Tensor] = []
            if self.hard_negs_per_identity >= 1:
                # Hard negative #1: same-frame distractor object (or same-category object)
                distractor_obs, _ = self._pick_same_frame_distractor(anchor_obs, rng)
                if distractor_obs is not None:
                    d_img = img_cache.get(distractor_obs.image_path)
                    if d_img is None:
                        d_img = safe_open_rgb(Path(distractor_obs.image_path))
                    if d_img is not None:
                        d_crop = extract_training_roi(d_img, distractor_obs, rng, mode="ios_exact")
                        if rng.random() < 0.55:
                            d_crop = self.augment(d_crop, rng)
                        hard_neg_tensors.append(pil_to_float01_tensor(d_crop))

            if self.hard_negs_per_identity >= 2 or (
                self.hard_negs_per_identity == 1 and not hard_neg_tensors
            ):
                # Hard negative #2: same-frame background-drift crop
                bg_crop = sample_background_shift_crop(anchor_img, anchor_obs, rng)
                if rng.random() < 0.50:
                    bg_crop = self.augment(bg_crop, rng)
                hard_neg_tensors.append(pil_to_float01_tensor(bg_crop))

            # Ensure fixed hard-neg tensor count per episode for clean batch collation
            while len(hard_neg_tensors) < self.hard_negs_per_identity:
                bg_crop = sample_background_shift_crop(anchor_img, anchor_obs, rng)
                hard_neg_tensors.append(pil_to_float01_tensor(bg_crop))

            return {
                "identity_id": iid,
                "positives": torch.stack(pos_tensors, dim=0),  # (K, 3, 128, 128)
                "hard_negs": (
                    torch.stack(hard_neg_tensors, dim=0)
                    if hard_neg_tensors
                    else torch.empty((0, 3, INPUT_SIZE, INPUT_SIZE), dtype=torch.float32)
                ),
            }

        raise RuntimeError(f"Failed to decode any valid real image after 5 retries in split={self.split!r}")


def collate_tracking_episodes(episodes: list[dict[str, Any]]) -> dict[str, torch.Tensor]:
    """Collate P identity episodes into one flat batch with exact identity & hard-negative indexing."""
    # Map duplicate identity_ids in the same random batch to the SAME integer label
    # so we NEVER treat two occurrences of the same identity as false negatives!
    id_to_int: dict[str, int] = {}
    pos_imgs: list[torch.Tensor] = []
    pos_labels: list[int] = []
    hn_imgs: list[torch.Tensor] = []
    hn_anchor_labels: list[int] = []

    for ep in episodes:
        iid = ep["identity_id"]
        if iid not in id_to_int:
            id_to_int[iid] = len(id_to_int)
        lbl = id_to_int[iid]

        p_tensor = ep["positives"]  # (K, 3, 128, 128)
        pos_imgs.append(p_tensor)
        pos_labels.extend([lbl] * p_tensor.shape[0])

        hn_tensor = ep["hard_negs"]  # (H, 3, 128, 128)
        if hn_tensor.shape[0] > 0:
            hn_imgs.append(hn_tensor)
            hn_anchor_labels.extend([lbl] * hn_tensor.shape[0])

    pos_batch = torch.cat(pos_imgs, dim=0)
    num_pos = pos_batch.shape[0]

    if hn_imgs:
        hn_batch = torch.cat(hn_imgs, dim=0)
        images = torch.cat([pos_batch, hn_batch], dim=0)
        # Assign unique negative-only labels (>= 1_000_000) so hard negs are never positives with each other
        hn_unique_labels = [1_000_000 + i for i in range(hn_batch.shape[0])]
        labels = torch.tensor(pos_labels + hn_unique_labels, dtype=torch.long)
        hn_parent_labels = torch.tensor(hn_anchor_labels, dtype=torch.long)
    else:
        images = pos_batch
        labels = torch.tensor(pos_labels, dtype=torch.long)
        hn_parent_labels = torch.empty((0,), dtype=torch.long)

    return {
        "images": images,                     # (N_pos + N_hn, 3, 128, 128) float32 [0, 1]
        "labels": labels,                     # (N_pos + N_hn,)
        "num_positives": torch.tensor(num_pos, dtype=torch.long),
        "hn_parent_labels": hn_parent_labels, # (N_hn,) maps each hard negative to its anchor's identity label
    }
