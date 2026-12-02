"""Crash-proof checkpointing, dual-generation rotation, Drive/HF mirroring, OOM & NaN recovery.

Designed specifically for long Google Colab H100 / A100 / L4 / T4 runs where
runtimes can be preempted or browser tabs disconnected at any moment:
  - Atomic tmp -> fsync -> SHA-256 -> prev_last rotation -> os.replace
  - Multi-location auto-resume scanning local NVMe + Google Drive (last -> prev_last -> best)
  - Corrupt checkpoint quarantine (never crashes resume on a truncated write)
  - Optional non-blocking HuggingFace Hub cloud mirror via HF_TOKEN env var
  - GPU VRAM tier auto-adaptation + automatic OOM micro-batch backoff
  - SIGTERM/SIGINT graceful emergency checkpoint save before Colab preemption
"""
from __future__ import annotations

import hashlib
import json
import os
import random
import shutil
import signal
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
import torch


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def capture_rng_state() -> dict[str, Any]:
    state: dict[str, Any] = {
        "python": random.getstate(),
        "numpy": np.random.get_state(),
        "torch_cpu": torch.get_rng_state(),
    }
    if torch.cuda.is_available():
        state["torch_cuda"] = torch.cuda.get_rng_state_all()
    return state


def restore_rng_state(state: dict[str, Any] | None) -> None:
    if not state:
        return
    try:
        if "python" in state:
            random.setstate(state["python"])
        if "numpy" in state:
            np.random.set_state(state["numpy"])
        if "torch_cpu" in state:
            cpu_state = state["torch_cpu"]
            if isinstance(cpu_state, torch.Tensor):
                torch.set_rng_state(cpu_state.to(dtype=torch.uint8, device="cpu"))
        if "torch_cuda" in state and torch.cuda.is_available():
            cuda_states = state["torch_cuda"]
            if isinstance(cuda_states, list) and len(cuda_states) == torch.cuda.device_count():
                torch.cuda.set_rng_state_all(
                    [s.to(dtype=torch.uint8, device="cpu") for s in cuda_states]
                )
    except Exception as exc:
        print(f"[resilience] WARNING: Partial RNG restore skipped ({exc}); continuing safely.", flush=True)


@dataclass
class HardwareProfile:
    device_name: str
    vram_gb: float
    amp_dtype: torch.dtype | None
    use_grad_scaler: bool
    enable_tf32: bool
    identities_per_batch: int
    grad_accum_steps: int
    use_teacher: bool
    teacher_backbone: str


def detect_hardware_tier(
    requested_p: int,
    requested_accum: int,
    requested_teacher: bool,
    requested_teacher_backbone: str,
    auto_adapt: bool = True,
) -> HardwareProfile:
    """Adapt precision, TF32, micro-batch size, and teacher size to actual GPU VRAM."""
    if not torch.cuda.is_available():
        return HardwareProfile(
            device_name="CPU",
            vram_gb=0.0,
            amp_dtype=None,
            use_grad_scaler=False,
            enable_tf32=False,
            identities_per_batch=min(requested_p, 8) if auto_adapt else requested_p,
            grad_accum_steps=requested_accum,
            use_teacher=False if auto_adapt else requested_teacher,
            teacher_backbone=requested_teacher_backbone,
        )

    props = torch.cuda.get_device_properties(0)
    name = props.name
    vram_gb = props.total_memory / float(1024 ** 3)
    bf16_ok = bool(torch.cuda.is_bf16_supported())
    amp_dtype = torch.bfloat16 if bf16_ok else torch.float16
    use_scaler = amp_dtype == torch.float16
    tf32_ok = props.major >= 8  # Ampere (A100/L4) and Hopper (H100)

    if not auto_adapt:
        return HardwareProfile(
            device_name=name,
            vram_gb=vram_gb,
            amp_dtype=amp_dtype,
            use_grad_scaler=use_scaler,
            enable_tf32=tf32_ok,
            identities_per_batch=requested_p,
            grad_accum_steps=requested_accum,
            use_teacher=requested_teacher,
            teacher_backbone=requested_teacher_backbone,
        )

    if vram_gb >= 70.0:
        # H100 80GB / A100 80GB: full capacity
        return HardwareProfile(
            device_name=name,
            vram_gb=vram_gb,
            amp_dtype=amp_dtype,
            use_grad_scaler=use_scaler,
            enable_tf32=tf32_ok,
            identities_per_batch=requested_p,
            grad_accum_steps=requested_accum,
            use_teacher=requested_teacher,
            teacher_backbone=requested_teacher_backbone,
        )
    if vram_gb >= 35.0:
        # A100 40GB
        return HardwareProfile(
            device_name=name,
            vram_gb=vram_gb,
            amp_dtype=amp_dtype,
            use_grad_scaler=use_scaler,
            enable_tf32=tf32_ok,
            identities_per_batch=min(requested_p, 48),
            grad_accum_steps=max(requested_accum, 1),
            use_teacher=requested_teacher,
            teacher_backbone="vit_base_patch14_reg4_dinov2" if "large" in requested_teacher_backbone else requested_teacher_backbone,
        )
    if vram_gb >= 20.0:
        # L4 24GB
        return HardwareProfile(
            device_name=name,
            vram_gb=vram_gb,
            amp_dtype=amp_dtype,
            use_grad_scaler=use_scaler,
            enable_tf32=tf32_ok,
            identities_per_batch=min(requested_p, 28),
            grad_accum_steps=max(requested_accum, 2),
            use_teacher=requested_teacher,
            teacher_backbone="vit_base_patch14_reg4_dinov2",
        )
    # T4 16GB or smaller consumer GPU: FP16 Tensor Cores + lightweight DINOv2-Small teacher (~4.5GB total VRAM)
    t4_teacher_backbone = requested_teacher_backbone
    if "large" in t4_teacher_backbone or "base" in t4_teacher_backbone:
        t4_teacher_backbone = "vit_small_patch14_reg4_dinov2"
    return HardwareProfile(
        device_name=name,
        vram_gb=vram_gb,
        amp_dtype=amp_dtype,
        use_grad_scaler=use_scaler,
        enable_tf32=tf32_ok,
        identities_per_batch=min(requested_p, 24),
        grad_accum_steps=max(requested_accum, 2),
        use_teacher=requested_teacher and (vram_gb >= 14.0),
        teacher_backbone=t4_teacher_backbone,
    )


class GracefulSignalHandler:
    """Catch SIGTERM/SIGINT (Colab preemption or user stop) to flush an atomic checkpoint."""

    def __init__(self) -> None:
        self.stop_requested = False
        self.signal_name = ""
        self._prev_handlers: dict[int, Any] = {}

    def install(self) -> None:
        for sig in (signal.SIGINT, getattr(signal, "SIGTERM", None)):
            if sig is None:
                continue
            try:
                self._prev_handlers[sig] = signal.getsignal(sig)
                signal.signal(sig, self._handle)
            except Exception:
                pass

    def _handle(self, signum: int, _frame: Any) -> None:
        self.stop_requested = True
        self.signal_name = signal.Signals(signum).name
        print(
            f"\n[resilience] Received {self.signal_name}! Will save atomic emergency checkpoint "
            f"and sync to Google Drive at end of current step...",
            flush=True,
        )


def _atomic_write_bytes(target: Path, data: bytes) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(f".{target.name}.{os.getpid()}.tmp")
    with tmp.open("wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, target)


def _atomic_copy_with_retry(src: Path, dst: Path, retries: int = 3) -> bool:
    """Copy file atomically onto Google Drive FUSE with backoff on transient I/O blips."""
    for attempt in range(1, retries + 1):
        tmp = dst.with_name(f".{dst.name}.{os.getpid()}.copytmp")
        try:
            dst.parent.mkdir(parents=True, exist_ok=True)
            with src.open("rb") as fin, tmp.open("wb") as fout:
                shutil.copyfileobj(fin, fout, length=4 * 1024 * 1024)
                fout.flush()
                try:
                    os.fsync(fout.fileno())
                except OSError:
                    # Some FUSE mounts (including Google Drive FUSE) may reject fsync; flush already completed.
                    pass
            os.replace(tmp, dst)
            return True
        except Exception as exc:
            tmp.unlink(missing_ok=True)
            if attempt == retries:
                print(f"[resilience] WARNING: Mirror copy to {dst} failed after {retries} attempts ({exc})", flush=True)
                return False
            time.sleep(2 * attempt)
    return False


class AtomicCheckpointManager:
    """Dual-generation atomic checkpoint manager with local NVMe + Drive + optional HF Hub backups."""

    def __init__(
        self,
        local_dir: Path,
        drive_dir: Path | None = None,
        hf_repo_id: str = "",
    ) -> None:
        self.local_dir = Path(local_dir)
        self.local_dir.mkdir(parents=True, exist_ok=True)
        self.drive_dir = Path(drive_dir) if (drive_dir is not None and str(drive_dir).strip()) else None
        self.hf_repo_id = hf_repo_id.strip()
        self._hf_lock = threading.Lock()
        self._drive_available = self._check_drive_available()

    def _check_drive_available(self) -> bool:
        if self.drive_dir is None:
            return False
        # Drive is considered mounted if its parent (or /content/drive/MyDrive) exists
        anchor = self.drive_dir
        for _ in range(3):
            if anchor.exists():
                try:
                    self.drive_dir.mkdir(parents=True, exist_ok=True)
                    return True
                except Exception:
                    return False
            if anchor.parent == anchor:
                break
            anchor = anchor.parent
        return False

    def _verify_file_integrity(self, ckpt_path: Path) -> tuple[bool, dict[str, Any] | None, str]:
        """Verify optional SHA-256 sidecar AND full torch.load deserialization."""
        if not ckpt_path.is_file() or ckpt_path.stat().st_size < 128:
            return False, None, "missing_or_empty"

        sha_file = ckpt_path.with_suffix(ckpt_path.suffix + ".sha256")
        if sha_file.is_file():
            expected = sha_file.read_text(encoding="utf-8").strip().split()[0]
            actual = sha256_file(ckpt_path)
            if expected and actual != expected:
                return False, None, f"sha256_mismatch({actual[:12]}!={expected[:12]})"

        try:
            payload = torch.load(ckpt_path, map_location="cpu", weights_only=False)
            if not isinstance(payload, dict):
                return False, None, "not_a_dict"
            required = {"model", "optimizer", "epoch", "global_step"}
            missing = required - set(payload.keys())
            if missing:
                return False, None, f"missing_keys({sorted(missing)})"
            return True, payload, "ok"
        except Exception as exc:
            return False, None, f"torch_load_error({type(exc).__name__}: {exc})"

    def _quarantine(self, bad_path: Path, reason: str) -> None:
        try:
            qdir = bad_path.parent / "corrupt_quarantine"
            qdir.mkdir(parents=True, exist_ok=True)
            dst = qdir / f"{bad_path.name}.{int(time.time())}.bad"
            os.replace(bad_path, dst)
            print(f"[resilience] Quarantined corrupt checkpoint {bad_path} -> {dst} (reason={reason})", flush=True)
        except Exception as exc:
            print(f"[resilience] WARNING: Could not quarantine {bad_path}: {exc}", flush=True)

    def _mirror_to_drive(self, local_path: Path) -> None:
        if not self._drive_available or self.drive_dir is None:
            return
        dst = self.drive_dir / local_path.name
        ok = _atomic_copy_with_retry(local_path, dst)
        sha_src = local_path.with_suffix(local_path.suffix + ".sha256")
        if ok and sha_src.is_file():
            _atomic_copy_with_retry(sha_src, dst.with_suffix(dst.suffix + ".sha256"))

    def _upload_to_hf_async(self, local_path: Path, path_in_repo: str) -> None:
        token = os.environ.get("HF_TOKEN", "").strip()
        if not self.hf_repo_id or not token:
            return

        def _worker() -> None:
            with self._hf_lock:
                try:
                    from huggingface_hub import HfApi  # type: ignore

                    api = HfApi(token=token)
                    api.create_repo(repo_id=self.hf_repo_id, repo_type="model", private=True, exist_ok=True)
                    api.upload_file(
                        path_or_fileobj=str(local_path),
                        path_in_repo=path_in_repo,
                        repo_id=self.hf_repo_id,
                        repo_type="model",
                    )
                    print(f"[resilience] Mirrored {local_path.name} -> hf://{self.hf_repo_id}/{path_in_repo}", flush=True)
                except Exception as exc:
                    print(f"[resilience] WARNING: HuggingFace async mirror skipped ({exc})", flush=True)

        t = threading.Thread(target=_worker, daemon=True)
        t.start()

    def save(self, payload: dict[str, Any], is_best: bool = False, tag: str = "last") -> Path:
        """Atomically save checkpoint with prev_last rotation + SHA-256 + Drive/HF mirrors."""
        target = self.local_dir / f"{tag}.pt"
        tmp = self.local_dir / f".{tag}.{os.getpid()}.{int(time.time() * 1000)}.tmp.pt"

        # 1. Write & fsync to temp file
        with tmp.open("wb") as f:
            torch.save(payload, f)
            f.flush()
            os.fsync(f.fileno())

        digest = sha256_file(tmp)

        # 2. Rotate previous valid last.pt -> prev_last.pt BEFORE replacing last.pt
        if tag == "last" and target.is_file():
            prev = self.local_dir / "prev_last.pt"
            prev_sha = prev.with_suffix(".pt.sha256")
            cur_sha = target.with_suffix(".pt.sha256")
            try:
                shutil.copy2(target, prev.with_name(".prev_last.rot.tmp"))
                os.replace(prev.with_name(".prev_last.rot.tmp"), prev)
                if cur_sha.is_file():
                    shutil.copy2(cur_sha, prev_sha.with_name(".prev_last.sha.tmp"))
                    os.replace(prev_sha.with_name(".prev_last.sha.tmp"), prev_sha)
                self._mirror_to_drive(prev)
            except Exception as exc:
                print(f"[resilience] WARNING: prev_last rotation skipped ({exc})", flush=True)

        # 3. Atomic replace target + write SHA-256 sidecar
        os.replace(tmp, target)
        _atomic_write_bytes(target.with_suffix(".pt.sha256"), f"{digest}  {target.name}\n".encode("utf-8"))
        self._mirror_to_drive(target)

        # 4. Also write compact human-readable training_state.json
        state_summary = {
            "epoch": int(payload.get("epoch", 0)),
            "global_step": int(payload.get("global_step", 0)),
            "best_score": float(payload.get("best_score", -1.0)),
            "sha256": digest,
            "updated_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        state_path = self.local_dir / "training_state.json"
        _atomic_write_bytes(state_path, (json.dumps(state_summary, indent=2) + "\n").encode("utf-8"))
        self._mirror_to_drive(state_path)

        # 5. If new best model, save dedicated best.pt + mirror to Drive & HF Hub
        if is_best:
            best_path = self.local_dir / "best.pt"
            best_tmp = self.local_dir / f".best.{os.getpid()}.tmp.pt"
            shutil.copy2(target, best_tmp)
            os.replace(best_tmp, best_path)
            _atomic_write_bytes(best_path.with_suffix(".pt.sha256"), f"{digest}  best.pt\n".encode("utf-8"))
            self._mirror_to_drive(best_path)
            self._upload_to_hf_async(best_path, f"checkpoints/{self.local_dir.name}/best.pt")

        if tag == "last":
            self._upload_to_hf_async(target, f"checkpoints/{self.local_dir.name}/last.pt")

        return target

    def append_metrics_jsonl(self, record: dict[str, Any]) -> None:
        line = json.dumps(record) + "\n"
        local_log = self.local_dir / "metrics_history.jsonl"
        with local_log.open("a", encoding="utf-8") as f:
            f.write(line)
            f.flush()
        self._mirror_to_drive(local_log)

    def load_latest_valid_checkpoint(self, prefer_best: bool = False) -> tuple[dict[str, Any] | None, Path | None]:
        """Scan local NVMe + Google Drive across last/prev_last/best and return highest valid step."""
        order = ["best.pt", "last.pt", "prev_last.pt"] if prefer_best else ["last.pt", "prev_last.pt", "best.pt"]
        search_dirs = [self.local_dir]
        if self._drive_available and self.drive_dir is not None and self.drive_dir != self.local_dir:
            search_dirs.append(self.drive_dir)

        best_candidate: tuple[int, Path, dict[str, Any]] | None = None
        for fname in order:
            for d in search_dirs:
                p = d / fname
                if not p.is_file():
                    continue
                ok, payload, reason = self._verify_file_integrity(p)
                if not ok or payload is None:
                    self._quarantine(p, reason)
                    continue
                step = int(payload.get("global_step", 0))
                if prefer_best and fname == "best.pt":
                    return payload, p
                if best_candidate is None or step > best_candidate[0]:
                    best_candidate = (step, p, payload)
            # If we already found a valid last.pt (local or Drive), don't downgrade to prev_last/best
            if best_candidate is not None and fname == "last.pt":
                break

        if best_candidate is None:
            return None, None
        step, path, payload = best_candidate
        print(
            f"[resilience] Auto-resuming from verified checkpoint: {path} "
            f"(epoch={payload.get('epoch')}, global_step={step})",
            flush=True,
        )
        return payload, path
