# BÁO CÁO SÁNG MAI — Rà soát & dọn dẹp code Align Studio

Nhánh làm việc: `audit/overnight-2026-12-04`. Nhánh `main` **không bị đụng** (vẫn ở `8dda90e`, không merge).

## 1. Tổng số phát hiện: 541
| Trạng thái | Số lượng | Ý nghĩa |
|---|---|---|
| DONE (đã sửa) | **116** | 12 nghiêm trọng nhất, 87 mức cao, 10 trung bình, 7 thấp. |
| NEEDS_HUMAN (cần người xem) | **221** | Nằm trong vùng khóa bảo vệ, hoặc đổi sẽ ảnh hưởng thuật toán/màu/GPU, cần thử trên iPhone thật. |
| SKIPPED (bỏ qua có chủ ý) | **204** | Việc nhỏ, hoặc code có thể thừa nhưng chưa chắc chắn nên không xóa. |
| TODO (chưa làm) | 0 | |

## 2. Năm vấn đề quan trọng nhất đã tìm ra
1. **Nhiều chỗ có thể làm app sập do hai luồng xử lý cùng lúc** (AI Compose 2, ghi video 2 camera, xuất video chất lượng cao, đo sáng…). Đã thêm khóa/đồng bộ đúng chỗ.
2. **Ghi nhầm vùng nhớ** khi xử lý ảnh/AI (con trỏ bộ nhớ hết hạn ở nhiều file, đọc dữ liệu AI sai kiểu/sai bước nhảy, phần C++ đọc tràn mảng). Đã sửa và thêm kiểm tra đầu vào.
3. **Tốn RAM/hao pin**: ảnh 48MP giữ quá nhiều bản, tạo lại bộ xử lý ảnh mỗi lần gọi, đọc icon từ đĩa mỗi lần vẽ lại, đối tượng rung (haptic) tạo hàng trăm lần mỗi giây. Đã tối ưu.
4. **Giao diện bị kẹt**: màn đen khi mở ảnh/video không có dữ liệu, kéo tâm mục tiêu bị đứng sau 44pt, nút khóa AWB/AF bấm nhầm, màn thư viện treo khi hủy tải ảnh, chạm 5 lần mở Khung Master không bao giờ kích hoạt. Đã sửa.
5. **Công cụ kiểm tra CI có lỗ hổng** (báo xanh giả khi gõ sai tên bài test; kiểm tra vùng khóa có thể bị qua mặt). Đã vá.

## 3. Những gì CHƯA kiểm chứng
- **Đã kiểm chứng**: CI GitHub Actions (macOS) xanh hoàn toàn — run `47489364232` ở commit `e770c8d`: 19 bộ kiểm thử native, build iOS, stress test 35 vòng, benchmark 56 ảnh, đóng gói IPA. Kiểm tra vùng khóa 19/19 + 3/3.
- **CHƯA kiểm chứng trên iPhone thật** (CI không chạy được camera/GPU): mọi sửa liên quan camera, ghi video, chạm/kéo màn hình, zoom, Metal preview, haptic, hủy tải ảnh; cảm giác thao tác sau sửa nút AWB/AF, kéo tâm mục tiêu.
- `F-022` (sửa `.github/workflows/eval-gaicd.yml`): workflow chạy thủ công, **chưa build kiểm chứng**.
- `F-007` (trục Y ảnh 48MP lát gạch trên GPU): cần máy thật, giữ NEEDS_HUMAN.
- Lưu ý: dòng triage trong `PROGRESS.md` ghi "25" mục dead code, số đúng là 24 SKIPPED + 8 nằm trong vùng khóa (tổng 32 ứng viên bên dưới).

## 4. "Ứng viên xóa" (code có thể thừa, KHÔNG xóa)
32 mục, chi tiết trong `AUDIT/FINDINGS.md` (loại DEAD_CODE): `F-238, F-241, F-280, F-339, F-355, F-446, F-457, F-462, F-466, F-467, F-474, F-478, F-479, F-493, F-504, F-506, F-508, F-510, F-512, F-517, F-518, F-521, F-527, F-530`; trong vùng khóa: `F-418, F-436, F-438, F-531, F-535, F-536, F-538, F-540`.
Một số view (`AnimatedGridStyleIcon`, `CompositionRuleSettingsView`, `SuperResolutionMetalShaders`…) được script kiểm tra/test tham chiếu nên tuyệt đối không xóa vội.

## 5. Cách hoàn tác
- Không muốn dùng bản sửa: cứ dùng `main` (`8dda90e`), nhánh audit chưa merge nên không ảnh hưởng gì.
- Hoàn tác một lỗi: `git revert <mã commit>` (mỗi commit = một mã `F-xxx`).
- Bỏ hết: xóa nhánh `audit/overnight-2026-12-04`.
- Danh sách đầy đủ commit: xem `AUDIT/COMMIT_LIST.txt` (hoặc `git log --oneline 8dda90e..audit/overnight-2026-12-04`).

## File liên quan
`AUDIT/FINDINGS.md` (chi tiết 541 mục), `AUDIT/PROGRESS.md` (nhật ký), `AUDIT/FILE_COVERAGE.md` (160/160 file đã đọc).
