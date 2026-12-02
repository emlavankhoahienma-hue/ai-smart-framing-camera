"""Typed configuration and hardware/dataset profiles for RobustTargetEmbedder training."""
from __future__ import annotations

import json
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

from . import EMBEDDING_DIM, INPUT_SIZE, IOS_STRICT_THRESHOLD, TRACKING_SCHEMA


@dataclass
class FilterConfig:
    """Strict anti-garbage quality thresholds applied to every real observation."""

    min_bbox_side_px: int = 28
    min_area_frac: float = 0.003
    max_area_frac: float = 0.88
    max_aspect_ratio: float = 6.0
    min_mot_visibility: float = 0.45
    min_luma_std: float = 11.0
    min_center_luma_std: float = 6.5
    min_mean_luma: float = 14.0
    max_mean_luma: float = 244.0
    max_clipped_frac: float = 0.58
    min_laplacian_var: float = 18.0
    min_temporal_l1_diff: float = 2.2
    max_views_per_video_track: int = 32
    max_coco_instances_per_image: int = 12
    lvis_coco_dedup_iou: float = 0.70
    verify_patch_quality_fraction: float = 1.0  # 1.0 = audit 100% of patches on disk


@dataclass
class DataConfig:
    """Real multi-source dataset selection and storage paths."""

    local_data_dir: str = "/content/local_data"
    drive_cache_dir: str = "/content/drive/MyDrive/AlignAI_TargetEmbedder_Cache"
    custom_identities_dir: str = ""
    use_coco_train: bool = True
    use_coco_val: bool = True
    use_lvis: bool = True
    use_davis: bool = True
    davis_full_res: bool = True
    use_mot17: bool = True
    keep_downloaded_zips: bool = False
    max_train_images_coco: int = 0  # 0 = full dataset (all ~118k images)
    max_val_images_coco: int = 0    # 0 = full dataset (all 5k images)
    seed: int = 2026
    num_prepare_workers: int = 8


@dataclass
class ModelConfig:
    """Student embedder and optional frozen H100 teacher distillation configuration."""

    backbone: str = "mobilenetv4_conv_small.e2400_r224_in1k"
    pretrained_student: bool = True
    embedding_dim: int = EMBEDDING_DIM
    input_size: int = INPUT_SIZE
    head_hidden_dim: int = 256
    head_dropout: float = 0.10
    tracking_schema: str = TRACKING_SCHEMA
    teacher_backbone: str = "vit_large_patch14_reg4_dinov2"
    use_teacher_distillation: bool = True
    teacher_input_size: int = 224
    teacher_distill_weight: float = 0.35


@dataclass
class LossConfig:
    """Cosine metric learning margins calibrated to iOS 0.75 strict threshold."""

    target_threshold: float = IOS_STRICT_THRESHOLD
    pos_margin: float = 0.86
    neg_margin: float = 0.40
    hard_neg_margin: float = 0.50
    hard_neg_barrier: float = 0.68
    temperature: float = 0.07
    supcon_weight: float = 1.0
    margin_weight: float = 1.25
    hard_neg_weight: float = 1.75
    uniformity_weight: float = 0.02


@dataclass
class TrainConfig:
    """Crash-proof training schedule, batch geometry, and hardware safeguards."""

    run_name: str = "h100_mobilenetv4_small_v1"
    local_run_dir: str = "/content/local_runs"
    drive_run_dir: str = "/content/drive/MyDrive/AlignAI_TargetEmbedder_Runs"
    hf_repo_id: str = ""  # Optional secondary cloud backup via HF_TOKEN env var
    epochs: int = 24
    steps_per_epoch: int = 1200
    identities_per_batch: int = 64  # P (auto-adapted by GPU VRAM tier)
    views_per_identity: int = 4     # K
    hard_negs_per_identity: int = 2 # 1 same-frame distractor + 1 background-shift crop
    grad_accum_steps: int = 1
    base_lr: float = 3.5e-4
    backbone_lr_mult: float = 0.35
    weight_decay: float = 1.5e-2
    warmup_epochs: float = 2.0
    min_lr_ratio: float = 0.02
    grad_clip_norm: float = 1.5
    ema_decay: float = 0.998
    num_workers: int = 8
    prefetch_factor: int = 3
    save_every_minutes: float = 10.0
    eval_every_epochs: int = 1
    max_consecutive_nans: int = 5
    early_stop_patience: int = 6
    seed: int = 2026
    auto_adapt_gpu: bool = True
    simulate_crash_at_step: int = 0  # Non-zero only for preflight crash-resume test


@dataclass
class PipelineConfig:
    profile: str = "h100_max"
    data: DataConfig = field(default_factory=DataConfig)
    filter: FilterConfig = field(default_factory=FilterConfig)
    model: ModelConfig = field(default_factory=ModelConfig)
    loss: LossConfig = field(default_factory=LossConfig)
    train: TrainConfig = field(default_factory=TrainConfig)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)

    def save_json(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(self.to_dict(), indent=2) + "\n", encoding="utf-8")

    @classmethod
    def from_dict(cls, payload: dict[str, Any]) -> "PipelineConfig":
        return cls(
            profile=payload.get("profile", "custom"),
            data=DataConfig(**payload.get("data", {})),
            filter=FilterConfig(**payload.get("filter", {})),
            model=ModelConfig(**payload.get("model", {})),
            loss=LossConfig(**payload.get("loss", {})),
            train=TrainConfig(**payload.get("train", {})),
        )

    @classmethod
    def from_json(cls, path: Path) -> "PipelineConfig":
        return cls.from_dict(json.loads(path.read_text(encoding="utf-8")))


def build_profile_config(profile: str) -> PipelineConfig:
    """Return a validated preset config for preflight, t4_free, balanced, or h100_max runs."""
    if profile == "preflight":
        # Cheap 2-minute sanity run on Colab Free T4 / CPU using real COCO val2017 + DAVIS 480p subset.
        return PipelineConfig(
            profile="preflight",
            data=DataConfig(
                use_coco_train=False,
                use_coco_val=True,
                use_lvis=False,
                use_davis=True,
                davis_full_res=False,
                use_mot17=False,
                max_val_images_coco=400,
                num_prepare_workers=2,
            ),
            filter=FilterConfig(
                max_views_per_video_track=8,
                max_coco_instances_per_image=6,
            ),
            model=ModelConfig(
                backbone="mobilenetv4_conv_small.e2400_r224_in1k",
                pretrained_student=True,
                use_teacher_distillation=False,
            ),
            train=TrainConfig(
                run_name="preflight_smoke_v1",
                epochs=2,
                steps_per_epoch=20,
                identities_per_batch=12,
                views_per_identity=3,
                hard_negs_per_identity=2,
                warmup_epochs=0.5,
                num_workers=2,
                prefetch_factor=2,
                save_every_minutes=1.0,
            ),
        )

    if profile == "t4_free":
        # Tuned specifically for Google Colab Free GPU T4 (16GB VRAM, 12.7GB RAM, 2 vCPU, ~75GB NVMe).
        # Uses real COCO 2017 train+val (~123k real photos) + DAVIS 2017 480p (90 real videos) +
        # frozen DINOv2-Small FP16 teacher (~4.5GB total VRAM, <250MB Google Drive usage!).
        return PipelineConfig(
            profile="t4_free",
            data=DataConfig(
                use_coco_train=True,
                use_coco_val=True,
                use_lvis=False,  # Avoids 1.3GB LVIS JSON RAM spike on 12.7GB Colab Free instances
                use_davis=True,
                davis_full_res=False,
                use_mot17=False,
                keep_downloaded_zips=False,
                num_prepare_workers=4,
            ),
            model=ModelConfig(
                backbone="mobilenetv4_conv_small.e2400_r224_in1k",
                pretrained_student=True,
                teacher_backbone="vit_small_patch14_reg4_dinov2",
                use_teacher_distillation=True,
                teacher_input_size=196,  # 14x14 patches for patch_size=14: fast & sharp on T4 FP16
                teacher_distill_weight=0.30,
            ),
            train=TrainConfig(
                run_name="t4_mobilenetv4_small_v1",
                epochs=18,
                steps_per_epoch=650,
                identities_per_batch=24,  # 24 * (4 pos + 2 hn) = 144 crops/step; x2 accum = 288 eff.
                views_per_identity=4,
                hard_negs_per_identity=2,
                grad_accum_steps=2,
                base_lr=3.0e-4,
                warmup_epochs=1.5,
                num_workers=2,
                prefetch_factor=2,
                save_every_minutes=6.0,  # Sync to Drive every 6 min so free-tier disconnects lose <= 6 min
                early_stop_patience=5,
            ),
        )

    if profile == "balanced":
        # Fast L4 24GB / A100 40GB profile (~20 GB NVMe, requires >= 20GB RAM for LVIS).
        return PipelineConfig(
            profile="balanced",
            data=DataConfig(
                use_coco_train=True,
                use_coco_val=True,
                use_lvis=True,
                use_davis=True,
                davis_full_res=False,
                use_mot17=False,
                num_prepare_workers=8,
            ),
            model=ModelConfig(
                backbone="mobilenetv4_conv_small.e2400_r224_in1k",
                pretrained_student=True,
                teacher_backbone="vit_base_patch14_reg4_dinov2",
                use_teacher_distillation=True,
                teacher_distill_weight=0.30,
            ),
            train=TrainConfig(
                run_name="balanced_mobilenetv4_small_v1",
                epochs=18,
                steps_per_epoch=900,
                identities_per_batch=48,
                views_per_identity=4,
                hard_negs_per_identity=2,
                save_every_minutes=10.0,
            ),
        )

    if profile == "h100_max":
        # Full H100 80GB production profile: COCO + LVIS (1,203 classes) + DAVIS Full-Res + MOT17
        # + frozen DINOv2-Large teacher distillation.
        return PipelineConfig(profile="h100_max")

    raise ValueError(
        f"Unknown profile {profile!r}. Choose from: 'preflight', 't4_free', 'balanced', 'h100_max'."
    )
