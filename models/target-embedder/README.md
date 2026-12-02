# RobustTargetEmbedder Drop-In Directory

After finishing training on Google Colab (`training/target_embedder/Colab_Train_RobustTargetEmbedder.ipynb`), download `AlignAI_RobustTargetEmbedder_Bundle.zip` from Google Drive and place these files here:

- `embedder_export.pt` (required — portable PyTorch checkpoint with exact `rgb128_imagenet_in_graph_l2_128_v1` schema)
- `parity_probe.npz` (required — 32 real held-out uint8 patches + PyTorch embeddings for strict macOS `cosine >= 0.995` verification)
- `training_report.json` (recommended — honest held-out metrics & quality audit provenance)

On the next GitHub Actions macOS build, `.github/workflows/ios-build.yml` automatically detects these files, runs `scripts/export_target_embedder_coreml.py --compile`, verifies CoreML FP16 parity on macOS, compiles `RobustTargetEmbedder.mlmodelc`, and bundles it into `AISmartFramingCamera.app` — activating `NeuralTargetTracker.swift` with zero Swift changes.
