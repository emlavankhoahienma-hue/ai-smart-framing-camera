"""Convert/verify H100-trained RobustTargetEmbedder for iOS 17 CoreML and macOS CI bundling.

Accepts EITHER:
  1. Portable checkpoint: models/target-embedder/embedder_export.pt (+ parity_probe.npz)
  2. Pre-exported CoreML: models/target-embedder/RobustTargetEmbedder.mlpackage (+ parity_probe.npz)

Performs on macOS (or GitHub Actions macos-26 runner):
  - Converts embedder_export.pt -> RobustTargetEmbedder.mlpackage (iOS 17 FP16 MLProgram) if needed
  - Verifies exact NeuralTargetTracker.swift metadata gate:
      tracking_schema == "rgb128_imagenet_in_graph_l2_128_v1", input image 128x128 RGB
  - Runs real Apple CoreML MLModel.predict() across all 32 uint8 patches in parity_probe.npz
    and FAILS if min_cosine < 0.995 or mean_cosine < 0.998
  - Compiles RobustTargetEmbedder.mlpackage -> RobustTargetEmbedder.mlmodelc via xcrun coremlc
  - Writes TargetEmbedderManifest.json with verified SHA-256 & parity results
"""
from __future__ import annotations

import argparse
import hashlib
import json
import platform
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image
import torch

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from training.target_embedder import INPUT_SIZE, TRACKING_SCHEMA
from training.target_embedder.config import ModelConfig
from training.target_embedder.model import build_student_model


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def tree_sha256(directory: Path) -> str:
    h = hashlib.sha256()
    for p in sorted(f for f in directory.rglob("*") if f.is_file()):
        h.update(p.relative_to(directory).as_posix().encode("utf-8"))
        with p.open("rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
    return h.hexdigest()


def convert_from_export_pt(export_pt: Path, out_mlpackage: Path) -> tuple[str, dict]:
    import coremltools as ct  # type: ignore

    payload = torch.load(export_pt, map_location="cpu", weights_only=False)
    schema = payload.get("tracking_schema")
    if schema != TRACKING_SCHEMA:
        raise RuntimeError(f"Schema mismatch in {export_pt}: expected {TRACKING_SCHEMA!r}, got {schema!r}")

    mcfg = ModelConfig(
        backbone=payload["backbone"],
        pretrained_student=False,
        embedding_dim=int(payload["embedding_dim"]),
        input_size=int(payload["input_size"]),
        head_hidden_dim=int(payload["head_hidden_dim"]),
        head_dropout=float(payload.get("head_dropout", 0.10)),
    )
    model = build_student_model(mcfg).cpu().eval()
    model.load_state_dict(payload["state_dict"], strict=True)
    model.eval()

    weights_sha = sha256_file(export_pt)
    example = torch.rand(1, 3, INPUT_SIZE, INPUT_SIZE)
    traced = torch.jit.trace(model, example)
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
    converted.user_defined_metadata["backbone"] = mcfg.backbone
    converted.user_defined_metadata["weights_sha256"] = weights_sha
    converted.save(str(out_mlpackage))
    return weights_sha, payload


def verify_mlpackage_contract_and_parity(
    mlpackage: Path,
    parity_probe_npz: Path,
) -> dict:
    import coremltools as ct  # type: ignore

    mlmodel = ct.models.MLModel(str(mlpackage))
    meta = dict(mlmodel.user_defined_metadata)
    if meta.get("tracking_schema") != TRACKING_SCHEMA:
        raise RuntimeError(f"CoreML tracking_schema invalid: {meta.get('tracking_schema')!r}")

    spec = mlmodel.get_spec()
    inputs = {inp.name: inp for inp in spec.description.input}
    if "image" not in inputs or not inputs["image"].type.HasField("imageType"):
        raise RuntimeError("CoreML model missing ImageType input named 'image'")
    img_type = inputs["image"].type.imageType
    if img_type.width != INPUT_SIZE or img_type.height != INPUT_SIZE:
        raise RuntimeError(f"CoreML image size mismatch: {img_type.width}x{img_type.height} != {INPUT_SIZE}x{INPUT_SIZE}")

    outputs = {out.name: out for out in spec.description.output}
    if "embedding" not in outputs:
        raise RuntimeError("CoreML model missing output named 'embedding'")

    parity_result = {
        "checked": False,
        "os": platform.system(),
        "probe_count": 0,
        "min_cosine": 0.0,
        "mean_cosine": 0.0,
        "max_norm_error": 0.0,
    }

    if platform.system() != "Darwin":
        print("[coreml-verify] Non-macOS host detected; CoreML MLModel.predict() parity requires macOS.", flush=True)
        return parity_result

    with np.load(parity_probe_npz) as probe:
        images_uint8 = probe["images_uint8"].copy()
        ref_emb = probe["pytorch_embeddings"].astype(np.float32).copy()

    cosines: list[float] = []
    norm_errs: list[float] = []
    for i in range(images_uint8.shape[0]):
        pil = Image.fromarray(images_uint8[i], mode="RGB")
        out = mlmodel.predict({"image": pil})
        pred = np.asarray(out["embedding"], dtype=np.float32).reshape(-1)
        if pred.shape != (128,) or not np.all(np.isfinite(pred)):
            raise RuntimeError(f"CoreML output invalid at probe {i}: shape={pred.shape}, finite={np.all(np.isfinite(pred))}")
        norm = float(np.linalg.norm(pred))
        norm_errs.append(abs(norm - 1.0))
        cos = float(np.dot(pred, ref_emb[i]) / max(norm * float(np.linalg.norm(ref_emb[i])), 1e-9))
        cosines.append(cos)

    min_cos = float(min(cosines))
    mean_cos = float(np.mean(cosines))
    max_norm_err = float(max(norm_errs))
    parity_result.update({
        "checked": True,
        "probe_count": int(images_uint8.shape[0]),
        "min_cosine": round(min_cos, 6),
        "mean_cosine": round(mean_cos, 6),
        "max_norm_error": round(max_norm_err, 6),
    })

    if min_cos < 0.995 or mean_cos < 0.998:
        raise RuntimeError(
            f"CoreML/PyTorch FP16 parity gate FAILED: min_cosine={min_cos:.6f}, mean_cosine={mean_cos:.6f}"
        )
    print(
        f"[coreml-verify] PASS macOS parity on {len(cosines)} real patches: "
        f"min_cos={min_cos:.6f}, mean_cos={mean_cos:.6f}, max_norm_err={max_norm_err:.6f}",
        flush=True,
    )
    return parity_result


def main() -> None:
    parser = argparse.ArgumentParser(description="Convert, parity-verify, and compile RobustTargetEmbedder for iOS 17")
    parser.add_argument("--input-dir", type=Path, default=ROOT / "models" / "target-embedder")
    parser.add_argument("--output-dir", type=Path, default=Path("."))
    parser.add_argument("--compile", action="store_true", help="Compile .mlpackage -> .mlmodelc via xcrun coremlc (macOS)")
    args = parser.parse_args()

    export_pt = args.input_dir / "embedder_export.pt"
    in_mlpackage = args.input_dir / "RobustTargetEmbedder.mlpackage"
    parity_npz = args.input_dir / "parity_probe.npz"
    out_mlpackage = args.output_dir / "RobustTargetEmbedder.mlpackage"

    args.output_dir.mkdir(parents=True, exist_ok=True)
    if not parity_npz.is_file():
        raise FileNotFoundError(f"Missing required parity probe: {parity_npz}")

    weights_sha = ""
    backbone = "unknown"
    if export_pt.is_file():
        weights_sha, payload = convert_from_export_pt(export_pt, out_mlpackage)
        backbone = str(payload.get("backbone", "unknown"))
    elif in_mlpackage.is_dir():
        if in_mlpackage.resolve() != out_mlpackage.resolve():
            import shutil
            if out_mlpackage.exists():
                shutil.rmtree(out_mlpackage)
            shutil.copytree(in_mlpackage, out_mlpackage)
        weights_sha = tree_sha256(out_mlpackage)
    else:
        raise FileNotFoundError(
            f"Neither {export_pt} nor {in_mlpackage} exists. "
            f"Run Colab H100 training and place export artifacts under {args.input_dir}."
        )

    parity = verify_mlpackage_contract_and_parity(out_mlpackage, parity_npz)

    compiled_sha = ""
    if args.compile:
        if platform.system() != "Darwin":
            raise RuntimeError("--compile requires macOS with xcrun coremlc")
        subprocess.run(["xcrun", "coremlc", "compile", str(out_mlpackage), str(args.output_dir)], check=True)
        compiled_dir = args.output_dir / "RobustTargetEmbedder.mlmodelc"
        if not compiled_dir.is_dir():
            raise RuntimeError(f"Expected compiled model directory missing: {compiled_dir}")
        compiled_sha = tree_sha256(compiled_dir)
        print(f"[coreml-verify] Compiled {compiled_dir} (SHA-256: {compiled_sha})", flush=True)

    manifest = {
        "trackingSchema": TRACKING_SCHEMA,
        "backbone": backbone,
        "weightsSHA256": weights_sha,
        "compiledSHA256": compiled_sha,
        "parity": parity,
    }
    manifest_path = args.output_dir / "TargetEmbedderManifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"[coreml-verify] Wrote manifest: {manifest_path}", flush=True)


if __name__ == "__main__":
    main()
