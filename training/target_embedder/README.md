# RobustTargetEmbedder Training Pipeline (Colab T4 / L4 / A100 / H100)

[![Open In Colab](https://colab.research.google.com/assets/colab-badge.svg)](https://colab.research.google.com/github/emlavankhoahienma-hue/ai-smart-framing-camera/blob/main/training/target_embedder/Colab_Train_RobustTargetEmbedder.ipynb)

1-click Google Colab URL:
https://colab.research.google.com/github/emlavankhoahienma-hue/ai-smart-framing-camera/blob/main/training/target_embedder/Colab_Train_RobustTargetEmbedder.ipynb

## Quick Start on Google Colab Free (`GPU T4`)
1. Open the 1-click Colab link above.
2. Go to **Runtime -> Change runtime type -> `GPU T4`** (do **not** select `TPU v5e-1`).
3. Press **`Runtime -> Run all` (`Ctrl+F9`)** and allow Google Drive mount when prompted.
   - First run automatically executes a 2-minute real-data Preflight + crash-resume self-test, cleans up temporary preflight files, downloads & anti-garbage filters real `COCO 2017` + `DAVIS 2017 480p` onto fast local NVMe (`/content/local_data`), and trains with dual-generation checkpoints mirrored to Google Drive every 6 minutes (< 250 MB total Drive usage).
   - If Colab disconnects mid-run: reconnect `GPU T4` and press **`Ctrl+F9`** again — Preflight is skipped automatically and training resumes from the exact saved step.
4. When finished, download `AlignAI_RobustTargetEmbedder_Bundle.zip` from `MyDrive/AlignAI_TargetEmbedder_Runs/<run_name>/` and extract `embedder_export.pt` + `parity_probe.npz` into `models/target-embedder/`.
5. Push to GitHub — `.github/workflows/ios-build.yml` on `macos-26` automatically verifies `cosine >= 0.995` CoreML FP16 parity, compiles `RobustTargetEmbedder.mlmodelc`, and bundles it into `AISmartFramingCamera.app`.

## Hardware Profiles
| Profile | Target GPU | Datasets | Teacher Distillation |
|---|---|---|---|
| `preflight` | Any GPU / CPU | COCO `val2017` (400 imgs) + DAVIS 480p | Off |
| `t4_free` *(default)* | Colab Free **T4 16GB** (12.7GB RAM) | COCO `train+val` + DAVIS 480p | `vit_small_patch14_reg4_dinov2` (FP16) |
| `balanced` | **L4 24GB / A100 40GB** (>=20GB RAM) | COCO + LVIS v1 (1,203 classes) + DAVIS 480p | `vit_base_patch14_reg4_dinov2` (BF16) |
| `h100_max` | **H100 80GB** | COCO + LVIS v1 + DAVIS Full-Res + MOT17 | `vit_large_patch14_reg4_dinov2` (BF16) |
