"""ANE-optimal student embedder, frozen DINOv2 H100 teacher, and 0.75-calibrated metric loss.

CoreML iOS 17 FP16 contract (NeuralTargetTracker.swift):
  - Input:  image (1x3x128x128 RGB [0, 1]) -> ImageNet normalized inside graph
  - Output: embedding (1x128 L2-normalized unit vector, FP16-safe eps=1e-4)
  - Schema: rgb128_imagenet_in_graph_l2_128_v1
"""
from __future__ import annotations

import copy
from typing import Any

import timm
import torch
import torch.nn as nn
import torch.nn.functional as F

from . import EMBEDDING_DIM, IMAGENET_MEAN, IMAGENET_STD, INPUT_SIZE
from .config import LossConfig, ModelConfig

# FP16 smallest positive normal is ~6.1e-5; eps=1e-4 guarantees zero subnormal FTZ NaN on Apple ANE.
FP16_SAFE_L2_EPS = 1e-4

SUPPORTED_BACKBONES = (
    "mobilenetv4_conv_small.e2400_r224_in1k",
    "mobilenetv4_conv_medium.e500_r256_in1k",
    "mobilenetv3_large_100",
    "convnext_atto",
    "efficientnet_b0",
)


class TargetEmbedderNet(nn.Module):
    """Compact ANE-friendly open-object Re-ID embedder (normalized ImageNet input -> 128-d L2)."""

    def __init__(
        self,
        backbone_name: str = "mobilenetv4_conv_small.e2400_r224_in1k",
        pretrained: bool = True,
        embedding_dim: int = EMBEDDING_DIM,
        head_hidden_dim: int = 256,
        head_dropout: float = 0.10,
    ) -> None:
        super().__init__()
        self.backbone_name = backbone_name
        self.embedding_dim = embedding_dim
        self.head_hidden_dim = head_hidden_dim

        self.backbone = timm.create_model(
            backbone_name,
            pretrained=pretrained,
            num_classes=0,
            global_pool="",
        )
        with torch.no_grad():
            dummy = torch.zeros(1, 3, INPUT_SIZE, INPUT_SIZE)
            feat = self.backbone(dummy)
            feat_ch = int(feat.shape[1])

        self.feat_channels = feat_ch
        self.head = nn.Sequential(
            nn.Linear(feat_ch * 2, head_hidden_dim, bias=False),
            nn.BatchNorm1d(head_hidden_dim),
            nn.Hardswish(),
            nn.Dropout(p=head_dropout),
            nn.Linear(head_hidden_dim, embedding_dim, bias=True),
        )

    def forward(self, normalized_image: torch.Tensor) -> torch.Tensor:
        feat = self.backbone(normalized_image)  # (B, C, H, W)
        # Dual Avg + Max static reduction preserves global tone + fine local details (100% ANE-safe)
        avg_pool = feat.mean(dim=(2, 3))
        max_pool = feat.amax(dim=(2, 3))
        pooled = torch.cat([avg_pool, max_pool], dim=1)
        emb = self.head(pooled)
        return F.normalize(emb, p=2, dim=1, eps=FP16_SAFE_L2_EPS)


class ImageInputEmbedder(nn.Module):
    """Production wrapper baking RGB [0,1] -> ImageNet normalization into the CoreML graph."""

    def __init__(self, embedder: TargetEmbedderNet) -> None:
        super().__init__()
        self.model = embedder
        self.register_buffer("mean", torch.tensor(IMAGENET_MEAN, dtype=torch.float32).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor(IMAGENET_STD, dtype=torch.float32).view(1, 3, 1, 1))

    def forward(self, image: torch.Tensor) -> torch.Tensor:
        normalized = (image - self.mean) / self.std
        return self.model(normalized)

    def param_groups(self, base_lr: float, backbone_lr_mult: float, weight_decay: float) -> list[dict[str, Any]]:
        """Separate learning rates for pretrained backbone vs newly initialized projection head."""
        backbone_decay, backbone_no_decay = [], []
        head_decay, head_no_decay = [], []

        for name, param in self.model.named_parameters():
            if not param.requires_grad:
                continue
            no_decay = param.ndim <= 1 or name.endswith(".bias") or "bn" in name.lower() or "norm" in name.lower()
            if name.startswith("backbone."):
                (backbone_no_decay if no_decay else backbone_decay).append(param)
            else:
                (head_no_decay if no_decay else head_decay).append(param)

        groups = []
        if backbone_decay:
            groups.append({"params": backbone_decay, "lr": base_lr * backbone_lr_mult, "weight_decay": weight_decay})
        if backbone_no_decay:
            groups.append({"params": backbone_no_decay, "lr": base_lr * backbone_lr_mult, "weight_decay": 0.0})
        if head_decay:
            groups.append({"params": head_decay, "lr": base_lr, "weight_decay": weight_decay})
        if head_no_decay:
            groups.append({"params": head_no_decay, "lr": base_lr, "weight_decay": 0.0})
        return groups


def build_student_model(cfg: ModelConfig) -> ImageInputEmbedder:
    net = TargetEmbedderNet(
        backbone_name=cfg.backbone,
        pretrained=cfg.pretrained_student,
        embedding_dim=cfg.embedding_dim,
        head_hidden_dim=cfg.head_hidden_dim,
        head_dropout=cfg.head_dropout,
    )
    return ImageInputEmbedder(net)


class ModelEMA:
    """Exponential Moving Average copy of student weights with standard warmup ramp-up."""

    def __init__(self, model: nn.Module, decay: float = 0.998) -> None:
        self.decay = float(decay)
        self.num_updates = 0
        self.ema = copy.deepcopy(model).eval()
        for p in self.ema.parameters():
            p.requires_grad_(False)

    @torch.no_grad()
    def update(self, model: nn.Module) -> None:
        self.num_updates += 1
        # Standard EMA warmup ramp so early epochs aren't stuck on randomly initialized head/BN stats
        d = min(self.decay, (1.0 + self.num_updates) / (10.0 + self.num_updates))
        msd = model.state_dict()
        for k, v in self.ema.state_dict().items():
            src = msd[k].detach()
            if v.dtype.is_floating_point:
                v.mul_(d).add_(src.to(dtype=v.dtype, device=v.device), alpha=1.0 - d)
            else:
                v.copy_(src)

    def state_dict(self) -> dict[str, Any]:
        return {"decay": self.decay, "num_updates": self.num_updates, "state_dict": self.ema.state_dict()}

    def load_state_dict(self, payload: dict[str, Any]) -> None:
        self.decay = float(payload.get("decay", self.decay))
        self.num_updates = int(payload.get("num_updates", 0))
        self.ema.load_state_dict(payload["state_dict"])


class FrozenDinov2Teacher(nn.Module):
    """Frozen DINOv2-Large/Base open-world visual teacher for H100 relational distillation."""

    def __init__(self, backbone_name: str = "vit_large_patch14_reg4_dinov2", input_size: int = 224) -> None:
        super().__init__()
        self.backbone_name = backbone_name
        self.input_size = int(input_size)
        self.register_buffer("mean", torch.tensor(IMAGENET_MEAN, dtype=torch.float32).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor(IMAGENET_STD, dtype=torch.float32).view(1, 3, 1, 1))
        self.encoder = timm.create_model(
            backbone_name,
            pretrained=True,
            num_classes=0,
            dynamic_img_size=True,
        ).eval()
        for p in self.encoder.parameters():
            p.requires_grad_(False)

    @torch.no_grad()
    def forward(self, image_float01: torch.Tensor) -> torch.Tensor:
        x = (image_float01 - self.mean) / self.std
        if x.shape[-1] != self.input_size or x.shape[-2] != self.input_size:
            x = F.interpolate(x, size=(self.input_size, self.input_size), mode="bilinear", align_corners=False)
        feats = self.encoder(x)
        return F.normalize(feats.float(), p=2, dim=1, eps=1e-6)


class CalibratedTrackingLoss(nn.Module):
    """Multi-objective cosine metric loss explicitly calibrated to VisionFramingEngine's 0.75 gate.

    Components:
      1. Multi-positive Supervised Contrastive (SupCon) loss over all positive views vs negatives
      2. Explicit cosine margin calibration:
           - Pull positive pairs >= pos_margin (0.86)
           - Push general negative pairs <= neg_margin (0.40)
      3. Same-frame distractor & background-drift hard-negative barrier:
           - Quadratic margin penalty above 0.50 + steep 3x barrier above 0.68 (< 0.75 iOS gate!)
      4. Optional frozen DINOv2 relational distillation on negative similarity geometry
      5. Hypersphere uniformity regularizer preventing dimensional collapse
    """

    def __init__(self, cfg: LossConfig, distill_weight: float = 0.0) -> None:
        super().__init__()
        self.cfg = cfg
        self.distill_weight = float(distill_weight)

    def forward(
        self,
        embeddings: torch.Tensor,
        labels: torch.Tensor,
        num_positives: int,
        hn_parent_labels: torch.Tensor,
        teacher_embeddings: torch.Tensor | None = None,
    ) -> tuple[torch.Tensor, dict[str, float]]:
        # Compute similarity math strictly in FP32 for numerical stability under BF16/FP16 AMP
        z = F.normalize(embeddings.float(), p=2, dim=1, eps=1e-6)
        n = z.shape[0]
        sim = torch.matmul(z, z.t())  # (N, N) in [-1, 1]
        eye = torch.eye(n, dtype=torch.bool, device=z.device)

        pos_z = z[:num_positives]
        pos_labels = labels[:num_positives]
        sim_anchors = sim[:num_positives]  # (P*K, N)
        eye_anchors = eye[:num_positives]

        # Positive mask among anchor rows (same identity, excluding self)
        pos_mask = (pos_labels.unsqueeze(1) == labels.unsqueeze(0)) & (~eye_anchors)
        neg_mask = (pos_labels.unsqueeze(1) != labels.unsqueeze(0)) & (~eye_anchors)

        # 1. Supervised Contrastive (SupCon) loss
        logits = sim_anchors / self.cfg.temperature
        logits = logits.masked_fill(eye_anchors, -1e4)
        log_prob = logits - torch.logsumexp(logits, dim=1, keepdim=True)
        pos_counts = pos_mask.sum(dim=1).clamp(min=1)
        valid_anchors = pos_mask.sum(dim=1) > 0
        if valid_anchors.any():
            supcon_per_row = -(log_prob * pos_mask.float()).sum(dim=1) / pos_counts.float()
            loss_supcon = supcon_per_row[valid_anchors].mean()
        else:
            loss_supcon = torch.zeros((), device=z.device)

        # 2. Explicit 0.75-calibrated cosine margin loss (positive floor + semi-hard/hard negative ceiling)
        if pos_mask.any():
            pos_sims = sim_anchors[pos_mask]
            # Weight harder positives slightly more while staying smooth
            pos_deficit = F.relu(self.cfg.pos_margin - pos_sims)
            loss_pos_margin = (pos_deficit.pow(2) * (1.0 + 2.0 * pos_deficit)).mean()
            mean_pos_cos = float(pos_sims.detach().mean().item())
        else:
            loss_pos_margin = torch.zeros((), device=z.device)
            mean_pos_cos = 0.0

        if neg_mask.any():
            neg_sims = sim_anchors[neg_mask]
            neg_excess = F.relu(neg_sims - self.cfg.neg_margin)
            # Focus on the top violating negatives so easy negatives don't dilute gradients
            active_neg = neg_excess > 0
            if active_neg.any():
                loss_neg_margin = neg_excess[active_neg].pow(2).mean()
            else:
                loss_neg_margin = torch.zeros((), device=z.device)
            mean_neg_cos = float(neg_sims.detach().mean().item())
        else:
            loss_neg_margin = torch.zeros((), device=z.device)
            mean_neg_cos = 0.0

        loss_margin = loss_pos_margin + loss_neg_margin

        # 3. Same-frame distractor + background-drift paired hard-negative barrier
        if num_positives < n and hn_parent_labels.numel() > 0:
            hn_z = z[num_positives:]  # (N_hn, D)
            # Pair every hard negative against every positive view of its parent anchor identity
            sim_hn = torch.matmul(pos_z, hn_z.t())  # (N_pos, N_hn)
            pair_mask = pos_labels.unsqueeze(1) == hn_parent_labels.unsqueeze(0)
            if pair_mask.any():
                hn_sims = sim_hn[pair_mask]
                soft_excess = F.relu(hn_sims - self.cfg.hard_neg_margin).pow(2)
                barrier_excess = F.relu(hn_sims - self.cfg.hard_neg_barrier).pow(2)
                loss_hard_neg = (soft_excess + 3.0 * barrier_excess).mean()
                mean_hn_cos = float(hn_sims.detach().mean().item())
                hn_above_075 = float((hn_sims.detach() >= self.cfg.target_threshold).float().mean().item())
            else:
                loss_hard_neg = torch.zeros((), device=z.device)
                mean_hn_cos = 0.0
                hn_above_075 = 0.0
        else:
            loss_hard_neg = torch.zeros((), device=z.device)
            mean_hn_cos = 0.0
            hn_above_075 = 0.0

        # 4. Frozen DINOv2 relational distillation (negative pair geometry)
        if teacher_embeddings is not None and self.distill_weight > 0.0:
            t = F.normalize(teacher_embeddings.float(), p=2, dim=1, eps=1e-6)
            t_sim = torch.matmul(t, t.t())
            full_neg_mask = (labels.unsqueeze(1) != labels.unsqueeze(0)) & (~eye)
            if full_neg_mask.any():
                loss_distill = F.smooth_l1_loss(sim[full_neg_mask], t_sim[full_neg_mask], beta=0.1)
            else:
                loss_distill = torch.zeros((), device=z.device)
        else:
            loss_distill = torch.zeros((), device=z.device)

        # 5. Hypersphere uniformity regularizer on anchor embeddings
        if num_positives >= 4:
            sq_dist = (2.0 - 2.0 * sim[:num_positives, :num_positives]).clamp(min=0.0)
            off_diag = ~torch.eye(num_positives, dtype=torch.bool, device=z.device)
            loss_uniform = torch.log(torch.exp(-2.0 * sq_dist[off_diag]).mean().clamp(min=1e-8))
        else:
            loss_uniform = torch.zeros((), device=z.device)

        total = (
            self.cfg.supcon_weight * loss_supcon
            + self.cfg.margin_weight * loss_margin
            + self.cfg.hard_neg_weight * loss_hard_neg
            + self.distill_weight * loss_distill
            + self.cfg.uniformity_weight * loss_uniform
        )

        stats = {
            "loss_total": float(total.detach().item()),
            "loss_supcon": float(loss_supcon.detach().item()),
            "loss_margin": float(loss_margin.detach().item()),
            "loss_hard_neg": float(loss_hard_neg.detach().item()),
            "loss_distill": float(loss_distill.detach().item()),
            "pos_cos": mean_pos_cos,
            "neg_cos": mean_neg_cos,
            "hard_neg_cos": mean_hn_cos,
            "hard_neg_far_075": hn_above_075,
        }
        return total, stats
