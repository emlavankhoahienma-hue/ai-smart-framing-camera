# Local CoreML Models

This directory holds local model licenses, pre-packaged CoreML packages, and conversion notes for the models bundled into the iOS app during CI builds.

## Bundled Models & Export Scripts

- **Object detection (`yolo12n`, `yolo12s`, `yolov26`)**
  - The workflow downloads `yolo12n.pt` and `yolo12s.pt` from Ultralytics `v8.3.0`, checks their SHA-256 hashes, and exports FP16 CoreML packages with NMS.
  - `models/yolov26-engine` contains pre-packaged `yolov26_ane.mlpackage` and `yolov26_416_fp16.mlpackage` compiled alongside YOLO12.
- **Open-world photographic detector (`OpenWorldPhotoYOLOE`)**
  - `scripts/export_openworld_yoloe_coreml.py` exports the open-vocabulary detector with offline text embeddings (`OpenWorldPhotoClasses.json`) and checks CoreML parity.
- **Monocular depth (`DepthAnythingV2SmallF16`)**
  - `scripts/fetch_depth_anything_coreml.py` downloads and verifies the CoreML package and writes `DepthAnythingManifest.json`.
- **Scene embeddings (`SigLIPBaseImage`)**
  - `scripts/export_siglip_coreml.py` pins the SigLIP checkpoint digest, verifies conversion parity, and exports the image encoder plus normalized prompt vectors (`SigLIPPrompts.json`).
- **Composition & aesthetics (`GAICCompositionScorer`, `SAMPComposition`, `CharmAesthetics`)**
  - `models/gaic-cropper/export_coreml.py` converts the GAIC crop scorer (`gaic_cropper.pt`).
  - `scripts/export_composition_coreml.py` converts SAMP-Net (BMVC 2021) with pinned hashes and parity checks; `SAMP-Net-LICENSE.txt` is copied into the bundle. See [local composition model notes](../docs/LOCAL_COMPOSITION_MODEL.md).
  - `scripts/export_charm_coreml.py` converts Charm-PARA (DINOv2-small) and exports its position embedding binary (`CharmPositionEmbedding.bin`); `Charm-LICENSE.txt` is copied into the bundle.
- **Vietnamese / English line OCR (`VietOCREncoder`, `VietOCRDecoder.bin`)**
  - `scripts/export_vietocr_coreml.py` converts the VietOCR `vgg_seq2seq` encoder to CoreML and packs the decoder weights and vocabulary (`VietOCRVocab.json`), checking token and text parity against PyTorch.
- **Auto color grading (`Adaptive3DLUTClassifier`, `Adaptive3DLUTBasis.bin`)**
  - `scripts/export_adaptive_3dlut_coreml.py` downloads the pinned `HuiZeng/Image-Adaptive-3DLUT` MIT-Adobe FiveK sRGB checkpoints (`Apache-2.0`), exports the classifier to FP32 CoreML (to avoid FP16 variance drift across its `InstanceNorm2d` layers), and packs the three 33×33×33 basis LUTs into `Adaptive3DLUTBasis.bin`.

## Bundle Verification

Every release build runs `scripts/verify_model_bundle.py` on `Payload/AISmartFramingCamera.app` to confirm weight SHA-256 digests, required manifests/licenses, parity check flags, and compiled `.mlmodelc` directory hashes before zipping the `.ipa`.

For runtime model selection, fallback order, and memory lifecycle details, see [PHOTOGRAPHIC_COMPOSITION.md](../docs/PHOTOGRAPHIC_COMPOSITION.md).

