# AlignAI Studio

Ứng dụng camera, quay phim, chụp ảnh RAW, photobooth và chỉnh ảnh hậu kỳ mã nguồn mở cho iPhone (iOS 17+), phát triển bằng Swift, SwiftUI, AVFoundation, Metal, CoreImage, Vision, CoreML và C++20.

Dự án hướng đến việc xây dựng một ứng dụng camera iOS toàn diện chạy trực tiếp trên thiết bị, kết hợp đầy đủ các công cụ chụp thủ công, xử lý Bayer RAW nhiều khung hình trên GPU, quay video chuyên sâu, giả lập màu phim, photobooth in ảnh, chỉnh ảnh hậu kỳ và hỗ trợ căn bố cục.

## Tính năng chính

### Chụp ảnh & điều khiển thủ công (Photo / Pro)
- Chụp ảnh 12MP / 48MP, hỗ trợ chụp ghép nhiều khung (Ultra Sharp), chế độ 2 camera cùng lúc (Dual Camera PIP) và đóng khung thông số EXIF.
- Chế độ Pro Photo cho phép chỉnh tay ISO, tốc độ màn trập, bù sáng (EV), cân bằng trắng (Kelvin / preset) và lấy nét tay (MF).
- Công cụ hỗ trợ ngắm chụp: lưới bố cục (1/3, tỷ lệ vàng, đường chéo, 4x4, tâm ngắm), thước cân bằng đường chân trời, focus peaking và biểu đồ RGB trực tiếp.

### Xử lý Direct Bayer RAW (Metal & C++20)
- Hỗ trợ chụp chuỗi nhiều khung hình Bayer RAW trực tiếp từ cảm biến (từ iPhone XS trở lên, iOS 17+), xử lý ghép khung khử nhiễu, demosaic, khôi phục vùng sáng và cân bằng tông màu trên GPU Metal và lõi C++20.
- Hỗ trợ nhập/xuất cấu hình thông số bằng file XML và xuất ảnh DNG/HEIF giữ đầy đủ metadata EXIF.

### Quay video chuyên nghiệp (Pro Video)
- Điều khiển thủ công mượt thông số khi đang quay: ISO, tốc độ màn trập, bù sáng, cân bằng trắng và lấy nét tay (hỗ trợ chuyển nét A/B).
- Đo mức âm thanh VU trực tiếp, khóa đường chân trời 360 độ (Horizon Lock) bằng con quay hồi chuyển kết hợp lõi C++20, theo dõi chuyển động chủ thể trong khung hình video và đóng khung thông số cho video.

### Màu ảnh, giả lập phim & trình chỉnh ảnh (Darkroom)
- Bảng chỉnh Photographic Styles 2D (Tone / Color / Palette) gồm 16 kiểu màu, hỗ trợ so sánh nhanh với ảnh gốc.
- Bộ lọc giả lập máy phim cổ điển xem trước trực tiếp bằng Metal shader; mặc định giữ màu gốc của máy khi chưa bật bộ lọc.
- Trình chỉnh ảnh hậu kỳ gồm 4 nhóm chính (Màu, Chỉnh, Hiệu ứng, Cắt):
  - Áp màu phim và lưu công thức chỉnh cá nhân để dùng lại.
  - 16 thông số ánh sáng và màu (Phơi sáng, Vùng sáng, Vùng tối, Tương phản, Độ sáng, Điểm đen, Điểm trắng, Bão hòa, Rực rỡ, Độ ấm, Sắc thái, Độ nét, Khử nhiễu, HSL 8 màu, Curves RGB).
  - Cân màu tự động bằng model `Image-Adaptive-3DLUT` chạy cục bộ trên máy, chỉnh cường độ từ 0% đến 100%.
  - 14 hiệu ứng quang học và phim (hạt phim, tối góc, halation, tỏa sáng, lọt sáng, bụi phim, dấu ngày, khung ảnh).
  - Cắt ảnh tự do hoặc theo tỷ lệ cố định, cân thẳng góc, xoay 90 độ và lật ngang.

### Photobooth Studio
- 11 bố cục in (4x1, 6 Cut Studio 2x3, 2x4, 2x4 Đôi, 2x2, 3x1, 2x1, 3x2, 1x1, Polaroid, Tạp chí 3 khung) và 80 mẫu khung in 300 DPI.
- Chọn khung trước khi chụp, chụp dư nhiều ảnh để chọn lại các tấm ưng ý, đánh giá độ nét khuôn mặt cục bộ và hỗ trợ thêm sticker đóng gói sẵn hoặc tách chủ thể làm sticker.
- Thay phông nền studio theo thời gian thực bằng Apple Vision, `CIGuidedFilter` và Metal shader; hỗ trợ gắn mã QR quét thật (4 kiểu hiển thị vector, 3 vị trí) lên mọi khung in và xuất video hậu trường dọc 9:16.

### Hỗ trợ căn bố cục, OCR & quét QR
- Nhận diện chủ thể (người, khuôn mặt, thú cưng, đồ vật, phong cảnh), gợi ý hướng xoay máy và mức zoom (0.5x - 3.0x) hoàn toàn offline bằng các model CoreML trên máy; có tùy chọn kết nối thêm API ngoài (Gemini / OpenAI-compatible) nếu người dùng tự cấu hình API key.
- Nhấn giữ ảnh để tách nhanh chủ thể hoặc quét nhiều mã QR cùng lúc.
- Nhận diện và sao chép chữ tiếng Việt/Anh trực tiếp trên ảnh (Apple Vision kết hợp VietOCR), tự nhận diện số điện thoại, email, đường dẫn và địa chỉ để thao tác nhanh.

### Giao diện & kiến trúc
- Giao diện camera tối giản tập trung vào khung ngắm, hỗ trợ hiệu ứng vật liệu kính (Liquid Glass) dùng API hệ thống trên iOS 26+ và Metal shader trên iOS 17-25.
- Các tác vụ tính toán nặng (theo dõi chủ thể, ổn định đường chân trời, xử lý RAW, dựng màu và ghép ảnh) được triển khai bằng C++20 và Metal.

## Các model chạy cục bộ trong gói cài

| Model | Mục đích |
| :--- | :--- |
| `yolo12n` / `yolo12s` / `yolov26` | Nhận diện vật thể phổ thông (80 lớp COCO) |
| `OpenWorldPhotoYOLOE` | Nhận diện mở rộng nhóm đối tượng chụp ảnh (hoa, trời, kiến trúc, đồ ăn...) |
| `DepthAnythingV2SmallF16` | Ước lượng độ sâu tiền cảnh và hậu cảnh |
| `SigLIPBaseImage` | Phân loại bối cảnh chụp |
| `GAICCompositionScorer`, `SAMPComposition`, `CharmAesthetics` | Chấm điểm khung cắt và bố cục |
| `VietOCREncoder` + `VietOCRDecoder.bin` | Hỗ trợ nhận diện chữ tiếng Việt dấu nhỏ hoặc mờ |
| `Adaptive3DLUTClassifier` + `Adaptive3DLUTBasis.bin` | Cân màu tự động theo ảnh (Image-Adaptive-3DLUT, tập FiveK) |
| Apple Vision (có sẵn trên iOS) | Nhận diện mặt, tư thế, tách chủ thể, đọc chữ, quét QR, kiểm tra vết mờ ống kính (iOS 26+) |

Tất cả model CoreML được kiểm tra SHA-256 và đối chiếu sai số đầu ra giữa PyTorch và CoreML trên macOS CI (`scripts/verify_model_bundle.py`) trước khi đóng gói `.ipa`.

## Yêu cầu & cài đặt

- **Thiết bị**: iPhone chạy **iOS 17.0 trở lên** (khuyến nghị RAM từ 6 GB để chạy đầy đủ các model phân tích trên thiết bị; iOS 26+ bật thêm Liquid Glass hệ thống và kiểm tra vết mờ ống kính).
- **Cài đặt**: tải file `AISmartFramingCamera.ipa` ở mục [Releases](https://github.com/emlavankhoahienma-hue/ai-smart-framing-camera/releases/latest) và cài bằng Sideloadly, AltStore hoặc TrollStore.

## Cấu trúc mã nguồn

```text
AISmartFramingCamera/
├── App/          # Điểm khởi chạy ứng dụng
├── Models/       # Kiểu dữ liệu camera, RAW, video, chỉnh ảnh, OCR, photobooth, màu phim
├── Services/     # CameraService, Direct RAW, Pro Video, Horizon Lock, Photobooth, lõi C++20/Metal/CoreML
├── ViewModels/   # Trạng thái và điều phối toàn bộ luồng camera
├── Views/        # Giao diện camera, Pro controls, Darkroom, Photobooth, cài đặt
└── Resources/    # LUT, texture phim, icon và tài nguyên photobooth
scripts/          # Script export CoreML, kiểm tra bundle, kiểm tra ranh giới và chạy CI test
tests/            # 25 bộ regression test Swift/C++20/Metal và file khóa vùng bảo vệ
```

## Kiểm thử & phát triển

Hai file `tests/TrackingBoundary.json` và `tests/PhotographicDetectionBoundary.json` khóa hash các đoạn cốt lõi của tracking và nhận diện để tránh sửa nhầm làm ảnh hưởng logic đang ổn định.

Kiểm tra nhanh trước khi commit:

```bash
python scripts/verify_tracking_boundary.py
python scripts/check_swift_brackets.py
```

Trên macOS có thể chạy toàn bộ 25 bộ test native (Swift, C++20, Metal, CoreImage, Vision):

```bash
bash scripts/run_native_ci_tests.sh
```

## Tác giả & giấy phép

- **Tác giả**: Trần Văn Khoa (Ace4youblade) — Hải Phòng, Việt Nam
- **GitHub**: [@emlavankhoahienma-hue](https://github.com/emlavankhoahienma-hue)
- **Email**: `tranvantrinhhd@gmail.com`
- **Giấy phép**: MIT License (xem [LICENSE](LICENSE)). Trọng số của các model bên thứ ba tuân theo giấy phép gốc tương ứng (`Apache-2.0`, `MIT`, Ultralytics và các file license trong thư mục `models/`).
