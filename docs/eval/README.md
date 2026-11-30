# Hướng dẫn bộ chấm điểm bố cục offline (GAICD)

Thư mục này ghi lại cách chuẩn bị dữ liệu GAICD và chấm điểm kết quả cắt khung bằng Python trên máy cá nhân. Phần này không tải model nặng và không cần cài `torch` hay `transformers`, chỉ dùng `numpy`, `pillow`, `matplotlib` và `pytest`.

## 1. Cài môi trường Python

Chạy từ thư mục gốc của repo:

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install numpy pillow matplotlib pytest
```

## 2. Chạy test kiểm tra bộ chấm điểm

Nên chạy bước này trước để chắc chắn logic tính IoU và chuyển tọa độ không bị lệch:

```powershell
.\.venv\Scripts\python.exe -m pytest tools/eval/test_harness.py -q
```

Test kiểm tra IoU, chuyển đổi tọa độ, ngưỡng khớp 0.80 và trường hợp chuẩn (crop trùng crop điểm MOS cao nhất cho `best_iou = 1.0`, `mos_percentile = 100`) bằng dữ liệu tổng hợp.

## 3. Chuẩn bị dữ liệu GAICD

Tải bộ GAICD (từ repo `HuiZeng/Grid-Anchor-based-Image-Cropping`), giải nén vào `data\GAICD\`, sau đó chạy:

```powershell
.\.venv\Scripts\python.exe tools/eval/prepare_gaicd.py
```

Script sẽ tạo:
- `docs/eval/GAICD_FORMAT.md`: ghi lại cấu trúc cột đọc được từ dataset.
- `debug/gaicd_check_*.jpg`: ảnh vẽ thử 3 khung điểm cao nhất (xanh lá) và 3 khung điểm thấp nhất (đỏ) để kiểm tra bằng mắt.
- `eval_set.json` (150 ảnh, seed 42) và thư mục ảnh `eval_input/`.

Nếu thứ tự cột khác mặc định, script sẽ dừng (mã thoát `2`) để bạn truyền thêm `--order xyxy|yxyx|xywh|yxhw` hoặc `--mos-col N`. Các thư mục `data/`, `eval_input/` và `debug/` đều đã nằm trong `.gitignore`.

## 4. Chấm điểm một file kết quả

```powershell
.\.venv\Scripts\python.exe tools/eval/score_results.py --results eval_results.json --eval-set eval_set.json
```

Kết quả được lưu trong `eval_runs\<timestamp>_<git hash>\` gồm `report.md`, `report.csv`, `per_image.csv`, `per_image.json`, `summary.json`, `meta.json` và bản sao `eval_results.json`.

## 5. So sánh hai lần chạy và vẽ ảnh kiểm tra

```powershell
.\.venv\Scripts\python.exe tools/eval/compare_runs.py eval_runs\<A> eval_runs\<B>
.\.venv\Scripts\python.exe tools/eval/visualize.py --results eval_results.json --eval-set eval_set.json --images eval_input --out debug/vis
```

Quy ước màu trên ảnh debug: đỏ là khung dự đoán, xanh lá là khung MOS cao nhất, vàng là khung chủ thể.

## 6. Chạy thử bằng dữ liệu giả

Dùng để test pipeline chấm điểm khi chưa có kết quả thật (mỗi bản ghi được gắn `impl: "FAKE_FROM_ANNOTATION"`):

```powershell
.\.venv\Scripts\python.exe tools/eval/make_fake_results.py --eval-set eval_set.json --mode best --out fake_results.json
.\.venv\Scripts\python.exe tools/eval/score_results.py --results fake_results.json --eval-set eval_set.json --label "FAKE DATA"
```

Xem thêm định dạng JSON đầu vào trong [SCHEMA.md](SCHEMA.md) và ghi chú CI trong [CI_AUDIT.md](CI_AUDIT.md).

