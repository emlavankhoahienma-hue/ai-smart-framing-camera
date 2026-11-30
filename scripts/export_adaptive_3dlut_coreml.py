"""Export pinned official HuiZeng/Image-Adaptive-3DLUT (CVPR 2020, Apache-2.0) MIT-Adobe FiveK sRGB
weights to a lightweight iOS 16+ CoreML FP32 classifier + FP16 33x33x33 Basis 3D LUT binary.

Produces:
  - Adaptive3DLUTClassifier.mlpackage  (~1.08 MB FP32 CoreML MLProgram, iOS 16+, input 1x3x256x256 RGB [0,1])
  - Adaptive3DLUTBasis.bin             (~0.65 MB FP16 binary, 32-byte '3DLT' header + 3x33^3x3 RGB LUTs)
  - Adaptive3DLUTManifest.json         (pinned SHA-256 provenance + macOS CoreML parity metrics)
"""
from __future__ import annotations

import argparse
import hashlib
import json
import struct
import sys
import time
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image
import torch
from torch import nn

CLASSIFIER_URL = "https://raw.githubusercontent.com/HuiZeng/Image-Adaptive-3DLUT/master/pretrained_models/sRGB/classifier.pth"
CLASSIFIER_SHA256 = "bae9865395625ecae58cfe86147e521093bb1e29e7b2544e02adb238b8035021"

LUTS_URL = "https://raw.githubusercontent.com/HuiZeng/Image-Adaptive-3DLUT/master/pretrained_models/sRGB/LUTs.pth"
LUTS_SHA256 = "c1bb2bc4b7239c1a7e96159f5923123ba796b1fceb0b8c3132b423ea825b821a"

BASIS_MAGIC = 0x544C4433  # "3DLT" little-endian
BASIS_VERSION = 1
LUT_DIM = 33
LUT_COUNT = 3


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def ensure_pinned_file(url: str, expected_sha256: str, cache_path: Path) -> Path:
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    if cache_path.is_file():
        actual = sha256_file(cache_path)
        if actual == expected_sha256:
            print(f"Using cached verified weight: {cache_path}")
            return cache_path
        print(f"Cache hash mismatch for {cache_path.name} ({actual}); re-downloading...")
        cache_path.unlink()

    tmp = cache_path.with_suffix(cache_path.suffix + ".part")
    for attempt in range(1, 5):
        try:
            print(f"Downloading {cache_path.name} (attempt {attempt}/4)...")
            req = urllib.request.Request(url, headers={"User-Agent": "AISmartFramingCamera-CI/1.0"})
            with urllib.request.urlopen(req, timeout=90) as resp, tmp.open("wb") as out:
                while True:
                    block = resp.read(1024 * 1024)
                    if not block:
                        break
                    out.write(block)
            actual = sha256_file(tmp)
            if actual != expected_sha256:
                raise RuntimeError(f"SHA-256 mismatch for {cache_path.name}: expected {expected_sha256}, got {actual}")
            tmp.replace(cache_path)
            print(f"Verified {cache_path.name} SHA-256: {actual}")
            return cache_path
        except Exception as exc:
            if tmp.exists():
                tmp.unlink()
            if attempt == 4:
                raise
            print(f"Attempt {attempt} failed ({exc}); retrying in {3 * attempt}s...")
            time.sleep(3 * attempt)
    raise RuntimeError(f"Failed to fetch {url}")


def _discriminator_block(in_filters: int, out_filters: int, normalization: bool = False) -> list[nn.Module]:
    layers: list[nn.Module] = [nn.Conv2d(in_filters, out_filters, 3, stride=2, padding=1), nn.LeakyReLU(0.2)]
    if normalization:
        layers.append(nn.InstanceNorm2d(out_filters, affine=True))
    return layers


class Adaptive3DLUTClassifierNet(nn.Module):
    """Exact CVPR 2020 Image-Adaptive-3DLUT sRGB Classifier (strict=True state_dict match)."""

    def __init__(self) -> None:
        super().__init__()
        self.model = nn.Sequential(
            nn.Upsample(size=(256, 256), mode="bilinear"),
            nn.Conv2d(3, 16, 3, stride=2, padding=1),
            nn.LeakyReLU(0.2),
            nn.InstanceNorm2d(16, affine=True),
            *_discriminator_block(16, 32, normalization=True),
            *_discriminator_block(32, 64, normalization=True),
            *_discriminator_block(64, 128, normalization=True),
            *_discriminator_block(128, 128, normalization=False),
            nn.Dropout(p=0.5),
            nn.Conv2d(128, 3, 8, padding=0),
        )

    def forward(self, image: torch.Tensor) -> torch.Tensor:
        # Input is already 1x3x256x256; run blocks 1..16 cleanly without redundant dynamic upsample op
        x = image
        for idx in range(1, len(self.model)):
            x = self.model[idx](x)
        return x.reshape(-1, 3)


def pack_basis_luts(luts_pth: Path, out_bin: Path) -> tuple[str, np.ndarray]:
    """Packs 3 learned 33x33x33 basis LUTs into little-endian FP16 layout `[lut][b][g][r][rgb]`.

    HuiZeng/Image-Adaptive-3DLUT stores each LUT tensor as `(3, 33, 33, 33)` where:
      - axis 0 = output RGB channel `(0=R, 1=G, 2=B)`
      - axis 1 = Blue grid index `0..32`
      - axis 2 = Green grid index `0..32`
      - axis 3 = Red grid index `0..32`
    Transposing `(3, 33, 33, 33) -> (33, 33, 33, 3)` yields exact `CIColorCubeWithColorSpace`
    spatial traversal order (R fastest, G second, B slowest) with contiguous RGB triplets!
    """
    raw = torch.load(luts_pth, map_location="cpu", weights_only=False)
    basis_list = []
    for i in range(LUT_COUNT):
        tensor = raw[str(i)]["LUT"].detach().cpu().numpy().astype(np.float32)
        if tensor.shape != (3, LUT_DIM, LUT_DIM, LUT_DIM):
            raise RuntimeError(f"Unexpected LUT[{i}] shape: {tensor.shape}")
        # (3, B, G, R) -> (B, G, R, 3)
        basis_list.append(np.transpose(tensor, (1, 2, 3, 0)).copy())

    stacked_f32 = np.stack(basis_list, axis=0)  # (3, 33, 33, 33, 3)
    stacked_f16 = stacked_f32.astype("<f2")
    header = struct.pack(
        "<IIIIIIII",
        BASIS_MAGIC,
        BASIS_VERSION,
        LUT_COUNT,
        LUT_DIM,
        3,  # channels per grid entry (R, G, B)
        2,  # float16 bytes per scalar
        0,
        0,
    )
    assert len(header) == 32
    payload = header + stacked_f16.tobytes()
    out_bin.write_bytes(payload)
    return sha256_file(out_bin), stacked_f32


def load_rgb_256(img_path: Path) -> np.ndarray:
    im = Image.open(img_path).convert("RGB").resize((256, 256), Image.Resampling.BILINEAR)
    arr = np.asarray(im, dtype=np.float32) / 255.0  # HWC [0, 1]
    return np.transpose(arr, (2, 0, 1))[None, :, :, :].copy()  # 1x3x256x256


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache-dir", type=Path, default=Path(".model-cache/adaptive3dlut"))
    ap.add_argument("--output-mlpackage", type=Path, default=Path("Adaptive3DLUTClassifier.mlpackage"))
    ap.add_argument("--output-basis", type=Path, default=Path("Adaptive3DLUTBasis.bin"))
    ap.add_argument("--output-manifest", type=Path, default=Path("Adaptive3DLUTManifest.json"))
    ap.add_argument("--parity-dir", type=Path, default=Path("test-images"))
    ap.add_argument("--skip-coreml", action="store_true", help="Verify PyTorch & basis binary only (for non-macOS smoke test)")
    args = ap.parse_args()

    cls_path = ensure_pinned_file(CLASSIFIER_URL, CLASSIFIER_SHA256, args.cache_dir / "classifier.pth")
    luts_path = ensure_pinned_file(LUTS_URL, LUTS_SHA256, args.cache_dir / "LUTs.pth")

    model = Adaptive3DLUTClassifierNet().eval()
    sd = torch.load(cls_path, map_location="cpu", weights_only=False)
    model.load_state_dict(sd, strict=True)
    print("Loaded Adaptive3DLUTClassifierNet state_dict cleanly (strict=True).")

    basis_sha, basis_f32 = pack_basis_luts(luts_path, args.output_basis)
    print(f"Packed {args.output_basis} ({args.output_basis.stat().st_size:,} bytes, sha256={basis_sha[:16]}...).")

    # Collect sample images for real-photo parity verification
    sample_imgs: list[Path] = []
    if args.parity_dir.is_dir():
        for ext in ("*.jpg", "*.jpeg", "*.png"):
            sample_imgs.extend(sorted(args.parity_dir.glob(ext)))
    sample_imgs = sample_imgs[:12]

    torch_samples: list[tuple[str, np.ndarray, np.ndarray]] = []
    with torch.no_grad():
        if sample_imgs:
            for p in sample_imgs:
                x_np = load_rgb_256(p)
                y_pt = model(torch.from_numpy(x_np)).cpu().numpy()[0]
                torch_samples.append((p.name, x_np, y_pt))
        else:
            rng = np.random.default_rng(42)
            for idx in range(6):
                x_np = rng.uniform(0.0, 1.0, size=(1, 3, 256, 256)).astype(np.float32)
                y_pt = model(torch.from_numpy(x_np)).cpu().numpy()[0]
                torch_samples.append((f"synthetic_{idx}", x_np, y_pt))

    # Sanity-check fused LUT output bounds on first sample
    w0 = torch_samples[0][2]
    fused0 = np.clip(w0[0] * basis_f32[0] + w0[1] * basis_f32[1] + w0[2] * basis_f32[2], 0.0, 1.0)
    print(
        f"Sample[0] ({torch_samples[0][0]}) weights={np.round(w0, 4).tolist()} "
        f"fusedLUT mean={float(fused0.mean()):.4f} min={float(fused0.min()):.4f} max={float(fused0.max()):.4f}"
    )

    parity_info: dict[str, object] = {"checked": False, "images": len(torch_samples), "maxAbsWeightDiff": 0.0}

    if not args.skip_coreml:
        import coremltools as ct

        example = torch.zeros(1, 3, 256, 256, dtype=torch.float32)
        with torch.no_grad():
            traced = torch.jit.trace(model, example)

        # Use FLOAT32 precision: classifier is only 270K params (~1.08 MB) and contains 4 stacked InstanceNorm2d
        # layers whose variance reduction across 128x128 spatial maps loses precision under FLOAT16.
        mlmodel = ct.convert(
            traced,
            convert_to="mlprogram",
            inputs=[ct.TensorType(name="image", shape=(1, 3, 256, 256), dtype=np.float32)],
            outputs=[ct.TensorType(name="lut_weights", dtype=np.float32)],
            minimum_deployment_target=ct.target.iOS16,
            compute_precision=ct.precision.FLOAT32,
        )
        mlmodel.short_description = "CVPR 2020 Image-Adaptive-3DLUT sRGB Classifier (MIT-Adobe FiveK Expert C)"
        mlmodel.license = "Apache-2.0"
        if args.output_mlpackage.exists():
            import shutil
            shutil.rmtree(args.output_mlpackage)
        mlmodel.save(str(args.output_mlpackage))
        print(f"Exported CoreML package: {args.output_mlpackage}")

        # Verify macOS CoreML runtime numerical parity against PyTorch
        if sys.platform == "darwin":
            loaded = ct.models.MLModel(str(args.output_mlpackage), compute_units=ct.ComputeUnit.CPU_AND_GPU)
            max_diff = 0.0
            for name, x_np, y_pt in torch_samples:
                out = loaded.predict({"image": x_np})
                y_cm = np.asarray(out["lut_weights"], dtype=np.float32).reshape(-1)
                diff = float(np.max(np.abs(y_cm - y_pt)))
                max_diff = max(max_diff, diff)
            print(f"macOS CoreML parity verified across {len(torch_samples)} images: maxAbsWeightDiff={max_diff:.6f}")
            if max_diff > 0.02:
                raise RuntimeError(f"Adaptive3DLUT CoreML parity error too high: {max_diff}")
            parity_info = {
                "checked": True,
                "images": len(torch_samples),
                "maxAbsWeightDiff": round(max_diff, 6),
            }

    manifest = {
        "model": "Image-Adaptive-3DLUT-sRGB-FiveK",
        "sourceRepository": "HuiZeng/Image-Adaptive-3DLUT",
        "license": "Apache-2.0",
        "classifierWeightsSHA256": CLASSIFIER_SHA256,
        "basisLUTsWeightsSHA256": LUTS_SHA256,
        "basisBinarySHA256": basis_sha,
        "lutDimension": LUT_DIM,
        "basisCount": LUT_COUNT,
        "inputShape": [1, 3, 256, 256],
        "inputRange": "sRGB float32 NCHW [0, 1]",
        "computePrecision": "float32",
        "minimumDeploymentTarget": "iOS 16.0",
        "parity": parity_info,
    }
    args.output_manifest.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(f"Wrote manifest: {args.output_manifest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
