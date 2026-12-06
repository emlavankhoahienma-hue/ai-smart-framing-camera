# AlignAI Studio

Ứng dụng camera và chỉnh sửa ảnh cho iPhone (iOS 17+), viết bằng Swift, SwiftUI, Metal, Vision, CoreML và C++.

Mục tiêu chính của app là hỗ trợ căn bố cục khi chụp (gợi ý hướng xoay máy và mức zoom theo chủ thể), gom sẵn các công cụ chụp thủ công, giả lập màu phim, photobooth và bộ chỉnh ảnh hậu kỳ chạy trực tiếp trên máy.

## Tính năng chính

### Chụp ảnh & quay phim
- Chụp ảnh 48MP / 12MP, lưu RAW DNG, chụp ghép nhiều khung (Ultra Sharp) và chế độ 2 camera cùng lúc (Dual Camera).
- Hỗ trợ lưới bố cục (1/3, tỷ lệ vàng, đường chéo, 4×4, tâm ngắm), thước cân bằng ngang, focus peaking, biểu đồ màu RGB trực tiếp, đo mức âm thanh và chỉnh tay thông số khi quay video.
- Đóng khung EXIF cho cả ảnh và video.

### Gợi ý bố cục & theo dõi chủ thể
- Tự nhận diện chủ thể trong khung hình (người, khuôn mặt, thú cưng, cây cối, đồ vật, phong cảnh...) bằng các model CoreML chạy offline trên máy.
- Gợi ý hướng xoay máy và mức zoom phù hợp (0.5x – 3.0x), hiển thị tâm dẫn hướng để căn khung và tự chụp khi đưa máy vào đúng vị trí.
- Có tùy chọn kết nối thêm API bên ngoài (Gemini / OpenAI-compatible) nếu người dùng nhập API key; khi không có mạng app chạy hoàn toàn bằng model cục bộ.

### Màu chụp & Photobooth
- Bảng chỉnh Photographic Styles 2D (Tone / Color / Palette) với 16 kiểu màu, hỗ trợ so sánh nhanh ảnh gốc và xoay ngang.
- Bộ lọc màu phim xem trước trực tiếp, mặc định giữ màu gốc của máy khi chưa bật bộ lọc.
- Chế độ Photobooth (chạm 5 lần vào nút **Ảnh** để mở): 8 kiểu ghép khung in, 50 mẫu khung, sticker có sẵn hoặc tách từ ảnh chụp, tự ghi clip hậu trường và xuất video dọc 9:16.

### Chỉnh ảnh, quét QR & copy chữ sau khi chụp
- **Trình chỉnh ảnh (4 mục: Màu · Chỉnh · Hiệu ứng · Cắt)**:
  - Áp màu phim và lưu công thức chỉnh riêng để dùng lại.
  - 16 thông số chỉnh sáng/màu (Độ rực, Phơi sáng, Vùng sáng, Vùng tối, Tương phản, Độ sáng, Điểm đen, Điểm trắng, Bão hòa, Rực rỡ, Độ ấm, Sắc thái, Độ nét/Clarity, Khử nhiễu, HSL 8 màu, Curves RGB) cùng thước kéo kiểu Apple Photos.
  - Nút **AI Cân Màu** dùng model `Image-Adaptive-3DLUT` chạy cục bộ trên máy, chỉnh được cường độ từ 0% đến 100%.
  - 14 hiệu ứng film/quang học (hạt phim, tối góc, halation, tỏa sáng, lọt sáng, bụi phim, ngày giờ, khung ảnh...).
  - Cắt ảnh tự do hoặc theo tỷ lệ cố định, kéo 4 góc/4 cạnh/vùng giữa, chụm 2 ngón, cân thẳng góc, xoay 90° và lật ngang.
- **Nhấn giữ ảnh**: tách nhanh chủ thể hoặc quét mã QR trong ảnh (hỗ trợ nhiều mã QR cùng lúc).
- **Nhận diện & copy chữ (OCR)**: hỗ trợ tiếng Việt và tiếng Anh (Apple Vision kết hợp VietOCR), bôi chọn trực tiếp trên ảnh và tự nhận diện số điện thoại, tổng đài, email, đường dẫn, địa chỉ, lịch hẹn để mở nhanh sang ứng dụng tương ứng.

## Các model chạy cục bộ trong gói cài

| Model | Mục đích |
| :--- | :--- |
| `yolo12n` / `yolo12s` / `yolov26` | Nhận diện vật thể phổ thông (80 lớp COCO) |
| `OpenWorldPhotoYOLOE` | Nhận diện mở rộng nhóm đối tượng hay chụp (hoa, trời, kiến trúc, đồ ăn...) |
| `DepthAnythingV2SmallF16` | Ước lượng độ sâu tiền cảnh / hậu cảnh |
| `SigLIPBaseImage` | Phân loại bối cảnh chụp |
| `GAICCompositionScorer`, `SAMPComposition`, `CharmAesthetics` | Chấm điểm khung cắt và bố cục |
| `VietOCREncoder` + `VietOCRDecoder.bin` | Hỗ trợ đọc chữ tiếng Việt dấu nhỏ/mờ |
| `Adaptive3DLUTClassifier` + `Adaptive3DLUTBasis.bin` | Cân màu tự động theo ảnh (Image-Adaptive-3DLUT, tập FiveK) |
| Apple Vision (có sẵn trên iOS) | Nhận diện mặt, tư thế, tách chủ thể, đọc chữ, quét QR, kiểm tra vết mờ ống kính (iOS 26+) |

Tất cả model CoreML được kiểm tra SHA-256 và đối chiếu sai số đầu ra giữa PyTorch và CoreML trên macOS CI (`scripts/verify_model_bundle.py`) trước khi đóng gói `.ipa`.

## Yêu cầu & cài đặt

- **Thiết bị**: iPhone chạy **iOS 17.0 trở lên** (nên dùng máy RAM từ 6 GB để chạy đầy đủ các model bố cục; máy chạy iOS 26+ tự bật thêm hiệu ứng Liquid Glass và kiểm tra vết mờ ống kính).
- **Cài đặt**: tải file `AISmartFramingCamera.ipa` ở mục [Releases](https://github.com/emlavankhoahienma-hue/ai-smart-framing-camera/releases/latest) và cài bằng Sideloadly, AltStore hoặc TrollStore.

## Cấu trúc mã nguồn

```text
AISmartFramingCamera/
├── App/          # Điểm khởi chạy ứng dụng
├── Models/       # Kiểu dữ liệu camera, chỉnh ảnh, OCR, photobooth, film
├── Services/     # CameraService, tracking C++/Swift, CoreML, render Metal/CoreImage
├── ViewModels/   # Trạng thái và điều phối camera
├── Views/        # Giao diện camera, trình xem & chỉnh ảnh, cài đặt
└── Resources/    # LUT, texture nhiễu, icon máy phim, tài nguyên photobooth
scripts/          # Script export CoreML, kiểm tra bundle và chạy test
tests/            # Regression test Swift/C++ và file khóa vùng bảo vệ
```

### Lưu ý khi sửa mã nguồn
- Hai file `tests/TrackingBoundary.json` và `tests/PhotographicDetectionBoundary.json` khóa hash các đoạn cốt lõi của tracking và nhận diện để tránh sửa nhầm làm hỏng logic đang chạy ổn.
- Lệnh kiểm tra cơ bản trước khi commit:

```bash
python scripts/verify_tracking_boundary.py
python scripts/check_swift_brackets.py
```

Trên macOS có thể chạy toàn bộ 8 bộ test native bằng:

```bash
bash scripts/run_native_ci_tests.sh
```

## Tác giả & giấy phép

- **Tác giả**: Trần Văn Khoa (Ace4youblade) — Hải Phòng, Việt Nam
- **GitHub**: [@emlavankhoahienma-hue](https://github.com/emlavankhoahienma-hue)
- **Email**: `tranvantrinhhd@gmail.com`
- **Giấy phép**: MIT License (xem [LICENSE](LICENSE)). Trọng số của các model bên thứ ba tuân theo giấy phép gốc tương ứng (`Apache-2.0`, `MIT`, Ultralytics, và các file license trong `models/`).
- Vibecode 100%
