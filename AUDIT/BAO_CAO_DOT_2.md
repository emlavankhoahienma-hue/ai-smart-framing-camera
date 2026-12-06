# BÁO CÁO ĐỢT 2 — SỬA LỖI TRẢI NGHIỆM NGƯỜI DÙNG (ALIGN STUDIO)

- **Ngày thực hiện:** 06/12/2026
- **Nhánh làm việc:** `audit/overnight-2026-12-04`
- **Nhánh gốc `main`:** `8dda90e` (đã giữ nguyên 100%, không merge, không push `main`)
- **Mốc Đợt 1:** `def905b` (CI xanh `47489364232`)
- **Tổng số phát hiện trong phạm vi Đợt 2:** **23 / 23** (không chạm mã nào ngoài danh sách 23 mục được giao)
  - **19 mục ĐÃ SỬA & CI XANH 100%** (4/4 lượt CI xanh ngay lần chạy đầu, không phải hoàn tác lần nào)
  - **3 mục SKIPPED** (1 **BÁO ĐỘNG GIẢ**: `F-148`; 2 **CỐ Ý theo thiết kế hiện tại**: `F-259`, `F-325`)
  - **1 mục NEEDS_HUMAN** (`F-143` — cần test cảm ứng thực tế trên iPhone trước khi quyết định xóa 1 trong 2 bộ pinch-zoom)

> **Minh bạch kiểm chứng:**
> - **ĐÃ KIỂM CHỨNG (có log thật trên GitHub Actions macOS):** Toàn bộ 19 bản sửa đã biên dịch thành công cho iOS (Xcode unsigned `.ipa`), vượt qua kiểm tra biên giới SHA-256 (`verify_tracking_boundary.py`: `19/19 + 3/3 PASS`), vượt qua toàn bộ bộ test hồi quy C++/Swift, vượt qua bài Stress Test 35 vòng, bài Benchmark 56 ảnh thật AI Compose 2, và đóng gói thành công file cài `AISmartFramingCamera-IPA` (455.5 MB) ở lượt chạy cuối `47608617002`.
> - **CHƯA KIỂM CHỨNG (vì máy làm việc là Windows, không có iPhone thật cắm trực tiếp):** Cảm giác bấm chụp thực tế, nhiệt độ máy/RAM thực tế khi chụp 48MP/Ultra Sharp/Photobooth trên iPhone XS → 18 Pro Max, phản hồi đèn flash màn hình, chuyển Dual Camera và ghi video trên phần cứng thật. **Bạn cần cài file `.ipa` từ mục 5 và kiểm tra nhanh theo checklist mục 2 trước khi quyết định gộp vào `main`.**

---

## 1. Đã sửa những gì? (Người dùng sẽ thấy gì thay đổi)

### Lô A — Sửa các lỗi nghiêm trọng trong vùng lõi chụp ảnh (CI xanh `47604448972`)
1. **`F-016` — Hết bị đơ cứng toàn bộ app khi chụp ảnh bị treo (timeout 30 giây):**
   - *Trước đây:* Nếu camera bị kẹt quá 30 giây không trả ảnh, app báo lỗi nhưng quên mở khóa trạng thái bận, khiến nút chụp, zoom, đổi camera và đổi chế độ bị liệt hoàn toàn cho tới khi tắt app mở lại.
   - *Bây giờ:* Sau 30 giây, app tự dọn sạch yêu cầu bị treo, mở khóa nút chụp và khôi phục lại camera bình thường để bạn chụp tiếp được ngay.
2. **`F-196` — Hết bị khóa nút chụp khi bật Flash màn hình (camera trước):**
   - *Trước đây:* Nếu đang chụp selfie có Flash màn hình mà có cuộc gọi đến, bạn thoát ra màn hình chính hoặc bấm chụp liên tiếp đúng lúc màn hình trắng 0.2 giây, app tắt flash nhưng quên mở lại nút chụp khiến app bị kẹt luôn.
   - *Bây giờ:* Nếu Flash màn hình bị hủy giữa chừng trong 0.2 giây chờ sáng, app tự trả nút chụp, độ sáng màn hình và trạng thái AI về bình thường ngay.
3. **`F-195` — Khung chữ ký Master Watermark đã thực sự nằm trên ảnh HEIF lưu vào máy:**
   - *Trước đây:* Khi chụp ảnh HEIF bình thường mà chỉ bật Master Watermark (không bật bộ lọc màu phim), màn hình xem trước có khung chữ ký nhưng file ảnh lưu vào Apple Photos và kho trong app lại bị mất khung (vì app tưởng ảnh chưa chỉnh gì nên lưu file gốc).
   - *Bây giờ:* Ảnh HEIF lưu vào thư viện và kho nội bộ có đầy đủ khung Master Watermark đúng như lúc xem trước (ảnh RAW DNG vẫn giữ nguyên bản RAW).

### Lô B — Sửa lỗi bảo mật, Undo Darkroom, chuyển chế độ và nhập ảnh (CI xanh `47605883282`)
4. **`F-228` — Bảo vệ API key Gemini không lộ trên đường dẫn mạng & hỗ trợ nhập endpoint tùy chỉnh gọn hơn:**
   - *Trước đây:* Khóa API Google Gemini bị gắn thẳng lên đuôi URL (`?key=...`), tên model tùy chỉnh có dấu cách/ký tự lạ dễ gây lỗi, và endpoint Custom thiếu `/chat/completions` sẽ báo lỗi 404/405.
   - *Bây giờ:* API key chỉ gửi an toàn qua header `x-goog-api-key`, tên model được mã hóa URL an toàn, và endpoint Custom dạng `.../v1` được tự động nối `/chat/completions`.
5. **`F-253` — Xóa cấu hình AI là xóa sạch khóa thật sự & lưu lại không bị nhân bản trùng:**
   - *Trước đây:* Bấm lưu lại cùng một kết nối AI sẽ tạo thêm bản sao trùng lặp trong danh sách; xóa hết profile vẫn còn sót khóa cũ trong Keychain nên app vẫn âm thầm dùng lại key đã xóa.
   - *Bây giờ:* Sửa/lưu cùng một kết nối sẽ cập nhật đè lên đúng mục cũ (không tạo bản sao), và khi xóa hết profile của một nhà cung cấp, khóa tương ứng trong Keychain được xóa sạch hoàn toàn.
6. **`F-155` — Nút Hoàn tác (Undo) trong phòng tối Darkroom hoạt động đúng trên mọi thanh trượt và đường cong Curves:**
   - *Trước đây:* Kéo thanh chỉnh sáng/màu hoặc kéo điểm trên đồ thị Curves rồi bấm Undo không quay về trạng thái trước lúc kéo (vì app chụp mốc Undo *sau khi* giá trị đã bị đổi).
   - *Bây giờ:* App lưu mốc Undo *trước khi* thanh trượt hoặc đường cong thay đổi (kể cả khi chạm đúp để reset thanh trượt), nên bấm Undo sẽ trả về đúng trạng thái ngay trước thao tác đó.
7. **`F-139` — Bấm bật AI Compose khi đang quay video hoặc đang chụp không còn làm dừng quay giữa chừng:**
   - *Trước đây:* Nếu bấm nhầm nút AI Compose lúc đang quay video, app tự động chuyển sang chế độ chụp ảnh làm cắt ngang video đang quay; hoặc bấm lúc đang ở chế độ video đứng yên thì AI chạy sai tỉ lệ khung hình 16:9 trước khi camera kịp đổi về chế độ ảnh.
   - *Bây giờ:* Khi đang quay video hoặc đang chụp, bấm AI Compose bị chặn an toàn (không cắt video); khi ở chế độ video đang đứng yên, app đợi camera đổi hẳn sang chế độ ảnh xong rồi mới bắt đầu AI.
8. **`F-327` — Không còn bấm nhầm bật/tắt Dual Camera lúc đang quay video, đang chuyển camera hoặc lúc app đang ngủ đông:**
   - *Trước đây:* Nút Dual Camera có thể bị kích hoạt đè lên lúc đang quay/chụp/đổi ống kính; nếu bật Dual Camera thất bại hoặc app vừa ẩn xuống nền, giao diện vẫn báo nhầm camera đã sẵn sàng.
   - *Bây giờ:* Chặn bấm Dual Camera trong lúc máy bận hoặc đang ngủ đông, tự tắt hiệu ứng giả lập góc rộng 0.5x khi vào Dual Camera, và chỉ báo camera sẵn sàng khi session thực sự đang chạy.
9. **`F-136` — Mở lại app giữ đúng đầy đủ các cài đặt lần trước (Horizon Lock, lưới bố cục, tỉ lệ khung, tiếng màn trập, DNG/Live Photo):**
   - *Trước đây:* Khi tắt app mở lại, một số công tắc trên giao diện hiện đang bật (như Cân bằng chân trời Horizon Lock hay lưới thủ công) nhưng bộ xử lý video/camera bên dưới chưa được đồng bộ, dẫn tới video quay ra bị mất chống xoay chân trời.
   - *Bây giờ:* Ngay lúc mở app, tất cả cài đặt đã lưu được đồng bộ đầy đủ xuống phần cứng camera, bộ ghi video và động cơ màn trập.
10. **`F-160` — Nhập nhiều ảnh (tối đa 8 ảnh) vào Photobooth mượt hơn, không làm đứng màn hình liveview và giảm nguy cơ văng app:**
    - *Trước đây:* Khi chọn 4–8 ảnh từ thư viện vào Photobooth, app giải mã toàn bộ trên luồng giao diện chính làm khựng màn hình; ảnh chụp thẳng đứng (orientation `.up`) lại bị giữ nguyên kích thước gốc 48MP trong RAM.
    - *Bây giờ:* Quá trình giải mã và thu nhỏ xuống tối đa 1800px (áp dụng cho cả ảnh `.up`) chạy hoàn toàn ở luồng nền, giúp màn hình mượt và tiết kiệm RAM rõ rệt.

### Lô C — Sửa lỗi Dual Camera & chụp liên tiếp trong vùng lõi (CI xanh `47607325893`)
11. **`F-014` — Sửa lỗi văng app (crash) khi tắt Dual Camera trên iPhone đa ống kính:**
    - *Trước đây:* Khi tắt Dual Camera để quay lại camera đơn, code chỉnh cấu hình chuyển ống kính trước khi khóa cấu hình camera (`lockForConfiguration`), khiến iOS ném lỗi crash trên các máy có cụm camera ảo (iPhone 11/12/13/14/15/16/17/18 đa ống kính).
    - *Bây giờ:* Đã chuyển lệnh cấu hình vào đúng bên trong khối `lockForConfiguration()`.
12. **`F-183` — Đang dùng Dual Camera mà có cuộc gọi đến hoặc ra nền rồi quay lại sẽ tự phục hồi bình thường:**
    - *Trước đây:* App chỉ theo dõi sự kiện gián đoạn/lỗi hệ thống cho camera đơn, bỏ quên hoàn toàn Dual Camera. Nếu đang bật hoặc đang quay Dual Camera mà có cuộc gọi đến, app không dừng recorder đúng cách và quay lại app có thể bị đen hình.
    - *Bây giờ:* Đã đăng ký đầy đủ trình xử lý gián đoạn, hết gián đoạn (tự chạy lại Dual Camera + gắn lại micro) và lỗi runtime cho `multiCamSession`, dọn sạch khi tắt Dual Camera.
13. **`F-181` — Chụp RAW DNG không còn nháy báo xử lý 2 lần & không bị đứt đuôi Live Photo khi đổi camera/chế độ sớm:**
    - *Trước đây:* Chụp DNG mở khóa nút chụp và báo "chụp xong khung tĩnh" tới 2 lần (lúc ảnh RAW về và lúc ảnh xem trước về); ngoài ra nếu bấm đổi camera trước/sau hoặc chuyển sang quay video ngay sau khi chụp Live Photo, app phá phiên chụp làm hỏng đoạn video ngắn Live Photo đang ghi.
    - *Bây giờ:* Chụp DNG đợi đủ cả file DNG lẫn ảnh xem trước rồi mới mở khóa & báo xong đúng 1 lần; đổi camera và đổi chế độ sẽ chờ ghi xong hoàn toàn các request Live Photo/DNG đang dở dang (không làm chậm thao tác bấm chụp liên tiếp Live Photo).
14. **`F-197` — Chụp nhiều ảnh liên tiếp nhanh không còn bị lẫn màu phim/khung/watermark giữa ảnh trước và ảnh sau:**
    - *Trước đây:* Chỉ có 1 biến lưu cài đặt chung cho ảnh đang chụp; nếu bạn chụp ảnh #1 (nhất là Live Photo), rồi nhanh tay đổi bộ lọc màu hoặc bật/tắt watermark để chụp ảnh #2, ảnh #1 có thể bị áp nhầm cài đặt của ảnh #2, làm nhảy trạng thái nút chụp của ảnh #2, hoặc nếu ảnh #1 gặp lỗi sau lúc nháy màn trập thì thông báo lỗi bị nuốt mất.
    - *Bây giờ:* Mỗi lần bấm chụp được xếp vào hàng đợi FIFO riêng kèm mã thứ tự và chụp lại đầy đủ toàn bộ cài đặt tại thời điểm bấm nút; ảnh #1 xử lý xong không bao giờ phá trạng thái ảnh #2 và lỗi luôn được báo rõ ràng.

### Lô D — Sửa lỗi xuất lại video & giảm đỉnh RAM chống văng app (CI xanh `47608617002`)
15. **`F-172` — Đổi kiểu khung, tắt khung hoặc áp màu lại trên video đã Windowed Zoom không còn bị chồng khung/chồng màu:**
    - *Trước đây:* Sau khi cắt Windowed Zoom, các lần bấm "Áp màu" hay đổi "Khung" tiếp theo lại lấy video *đã xuất* làm nguồn, khiến màu bị áp chồng 2–3 lớp, khung mới vẽ đè lên khung cũ, và bấm "Tắt khung" không gỡ được khung cũ ra.
    - *Bây giờ:* Mọi lần xuất lại đều đọc trực tiếp từ file video gốc ban đầu rồi áp đúng 1 lần các tùy chọn hiện tại (Windowed crop + màu + khung), nên đổi khung hay tắt khung luôn sạch sẽ và giữ độ nét gốc (chỉ nén 1 thế hệ).
16. **`F-133` — Bớt khựng màn hình khi bấm lưu dải ảnh Photobooth 300 DPI:**
    - *Trước đây:* Cả bước vẽ dải ảnh 300 DPI lẫn bước nén file HEIF/JPEG đều chạy chặn trên luồng giao diện chính.
    - *Bây giờ:* Bước nén HEIF/JPEG nặng đã được tách sang luồng nền (`DispatchQueue.global(qos: .userInitiated)` có `autoreleasepool`). *(Ghi chú trung thực: bước vẽ `PhotoboothStripRenderer.renderStrip` vẫn giữ trên `@MainActor` vì dùng API vẽ UIKit để đảm bảo giữ nguyên 100% chất lượng in 300 DPI, không thay đổi bố cục/font/sticker).*
17. **`F-123` — Giảm mạnh đỉnh RAM (~390 MB CPU RAM) khi chụp ảnh 48MP áp màu phim (đặc biệt CPM35) và chống ảnh đen khi GPU lỗi:**
    - *Trước đây:* Lúc chụp 48MP áp bộ lọc Metal, nhiều bộ đệm toàn độ phân giải (~195 MB mỗi bản) tồn tại song song gây đỉnh RAM ~1–1.4 GB dễ bị iOS đóng app; đồng thời không kiểm tra GPU chạy xong có thành công không trước khi đọc ảnh.
    - *Bây giờ:* Giải phóng ngay bộ đệm nguồn sau khi đẩy lên GPU, dùng bộ nhớ GPU `.private` cho các texture làm mờ CPM35, đọc thẳng vào `Data` bỏ hẳn 1 bản sao 195 MB, và kiểm tra `cmdBuf.status == .completed` trước khi đọc kết quả (nếu lỗi sẽ tự dự phòng sang CoreImage). Chất lượng pixel giống hệt 100%.
18. **`F-115` — Giảm đỉnh RAM (~48.8 MB ở 12MP) khi chụp chế độ Ultra Sharp:**
    - *Trước đây:* Bước tạo ảnh sau khi gộp Ultra Sharp tạo tới 3 bản sao bộ đệm 12MP song song (~146 MB CPU RAM cộng với bộ nhớ GPU), dễ gây văng app trên máy 4 GB RAM (iPhone XS/11).
    - *Bây giờ:* Đọc thẳng texture vào `Data`, giải phóng ngay bộ đệm thô sau khi tăng cường chi tiết C++20 và bỏ hoàn toàn bản sao `Data(finalBytes)` thừa. Chất lượng ảnh giống hệt 100%.
19. **`F-097` — Giảm đỉnh RAM Photobooth Timelapse từ ~1 GB xuống ~20–35 MB:**
    - *Trước đây:* Khi chụp Photobooth 4–8 ô, app giữ cùng lúc tới 120 khung ảnh thô chưa nén cho mỗi ô (~540 MB đến ~1.1 GB RAM) song song với camera và bộ lọc màu, rất dễ bị iOS đóng app đột ngột.
    - *Bây giờ:* Không còn giữ mảng ảnh thô 1 GB trong RAM; thay vào đó lưu JPEG chất lượng cao (`0.88`, tăng từ `0.72` cũ) và khi xuất video thì giải mã cuốn chiếu tối đa 2 khung/ô (đỉnh RAM xuất chỉ ~18 MB), đồng thời tự dọn cache CoreImage khi iOS cảnh báo thiếu RAM hoặc khi reset phiên Photobooth.

---

## 2. Danh sách kiểm tra tay trên iPhone thật (Checklist — 1 dòng / lỗi)

Bạn cài bản `.ipa` ở Mục 5 lên iPhone, rồi kiểm tra lần lượt từng dòng dưới đây:

1. **`F-016`:** Chụp nhiều ảnh bình thường và ảnh thiếu sáng/độ phân giải cao liên tiếp → nếu có lỗi/treo chụp, sau thông báo lỗi nút chụp/zoom/đổi camera vẫn bấm được bình thường, không cần thoát app.
2. **`F-196`:** Chuyển sang camera trước, bật Flash màn hình, bấm chụp rồi thử vuốt ra màn hình chính ngay lúc màn hình trắng sáng (hoặc bấm hủy) rồi quay lại app → độ sáng màn hình trở về cũ và nút chụp vẫn bấm được.
3. **`F-195`:** Tắt hết màu phim (chọn Ảnh gốc/Standard), bật **Master Watermark**, chụp 1 ảnh HEIF rồi mở ứng dụng **Ảnh (Apple Photos)** kiểm tra → ảnh đã lưu có đầy đủ khung chữ ký Master Watermark giống hệt màn hình xem trước.
4. **`F-228`:** Vào Cài đặt AI Compose, thử kiểm tra kết nối (Ping) với Google Gemini và/hoặc Custom endpoint chỉ nhập tới `.../v1` → kết nối/gợi ý hoạt động bình thường, không báo lỗi 404/405.
5. **`F-253`:** Lưu lại cùng 1 profile API AI (kiểm tra danh sách không bị nhân đôi), sau đó xóa hết profile đi rồi thử gọi AI → app báo chưa có khóa API (không dùng lại key cũ đã xóa).
6. **`F-155`:** Mở 1 ảnh vào Darkroom, kéo bất kỳ thanh trượt nào (Sáng, Tương phản, Màu...) hoặc chỉnh điểm trên Curves (và thử chạm đúp reset 1 thanh trượt), rồi bấm **Undo** → ảnh quay về đúng trạng thái ngay trước lúc kéo/reset.
7. **`F-139`:** Bắt đầu quay video, lúc đang quay bấm thử nút **AI Compose / AI Compose 2** → video KHÔNG bị dừng đột ngột; dừng quay xong (vẫn đang ở chế độ Video) rồi bấm AI Compose → camera chuyển sang chế độ Ảnh gọn gàng rồi mới chạy AI.
8. **`F-327`:** Khi đang quay video thử bấm nút Dual Camera → không phá luồng quay; khi đứng yên bật Dual Camera (lúc trước đó đang bật giả lập 0.5x nếu có) → vào Dual Camera sạch, tắt đi quay lại bình thường.
9. **`F-136`:** Bật **Horizon Lock** (cân bằng chân trời) và 1 kiểu lưới, tắt hẳn app (vuốt đóng đa nhiệm) rồi mở lại app và quay thử 1 đoạn video nghiêng máy → video quay ra vẫn có cân bằng chân trời và lưới hiển thị đúng như trước khi tắt app.
10. **`F-160`:** Mở Photobooth → chọn nhập 4 đến 8 ảnh độ phân giải cao từ thư viện ảnh → màn hình không bị đơ cứng lúc nạp ảnh và app không bị văng vì tràn RAM.
11. **`F-014`:** Trên iPhone có từ 2–3 ống kính trở lên, bật **Dual Camera** vài giây rồi bấm **tắt Dual Camera** lặp lại 3–5 lần → quay về camera đơn mượt mà, tuyệt đối không văng app.
12. **`F-183`:** Bật **Dual Camera** (thử cả lúc xem trước và lúc đang quay video), gọi điện/Zalo từ máy khác tới hoặc thoát ra màn hình chính vài giây rồi quay lại app → video đang quay được dừng/lưu an toàn và hình Dual Camera tự chạy lại khi hết cuộc gọi.
13. **`F-181`:** Chụp 1 ảnh **DNG RAW** (kiểm tra hiệu ứng màn trập chỉ chạy 1 lần, ảnh lưu đủ) và chụp 1 ảnh **Live Photo** rồi bấm đổi camera trước/sau hoặc đổi sang Video ngay lập tức → đổi được an toàn và ảnh Live Photo lưu trong Apple Photos vẫn phát được chuyển động bình thường.
14. **`F-197`:** Bật Live Photo, chụp nhanh ảnh #1 với 1 màu phim (hoặc có Watermark), lập tức đổi sang màu phim khác (hoặc tắt Watermark) rồi chụp ảnh #2 → kiểm tra trong Apple Photos: ảnh #1 giữ đúng cài đặt của #1, ảnh #2 giữ đúng cài đặt của #2, nút chụp không bị kẹt.
15. **`F-172`:** Quay 1 video có bật **Windowed Zoom**, mở màn hình xem trước video: bấm **Áp màu** → chọn **Khung Master** → đổi sang kiểu khung khác → chọn **Tắt khung** → video không bị chồng 2 lớp khung, không bị đậm màu gấp đôi và tắt khung là sạch khung hoàn toàn.
16. **`F-133`:** Chụp xong 1 dải Photobooth rồi bấm **Lưu dải ảnh 300 DPI** → giao diện ít khựng hơn, ảnh lưu vào Apple Photos giữ nguyên sắc nét, đúng khung/sticker/chữ.
17. **`F-123`:** Bật chế độ ảnh 48MP + màu phim **CPM35**, chụp liên tiếp 3–5 tấm → ảnh ra màu đẹp bình thường (không bị đen ảnh), máy ít giật/không bị văng app vì đầy RAM.
18. **`F-115`:** Chụp 2–3 tấm ở chế độ **Ultra Sharp** (đặc biệt trên máy RAM ít như iPhone XS/11/12/13) → ảnh gộp sắc nét như cũ, không bị văng app giữa chừng.
19. **`F-097`:** Chụp 1 phiên Photobooth bố cục nhiều ô (4 ô hoặc 8 ô), sau đó bấm **Xuất video tua hậu trường (Timelapse)** → trong lúc chụp và lúc xuất app chạy ổn định không bị văng RAM, video MP4 xuất ra chuyển động mượt và sắc nét.

---

## 3. Các mục đã BỎ QUA (`SKIPPED`) và CẦN NGƯỜI XEM (`NEEDS_HUMAN`)

| Mã lỗi | Trạng thái | Lý do cụ thể (đã kiểm chứng trong mã nguồn) |
|---|---|---|
| **`F-148`** | `SKIPPED (BÁO ĐỘNG GIẢ)` | Đã kiểm tra toàn bộ 4 nơi khởi tạo `CapturedPhotoItem` trong cả dự án: 3 nơi mở màn hình xem trước (`CameraViewModel.swift:10020`, `PhotoGallerySheetView.swift:817`, `PhotoGallerySheetView.swift:900`) **đều đã tiền-giải-mã ảnh proxy trên luồng nền sẵn rồi**; nơi thứ 4 (`CapturedPhotoPreviewView.swift:1795`) chỉ tạo để lưu ảnh vào thư viện chứ không mở màn hình xem trước. Nhánh giải mã đồng bộ trong `CapturedPhotoPreviewView.init` không bao giờ chạy trên luồng dùng thật. |
| **`F-259`** | `SKIPPED (CỐ Ý)` | Đã quét toàn bộ thư mục `AISmartFramingCamera/Views/*.swift`: **không còn giao diện Cài đặt thủ công nào** cho các tham số `MechanicalShutterEngine` (`selectedProfile`, `soundVolume`, `hapticIntensity`, `respectSilentSwitch`, `enableHalfPressHaptic`, `enableMechanicalDialTicks`). Comment trong `MechanicalShutterEngine.init()` cũng ghi rõ chủ đích: *"ẩn cấu hình thủ công trong Cài đặt, luôn tự động khớp màn trập & rung theo dòng máy phim/chế độ"*. |
| **`F-325`** | `SKIPPED (CỐ Ý)` | Đã quét toàn bộ thư mục `AISmartFramingCamera/Views/*.swift`: **không còn màn hình hiệu chuẩn thủ công** (`isShowingGyroCalibration`, `gyroRollOffsetDegrees`) cho người dùng chỉnh. Comment trong `CameraViewModel.syncHorizonLevelerLifecycle()` ghi rõ chủ đích: *"Luôn dùng trọng lực hiệu chuẩn gốc nhà máy của Apple CoreMotion (tránh lệch vĩnh viễn do offset cũ)"*. |
| **`F-143`** | `NEEDS_HUMAN` | Hiện có 2 bộ phóng to/thu nhỏ 2 ngón (pinch-to-zoom) nằm chồng lên nhau: `MagnificationGesture` (SwiftUI) trên `ARFramingOverlayView` và `UIPinchGestureRecognizer` (UIKit) trên `CameraPreviewView`. Nếu tự ý xóa 1 trong 2 khi không có iPhone thật để test cảm ứng với mọi lớp phủ (`WindowedZoomOverlayView`, `DualCameraPIPOverlayView`, chạm lấy nét), rất dễ làm mất cử chỉ pinch-to-zoom ở một số chế độ. Để lại để bạn quyết định sau khi có điều kiện test cảm ứng trực tiếp trên máy thật. |

---

## 4. Các dòng SHA-256 đã mở khóa & cập nhật trong `tests/TrackingBoundary.json`

Đợt 2 **CHỈ** mở khóa và cập nhật đúng **2 mục** được cho phép trong `tests/TrackingBoundary.json` (tương ứng 7 mã vùng khóa ở Lô A và Lô C).
- **17 mục còn lại** trong `tests/TrackingBoundary.json`: giữ nguyên 100%.
- **3 mục** trong `tests/PhotographicDetectionBoundary.json`: giữ nguyên 100%.
- **`scripts/verify_tracking_boundary.py`**: không đụng 1 dòng nào.
- Kết quả kiểm tra cuối cùng: `PASS: 19 boundaries in TrackingBoundary.json` + `PASS: 3 boundaries in PhotographicDetectionBoundary.json`.

| Mục trong `tests/TrackingBoundary.json` | Đợt / Commit HASH | Các mã lỗi liên quan | SHA-256 cũ → SHA-256 mới |
|---|---|---|---|
| `[9] AISmartFramingCamera/Services/CameraService.swift` (toàn file) | Lô A (`5c63a0b`) | `F-016` | `907afdfea337225406a0dd392adb7095f94b9887edc1c667292cd5420a53fa76` → `4b796ed13205bcfc1c95a327d12c702c1f78243fa6710996a912289fb43eb218` |
| `[9] AISmartFramingCamera/Services/CameraService.swift` (toàn file) | Lô C (`298c94e`) | `F-014`, `F-183`, `F-181` | `4b796ed13205bcfc1c95a327d12c702c1f78243fa6710996a912289fb43eb218` → `1ebe3843a3020a892b7e135f45f126630a410d6a165982e6e08f0e7c3ca2609e` |
| `[12] AISmartFramingCamera/ViewModels/CameraViewModel.swift` (`verifyAndCaptureWhenReady()` đến hết file) | Lô A (`5c63a0b`) | `F-196`, `F-195` | `57b4a7b2710d317b3de968f09a777216941b441e2bb5492bea3996ae14172523` → `a5b2a5671f6ced33f939443e054d95959619d88afda441f5901c5ebc7581dc9f` |
| `[12] AISmartFramingCamera/ViewModels/CameraViewModel.swift` (`verifyAndCaptureWhenReady()` đến hết file) | Lô C (`298c94e`) | `F-197` | `a5b2a5671f6ced33f939443e054d95959619d88afda441f5901c5ebc7581dc9f` → `9ab8452de68d2ce75be2a647ca189595a920a3677bc28da9cea87e40b0d6f260` |

---

## 5. Hướng dẫn lấy file `.ipa` cài lên iPhone để test + Danh sách commit & Cách hoàn tác

### A. Cách tải file `.ipa` bản Đợt 2 về cài lên iPhone
*(Lưu ý: Trên GitHub, mục **Releases** chỉ tự động tạo khi đẩy lên nhánh `main`. Vì Đợt 2 chạy trên nhánh thử nghiệm `audit/overnight-2026-12-04`, file `.ipa` nằm trong phần **Artifacts** của lượt build CI xanh cuối cùng.)*

1. Mở trang lượt CI xanh cuối cùng trên trình duyệt (đăng nhập tài khoản GitHub của bạn):
   - Link trực tiếp: `https://github.com/emlavankhoahienma-hue/ai-smart-framing-camera/actions/runs/47608617002`
2. Kéo xuống cuối trang, mục **Artifacts**, bấm vào **`AISmartFramingCamera-IPA`** (dung lượng khoảng **455.5 MB**, chứa đủ toàn bộ 19 bản sửa Đợt 2 + toàn bộ bản sửa Đợt 1).
   - *(Hoặc tải nhanh bằng dòng lệnh trên Windows nếu đã cài `gh`: `gh run download 47608617002 -n AISmartFramingCamera-IPA`)*
3. Giải nén file `.zip` vừa tải về, bên trong sẽ có file **`AISmartFramingCamera.ipa`**.
4. Cài file `AISmartFramingCamera.ipa` lên iPhone theo cách bạn vẫn dùng:
   - **Bằng Sideloadly (Windows/Mac):** Cắm cáp iPhone → mở Sideloadly → kéo thả file `AISmartFramingCamera.ipa` vào → nhập Apple ID → bấm **Start** → trên iPhone vào *Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị* để Tin cậy chứng chỉ (nếu lần đầu).
   - **Bằng TrollStore (máy có hỗ trợ):** Chép file `.ipa` sang iPhone (AirDrop / iCloud / Files) → mở bằng TrollStore → bấm **Install**.
   - **Bằng AltStore / SideStore:** Chép file `.ipa` sang iPhone → mở AltStore → tab *My Apps* → bấm dấu `+` → chọn file `.ipa`.

### B. Lịch sử các lượt CI Đợt 2 (4/4 XANH)
- **Lô A (`F-016`, `F-196`, `F-195`):** Run `47604448972` — XANH (12 phút 31 giây)
- **Lô B (`F-228`, `F-253`, `F-155`, `F-139`, `F-327`, `F-136`, `F-160`):** Run `47605883282` — XANH (11 phút 23 giây)
- **Lô C (`F-014`, `F-183`, `F-181`, `F-197`):** Run `47607325893` — XANH (10 phút 23 giây)
- **Lô D & E cuối Đợt 2 (`F-172`, `F-133`, `F-123`, `F-115`, `F-097` + kiểm chứng toàn bộ):** Run `47608617002` — XANH (10 phút 51 giây)

### C. Danh sách toàn bộ commit Đợt 2 (từ sau mốc Đợt 1 `def905b`)
1. `f1eda2e` — `UNLOCK F-016`: Giải phóng trạng thái bận khi chụp ảnh timeout 30 giây (`CameraService.swift`)
2. `833bb85` — `UNLOCK F-196`: Sửa hủy watchdog và khôi phục nút chụp khi flash màn hình tắt sớm (`CameraViewModel.swift`)
3. `7d9ad61` — `UNLOCK F-195`: Lưu ảnh HEIF kèm Master Watermark thay vì ghi đè bản gốc (`CameraViewModel.swift`)
4. `5c63a0b` — `HASH`: Cập nhật SHA-256 cho Lô A (`tests/TrackingBoundary.json`)
5. `784cac9` — `AUDIT`: Ghi nhận tiến độ Lô A
6. `f066836` — `F-228`: Bỏ API key khỏi URL Gemini, mã hóa tên model, chuẩn hóa Custom endpoint (`AIComposeV2CloudAdvisor.swift`)
7. `fccf1b2` — `F-160`: Giải mã & thu nhỏ tối đa 1800px cho 8 ảnh Photobooth trên luồng nền (`PhotoboothCameraOverlayView.swift`)
8. `09f5709` — `F-253`: Cập nhật profile cũ thay vì tạo trùng & xóa sạch khóa Keychain cấp provider (`GeminiService.swift`)
9. `27288bd` — `F-139`: Chặn bật AI Compose khi đang quay/chụp và chờ đổi sang chế độ ảnh xong (`CameraViewModel.swift`)
10. `a2b21b3` — `F-155`: Lưu Undo Snapshot trước khi đổi giá trị trên toàn bộ slider & Curves Darkroom (`PhotoDarkroomControlsView.swift`)
11. `fc3d26c` — `F-327`: Chặn bật/tắt Dual Camera khi máy bận/ngủ đông & đồng bộ `isCameraReady` (`CameraViewModel.swift`)
12. `4a95023` — `F-136`: Đồng bộ đủ cài đặt khôi phục từ UserDefaults lúc mở app (`CameraViewModel.swift`)
13. `bea4c5b` — `AUDIT`: Ghi nhận Lô A CI xanh và Lô B
14. `3354f90` — `UNLOCK F-014`: Đưa `configureConstituentDeviceSwitching` vào trong `lockForConfiguration` khi tắt Dual Cam (`CameraService.swift`)
15. `9cf7ba1` — `UNLOCK F-183`: Thêm observer gián đoạn/hết gián đoạn/lỗi runtime cho `multiCamSession` (`CameraService.swift`)
16. `11e0344` — `UNLOCK F-181`: Báo still frame 1 lần khi đủ cặp DNG & chờ ghi xong request trước khi đổi camera/chế độ (`CameraService.swift`)
17. `7fa9f1c` — `UNLOCK F-197`: Dùng hàng đợi FIFO + mã thứ tự cấu hình chụp ảnh liên tiếp (`CameraViewModel.swift`)
18. `298c94e` — `HASH`: Cập nhật SHA-256 cho Lô C (`tests/TrackingBoundary.json`)
19. `03fa97a` — `AUDIT`: Ghi nhận Lô B CI xanh và Lô C
20. `29adc62` — `F-172`: Luôn đọc từ video gốc khi áp màu/đổi khung/tắt khung sau Windowed Zoom (`VideoPreviewSheetView.swift`)
21. `65cc402` — `F-133`: Chuyển bước nén HEIF/JPEG dải ảnh Photobooth 300 DPI sang luồng nền (`CameraViewModel.swift`)
22. `9c9a28e` — `F-123`: Giảm đỉnh RAM 48MP & kiểm tra `cmdBuf.status == .completed` (`UnifiedMetalColorEngine.swift`)
23. `01f65e8` — `F-115`: Loại bỏ bản sao RAM thừa trong `UltraSharpMetalEngine.makeCGImage` (`UltraSharpMetalEngine.swift`)
24. `6172c2f` — `F-097`: Bỏ cache CGImage ~1GB & dùng giải mã cuốn chiếu 2 khung trong Photobooth Timelapse (`PhotoboothTimelapseEngine.swift`)
25. `488d776` — `AUDIT`: Ghi nhận Lô C CI xanh và Lô D/E

### D. Hướng dẫn hoàn tác (Rollback) nếu test trên iPhone thấy bất thường
- **Muốn hoàn tác riêng 1 lỗi bất kỳ** (ví dụ không ưng `F-172`, mã commit `29adc62`):
  ```bash
  git checkout audit/overnight-2026-12-04
  git revert 29adc62
  ```
  *(Lưu ý: Nếu hoàn tác một commit thuộc vùng khóa `UNLOCK F-xxx` ở Lô A hoặc Lô C, cần cập nhật lại đúng dòng SHA-256 tương ứng trong `tests/TrackingBoundary.json` bằng lệnh `python3 scripts/verify_tracking_boundary.py` để kiểm tra).*
- **Muốn hủy toàn bộ Đợt 2, quay về đúng cuối Đợt 1 (`def905b`):**
  ```bash
  git checkout audit/overnight-2026-12-04
  git reset --hard def905b
  ```
- **Muốn bỏ cả nhánh thử nghiệm, quay về bản gốc `main` (`8dda90e`):**
  Nhánh `main` chưa hề bị đụng tới (`8dda90e`), chỉ cần:
  ```bash
  git checkout main
  ```
- **Nếu test trên iPhone thấy mọi thứ đều ngon và bạn muốn gộp vào `main`:**
  Hãy nhắn mình (hoặc tự tạo Pull Request trên GitHub từ `audit/overnight-2026-12-04` vào `main`), lúc đó mình mới thực hiện merge sau khi bạn xác nhận.
