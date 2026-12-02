"""Crash-proof H100/A100/L4/T4 training CLI for RobustTargetEmbedder.

Usage examples:
  # 1. Cheap 2-minute end-to-end preflight test on T4/L4 (real val2017 + DAVIS subset)
  python -m training.target_embedder.train_h100 --profile preflight --stage all

  # 2. Full H100 80GB production run (prepare + train + held-out test eval + export)
  python -m training.target_embedder.train_h100 --profile h100_max --stage all

  # 3. Resume interrupted training automatically from local NVMe or Google Drive
  python -m training.target_embedder.train_h100 --profile h100_max --stage train
"""
from __future__ import annotations

import argparse
import contextlib
import json
import math
import os
import random
import shutil
import sys
import time
import zipfile
from pathlib import Path
from typing import Any

import numpy as np
import torch
from torch.utils.data import DataLoader

from .augmentations import EpisodicTrackingDataset, collate_tracking_episodes
from .config import PipelineConfig, build_profile_config
from .data_sources import prepare_all_datasets
from .evaluate_and_export import (
    build_deterministic_eval_pairs,
    evaluate_pairs,
    export_portable_and_coreml,
    save_cosine_distribution_plot,
)
from .model import (
    CalibratedTrackingLoss,
    FrozenDinov2Teacher,
    ImageInputEmbedder,
    ModelEMA,
    build_student_model,
)
from .resilience import (
    AtomicCheckpointManager,
    GracefulSignalHandler,
    capture_rng_state,
    detect_hardware_tier,
    restore_rng_state,
)


def seed_everything(seed: int) -> None:
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)
    if torch.cuda.is_available():
        torch.cuda.manual_seed_all(seed)


def _cosine_lr_multiplier(step: int, warmup_steps: int, total_steps: int, min_lr_ratio: float) -> float:
    if total_steps <= 0:
        return 1.0
    if step < warmup_steps:
        return float(step + 1) / float(max(1, warmup_steps))
    progress = float(step - warmup_steps) / float(max(1, total_steps - warmup_steps))
    progress = min(1.0, max(0.0, progress))
    cosine = 0.5 * (1.0 + math.cos(math.pi * progress))
    return min_lr_ratio + (1.0 - min_lr_ratio) * cosine


def _build_train_loader(
    sqlite_path: Path,
    cfg: PipelineConfig,
    identities_per_batch: int,
    epoch: int,
) -> tuple[EpisodicTrackingDataset, DataLoader]:
    dataset = EpisodicTrackingDataset(
        sqlite_path=sqlite_path,
        split="train",
        steps_per_epoch=cfg.train.steps_per_epoch,
        identities_per_batch=identities_per_batch,
        views_per_identity=cfg.train.views_per_identity,
        hard_negs_per_identity=cfg.train.hard_negs_per_identity,
        seed=cfg.train.seed,
    )
    dataset.set_epoch(epoch)
    num_workers = max(0, min(cfg.train.num_workers, (os.cpu_count() or 2)))
    loader_kwargs: dict[str, Any] = {
        "batch_size": identities_per_batch,
        "shuffle": False,  # Deterministic seeded episode sampler per epoch+idx
        "drop_last": True,
        "num_workers": num_workers,
        "collate_fn": collate_tracking_episodes,
        "pin_memory": torch.cuda.is_available(),
    }
    if num_workers > 0:
        loader_kwargs["prefetch_factor"] = max(2, cfg.train.prefetch_factor)
        loader_kwargs["persistent_workers"] = False
    return dataset, DataLoader(dataset, **loader_kwargs)


def run_training(cfg: PipelineConfig, sqlite_path: Path) -> dict[str, Any]:
    """Execute crash-proof training with auto-resume, OOM backoff, NaN rollback, and Drive sync."""
    seed_everything(cfg.train.seed)

    hw = detect_hardware_tier(
        requested_p=cfg.train.identities_per_batch,
        requested_accum=cfg.train.grad_accum_steps,
        requested_teacher=cfg.model.use_teacher_distillation,
        requested_teacher_backbone=cfg.model.teacher_backbone,
        auto_adapt=cfg.train.auto_adapt_gpu,
    )
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    if hw.enable_tf32 and device.type == "cuda":
        torch.backends.cuda.matmul.allow_tf32 = True
        torch.backends.cudnn.allow_tf32 = True
        torch.set_float32_matmul_precision("high")

    print(
        f"[train] Hardware={hw.device_name} ({hw.vram_gb:.1f} GB) | amp={hw.amp_dtype} | "
        f"TF32={hw.enable_tf32} | P={hw.identities_per_batch} x K={cfg.train.views_per_identity} "
        f"+ {cfg.train.hard_negs_per_identity} hard_negs | accum={hw.grad_accum_steps} | "
        f"teacher={hw.teacher_backbone if hw.use_teacher else 'OFF'}",
        flush=True,
    )

    local_run_dir = Path(cfg.train.local_run_dir) / cfg.train.run_name
    drive_run_dir = (
        Path(cfg.train.drive_run_dir) / cfg.train.run_name
        if cfg.train.drive_run_dir.strip()
        else None
    )
    ckpt_mgr = AtomicCheckpointManager(
        local_dir=local_run_dir,
        drive_dir=drive_run_dir,
        hf_repo_id=cfg.train.hf_repo_id,
    )
    cfg.save_json(local_run_dir / "pipeline_config.json")
    if ckpt_mgr._drive_available and ckpt_mgr.drive_dir is not None:
        cfg.save_json(ckpt_mgr.drive_dir / "pipeline_config.json")

    sig_handler = GracefulSignalHandler()
    sig_handler.install()

    # Build student, EMA copy, optional frozen DINOv2 teacher, optimizer, and scheduler
    model: ImageInputEmbedder = build_student_model(cfg.model).to(device)
    ema = ModelEMA(model, decay=cfg.train.ema_decay)

    teacher: FrozenDinov2Teacher | None = None
    active_distill_weight = 0.0
    if hw.use_teacher and cfg.model.teacher_distill_weight > 0.0:
        try:
            print(f"[train] Loading frozen teacher {hw.teacher_backbone} ...", flush=True)
            teacher = FrozenDinov2Teacher(
                backbone_name=hw.teacher_backbone,
                input_size=cfg.model.teacher_input_size,
            ).to(device)
            active_distill_weight = cfg.model.teacher_distill_weight
        except Exception as exc:
            print(f"[train] WARNING: Teacher load failed ({exc}); continuing with pure calibrated metric loss.", flush=True)
            teacher = None
            active_distill_weight = 0.0

    criterion = CalibratedTrackingLoss(cfg.loss, distill_weight=active_distill_weight).to(device)
    param_groups = model.param_groups(
        base_lr=cfg.train.base_lr,
        backbone_lr_mult=cfg.train.backbone_lr_mult,
        weight_decay=cfg.train.weight_decay,
    )
    optimizer = torch.optim.AdamW(param_groups)
    scaler = torch.amp.GradScaler("cuda", enabled=(device.type == "cuda" and hw.use_grad_scaler))

    total_opt_steps = max(1, (cfg.train.epochs * cfg.train.steps_per_epoch) // max(1, hw.grad_accum_steps))
    warmup_opt_steps = int(cfg.train.warmup_epochs * (cfg.train.steps_per_epoch / max(1, hw.grad_accum_steps)))
    scheduler = torch.optim.lr_scheduler.LambdaLR(
        optimizer,
        lr_lambda=lambda s: _cosine_lr_multiplier(s, warmup_opt_steps, total_opt_steps, cfg.train.min_lr_ratio),
    )

    # Auto-resume from newest verified local or Google Drive checkpoint!
    start_epoch = 0
    resume_step_in_epoch = 0
    global_step = 0
    best_score = -1.0
    epochs_without_improve = 0
    nan_strikes = 0
    active_p = hw.identities_per_batch
    active_accum = hw.grad_accum_steps

    resumed_payload, resumed_path = ckpt_mgr.load_latest_valid_checkpoint(prefer_best=False)
    if resumed_payload is not None:
        model.load_state_dict(resumed_payload["model"])
        if "ema" in resumed_payload:
            ema.load_state_dict(resumed_payload["ema"])
        optimizer.load_state_dict(resumed_payload["optimizer"])
        if "scheduler" in resumed_payload:
            scheduler.load_state_dict(resumed_payload["scheduler"])
        if "scaler" in resumed_payload and scaler.is_enabled():
            scaler.load_state_dict(resumed_payload["scaler"])
        start_epoch = int(resumed_payload.get("epoch", 0))
        resume_step_in_epoch = int(resumed_payload.get("step_in_epoch", 0))
        global_step = int(resumed_payload.get("global_step", 0))
        best_score = float(resumed_payload.get("best_score", -1.0))
        epochs_without_improve = int(resumed_payload.get("epochs_without_improve", 0))
        nan_strikes = int(resumed_payload.get("nan_strikes", 0))
        active_p = int(resumed_payload.get("active_p", active_p))
        active_accum = int(resumed_payload.get("active_accum", active_accum))
        restore_rng_state(resumed_payload.get("rng_state"))
        if resume_step_in_epoch >= cfg.train.steps_per_epoch:
            start_epoch += 1
            resume_step_in_epoch = 0
        print(
            f"[train] Restored state from {resumed_path}: epoch={start_epoch}, "
            f"step_in_epoch={resume_step_in_epoch}, global_step={global_step}, best={best_score:.4f}",
            flush=True,
        )

    # Build deterministic held-out validation pairs ONCE (zero train overlap guaranteed by SQLite index)
    val_max_pairs = 80 if cfg.profile == "preflight" else 350
    val_pairs, _ = build_deterministic_eval_pairs(
        sqlite_path=sqlite_path,
        split="val",
        max_pairs_per_bucket=val_max_pairs,
        seed=cfg.train.seed + 100,
    )
    print(f"[train] Built {len(val_pairs):,} deterministic held-out validation pairs.", flush=True)

    def _make_payload(epoch_idx: int, step_in_ep: int) -> dict[str, Any]:
        return {
            "epoch": epoch_idx,
            "step_in_epoch": step_in_ep,
            "global_step": global_step,
            "best_score": best_score,
            "epochs_without_improve": epochs_without_improve,
            "nan_strikes": nan_strikes,
            "active_p": active_p,
            "active_accum": active_accum,
            "model": model.state_dict(),
            "ema": ema.state_dict(),
            "optimizer": optimizer.state_dict(),
            "scheduler": scheduler.state_dict(),
            "scaler": scaler.state_dict(),
            "rng_state": capture_rng_state(),
            "config": cfg.to_dict(),
        }

    last_time_save = time.monotonic()
    last_val_metrics: dict[str, Any] = {}
    simulated_crash_triggered = False

    for epoch in range(start_epoch, cfg.train.epochs):
        if sig_handler.stop_requested:
            break

        step_cursor = resume_step_in_epoch if epoch == start_epoch else 0
        resume_step_in_epoch = 0
        epoch_t0 = time.monotonic()

        while step_cursor < cfg.train.steps_per_epoch and not sig_handler.stop_requested:
            oom_triggered = False
            _, train_loader = _build_train_loader(sqlite_path, cfg, active_p, epoch)
            model.train()
            optimizer.zero_grad(set_to_none=True)

            running: dict[str, float] = {}
            running_steps = 0

            for batch_idx, batch in enumerate(train_loader):
                if batch_idx < step_cursor:
                    continue
                if batch_idx >= cfg.train.steps_per_epoch:
                    break
                if sig_handler.stop_requested:
                    break

                try:
                    images = batch["images"].to(device, non_blocking=True)
                    labels = batch["labels"].to(device, non_blocking=True)
                    num_pos = int(batch["num_positives"].item())
                    hn_parents = batch["hn_parent_labels"].to(device, non_blocking=True)

                    amp_ctx = (
                        torch.amp.autocast(device_type="cuda", dtype=hw.amp_dtype)
                        if (device.type == "cuda" and hw.amp_dtype is not None)
                        else contextlib.nullcontext()
                    )

                    with amp_ctx:
                        emb = model(images)
                        teacher_emb = None
                        if teacher is not None:
                            with torch.no_grad():
                                teacher_emb = teacher(images)
                        loss, stats = criterion(emb, labels, num_pos, hn_parents, teacher_emb)

                    if not torch.isfinite(loss):
                        nan_strikes += 1
                        print(
                            f"[resilience] WARNING: Non-finite loss at epoch={epoch} step={global_step} "
                            f"(strike {nan_strikes}/{cfg.train.max_consecutive_nans}); skipping step.",
                            flush=True,
                        )
                        optimizer.zero_grad(set_to_none=True)
                        if nan_strikes >= cfg.train.max_consecutive_nans:
                            # Roll back to last known good best/prev checkpoint and halve learning rate
                            rollback_payload, rb_path = ckpt_mgr.load_latest_valid_checkpoint(prefer_best=True)
                            if rollback_payload is not None:
                                model.load_state_dict(rollback_payload["model"])
                                if "ema" in rollback_payload:
                                    ema.load_state_dict(rollback_payload["ema"])
                                print(f"[resilience] Rolled back weights from {rb_path} and halved LR.", flush=True)
                            for pg in optimizer.param_groups:
                                pg["lr"] *= 0.5
                            nan_strikes = 0
                        step_cursor = batch_idx + 1
                        continue

                    nan_strikes = 0
                    scaled_loss = loss / float(active_accum)
                    if scaler.is_enabled():
                        scaler.scale(scaled_loss).backward()
                    else:
                        scaled_loss.backward()

                    should_step = ((batch_idx + 1) % active_accum == 0) or (
                        batch_idx + 1 == cfg.train.steps_per_epoch
                    )
                    if should_step:
                        if scaler.is_enabled():
                            scaler.unscale_(optimizer)
                        torch.nn.utils.clip_grad_norm_(model.parameters(), cfg.train.grad_clip_norm)
                        if scaler.is_enabled():
                            scaler.step(optimizer)
                            scaler.update()
                        else:
                            optimizer.step()
                        optimizer.zero_grad(set_to_none=True)
                        scheduler.step()
                        ema.update(model)

                    global_step += 1
                    step_cursor = batch_idx + 1
                    running_steps += 1
                    for k, v in stats.items():
                        running[k] = running.get(k, 0.0) + v

                    if step_cursor % max(1, min(50, cfg.train.steps_per_epoch // 4)) == 0:
                        avg_loss = running["loss_total"] / running_steps
                        avg_pos = running["pos_cos"] / running_steps
                        avg_hn = running["hard_neg_cos"] / running_steps
                        lr_now = optimizer.param_groups[-1]["lr"]
                        print(
                            f"[train] ep={epoch + 1}/{cfg.train.epochs} "
                            f"step={step_cursor}/{cfg.train.steps_per_epoch} (g={global_step}) "
                            f"loss={avg_loss:.4f} pos_cos={avg_pos:.3f} hn_cos={avg_hn:.3f} lr={lr_now:.2e}",
                            flush=True,
                        )

                    # Wall-clock periodic atomic checkpointing (max lost GPU work <= save_every_minutes!)
                    if (time.monotonic() - last_time_save) >= cfg.train.save_every_minutes * 60.0:
                        ckpt_mgr.save(_make_payload(epoch, step_cursor), is_best=False, tag="last")
                        last_time_save = time.monotonic()
                        print(f"[resilience] Periodic Drive-synced checkpoint saved at global_step={global_step}.", flush=True)

                    # Optional deterministic crash-simulation hook for preflight self-test
                    if cfg.train.simulate_crash_at_step > 0 and global_step == cfg.train.simulate_crash_at_step:
                        ckpt_mgr.save(_make_payload(epoch, step_cursor), is_best=False, tag="last")
                        simulated_crash_triggered = True
                        raise KeyboardInterrupt("Preflight simulated crash to verify exact auto-resume")

                except torch.cuda.OutOfMemoryError:
                    oom_triggered = True
                    optimizer.zero_grad(set_to_none=True)
                    torch.cuda.empty_cache()
                    if active_p <= 8:
                        raise RuntimeError("CUDA OOM even at minimum micro-batch P=8; disable teacher or use larger GPU.")
                    active_p = max(8, active_p // 2)
                    active_accum = min(8, active_accum * 2)
                    print(
                        f"[resilience] CUDA OOM caught at step={step_cursor}! Auto-backing off to "
                        f"P={active_p}, grad_accum={active_accum} and continuing safely...",
                        flush=True,
                    )
                    break

            if not oom_triggered:
                break

        # Emergency save on SIGTERM/SIGINT preemption
        if sig_handler.stop_requested:
            ckpt_mgr.save(_make_payload(epoch, step_cursor), is_best=False, tag="last")
            print(f"[resilience] Emergency checkpoint synced safely before exiting on {sig_handler.signal_name}.", flush=True)
            return {
                "status": f"interrupted_saved_safely ({sig_handler.signal_name})",
                "epoch": epoch,
                "global_step": global_step,
                "best_score": best_score,
            }

        # End-of-epoch honest held-out validation using EMA student weights
        val_metrics, _ = evaluate_pairs(ema.ema.to(device), val_pairs, device=device)
        last_val_metrics = val_metrics
        score = float(val_metrics.get("selection_score", 0.0))
        is_best = score > best_score
        if is_best:
            best_score = score
            epochs_without_improve = 0
        else:
            epochs_without_improve += 1

        elapsed_s = time.monotonic() - epoch_t0
        print(
            f"[eval] Epoch {epoch + 1}/{cfg.train.epochs} ({elapsed_s:.1f}s) | "
            f"sel={score:.4f} (best={best_score:.4f}) | AUC={val_metrics.get('roc_auc', 0):.4f} | "
            f"EER={val_metrics.get('eer', 0):.4f} | TAR@0.75={val_metrics.get('tar_at_0_75', 0):.4f} | "
            f"SameFrameFAR@0.75={val_metrics.get('far_same_frame_at_0_75', 0):.4f} | "
            f"BgShiftFAR@0.75={val_metrics.get('far_bg_shift_at_0_75', 0):.4f}",
            flush=True,
        )

        # Atomic epoch checkpoint + best.pt rotation + Google Drive / HF mirror
        ckpt_mgr.save(_make_payload(epoch + 1, 0), is_best=is_best, tag="last")
        last_time_save = time.monotonic()
        ckpt_mgr.append_metrics_jsonl({
            "epoch": epoch + 1,
            "global_step": global_step,
            "elapsed_sec": round(elapsed_s, 1),
            "is_best": is_best,
            "val": val_metrics,
        })

        if epochs_without_improve >= cfg.train.early_stop_patience:
            print(
                f"[train] Early stopping triggered after {epochs_without_improve} epochs without held-out gain.",
                flush=True,
            )
            break

    return {
        "status": "completed",
        "global_step": global_step,
        "best_score": best_score,
        "last_val_metrics": last_val_metrics,
        "local_run_dir": str(local_run_dir),
        "drive_run_dir": str(drive_run_dir) if drive_run_dir else "",
        "simulated_crash_triggered": simulated_crash_triggered,
    }


def run_final_eval_and_export(cfg: PipelineConfig, sqlite_path: Path) -> dict[str, Any]:
    """Load best verified checkpoint, evaluate on strictly untouched held-out test split, and export."""
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    local_run_dir = Path(cfg.train.local_run_dir) / cfg.train.run_name
    drive_run_dir = (
        Path(cfg.train.drive_run_dir) / cfg.train.run_name
        if cfg.train.drive_run_dir.strip()
        else None
    )
    ckpt_mgr = AtomicCheckpointManager(local_dir=local_run_dir, drive_dir=drive_run_dir)
    payload, ckpt_path = ckpt_mgr.load_latest_valid_checkpoint(prefer_best=True)
    if payload is None:
        raise RuntimeError(f"No verified checkpoint found under {local_run_dir} or {drive_run_dir}")

    model = build_student_model(cfg.model).to(device)
    if "ema" in payload and isinstance(payload["ema"], dict) and "state_dict" in payload["ema"]:
        model.load_state_dict(payload["ema"]["state_dict"])
        print(f"[export] Loaded EMA weights from {ckpt_path}", flush=True)
    else:
        model.load_state_dict(payload["model"])
        print(f"[export] Loaded student weights from {ckpt_path}", flush=True)

    # Prefer untouched 'test' split; fall back to 'val' only if test split is empty (e.g. tiny custom run)
    eval_split = "test"
    max_pairs = 120 if cfg.profile == "preflight" else 500
    pairs, probes = build_deterministic_eval_pairs(sqlite_path, split="test", max_pairs_per_bucket=max_pairs, seed=9001)
    if len(pairs) < 20:
        eval_split = "val"
        pairs, probes = build_deterministic_eval_pairs(sqlite_path, split="val", max_pairs_per_bucket=max_pairs, seed=9002)

    metrics, score_arrays = evaluate_pairs(model, pairs, device=device)
    metrics["evaluated_split"] = eval_split
    metrics["checkpoint_source"] = str(ckpt_path)

    export_dir = local_run_dir / "export"
    export_dir.mkdir(parents=True, exist_ok=True)
    plot_path = export_dir / "cosine_distributions.png"
    save_cosine_distribution_plot(score_arrays, plot_path)

    report = export_portable_and_coreml(
        model=model,
        cfg=cfg,
        export_dir=export_dir,
        parity_uint8_patches=probes,
        eval_metrics=metrics,
    )

    # Copy audit report if available
    audit_src = Path(cfg.data.local_data_dir) / "dataset_quality_audit.json"
    if audit_src.is_file():
        shutil.copy2(audit_src, export_dir / "dataset_quality_audit.json")

    # Package 1-click bundle zip for macOS CI / iOS app integration
    bundle_zip = local_run_dir / "AlignAI_RobustTargetEmbedder_Bundle.zip"
    with zipfile.ZipFile(bundle_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for fpath in sorted(export_dir.rglob("*")):
            if fpath.is_file():
                zf.write(fpath, arcname=fpath.relative_to(export_dir).as_posix())

    # Mirror entire export directory + zip to Google Drive if mounted
    if ckpt_mgr._drive_available and ckpt_mgr.drive_dir is not None:
        drive_export = ckpt_mgr.drive_dir / "export"
        if drive_export.exists():
            shutil.rmtree(drive_export)
        shutil.copytree(export_dir, drive_export)
        shutil.copy2(bundle_zip, ckpt_mgr.drive_dir / bundle_zip.name)
        print(f"[export] Synced full export + bundle zip to Google Drive: {ckpt_mgr.drive_dir}", flush=True)

    print(f"[export] Final held-out ({eval_split}) summary:", flush=True)
    print(json.dumps(metrics, indent=2), flush=True)
    return report


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Crash-proof Colab GPU (T4/L4/A100/H100) training pipeline for RobustTargetEmbedder")
    p.add_argument("--profile", choices=["preflight", "t4_free", "balanced", "h100_max"], default="t4_free")
    p.add_argument("--stage", choices=["prepare", "train", "eval_export", "all"], default="all")
    p.add_argument("--run-name", type=str, default="")
    p.add_argument("--backbone", type=str, default="")
    p.add_argument("--epochs", type=int, default=0)
    p.add_argument("--steps-per-epoch", type=int, default=0)
    p.add_argument("--local-data-dir", type=str, default="")
    p.add_argument("--drive-cache-dir", type=str, default="")
    p.add_argument("--local-run-dir", type=str, default="")
    p.add_argument("--drive-run-dir", type=str, default="")
    p.add_argument("--custom-identities-dir", type=str, default="")
    p.add_argument("--hf-repo-id", type=str, default="")
    p.add_argument("--no-teacher", action="store_true")
    p.add_argument("--no-mot17", action="store_true")
    p.add_argument("--no-lvis", action="store_true")
    p.add_argument("--davis-480p", action="store_true")
    p.add_argument("--keep-zips", action="store_true")
    p.add_argument("--force-prepare", action="store_true")
    p.add_argument("--simulate-crash-at-step", type=int, default=0)
    return p.parse_args(argv)


def main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    cfg = build_profile_config(args.profile)

    if args.run_name:
        cfg.train.run_name = args.run_name
    if args.backbone:
        cfg.model.backbone = args.backbone
    if args.epochs > 0:
        cfg.train.epochs = args.epochs
    if args.steps_per_epoch > 0:
        cfg.train.steps_per_epoch = args.steps_per_epoch
    if args.local_data_dir:
        cfg.data.local_data_dir = args.local_data_dir
    if args.drive_cache_dir:
        cfg.data.drive_cache_dir = args.drive_cache_dir
    if args.local_run_dir:
        cfg.train.local_run_dir = args.local_run_dir
    if args.drive_run_dir:
        cfg.train.drive_run_dir = args.drive_run_dir
    if args.custom_identities_dir:
        cfg.data.custom_identities_dir = args.custom_identities_dir
    if args.hf_repo_id:
        cfg.train.hf_repo_id = args.hf_repo_id
    if args.no_teacher:
        cfg.model.use_teacher_distillation = False
    if args.no_mot17:
        cfg.data.use_mot17 = False
    if args.no_lvis:
        cfg.data.use_lvis = False
    if args.davis_480p:
        cfg.data.davis_full_res = False
    if args.keep_zips:
        cfg.data.keep_downloaded_zips = True
    if args.simulate_crash_at_step > 0:
        cfg.train.simulate_crash_at_step = args.simulate_crash_at_step

    sqlite_path = Path(cfg.data.local_data_dir) / "dataset_index.sqlite"

    if args.stage in ("prepare", "all"):
        if sqlite_path.is_file() and not args.force_prepare:
            print(f"[pipeline] Reusing existing verified SQLite index: {sqlite_path} (pass --force-prepare to rebuild)", flush=True)
        else:
            prep_report = prepare_all_datasets(cfg)
            print("[pipeline] Dataset preparation complete:", flush=True)
            print(json.dumps(prep_report["splits"], indent=2), flush=True)

    if args.stage in ("train", "all"):
        if not sqlite_path.is_file():
            raise FileNotFoundError(f"Missing {sqlite_path}; run --stage prepare first.")
        run_training(cfg, sqlite_path)

    if args.stage in ("eval_export", "all"):
        if not sqlite_path.is_file():
            raise FileNotFoundError(f"Missing {sqlite_path}; run --stage prepare first.")
        run_final_eval_and_export(cfg, sqlite_path)


if __name__ == "__main__":
    main()
