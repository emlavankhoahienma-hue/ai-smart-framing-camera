# AUDIT FINDINGS — Align Studio

- Thời điểm chốt Giai đoạn 1: `2026-12-05 00:05:01 +07:00`
- Phạm vi đã đọc: **160 / 160 file (100.0%)**, 140,874 dòng code
- Tổng số phát hiện đã lọc trùng & kiểm chứng chéo: **541**
  - `CRITICAL`: **17** | `HIGH`: **181** | `MEDIUM`: **240** | `LOW`: **103**
  - Phân loại: `CRASH`: 122 | `MEMORY`: 43 | `HIỆU_NĂNG`: 89 | `DỞ_DANG`: 40 | `DEAD_CODE`: 37 | `KHÁC`: 210
  - Nằm trong 22 vùng khóa SHA-256 (`TrackingBoundary.json` / `PhotographicDetectionBoundary.json`): **76** phát hiện (không được tự ý sửa khi chưa mở khóa).

---

### F-001
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2Engine.swift:72-75,167-171,467-558`
- Mô tả: `AIComposeV2Engine.shared` được gắn `@unchecked Sendable` nhưng `analyze(...)` không có lock/serial queue nào bảo vệ. Nếu hai lệnh phân tích chồng chéo (ví dụ người dùng hủy rồi bấm lại nhanh trong khi Stage 3 vẫn chạy), hai luồng sẽ đồng thời truy cập `depthRenderer` và các singleton CoreML không thread-safe (`PhotographicCompositionModel` ghi đè `input.dataPointer`/`imageInput.dataPointer`, `GAICCompositionModel` dùng chung `reusableBoxes`), gây data race / hỏng bộ nhớ / crash.
- Bằng chứng:
```swift
public final class AIComposeV2Engine: @unchecked Sendable {
    public static let shared = AIComposeV2Engine()
    private let depthRenderer = CompositionImageRenderer()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit e4df8de — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-002
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/GAICCompositionModel.swift:94,228-261`
- Mô tả: `GAICCompositionModel.cachedOrLoad(url:)` trả về cùng một instance singleton dùng chung, nhưng `reusableBoxes: MLMultiArray?` bị khởi tạo lười và ghi đè trực tiếp qua `dataPointer` trong `fillBoxArray` mà hoàn toàn không có lock bảo vệ. Khi hai luồng phân tích chạy chồng nhau (hoặc lần phân tích cũ bị hủy nhưng đang giữa `model.prediction`), luồng mới ghi đè vùng nhớ `reusableBoxes` đúng lúc ANE/CPU đang đọc gây data race, sai điểm hoặc crash bộ nhớ. Ngoài ra `ModelCache.getOrLoad` (53–82) không khóa trong lúc `MLModel(contentsOf:)`, nên hai luồng cold-start sẽ nạp song song 2 bản sao model gây tăng gấp đôi RAM đỉnh.
- Bằng chứng:
```swift
    private var reusableBoxes: MLMultiArray?
...
    private func fillBoxArray(_ boxes: [CGRect]) -> MLMultiArray? {
        if reusableBoxes == nil {
            reusableBoxes = try? MLMultiArray(
                shape: [1, NSNumber(value: Self.maxBoxes), 4],
                dataType: .float32
            )
        }
        guard let array = reusableBoxes, array.count >= Self.maxBoxes * 4 else { return nil }
...
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit dee72e1 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-003
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/DualCameraAssetRecorder.swift:156,167-169,204,298,324,348-358`
- Mô tả: Trong `DualCameraAssetRecorder`, `assetWriter`/`videoInput`/`videoAdaptor`/`audioInput` được đọc-ghi trên `recordQueue` không có `stateLock`, nhưng `stopRecording` lại nil chúng trong callback `writer.finishWriting` (chạy trên queue nội bộ bất kỳ của AVFoundation) gây Swift ARC data race. Hơn nữa `isRecordingInternal = false` được đặt ở dòng 324 trước khi `finishWriting` xong: nếu gọi `startRecording` lại ngay sau đó, callback `finishWriting` cũ sẽ chạy sau và xóa sạch `assetWriter`/`videoInput`/`currentOutputURL` của phiên ghi mới trong khi `isRecordingInternal` vẫn là `true`. Ngoài ra nếu `startWriting()` thất bại (161), `self.audioInput` (156) và `self.currentOutputURL` (95) không được dọn; và dòng 349 `guard let self else { return }` làm mất `completion`.
- Bằng chứng:
```swift
            self.isRecordingInternal = false
            let outURL = self.currentOutputURL
...
            writer.finishWriting { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                self.assetWriter = nil
                self.videoInput = nil
                self.videoAdaptor = nil
                self.audioInput = nil
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 08a7e7b — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-004
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/DualCameraAssetRecorder.swift:608-611,685-701,742-760,834-843,930-933,945,977-1006`
- Mô tả: `EffectVideoAssetRecorder` vi phạm đồng bộ hóa đa queue nghiêm trọng giữa `recordQueue`, `writerAppendQueue` và luồng gọi `stopRecording`: (a) `assetWriter`/`videoInput`/`videoAdaptor` ghi trên `writerAppendQueue` (696–700, 977–979, 998–1000) nhưng đọc không lock trên `recordQueue` (759–760); (b) `audioInput` ghi trên `recordQueue` (685, 687) nhưng đọc/xóa trên `writerAppendQueue` (930, 980, 1001); (c) `sessionStartTime`, `lastVideoPTS`, `recordedFrameCount` ghi dưới `stateLock` trên `recordQueue` (608–611) nhưng đọc/ghi không lock trên `writerAppendQueue` (834–842, 912–919, 932, 969–982, 1002–1003), còn `lastSubmittedPTS` ngược lại bị xóa không có `stateLock` ở 983/1004; (d) `isRecordingInternal = false` đặt ngay ở dòng 945 trước khi `finishWriting` xong nên gọi `startRecording` kế tiếp sẽ bị callback cũ ở 997–1006 xóa sạch `assetWriter`/inputs mới.
- Bằng chứng:
```swift
                if writer.canAdd(aInput) {
                    writer.add(aInput)
                    self.audioInput = aInput
                }
...
                self.writerAppendQueue.sync {
                    self.assetWriter = writer
                    self.videoInput = vInput
                    self.videoAdaptor = adaptor
                    self.activeOutputPixelFormat = pixelFormat
                }
...
            guard let writer = self.assetWriter, let vInput = self.videoInput, let adaptor = self.videoAdaptor else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 9a11490 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-005
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/HighFidelityVideoExporter.swift:485-495` & `619-638`
- Mô tả: Khi task bị hủy, `onCancel` gọi `box.reader.cancelReading()` trực tiếp trên thread bất kỳ song song với `videoQueue`/`audioQueue` đang gọi `copyNextSampleBuffer()` (`AVAssetReader` không thread-safe, có thể crash/ném ObjC exception). Nghiêm trọng hơn, nếu `Task` đã bị cancel trước khi vào `withTaskCancellationHandler` (sau 8 điểm `await` ở dòng 207–284), `onCancel` chạy ngay lập tức và gọi `box.videoInput.markAsFinished()` trên `videoQueue` trước khi body gọi `box.videoInput.requestMediaDataWhenReady(on: videoQueue)`, làm AVFoundation ném `NSInternalInconsistencyException` (fatal crash).
- Bằng chứng:
```swift
try await withTaskCancellationHandler {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        box.videoInput.requestMediaDataWhenReady(on: videoQueue) {
...
} onCancel: {
    box.markCancelled()
    box.reader.cancelReading()
    videoQueue.async {
        if !box.videoFinished {
            box.videoFinished = true
            box.videoInput.markAsFinished()
            group.leave()
        }
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 2f579ae — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-006
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/ProPhotoManualControlsService.swift:956-960` (và trùng lặp tại `1032-1036`)
- Mô tả: Gọi `try? camera.lockForConfiguration()` rồi lập tức gọi `camera.setWhiteBalanceModeLocked(...)` và `camera.unlockForConfiguration()` mà không kiểm tra lock có thành công hay không. Nếu `lockForConfiguration()` ném lỗi (camera đang bận/gián đoạn), `setWhiteBalanceModeLocked` sẽ văng `NSGenericException` (ObjC uncaught exception -> crash app ngay lập tức) và `unlockForConfiguration()` bị mất cân bằng lock.
- Bằng chứng:
```swift
                if camera.isWhiteBalanceModeSupported(.locked) {
                    try? camera.lockForConfiguration()
                    camera.setWhiteBalanceModeLocked(with: AVCaptureDevice.currentWhiteBalanceGains, completionHandler: nil)
                    camera.unlockForConfiguration()
                }
  ```
  (và dòng 1032-1036:)
  ```swift
                if camera.isWhiteBalanceModeSupported(.locked), camera.whiteBalanceMode != .locked {
                    try? camera.lockForConfiguration()
                    camera.setWhiteBalanceModeLocked(with: AVCaptureDevice.currentWhiteBalanceGains, completionHandler: nil)
                    camera.unlockForConfiguration()
                }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 4a47254 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-007
- Mức độ: CRITICAL
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotographicStyleMetalKernel.swift:157-167` & `434-448`
- Mô tả: `CIImageProcessorKernel` bỏ qua hoàn toàn `input.region` và `output.region`: kernel đọc `inTexture.read(gid)` tại cùng tọa độ `gid` của `outTexture` và dispatch theo `destTexture.width x destTexture.height`. Trong Core Image, backing `metalTexture` được tái sử dụng từ pool (có thể lớn hơn `region`) và khi chia tile ảnh lớn (12MP/48MP) hoặc đứng sau crop/transform, `input.region.origin` có thể lệch so với `output.region.origin` -> đọc sai tọa độ pixel (lệch ảnh / sọc đường ghép tile).
- Bằng chứng:
```metal
        uint2 inCoord = uint2(
            min(gid.x, max(1u, inTexture.get_width()) - 1u),
            min(gid.y, max(1u, inTexture.get_height()) - 1u)
        );
        float4 raw = inTexture.read(inCoord);
  ```
  ```swift
        let threadgroups = MTLSize(
            width: (destTexture.width + tgW - 1) / tgW,
            height: (destTexture.height + tgH - 1) / tgH,
            depth: 1
        )
        encoder.dispatchThreadgroups(threadgroups, threadsPerThreadgroup: threadsPerGroup)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (can test GPU tiled 48MP tren iPhone that de xac nhan huong truc Y cua CIImageProcessorKernel metalTexture; khong doan bua tren Windows)

### F-008
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraSharpService.swift:108-110`, `334-354`, `399-411`
- Mô tả: `executeStreamingFusionPipeline` chỉ giải phóng Metal pool trong `defer { metalEngine.releaseTransientResources() }` ở cuối hàm, nhưng lại đặt `isProcessing = false` TRƯỚC khi `decodeEnhancedCGImage` chạy xong (trong `fallbackToReferenceBuffer` dòng 400) và TRƯỚC khi `completion` & `defer` kết thúc (dòng 335). Nếu lượt chụp Ultra Sharp thứ 2 bắt đầu ngay lúc này, `defer` của lượt 1 sẽ xóa sạch toàn bộ texture/buffer Metal đang được lượt 2 sử dụng, gây race condition / hỏng kết quả / crash.
- Bằng chứng:
```swift
        defer {
            metalEngine.releaseTransientResources()
        }
...
        stateLock.lock()
        isProcessing = false
        stateLock.unlock()

        guard let cg = decodeEnhancedCGImage(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit d9cd638 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-009
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:158,394-436`
- Mô tả: `MetalFilmSimulationRenderer.draw(in:)` gọi `inflightSemaphore.wait(timeout: .now())` trên Main Thread (giảm count từ `2` xuống `1`/`0`), sau đó `renderQueue.async { [weak self] ... }` và `commandBuffer.addCompletedHandler { [weak self] ... }` bắt `[weak self]` trước khi gọi `self?.inflightSemaphore.signal()`. Nếu `MetalFilmSimulationRenderer` bị giải phóng trong lúc đang có 1–2 frame đợi trên `renderQueue` hoặc đang chạy trên GPU, `inflightSemaphore` bị `deinit` khi count < initial value (`2`), gây **crash cứng ngay lập tức từ `libdispatch`** (`EXC_BREAKPOINT: Semaphore object deallocated while in use`)!
- Bằng chứng:
```swift
    guard inflightSemaphore.wait(timeout: .now()) == .success else { return }
    ...
    renderQueue.async { [weak self] in
        guard let self else { return }
        ...
        commandBuffer.addCompletedHandler { [weak self] cb in
            _ = pb
            ...
            self?.inflightSemaphore.signal()
        }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit e990493 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-010
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:295-304,418-461`
- Mô tả: Race condition gây crash Metal khi vào nền (background): `draw(in:)` đọc `isHibernating == false` rồi đẩy `renderQueue.async` mà bên trong `renderQueue.async` **không kiểm tra lại `isHibernating`** trước khi gọi `commandBuffer.present(drawable); commandBuffer.commit()`, đồng thời `setHibernating(true)` không chờ `renderQueue` rút hết lệnh đang xếp hàng. Nếu app chuyển sang `.background` đúng khoảnh khắc 1 frame vừa được đẩy vào `renderQueue`, `commandBuffer.commit()` thực thi dưới nền sẽ bị iOS chặn/chấm dứt app (`kIOGPUCommandBufferCallbackErrorBackgroundExecutionNotPermitted`).
- Bằng chứng:
```swift
    renderQueue.async { [weak self] in
        guard let self else { return }
        guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
            self.inflightSemaphore.signal()
            return
        }
        ...
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit dfcefa1 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-011
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:2756-2770` và `2814-2829`
- Mô tả: Truyền `&lumaBytes` trực tiếp vào `CGContext(data: &lumaBytes, ...)` tạo **dangling pointer (Undefined Behavior)** ngay sau khi `CGContext.init` trả về. Khi `grayCtx.draw(...)` chạy ở dòng 2770 và 2829, CoreGraphics ghi pixel vào con trỏ đã hết vòng đời Swift, dễ gây crash `EXC_BAD_ACCESS`, hỏng bộ nhớ heap hoặc đọc mảng toàn 0 dưới tối ưu `-O`.
- Bằng chứng:
```swift
    2756:         var lumaBytes = [UInt8](repeating: 0, count: pw * ph)
    2757:         let grayCS = CGColorSpaceCreateDeviceGray()
    2758:         guard let grayCtx = CGContext(
    2759:             data: &lumaBytes,
    ...
    2770:         grayCtx.draw(patchCG, in: CGRect(x: 0, y: 0, width: pw, height: ph))
    ```
    ```swift
    2814:         var lumaBytes = [UInt8](repeating: 0, count: pw * ph)
    2817:         guard let grayCtx = CGContext(
    2818:             data: &lumaBytes,
    ...
    2829:         grayCtx.draw(croppedCG, in: CGRect(x: 0, y: 0, width: pw, height: ph))
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit faee548 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-012
- Mức độ: CRITICAL
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:189-202`, `992`, `1251-1279`, `1488-1493`
- Mô tả: `rebuildBaseStripPreviewCache()` render cả dải ảnh 960px đồng bộ trên **Main Thread**, và `prepareShareStrip()` render bản in 300 DPI đồng bộ trên **Main Thread** (tương tự `applyAutoOutfitColor()` ở dòng 1370). Nghiêm trọng hơn, `.onChangeCompatible(of: viewModel.photoboothStripConfig)` gọi cả `rebuildBaseStripPreviewCache()` lẫn `refreshVisionSlotAnchors()` (Vision nhận diện khuôn mặt, không cancel task cũ) trên **MỖI KÝ TỰ GÕ** vào `TextField(..., text: $viewModel.photoboothStripConfig.customCaption)` (dòng 992) và mỗi lần đổi khung/chất liệu giấy/ngày — gây đơ bàn phím và tạo bão task Vision chạy chồng lấn, ghi đè `slotSemanticMaps` sai thứ tự.
- Bằng chứng:
```swift
.onChangeCompatible(of: viewModel.photoboothStripConfig) { _ in
    justSavedStrip = false
    rebuildBaseStripPreviewCache()
    refreshVisionSlotAnchors()
}
```
```swift
private func rebuildBaseStripPreviewCache() {
    let stripCG = PhotoboothStripRenderer.renderStrip(
        slots: viewModel.photoboothSlots,
        config: viewModel.photoboothStripConfig,
        stickers: [],
        assetManager: assetManager,
        targetWidth: 960
    )
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 81c2a05 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-013
- Mức độ: CRITICAL
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/VideoPreviewSheetView.swift:358-369`, `1403-1471`, `1757-1787` (và các `Task` không lưu tại `1183-1185`, `1509-1511`, `1808-1810`, `1819-1821`)
- Mô tả: Khi người dùng đóng `VideoPreviewSheetView` trong lúc đang xuất video (kể cả tự động xuất ở `.onAppear` khi có Windowed Zoom / Khung Master), `.onDisappear` gọi `exportTask?.cancel()` và `playback.teardown()` (đặt `playback.player = nil`). Khi `HighFidelityVideoExporter.export` ném lỗi hủy, nhánh `catch` chạy trên `MainActor` thấy `self.playback.player == nil` là `true` nên gọi `self.playback.load(url: sourceURL, autoPlay: true)` **SAU KHI sheet đã biến mất**, tạo lại `AVPlayer` mới và phát âm thanh lặp vô hạn dưới nền không thể tắt; nhánh thành công (dòng 1439) và `applyLiveTrackedPreview` (dòng 1777, gọi từ 4 `Task` không lưu/không hủy) cũng không kiểm tra `Task.isCancelled` hay cờ đã đóng view trước khi gọi `playback.load(..., autoPlay: true)`.
- Bằng chứng:
```swift
                exportTask?.cancel()
                playback.teardown()
```
```swift
                    if let comp = self.activeMotionComposition, let tok = self.activeMotionCompositionToken, self.activeMotionTrackResult != nil {
                        self.playback.load(url: self.videoURL, videoComposition: comp, compositionToken: tok, autoPlay: true)
                    } else if self.playback.player == nil {
                        self.playback.load(url: sourceURL, autoPlay: true)
                    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 0d9b8e3 — DA KIEM CHUNG CI XANH run 47385312102) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-014
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:1931-1944` (cùng `708-715`)
- Mô tả: Trong `stopDualCamera()`, `configureConstituentDeviceSwitching(for: cam)` gọi `cam.setPrimaryConstituentDeviceSwitchingBehavior(.auto, ...)` **trước khi** khóa thiết bị bằng `cam.lockForConfiguration()` (ở dòng 1944). Trên mọi iPhone có virtual multi-camera (iOS 15+), AVFoundation sẽ ném `NSGenericException` không thể catch trong Swift gây crash ngay khi tắt Dual Camera.
- Bằng chứng:
```swift
    if let cam = self.activeCamera {
        self.configureConstituentDeviceSwitching(for: cam)
        self.minZoom = cam.minAvailableVideoZoomFactor
    ...
        if let _ = try? cam.lockForConfiguration() {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (nam trong vung khoa SHA-256 tests/TrackingBoundary.json: CameraService.swift — can duyet mo khoa truoc khi sua)

### F-015
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:4721-4775`
- Mô tả: `computePcmLevels(from:)` lấy con trỏ dữ liệu bằng `CMBlockBufferGetDataPointer` nhưng lại dùng `totalLength` thay vì `lengthAtOffset` để duyệt mảng `Float`/`Int16`. Nếu `CMBlockBuffer` không liên tục (`lengthAtOffset < totalLength`), vòng lặp sẽ đọc vượt vùng nhớ heap gây crash `EXC_BAD_ACCESS`; ngoài ra hàm cũng không kiểm tra `kAudioFormatFlagIsNonInterleaved` hay `mBitsPerChannel == 32` cho float và có nguy cơ lỗi alignment với `bindMemory`. Ở `handleAudioSampleBuffer` (4700-4714), nếu `averagePowerLevel` là `NaN` thì `min(1.0, .nan)` trả về `1.0` làm vọt VU meter.
- Bằng chứng:
```swift
    guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset, totalLengthOut: &totalLength, dataPointerOut: &dataPointer) == noErr,
          let dataPointer = dataPointer, totalLength > 0 else {
        return (-60, -60)
    }
    ...
    let floatPtr = UnsafeRawPointer(dataPointer).bindMemory(to: Float.self, capacity: totalLength / 4)
    let sampleCount = totalLength / (4 * max(1, channelCount))
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (nam trong vung khoa SHA-256 tests/TrackingBoundary.json: CameraService.swift — can duyet mo khoa truoc khi sua)

### F-016
- Mức độ: CRITICAL
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:4462-4471`
- Mô tả: Timer timeout 30 giây của `capturePhoto` đánh dấu `request.failureReported = true` và báo lỗi `.captureTimedOut`, nhưng **không bao giờ** đặt lại `self.isPhotoCaptureInFlight = false` và không xóa `requestID` khỏi `inFlightPhotoRequests`/`pendingPhoto`. Nếu `didFinishCaptureFor` không về (chính là trường hợp timeout cần xử lý), toàn bộ app bị khóa vĩnh viễn không thể chụp ảnh, đổi camera, đổi chế độ hay zoom cho đến khi tắt app.
- Bằng chứng:
```swift
    self.sessionQueue.asyncAfter(deadline: .now() + 30) { [weak self] in
        guard let self, var request = self.inFlightPhotoRequests[requestID] ?? self.pendingPhoto,
              request.id == requestID, !request.failureReported, !request.stillDelivered else { return }
        request.failureReported = true
        request.fileData = nil; request.processedData = nil; request.preview = nil
        self.inFlightPhotoRequests[requestID] = request
        if self.pendingPhoto?.id == requestID { self.pendingPhoto = request }
        reject(CameraServiceError.captureTimedOut)
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (nam trong vung khoa SHA-256 tests/TrackingBoundary.json: CameraService.swift — can duyet mo khoa truoc khi sua)

### F-017
- Mức độ: CRITICAL
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/YOLODetectionEngine.swift:509-553`
- Mô tả: Trong `parseDedicatedANETensors`: (1) nhánh `else` (dòng 550-552) giả định mọi trường hợp không phải cả 2 tensor đều `.float16` thì đều là `Float32` và `bindMemory(to: Float.self)` — nếu model mixed-precision (1 tensor `.float16`, 1 tensor `.float32`) hoặc `.double`, sẽ đọc vượt gấp đôi kích thước vùng nhớ (`EXC_BAD_ACCESS` hoặc rác NaN/Inf); (2) không kiểm tra `conf.shape` có đủ `numBoxes` và `coords.shape.last >= 4`, đồng thời dòng 509-510 dùng `max(coords.count, numBoxes * coordBoxStride)` cho `capacity` che giấu lỗi đọc vượt biên `MLMultiArray`.
- Bằng chứng:
```swift
let coordsCapacity = max(coords.count, numBoxes * coordBoxStride)
let confCapacity = max(conf.count, numBoxes * confBoxStride)

if coords.dataType == .float16 && conf.dataType == .float16 {
...
} else {
    let coordsPtr = coords.dataPointer.bindMemory(to: Float.self, capacity: coordsCapacity)
    let confPtr = conf.dataPointer.bindMemory(to: Float.self, capacity: confCapacity)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (nam trong vung khoa SHA-256 tests/PhotographicDetectionBoundary.json: YOLODetectionEngine.swift — can duyet mo khoa truoc khi sua)

### F-018
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:1956-1980`
- Mô tả: Hàm chỉ kiểm tra `luma.count == other.luma.count`, `red.count == other.red.count`, `green.count == other.green.count`, `blue.count == other.blue.count`, nhưng vòng lặp `0..<luma.count` lại truy cập trực tiếp `red[i]`, `green[i]`, `blue[i]`. Vì cả 4 mảng đều `public var` và `init` không kiểm tra độ dài bằng nhau, nếu `red`/`green`/`blue` ngắn hơn `luma` sẽ crash ngay (`Index out of range`).
- Bằng chứng:
```swift
1957:         guard luma.count == other.luma.count,
1958:               red.count == other.red.count,
1959:               green.count == other.green.count,
1960:               blue.count == other.blue.count else { return false }
...
1971:         for i in 0..<luma.count {
1972:             if abs(luma[i] - other.luma[i]) >= 0.012 ||
1973:                abs(red[i] - other.red[i]) >= 0.016 ||
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit d1ad1ef — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-019
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:2356-2627`
- Mô tả: Class đánh dấu `@unchecked Sendable` và có `storageLock = NSLock()`, nhưng chỉ `persistCapture` và `deleteRecord` khóa lock; toàn bộ hàm đọc (`fetchAllRecords`, `latestRecord`, `photoURL`, `thumbnailURL`, `loadThumbnailImage`, `loadFullImage`) truy cập filesystem không khóa (race condition thấy trạng thái ghi/xóa dở dang). Ngược lại, `persistCapture` giữ `storageLock` suốt lúc vẽ lại `CGImage` + nén JPEG thumbnail (`generateThumbnailData`, dòng 2446) gây nghẽn chéo; và nếu ghi `metaURL` lỗi (dòng 2471-2476), hàm vẫn trả về `record` mà không dọn `photoURL`/`thumbURL`, để lại file mồ côi vĩnh viễn không hiện trong gallery.
- Bằng chứng:
```swift
2436:         storageLock.lock()
2437:         defer { storageLock.unlock() }
...
2446:         if let thumbData = generateThumbnailData(from: image, maxPixelSize: 512) {
...
2474:         } catch {
2475:             CameraLogger.warning("AppPhotoStorageService: Khong the ghi metadata: \(error.localizedDescription)", category: .photoKit)
2476:         }
2477: 
2478:         return record
...
2482:     public func fetchAllRecords() -> [StoredPhotoRecord] {
2483:         guard let metaFiles = try? fileManager.contentsOfDirectory(at: metadataDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit fd280d4 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-020
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:2551-2576`
- Mô tả: Tạo riêng một singleton `CIContext(options: [.useSoftwareRenderer: false, ...])` tách biệt khỏi Metal/CIContext chính của app (giữ GPU command queue/cache suốt vòng đời app và có nguy cơ lỗi GPU nếu chạy khi app vào nền). Khi xoay EXIF ảnh full-res (12–48MP), hàm cấp phát thêm một bitmap RGBA8 toàn phần (~192 MB với ảnh 48MP chồng lên `rawCG`), ép `.RGBA8` làm mất độ sâu màu 10/16-bit HDR/DNG, fail và trả về ảnh chưa xoay (`?? rawCG`) nếu `rawCG.colorSpace` là Grayscale/non-RGB, và không đọc `kCGImagePropertyTIFFOrientation` trong `kCGImagePropertyTIFFDictionary` (thường gặp ở DNG/TIFF).
- Bằng chứng:
```swift
2551:     private static let orientationCIContext = CIContext(options: [
2552:         .useSoftwareRenderer: false,
2553:         .cacheIntermediates: false
2554:     ])
...
2569:         let colorSpace = rawCG.colorSpace ?? CGColorSpaceCreateDeviceRGB()
2570:         return Self.orientationCIContext.createCGImage(
2571:             orientedCI,
2572:             from: extent,
2573:             format: .RGBA8,
2574:             colorSpace: colorSpace
2575:         ) ?? rawCG
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 0932ba9 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-021
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Models/AIComposeV2Models.swift:927-936`, `1020-1033`
- Mô tả: `updateLiveDirector` được gọi ở tần số 120Hz nhưng gán tuần tự 3 thuộc tính `@Published` tách rời (`trackedSubjectRect`, `coaching`, `phase`). `AIComposeV2CoachingUpdate` dùng `Equatable` tự sinh so sánh trực tiếp `Double`/`CGPoint` không có ngưỡng epsilon nên mỗi tick IMU 8.3ms đều lệch `1e-7`, phát ra 2–3 lần `objectWillChange.send()` mỗi frame (240–360 lần/giây trên `@MainActor`).
- Bằng chứng:
```swift
1021:     public func updateLiveDirector(rect: CGRect, update: AIComposeV2CoachingUpdate) {
1022:         guard phase == .guiding || phase == .ready else { return }
1023:         if trackedSubjectRect != rect {
1024:             trackedSubjectRect = rect
1025:         }
1026:         if coaching != update {
1027:             coaching = update
1028:         }
1029:         let nextPhase: AIComposeV2SessionPhase = update.isReadyToCapture ? .ready : .guiding
1030:         if phase != nextPhase {
1031:             phase = nextPhase
1032:         }
1033:     }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 89805b8 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-022
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `.github/workflows/eval-gaicd.yml:74-75`, `161-165`
- Mô tả: Các tham số `workflow_dispatch` kiểu chuỗi (`inputs.data_repo`, `inputs.data_tag`, `inputs.limit`, `inputs.fov_sweep`) được nội suy thẳng vào khối bash `run:` bên trong dấu ngoặc kép (và `EVAL_DATA_TOKEN` đang nằm trong `env:` ngay ở step 5). Nếu input chứa `$(...)`, backtick hoặc `"`, bash sẽ thực thi lệnh tùy ý (GitHub Actions script injection).
- Bằng chứng:
```yaml
70:         env:
71:           GH_TOKEN: ${{ secrets.EVAL_DATA_TOKEN }}
72:         run: |
73:           start_time=$(date +%s)
74:           TARGET_REPO="${{ inputs.data_repo || 'emlavankhoahienma-hue/eval-data' }}"
75:           TARGET_TAG="${{ inputs.data_tag || 'v1' }}"
...
161:           LIMIT="${{ inputs.limit }}"
...
165:           FOV_SWEEP="${{ inputs.fov_sweep }}"
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 38ece60 — CHUA BUILD KIEM CHUNG, workflow thu cong) — CHUA BUILD KIEM CHUNG (workflow chay thu cong eval-gaicd.yml)

### F-023
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera.xcodeproj/project.pbxproj:631-648` (đối chiếu `.github/workflows/ios-build.yml:356-384`, `.github/workflows/ui-snapshot.yml:25-45`, `.github/workflows/simulator-snapshots.yml:48-66`)
- Mô tả: `PBXResourcesBuildPhase` chỉ đóng gói `Assets.xcassets`, `RobustTargetEmbedder.bin` và 7 file PNG rời. Toàn bộ `LUTs/*.bin`, `Noise/*.png`, `CameraIcons/*`, `PhotoboothAssets/*` (36+ stickers & 8+ frames) chỉ được copy thủ công bằng shell trong `ios-build.yml` sau khi `xcodebuild` xong. Mọi bản build trực tiếp từ Xcode (Run lên iPhone/Simulator) cũng như 2 workflow snapshot (`ui-snapshot.yml` gồm cả `03_main_film`, và `simulator-snapshots.yml`) đều tạo ra `.app` thiếu sạch LUT 3D, noise CCD, icon máy ảnh cổ và toàn bộ asset Photobooth.
- Bằng chứng:
```
632: 		B40000000000000000000003 /* Resources */ = {
633: 			isa = PBXResourcesBuildPhase;
634: 			buildActionMask = 2147483647;
635: 			files = (
636: 				B20000000000000000000030 /* Assets.xcassets in Resources */,
637: 				B20000000000000000000031 /* RobustTargetEmbedder.bin in Resources */,
638: 				B20000000000000000000032 /* iconbuttonAI.png in Resources */,
...
644: 				C20000000000000000000043 /* AppLogo.png in Resources */,
645: 			);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (cau truc dong goi LUTs/PhotoboothAssets/CameraIcons hien dang do script ios-build.yml tu copy vao bundle; doi project.pbxproj can test truc tiep bang Xcode local)

### F-024
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/CompositionGuidelineModels.swift:286-292`, `317-332`
- Mô tả: Dòng 317 kiểm tra `lower.contains(" v")` trước các nhánh bên dưới, nên mọi chuỗi chứa dấu cách + chữ `v` (như `"vanishing point"`, `"leading vanishing lines"`, `"rule of thirds vertical"`, `"frame view"`, `"circle view"`) đều trả nhầm `.triangleV`, khiến nhánh `"vanishing"` ở dòng 329 bị che khuất khi đi sau từ khác. Ngoài ra dòng 288 khớp `rawValue` trước khi `lowercased()` và dòng 290 chỉ tìm trong `allVisibleCases` (loại bỏ `.off`), nên `"Off"` hoặc `"OFF"` bị rơi xuống mặc định `.ruleOfThirds`.
- Bằng chứng:
```swift
288:         if let exact = CompositionGuideline(rawValue: trimmed) { return exact }
289:         let lower = trimmed.lowercased()
290:         if let byName = allVisibleCases.first(where: { $0.englishName.lowercased() == lower }) {
...
317:         if lower.contains("triangle") || lower.contains("pyramid") || lower.contains(" v") { return .triangleV }
...
329:         if lower.contains("converg") || lower.contains("leading") || lower.contains("vanishing") { return .convergingLines }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit c4e9b8f — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-025
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/PhotoDarkroomModels.swift:2794-2799`
- Mô tả: `QRCodePayloadParser.parseGeoURI` gọi `body.split(separator: "?", maxSplits: 1)` (mặc định `omittingEmptySubsequences: true`) rồi truy cập trực tiếp `mainAndQuery[0]`. Khi quét mã QR chứa `"geo:"` hoặc `"geo:?"`, mảng `mainAndQuery` rỗng hoàn toàn và gây crash `Fatal error: Index out of range` ngay lập tức.
- Bằng chứng:
```swift
    private static func parseGeoURI(_ text: String) -> QRCodePayloadKind? {
        guard text.lowercased().hasPrefix("geo:") else { return nil }
        let body = String(text.dropFirst(4))
        let mainAndQuery = body.split(separator: "?", maxSplits: 1)
        let coordPart = String(mainAndQuery[0])
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 70867ff — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-026
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Models/PhotographicStyleModels.swift:1154-1244`
- Mô tả: `PhotographicStyleOrientationMonitor` không có `deinit`. Trong `start()`, class đăng ký block-based observer `NotificationCenter.default.addObserver(forName:object:queue:using:)` (dòng 1219), đăng ký `DeviceMotionService.shared.subscribe` giữ strong reference tới `coreBox` (dòng 1234), và gọi `UIDevice.current.beginGeneratingDeviceOrientationNotifications()` (dòng 1214). Nếu instance bị giải phóng trước khi `stop()` được gọi, `NotificationCenter` giữ vĩnh viễn block observer (leak memory + tạo `Task { @MainActor }` mỗi lần xoay máy), `DeviceMotionService.shared` tiếp tục chạy cảm biến IMU & gọi `coreBox.process` vô hạn (leak + hao pin), và refcount của `UIDevice` orientation notifications không bao giờ giảm.
- Bằng chứng:
```swift
        deviceOrientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 56f61f5 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-027
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/PhotographicStyleModels.swift:1246-1260`
- Mô tả: `stop()` gọi `UIDevice.current.endGeneratingDeviceOrientationNotifications()` vô điều kiện dù `start()` chưa từng chạy hoặc `stop()` bị gọi nhiều lần (trong khi `start()` có `guard motionSubscriptionID == nil`). Vì UIKit dùng bộ đếm lồng nhau toàn process cho `begin/endGeneratingDeviceOrientationNotifications()`, gọi thừa `end` sẽ làm âm/tụt bộ đếm của các module khác và tắt hoàn toàn `UIDevice.orientationDidChangeNotification` trên toàn ứng dụng.
- Bằng chứng:
```swift
        if let obs = deviceOrientationObserver {
            NotificationCenter.default.removeObserver(obs)
            deviceOrientationObserver = nil
        }
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        if orientation != .portrait {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 10344b2 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-028
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Models/StillPhotoTextModels.swift:2268-2757`, `2892-2989`, `3063-3088`
- Mô tả: `VietnameseSmartEntityExtractor` biên dịch mới `NSRegularExpression(pattern:)` trên MỌI lần gọi `regexMatchesWithRanges` (dòng 3082) và bên trong các vòng lặp theo từng dòng: `detectBankName` (gọi cho từng dòng ở dòng 2532) biên dịch tới 9 regex ngân hàng ngắn mỗi dòng, `vietnameseAddressTierCount` (dòng 2682-2701) biên dịch 4 regex Unicode `\p{L}` mỗi dòng, cộng thêm `extractInternationalAddresses` (dòng 2708) khởi tạo mới `NSDataDetector(types: .address)` trên mỗi lần `extract(from:)`. Một ảnh tài liệu/hóa đơn 50 dòng gây biên dịch ~500-700 `NSRegularExpression` + 1 `NSDataDetector` mỗi lượt.
- Bằng chứng:
```swift
        for (pattern, display) in bankKeywords {
            if pattern.count <= 3 {
                let regex = "(?i)(?<![a-z0-9])\(NSRegularExpression.escapedPattern(for: pattern))(?![a-z0-9])"
                if !regexMatches(regex, in: lowercasedText).isEmpty {
                    return display
                }
    ```
    ```swift
    private static func regexMatchesWithRanges(_ pattern: String, in text: String) -> [(text: String, range: Range<String.Index>)] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 0f75fe0 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-029
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2Engine.swift:167-228,467-468`
- Mô tả: Việc giải phóng các model CoreML nặng (`DepthAnythingV2`, `OpenWorldPhotoYOLOE`, `CharmAesthetics`, `SAMPComposition`) chỉ chạy ở cuối happy path thay vì `defer`, nên khi `analyze(...)` thoát sớm do hủy tại dòng 175 hoặc `return nil` tại dòng 203/220, các model vừa nạp vẫn kẹt trong RAM gây nguy cơ Jetsam OOM. Ngoài ra ngay cả ở happy path cũng quên gọi `GAICCompositionModel.clearCache()` dù dòng 468 đã nạp `GAICCompositionScorer` vào cache.
- Bằng chứng:
```swift
        if isCancelled() || cancellation.isCancelled { return nil }
...
        // Proactively release heavy one-shot CoreML models after planning
        depthRenderer.releaseDepthModel()
        OpenWorldSubjectDetector.shared.releaseCachedModel()
        CharmPhotographicModel.clearCache()
        PhotographicCompositionModel.clearCache()
        _ = CompositionMemoryBudget.trimForReserve()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 8d817d8 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-030
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:639-645,740-774`
- Mô tả: `analyze(...)` và `runConnectionSelfTest(...)` là hàm `async` non-isolated chạy trên cooperative thread pool nền nhưng đọc trực tiếp các thuộc tính `@Published` không đồng bộ hóa của `GeminiService.shared` (`ObservableObject` được ghi trên MainActor như `selectedProvider`, `customEndpointURL`, `activeProfileID` bên trong `apiKey`). Khi người dùng đổi provider/profile trong lúc phân tích Cloud đang chạy sẽ xảy ra data race trên các trường `String`/`UUID?`.
- Bằng chứng:
```swift
        let gemini = GeminiService.shared
        guard gemini.hasAPIKey else { return nil }
        let apiKey = gemini.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return nil }

        let provider = gemini.selectedProvider
        let customEndpoint = gemini.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 92c3c63 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-031
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:681-734`
- Mô tả: Hàm đọc `GeminiService.isModelHealthy($0)` và ghi `GeminiService.recordModelSuccess(...)` khi thành công, nhưng hoàn toàn không gọi `GeminiService.recordModelFailure(...)` khi gặp HTTP 404/429/5xx, JSON lỗi hay timeout. Kết quả là model hỏng hoặc hết quota không bao giờ bị circuit-breaker backoff và làm treo mọi lần gọi sau; cộng thêm chuỗi tối đa 3 model × 12s `timeoutIntervalForResource` có thể gây chờ tới 36 giây trước khi rơi về AI cục bộ.
- Bằng chứng:
```swift
        let healthyFirst = rawChain.filter { GeminiService.isModelHealthy($0) }
        let candidateModels = Array((healthyFirst.isEmpty ? rawChain : healthyFirst).prefix(3))
...
                if http.statusCode == 401 || http.statusCode == 403 {
                    return nil
                }
            } catch {
                if Task.isCancelled { return nil }
                continue
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 1632fe2 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-032
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudPrompts.swift:44-56` & `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:344-346`
- Mô tả: Mâu thuẫn công thức zoom giữa prompt và parser khi `currentZoom > 1.0`. Prompt luôn dạy model `optical zoom = 1000 / span` và `* 2.0x editorial portrait (50mm): span ~500`, nhưng `buildValidatedShotPlan` lại tính `rawZoom = currentZoom / max(0.2, span)`. Khi camera đang ở `2.0x` và Cloud muốn giữ chân dung `2.0x` (`span = 500`), app nhân đôi thành `4.0x`, còn `[0, 0, 1000, 1000]` lại thành `2.0x` thay vì `1.0x`.
- Bằng chứng:
```swift
        // AIComposeV2CloudPrompts.swift:51-54
        - Every shot's `crop_1000` is the EXACT final photograph inside this frame keeping the SAME aspect ratio (span = ymax - ymin == xmax - xmin; optical zoom = 1000 / span):
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (thay doi prompt Cloud va cong thuc zoom AI Compose 2 — can test tren anh that theo Luat 2)

### F-033
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2DirectorService.swift:212-251,383-391,444-454`
- Mô tả: `anchorSession` gọi `ncv2_director_set_optics(h, ...)` với `currentZoom` ở dòng 213 rồi gọi ngay `ncv2_director_anchor_shot(h, ..., captureOptics, ...)` ở dòng 220; trong C++ (`NativeComposeV2Director.cpp:797`), `anchorShot` gán `liveOptics = capOptics` ghi đè mất hoàn toàn lệnh set trước đó. Ngoài ra `ingestLivePixelBuffer` chỉ cập nhật biến Swift `liveOptics` (dòng 383) mà không gọi `ncv2_director_set_optics` và `updateVisualRGB` cũng không cập nhật `this->liveOptics`, nên tâm ngắm 3D bị chiếu bằng `captureOptics` cũ nếu người dùng đã zoom trong lúc chờ phân tích.
- Bằng chứng:
```swift
        if let h = cppHandle {
            ncv2_director_set_optics(h, liveOptics.fovLongDegrees, liveOptics.aspectWidthOverHeight, liveOptics.displayZoom)
...
            if hasRGB {
                anchored = rgbSnapshot.withUnsafeBufferPointer { buf in
                    ncv2_director_anchor_shot(
                        h,
                        captureTimestamp,
                        captureOptics,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 786e04c — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-034
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2DirectorService.swift:369,442-454`
- Mô tả: `ingestLivePixelBuffer` nhận timestamp gốc `now` của frame video (dòng 369), dispatch async sang `visualQueue`, trích RGB và tính `evaluateLiveFrame`, rồi ở dòng 442 lại truyền `self.latestMotionTimestamp` (quaternion hiện tại sau độ trễ xử lý) thay vì `now` vào `ncv2_director_update_visual_rgb`. Điều này vô hiệu hóa nội suy 200Hz SLERP `poseRing.interpolate(frameTs)` trong C++, làm lệch vị trí dự đoán template và bơm sai số parallax vào ESKF khi lia máy.
- Bằng chứng:
```swift
        let now = timestamp > 0 ? timestamp : Self.monotonicNow()
...
                let frameTs = self.latestMotionTimestamp > 0 ? self.latestMotionTimestamp : now
                let state: NCV2DirectorStateC = localRGB.withUnsafeBufferPointer { buf in
                    ncv2_director_update_visual_rgb(
                        h,
                        buf.baseAddress,
                        Int32(Self.rgbWidth),
                        Int32(Self.rgbHeight),
                        frameTs,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 966b15f — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-035
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2LiveCoach.swift:26-33,52,65-82,235-238`
- Mô tả: Hai mâu thuẫn về xử lý cắt biên chủ thể trong `evaluate(...)`: (1) Khác với `AIComposeV2ShotArchitect.swift:830-832`, `LiveCoach` không bỏ cờ `.bottom` cho ảnh chân dung bán thân/cận mặt chủ đích (`plan.subject.isPortrait && plan.idealCropRect.width < 0.85`), nên liên tục trừ 16 điểm `framingScore` và nhắc sai `"Lấy trọn phần chân chân dung"` (bị lặp chữ `"chân chân dung"` khi label là `"Chân dung"`). (2) Ngược lại, `isAligned`/`isReady` không kiểm tra `clipped.isEmpty`, nên dù chủ thể bị cắt ở biên trái/phải/trên mà `phase == .ready`, coach vẫn báo `"Khớp bố cục · Bấm chụp"` bỏ qua cảnh báo cắt biên ở dòng 80.
- Bằng chứng:
```swift
        let subjectRect = directorState.subjectRect
        let clipped = AIComposeV2EdgeClip.detect(for: subjectRect, margin: 0.022)
...
        let isAligned = (phase == .locked || phase == .ready) && !rollPenalty
        let isReady = (phase == .ready) && !rollPenalty
...
        let clipDeduct = clipped.isEmpty ? 0.0 : 0.16
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (thay doi heuristic cat bien chan dung cua AIComposeV2LiveCoach — giu nguyen thuat toan AI theo Luat 2)

### F-036
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2ShotArchitect.swift:757-765`
- Mô tả: Trong `buildDistractionAvoidanceCrop`, điều kiện `if !subject.isPortrait && ...` bỏ qua hoàn toàn kiểm tra bảo vệ trục dọc `ny` cho mọi chủ thể chân dung — kể cả `.groupPortrait` (vì `hero.isPortrait == true`). Khi biên trên bị rối (`clutteredBorders.contains(.top)`), `shiftY` đẩy khung crop xuống `+9%` mà không giữ `protectionRect.minY`, gây cắt thẳng vào đỉnh đầu người mẫu hoặc cắt đầu/chân của nhóm người.
- Bằng chứng:
```swift
        if !subject.isPortrait && protectionRect.height <= baseCrop.height * 0.92 {
            if protectionRect.minY < ny + 0.015 { ny = max(0.0, protectionRect.minY - 0.015) }
            if protectionRect.maxY > ny + baseCrop.height - 0.015 { ny = min(1.0 - baseCrop.height, protectionRect.maxY - baseCrop.height + 0.015) }
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (thay doi heuristic buildDistractionAvoidanceCrop cua AIComposeV2ShotArchitect — giu nguyen thuat toan AI theo Luat 2)

### F-037
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2ShotArchitect.swift:693-709`
- Mô tả: Trong `computeAnatomicallySafeCrop`, nhánh chống cắt mắt cá chân (`bottomFraction` trong `0.90..<0.97`, dòng 704-706) kéo `cropY` xuống `subject.rect.maxY + 0.02 - cropH` mà không ràng buộc `cropY <= minHeadTop`; với trường hợp `cropY == minHeadTop` và `bottomFraction < 0.97`, phép kéo xuống này chắc chắn đẩy `cropY > subject.rect.minY` làm cắt mất đỉnh đầu chủ thể. Ngoài ra nhánh tránh cắt cổ/cằm `(0.28..0.38)` nêu ở comment dòng 698 chưa được cài đặt, và `finalCutName` (dòng 708) dùng `bottomFraction` cũ trước khi dịch `cropY`.
- Bằng chứng:
```swift
            // Anti-awkward-joint-cut check: avoid landing bottom cut directly at neck/chin (0.28..0.38)
            // or knees/ankles (0.72..0.82, 0.90..0.96) of full body rect
            let bottomFraction = (cropY + cropH - subject.rect.minY) / max(0.05, subject.rect.height)
            if bottomFraction > 0.72 && bottomFraction < 0.82 && (cropY - 0.04) >= 0.0 {
                cropY = max(0.0, min(minHeadTop, cropY - 0.04))
            } else if bottomFraction > 0.90 && bottomFraction < 0.97 && (subject.rect.maxY + 0.02 - cropH) >= 0.0 {
                cropY = max(0.0, min(1.0 - cropH, subject.rect.maxY + 0.02 - cropH))
            }
            let finalCutName = bottomFraction < 0.48 ? "Cận mặt" : (bottomFraction < 0.66 ? "Bán thân" : (bottomFraction < 0.88 ? "Trung cảnh" : "Toàn thân"))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (thay doi heuristic computeAnatomicallySafeCrop cua AIComposeV2ShotArchitect — giu nguyen thuat toan AI theo Luat 2)

### F-038
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:31`, `AISmartFramingCamera/Services/CameraLogger.swift:922-925`, `AISmartFramingCamera/Services/CameraLogger.swift:988-989`
- Mô tả: `cleanExitMarkerCPath` là Swift `[CChar]` (không phải raw C pointer như `lastCheckpointRawBuf`) nhưng lại bị truy cập và truyền `&cleanExitMarkerCPath` trực tiếp trong POSIX crash signal handler `handleCrashSignal(_:)`, kích hoạt Swift exclusivity checking / COW / runtime hooks không async-signal-safe (dễ deadlock hoặc trap ngay lúc crash). Ngoài ra `signal(sig, SIG_DFL)` chỉ được đặt ở cuối hàm (dòng 988) sau `backtrace`/`backtrace_symbols_fd`, nên nếu handler tự lỗi (stack hỏng) sẽ đệ quy tín hiệu vô hạn.
- Bằng chứng:
```swift
private static var cleanExitMarkerCPath = [CChar](repeating: 0, count: Int(PATH_MAX))
```
```swift
public static func handleCrashSignal(_ sig: Int32) {
    if cleanExitMarkerCPath[0] != 0 {
        _ = Darwin.unlink(&cleanExitMarkerCPath)
    }
```
```swift
    signal(sig, SIG_DFL)
    raise(sig)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 43c29f8 + 21ec623, cho CI Checkpoint 2B) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-039
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:98-102`, `AISmartFramingCamera/Services/CameraLogger.swift:424`, `AISmartFramingCamera/Services/CameraLogger.swift:994-998`, `AISmartFramingCamera/Services/CameraLogger.swift:1051-1053`, `AISmartFramingCamera/Services/CameraLogger.swift:1084`, `AISmartFramingCamera/Services/CameraLogger.swift:1110`
- Mô tả: Data race trên `didPreviousSessionExitUncleanly` và `previousSessionAbnormalSummary` (`String?` — kiểu tham chiếu ARC không atomic). `appendMetricKitDiagnostic` (chạy trên background queue của MetricKit) và `clearAllLogs` ghi các biến này dưới `fileLock`, nhưng `readPreviousSessionLogTail` (1051), `readPreviousSessionQuickCopy` (1084), `exportCombinedDiagnosticsFileURL` (1110) và `installCrashHandlers` (424) đọc mà KHÔNG khóa `fileLock` (khác với `lastCrashHeadlineSummary()` ở dòng 583-588), dễ gây `EXC_BAD_ACCESS`.
- Bằng chứng:
```swift
fileLock.lock()
didPreviousSessionExitUncleanly = true
if previousSessionAbnormalSummary == nil {
    previousSessionAbnormalSummary = "MetricKit ghi nhận báo cáo Crash / Jetsam / CPU từ iOS cho phiên trước."
}
```
```swift
if didPreviousSessionExitUncleanly, let summary = previousSessionAbnormalSummary {
    output.append("=== TÓM TẮT NHANH ===\n" + summary)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 3516ea1 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-040
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:303-305`, `AISmartFramingCamera/Services/CameraLogger.swift:466-468`, `AISmartFramingCamera/Services/CameraLogger.swift:546-550`, `AISmartFramingCamera/Services/CameraLogger.swift:868-871`, `AISmartFramingCamera/Services/CameraLogger.swift:1035-1044`, `AISmartFramingCamera/Services/CameraLogger.swift:1063-1065`, `AISmartFramingCamera/Services/CameraLogger.swift:1089-1091`, `AISmartFramingCamera/Services/CameraLogger.swift:1135-1139`
- Mô tả: Cắt log tiếng Việt UTF-8 theo byte thô (`text.utf8.prefix(250)`, `data.suffix(524_288)`, `data.suffix(trimKeepBytes)`) có thể cắt đôi ký tự tiếng Việt nhiều byte, tạo chuỗi UTF-8 không hợp lệ trên đĩa (cả trong `alignai_session_current.log`, `alignai_session_previous.log` lẫn `alignai_crash_log.txt`). Vì mọi hàm đọc đều dùng `try? String(contentsOf: url, encoding: .utf8)` nghiêm ngặt, chỉ cần 1 byte lỗi là toàn bộ hàm trả `nil`, làm mất trắng báo cáo crash, dòng tiêu đề và log phiên trước/hiện tại.
- Bằng chứng:
```swift
let utf8 = Array(text.utf8.prefix(250))
```
```swift
let tailData = data.count > 524_288 ? data.suffix(524_288) : data
```
```swift
guard let prevURL = previousSessionLogURL,
      let text = try? String(contentsOf: prevURL, encoding: .utf8),
      !text.isEmpty else {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Thay doi logic cat log UTF-8 tai 8 diem trong CameraLogger, can kiem tra khong anh huong crash log export)

### F-041
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:866-873`
- Mô tả: Khi xoay/cắt log vượt 4MB, dòng 867 gọi `Darwin.close(sessionFD)` nhưng KHÔNG gán `sessionFD = -1` trước khi đọc 4MB + ghi atomic 2MB (dòng 868-871). Vì `handleCrashSignal` (dòng 985) ghi vào `sessionFD` không qua lock, nếu tiến trình dính signal trong cửa sổ I/O này (hoặc thread khác mở file/AVAssetWriter tái sử dụng đúng số FD đó), crash handler sẽ ghi đè rác vào FD đã đóng hoặc FD của file khác.
- Bằng chứng:
```swift
if pos > off_t(maxLogFileSize), let curURL = currentSessionLogURL {
    Darwin.close(sessionFD)
    if let data = try? Data(contentsOf: curURL), data.count > trimKeepBytes {
        let kept = data.suffix(trimKeepBytes)
        try? kept.write(to: curURL, options: .atomic)
    }
    sessionFD = Darwin.open(curURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit e7102c6 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-042
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:319-367`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:2414-2446`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3252-3258`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3370`
- Mô tả: Lỗi kép trong bộ ổn định zoom theo thời gian (`stabilizeZoom` + `commit`) khi `enableTemporalHysteresis == true`: (1) khi `stabilizeZoom` giữ zoom cũ (`heldByDwell == true`), dòng 3256 vẫn `commit` `zoomState: zoomSolution.state` (trạng thái CHƯA được xác nhận) vào `DirectorTemporalState` và trả ra ở `DirectorDecision.zoomState` (3370), làm hỏng `prevState` ở các frame sau và xuất `explanation` mâu thuẫn với `recommendedZoom`; (2) `stabilizeZoom` không nhận `currentZoom`, nên nếu người dùng tự pinch zoom out (vd. `2.0x -> 1.0x`) và AI đề xuất `.noZoomNeeded` tại `1.0x`, dòng 360 giữ `prevZoom = 2.0x` (thậm chí không kẹp `centerCropMax`) khiến camera bị ép zoom ngược lên `2.0x`.
- Bằng chứng:
```swift
let dwellSatisfied = (elapsed >= 0.55 && pendingConsistentFrames >= 2) || pendingConsistentFrames >= 5
if !dwellSatisfied {
    let held = prevState.isZoomInFamily ? min(prevZoom, centerCropMax) : prevZoom
    return (held, true)
}
```
```swift
if enableTemporalHysteresis {
    DirectorTemporalState.shared.commit(
        heroBounds: heroBox, domain: heroDomain, anchor: effectiveAnchor,
        dest: smoothedDest, role: role, zoom: finalZoom,
        zoomState: zoomSolution.state, now: now
    )
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Thuat toan on dinh zoom trong CameraFramingDirector — giu nguyen theo Luat 2 de tranh doi cam giac zoom AI)

### F-043
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:775-778`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:858-861`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1604`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1902-1905`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3672-3675`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3691-3695`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3714-3717`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3744-3747`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3777-3780`
- Mô tả: Nhiều phép ép kiểu `Int(Double(rect.minX) * Double(s))` không kiểm tra `isFinite` trước khi chuyển sang `Int`, sẽ gây crash `SIGTRAP` ngay lập tức nếu bất kỳ `boundingBox`/`anchor` nào chứa `NaN` hoặc `±Infinity` (đặc biệt dòng 1604 `if area < 0.0008 || area > maxAllowedArea { continue }` trả `false` với `NaN`, để lọt box `NaN` thẳng vào `meanDepth` ở dòng 1612).
- Bằng chứng:
```swift
if area < 0.0008 || area > maxAllowedArea { continue }
```
```swift
let x0 = max(0, min(s - 1, Int(Double(rect.minX) * Double(s))))
let x1 = max(x0 + 1, min(s, Int(ceil(Double(rect.maxX) * Double(s)))))
let y0 = max(0, min(s - 1, Int(Double(rect.minY) * Double(s))))
let y1 = max(y0 + 1, min(s, Int(ceil(Double(rect.maxY) * Double(s)))))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (9 vi tri ep kieu trong CameraFramingDirector — can test bo regression benchmark thuc te de tranh doi ket qua)

### F-044
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CharmPhotographicModel.swift:133`, `214-238`
- Mô tả: `ModelCache.shared` chia sẻ chung một instance `CharmPhotographicModel`, nhưng thuộc tính `private var patchInput: MLMultiArray?` bị tái sử dụng và ghi trực tiếp bộ nhớ raw (`patches.dataPointer`) không có lock trong `inputs(_:)`. Nếu 2 luồng (ví dụ tác vụ mới chạy trong khi tác vụ bị hủy trước đó chưa kết thúc `model.prediction`) gọi `assess`/`extractPatchAttention` đồng thời, `patchInput` sẽ bị cấp phát lại hoặc ghi đè ngay khi CoreML/MPSGraph đang đọc gây sai dữ liệu hoặc crash `EXC_BAD_ACCESS`.
- Bằng chứng:
```swift
    if patchInput?.count != count * 588 {
        patchInput = try? MLMultiArray(shape: [1, NSNumber(value: count), 588], dataType: .float32)
    }
    guard let patches = patchInput, let positions = positions(rows: rows, cols: cols) else { return nil }
    let values = patches.dataPointer.assumingMemoryBound(to: Float.self)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit c47b81d — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-045
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CompositionAestheticSearch.swift:294-312`, `382-390`, `464`
- Mô tả: Khi `usedGAIC == true`, `budget = 2` nên `pool = indices.prefix(budget)` chỉ lấy tối đa 2 ứng viên (`baseline` + 1 leader) rồi gán đè `evaluated = pool` (384/386), làm mất toàn bộ các ứng viên còn lại (khiến `zoomed`/`geomSorted` ở 294-302 bị cắt bỏ, `diverse(..., limit: 3)` ở 528 không đủ 3 khung, và kiểm tra `nearby` ở 541 gần như luôn rỗng). Ngoài ra: ở 385-387 (`else if modernCount > 0`), `assessedCount == evaluated.count` so sánh `assessedCount` của mảng cũ với `.count` của `pool` mới (luôn sai khi đã lọc bớt) và trộn lẫn điểm đã chấm Charm với điểm chưa chấm Charm; còn khi `usedGAIC == true`, `usedSpecialist == false` và Charm không chạy, dòng 464 bỏ qua toàn bộ guardrail chống thoái lui bố cục dù dòng 562 vẫn trả `usedSpecialist: true`.
- Bằng chứng:
```swift
    let budget = usedGAIC ? 2 : (thermalOrLowPower ? 2 : (isLowMemory ? 3 : 4))
    ...
    var pool = indices.prefix(budget).map { evaluated[$0] }
    ...
    } else if modernCount > 0 {
        evaluated = pool
        usedSpecialist = usedGAIC || assessedCount == evaluated.count
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Thuat toan tim kiem tham my GAIC trong CompositionAestheticSearch — giu nguyen theo Luat 2)

### F-046
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CompositionCalculator.swift:499-509`, `1067`, `1105-1112`
- Mô tả: `CompositionCalculator` đánh dấu `@unchecked Sendable` và bảo vệ `hysteresisTracker.reset()` bằng `stateLock` (1111), nhưng lại công khai trực tiếp `public var hysteresisTracker` (508) và `public var alignmentTolerance` (501) không qua lock. Nếu một luồng gọi `hysteresisTracker.track(...)` đồng thời với `resetHysteresis()` ở luồng khác sẽ gây data race struct và crash exclusivity violation của Swift.
- Bằng chứng:
```swift
    public final class CompositionCalculator: @unchecked Sendable {
        public static let shared = CompositionCalculator()
        public var alignmentTolerance: CGFloat = 0.038
        private let stateLock = NSLock()
        ...
        public var hysteresisTracker = SubjectHysteresisTracker()
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Thay doi public API hysteresisTracker cua CompositionCalculator — can rà lai caller & test suite)

### F-047
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CompositionCalculator.swift:786-790`
- Mô tả: Logic hysteresis cập nhật `activeWinningGridPoint` dựa trên `winning.score > lastWinningScore + 0.15`, so sánh với điểm đỉnh lịch sử của khung hình cũ thay vì điểm hiện tại của `activeWinningGridPoint` ở khung hình này. Khi khung trước đạt điểm cao (ví dụ ~1.05) rồi khung sau đổi hướng nhìn hoặc đổi cảnh (điểm mới tốt nhất chỉ ~0.90), điều kiện cập nhật không bao giờ thỏa nữa nên `activeWinningGridPoint` và `lastWinningScore` bị chốt cứng vĩnh viễn và tiếp tục cộng `+0.18` `temporalBonus` sai cho điểm cũ.
- Bằng chứng:
```swift
    if winning.score > lastWinningScore + 0.15 || hypot(winning.gridPoint.x - activeWinningGridPoint.x, winning.gridPoint.y - activeWinningGridPoint.y) < 0.05 {
        activeWinningRule = winning.rule
        activeWinningGridPoint = winning.gridPoint
        lastWinningScore = winning.score
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Thuat toan hysteresis chon diem luoi bo cuc — giu nguyen theo Luat 2)

### F-048
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/CompositionImageEvidence.swift:300-314`
- Mô tả: `CompositionImageRenderer` không phải singleton nhưng `init()` đăng ký block-based `NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, ...)` rồi bỏ qua token (`_ = ...`) và không có `deinit`, làm rò rỉ vĩnh viễn observer mỗi khi một instance được tạo và hủy. Đồng thời mọi instance đều ghi đè chung key `"DepthAnythingV2"` trong `CompositionMemoryBudget`, khiến nếu có nhiều hơn 1 instance tồn tại thì `cachedDepthModel` của instance trước đó không thể bị evict khi thiếu RAM.
- Bằng chứng:
```swift
    init() {
        CompositionMemoryBudget.registerCacheEvictor(id: "DepthAnythingV2", priority: 30) { [weak self] in
            self?.releaseDepthModel() ?? false
        }
        #if canImport(UIKit)
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            _ = self?.releaseDepthModel()
            Self.clearSharedCaches()
        }
        #endif
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 8c956bd — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-049
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CompositionImageEvidence.swift:438-464`, `587-612`
- Mô tả: `readDepthArray` mặc định mọi `MLMultiArray` có `dataType != .float16` đều là `Float` (`.float32`), dẫn đến đọc sai dữ liệu nếu model xuất `.double`/`.int32` hoặc đọc vượt biên nếu phần tử nhỏ hơn 4 byte; đồng thời dùng thẳng `array.dataPointer` (không khóa/đồng bộ IOSurface của ANE qua `withUnsafeBytes` trên iOS 16+) và không kiểm tra `offset` âm/vượt kích thước thực của buffer. Ở `estimateMonocularDepth` (438-464), nhánh `multiArrayConstraint` cũng giả định cứng layout NCHW `[1, 3, H, W]` và kiểu `.float32` mà không kiểm tra `shape[1] == 3` hay `dataType`.
- Bằng chứng:
```swift
    let isFloat16 = array.dataType == .float16
    let ptrF32 = isFloat16 ? nil : array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
    let ptrU16 = isFloat16 ? array.dataPointer.bindMemory(to: UInt16.self, capacity: array.count) : nil
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit f4bb208) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-050
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/DualCameraAssetRecorder.swift:58-60,557-562`
- Mô tả: Cả `DualCameraAssetRecorder` và `EffectVideoAssetRecorder` đều khai báo `@unchecked Sendable` và đọc các thuộc tính cấu hình dưới `stateLock` trong `recordQueue`, nhưng lại phơi bày chúng dưới dạng `public var` stored property không có lock (`pipCorner`, `pipScale`, `isSwapped`, `isHorizonLock`, `isSimulatedUW`, `simulatedFactor`, `filmPreset`, `filmIntensity`, `aiColorParams`). Khi UI thread ghi đồng thời các kiểu optional/struct nhiều word (`filmPreset`, `aiColorParams`) trong lúc đang quay sẽ gây Swift data race (UB/torn read/crash).
- Bằng chứng:
```swift
    private let stateLock = NSLock()
    public var isHorizonLock: Bool = false
    public var isSimulatedUW: Bool = false
    public var simulatedFactor: CGFloat = 0.5
    public var filmPreset: FilmPreset? = nil
    public var filmIntensity: Float = 1.0
    public var aiColorParams: AIColorParameters? = nil
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Thay doi public stored properties cua DualCameraAssetRecorder/EffectVideoAssetRecorder — can kiem tra dong bo UI/Video)

### F-051
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/DualCameraAssetRecorder.swift:722-734,821-828`
- Mô tả: `EffectVideoAssetRecorder.appendVideoPixelBuffer` gọi `inflightSemaphore.wait` và `inflightGroup.enter()` trước khi đẩy vào `recordQueue.async { [weak self] in guard let self else { return } }` và `cmdBuffer.addCompletedHandler { [weak self] cb in ... guard let self else { return } }`. Vì class có `public init()`, nếu một instance không phải singleton bị giải phóng khi còn frame đang chờ/render trên GPU, `signal()` và `leave()` không bao giờ được gọi dẫn đến libdispatch trap `EXC_BAD_INSTRUCTION` khi hủy semaphore có count nhỏ hơn giá trị ban đầu.
- Bằng chứng:
```swift
        guard inflightSemaphore.wait(timeout: .now()) == .success else { return }

        inflightGroup.enter()
        recordQueue.async { [weak self] in
            guard let self else { return }
...
                    cmdBuffer.addCompletedHandler { [weak self] cb in
                        _ = videoBuffer
                        guard let self else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 9a11490 — DA KIEM CHUNG CI XANH run 47385312102, da gop cung F-004) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-052
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/FilmSimulations/FilmSimulationCore.swift:63-74` (ảnh hưởng `FilmFilterEngine.swift:572-583`, `KodakFilmSimulations.swift`, `CCDDigicamSimulations.swift`, `FujiFilmSimulations.swift`, `CanonCCDSimulations.swift`, `AnalogDVSimulations.swift`, `InstantPolaroidSimulations.swift`, `VintagePhoneSimulations.swift`, `RicohGRSimulations.swift`, `CinemaAndStudioSimulations.swift`)
- Mô tả: `FilmSimulationCore.applyTempTint` gán `neutralTemp` vào `inputNeutral` và `(targetTemp, targetTint)` vào `inputTargetNeutral` — đảo ngược hoàn toàn chiều nhiệt độ màu và tint của `CITemperatureAndTint` (mâu thuẫn trực tiếp với chính `FilmFilterEngine.applySoftwareWhiteBalance` dòng 215–217 và `applyFilmTuning` dòng 235–239). Hệ quả là mọi preset ấm truyền `targetTemp > 6500` (Kodak Gold 200 `7100K`, Portra 400 `6780K`, ColorPlus 200 `7150K`, D-CCD Warm `7000K`, G-CCD Gold `7300K`, SX-70 `7100K`, DCR-DVD `6850K`, và `warmthShift > 0` trong `applyAIColorParameters`) đều bị ngả LẠNH/XANH, còn preset lạnh (`BlueSK Cool` `6150K`, `Classic Chrome` `6350K`, `Tokyo Clean` `6300K`, `Bleach Bypass` `6300K`) lại bị ngả ẤM/VÀNG.
- Bằng chứng:
```swift
    public static func applyTempTint(
        _ input: CIImage,
        neutralTemp: CGFloat = 6500,
        targetTemp: CGFloat,
        targetTint: CGFloat = 0
    ) -> CIImage {
        guard let filter = CIFilter(name: "CITemperatureAndTint") else { return input }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: neutralTemp, y: 0), forKey: "inputNeutral")
        filter.setValue(CIVector(x: targetTemp, y: targetTint), forKey: "inputTargetNeutral")
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Doi FilmSimulationCore.applyTempTint se dao tong mau TOAN BO preset phim — bat buoc nguoi duyet xem tren iPhone that)

### F-053
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/FilmicColorScienceKernel.swift:72-76,123-131,227-231,317,360,405`
- Mô tả: Cả 3 lớp `CIImageProcessorKernel` (`FilmicGamutHighlightKernel`, `FilmicLocalToneMetalKernel`, `FilmicMatteFadeExposureKernel`) hoàn toàn bỏ qua `input.region` và `output.region`, trong shader Metal đọc thẳng `inTexture.read(gid)` / `blurTexture.read(gid)` từ gốc `(0, 0)`. Khi CoreImage chia tile để render ảnh độ phân giải lớn (12MP/48MP) hoặc truyền intermediate texture có `region.origin` / kích thước khác `output.region` (đặc biệt với 2 input ở `FilmicLocalToneMetalKernel`), mọi tile sẽ lấy mẫu sai vùng góc trên-trái của input gây lệch/lặp tile và lệch mặt nạ blur.
- Bằng chứng:
```metal
        uint2 inCoord = uint2(
            min(gid.x, max(1u, inTexture.get_width()) - 1u),
            min(gid.y, max(1u, inTexture.get_height()) - 1u)
        );
        uint2 blurCoord = uint2(
            min(gid.x, max(1u, blurTexture.get_width()) - 1u),
            min(gid.y, max(1u, blurTexture.get_height()) - 1u)
        );
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Metal CIImageProcessorKernel FilmicColorScience — can test truc tiep tren GPU iPhone that)

### F-054
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/FilmicColorScienceKernel.swift:324-331,367-375,412-419,442`
- Mô tả: `FilmicColorScience.isMetalAvailable` chỉ kiểm tra `MTLCreateSystemDefaultDevice()` toàn cục, không kiểm tra `CIContext` đang render có dùng Metal hay không. Nếu ảnh tạo bởi `FilmicColorScience` được render trên CPU/software `CIContext` (hoặc biên dịch pipeline thất bại), `output.metalCommandBuffer` là `nil` và hàm `process(...)` chỉ `return` im lặng mà không throw lỗi cũng không ghi gì vào `output`, khiến kết quả là texture đen/rác chưa khởi tạo.
- Bằng chứng:
```swift
        guard let commandBuffer = output.metalCommandBuffer,
              let input = inputs?.first,
              let srcTex = input.metalTexture,
              let dstTex = output.metalTexture,
              let pipeline = FilmicColorSciencePipelineCache.shared.pipeline(named: "filmicGamutHighlightProtect", for: commandBuffer.device),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Fallback CPU/Metal cua FilmicColorScienceKernel — can test tren iPhone that va Simulator)

### F-055
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CompositionPureCalculations.swift:81-104`
- Mô tả: Hàm `appleMetadataToUprightRect` (82–89) bị xoay ngược 180° (đảo cả X lẫn Y) so với hai hàm nghịch đảo của nó là `uprightToMetadataOutputRect` (92–99) và `uprightToCaptureDevicePoint` (102–104). Với `R = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)`, `appleMetadataToUprightRect(uprightToMetadataOutputRect(R))` cho ra `(0.6, 0.4, 0.3, 0.4)` thay vì `R` (góc trên-trái ảnh dọc bị ánh xạ thành góc dưới-phải).
- Bằng chứng:
```swift
    public static func appleMetadataToUprightRect(_ metadataBounds: CGRect) -> CGRect {
        return CGRect(
            x: metadataBounds.origin.y,
            y: 1.0 - metadataBounds.origin.x - metadataBounds.size.width,
            width: metadataBounds.size.height,
            height: metadataBounds.size.width
        )
    }

    public static func uprightToMetadataOutputRect(_ uprightRect: CGRect) -> CGRect {
        guard !uprightRect.isEmpty, !uprightRect.isNull else { return .zero }
        let metaX = max(0.0, min(1.0, uprightRect.minY))
        let metaY = max(0.0, min(1.0, 1.0 - uprightRect.maxX))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Toa do upright trong CompositionPureCalculations — doi se anh huong truc tiep quy hoach khung hinh AI, giu nguyen theo Luat 2)

### F-056
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CompositionPureCalculations.swift:228-237`
- Mô tả: Trong `calculateContinuousIdealZoom`, dòng 234 dùng `max(maxRatioHead, availableY / max(0.04, boxHeight))` thay vì `min(...)`. Vì `estimatedHeadDistance = min(boxHeight * 0.5, boxHeight * 0.25)` luôn bằng `0.25 * boxHeight`, `maxRatioHead` luôn lớn hơn ít nhất 2× so với `availableY / boxHeight`, khiến giới hạn chống cắt dọc `availableY / boxHeight` bị vô hiệu hóa hoàn toàn và cho phép zoom vượt biên dọc gấp 2×–4.6×.
- Bằng chứng:
```swift
            let topAvailable = max(0.05, destY - safetyMargin)
            let estimatedHeadDistance = max(0.03, min(boxHeight * 0.5, boxHeight * 0.25))
            let maxRatioHead = max(1.0, topAvailable / estimatedHeadDistance)

            let availableY = 2.0 * min(destY - safetyMargin, 1.0 - safetyMargin - destY)
            let maxRatioY = max(1.0, max(maxRatioHead, availableY / max(0.04, boxHeight)))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Cong thuc tinh zoom ly tuong trong CompositionPureCalculations — giu nguyen thuat toan zoom theo Luat 2)

### F-057
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CompositionPlanning.swift:1326-1353,1608-1609,2549-2613`
- Mô tả: Hai lỗi logic kiêm lãng phí CPU cực lớn nằm ngay trong `evaluateWindowScore` (chạy 512–2000+ lần mỗi lần phân tích): (1) Dòng 1609 gọi `raster.visualTorqueBalance(heroRect: box, cropRect: CGRect(x: 0, y: 0, width: 1, height: 1))` với `cropRect` cố định toàn khung trong khi tham số `heroRect` hoàn toàn không được dùng bên trong `visualTorqueBalance` — kết quả duyệt `side×side` (~4096) pixel hàng nghìn lần chỉ để trả về cùng một hằng số, không hề đánh giá cân bằng mô-men của từng khung cắt! (2) Dòng 1608 gọi `computeOptimalEVBias` cho từng ứng viên (cấp phát mảng 4096 phần tử và chạy `.sort()` mỗi lần), nhưng 3 tham số `aimPoint`, `zoom`, `scene` không hề được dùng bên trong hàm nên kết quả luôn bất biến theo từng `subject`.
- Bằng chứng:
```swift
            evBias = computeOptimalEVBias(raster: raster, heroRect: subject.bounds, aimPoint: aimPoint, zoom: zoom, scene: intent)
            torqueBalance = raster.visualTorqueBalance(heroRect: box, cropRect: CGRect(x: 0, y: 0, width: 1, height: 1))
...
    func visualTorqueBalance(heroRect: CGRect, cropRect: CGRect) -> Double {
        guard isValid, cropRect.width > 0, cropRect.height > 0 else { return 0.5 }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Toi uu vong lap evaluateWindowScore trong CompositionPlanning — can doi chieu diem so 56 anh benchmark)

### F-058
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CompositionPlanning.swift:827-843,1193-1241,1601,1676,1741,2541,2649,2959-2961,2980`
- Mô tả: Các mảng dữ liệu của `CompositionRaster` đều là hằng `let`, nhưng `isValid` (quét 4 mảng × `side²` = 16,384 phần tử), `isDiffuseAttention` (gọi lại `isValid` + `.max()` + `.reduce`), và `vanishingPoint` (O(`side² × 256` ≈ 1 triệu phép lặp)) đều là computed property không cache. Mỗi ứng viên trong `evaluateWindowScore` kích hoạt `isValid` 6 lần (~100 triệu vòng lặp thừa mỗi lần phân tích); `vanishingPoint` bị tính lại 2 lần mỗi cặp `(subject, intent)` (lên tới ~24 lần = ~25 triệu phép lặp); và `measure` (2959–2961) chạy 144 phép chiếu tia 3D tính `symmetryError` cho mọi ứng viên kể cả khi `intent != .architecture` hoặc đang ở chế độ V5 không dùng `symmetry`.
- Bằng chứng:
```swift
    var isValid: Bool {
        (8...64).contains(side) && luminance.count == side * side &&
...
        luminance.allSatisfy { $0.isFinite && (0...1).contains($0) } &&
        attention.allSatisfy { $0.isFinite && (0...1).contains($0) } &&
        edges.allSatisfy { $0.isFinite && (0...1).contains($0) } &&
        synchronizedSaliency.allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Cache CompositionRaster trong CompositionPlanning — can doi chieu bo test CompositionPlanningRegression)

### F-059
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CompositionPlanning.swift:408-411,667-669,845-850,1392-1396,2932,2960`
- Mô tả: Nhiều phép ép kiểu `Int(Double/CGFloat)` thực hiện TRƯỚC khi clamp phạm vi hoặc không kiểm tra `isFinite`, dễ gây fatal trap (`Double/CGFloat value cannot be converted to Int because it is either infinite or NaN` hoặc tràn `Int`): (a) `CompositionRaster.value(_:at:)` (847–848) gọi từ `measure` (2932, 2960) trên `calibration.project(...).point` mà không check `isInFront` — nếu tia sát mặt phẳng ảnh, tọa độ hữu hạn cực lớn tràn `Int` ngay khi nhân `side`; (b) `CompositionSceneHints.build` (667–668) không check `mvp.point.x/y.isFinite`; (c) `clutterDensity` (408–411) không check `rect` finite; (d) `preferenceKey` (1393–1394) không check finite/clamp trước `Int(...)`. Ngoài ra `CompositionRaster.isValid` (827–836) không kiểm tra `foregroundDepth.allSatisfy(\.isFinite)` và dòng 508 trả về `hasRichGuidance: true` dù `raster.isValid == false`.
- Bằng chứng:
```swift
    func value(_ values: [Double], at point: CGPoint) -> Double {
        guard side > 0, values.count == side * side, point.x.isFinite, point.y.isFinite else { return 0 }
        let x = min(side - 1, max(0, Int(point.x * CGFloat(side))))
        let y = min(side - 1, max(0, Int(point.y * CGFloat(side))))
        return values[y * side + x]
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Chinh sua trong CompositionPlanning.swift ngay sat bien gioi SHA-256 — can nguoi review ky)

### F-060
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/FilmSimulations/FilmSimulationCore.swift:565-624`
- Mô tả: `CubeLUTLoader` có 3 lỗi nghiêm trọng: (1) `parseCube` cập nhật `parsedDim` từ dòng `LUT_3D_SIZE` của file `.cube` và trả về `Data` kích thước `parsedDim³ × 16`, nhưng KHÔNG trả về `parsedDim` cho caller vốn hardcode `dimension: 32` (`applyClassicChrome`, `applyCCD1Cyber`, `applyCPM35`,...) -> nếu file `.cube` có kích thước khác 32 (vd 17 hoặc 33), `CIColorCube` nhận sai kích thước và thất bại; (2) nhánh nạp `.bin` (565–573) hoàn toàn không kiểm tra `data.count == dimension³ * 4 * 4`; (3) `parsedDim * parsedDim * parsedDim * 4` (620) không chặn giá trị âm/lớn nên có thể tràn `Int` gây crash trên file `.cube` lỗi.
- Bằng chứng:
```swift
                if trimmed.hasPrefix("LUT_3D_SIZE") {
                    let parts = trimmed.split(separator: " ")
                    if parts.count >= 2, let d = Int(parts[1]) {
                        parsedDim = d
                    }
                    return
                }
...
            let expectedCount = parsedDim * parsedDim * parsedDim * 4
            guard floats.count == expectedCount else { return nil }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (CubeLUTLoader doi kich thuoc/dinh dang LUT se thay doi mau phim — can test tren iPhone that)

### F-061
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/HighFidelityVideoExporter.swift:507-516` & `574-579`
- Mô tả: Trong vòng lặp `while box.videoInput.isReadyForMoreMediaData`, nếu `pixelBufferPool` là `nil` hoặc `CVPixelBufferPoolCreatePixelBuffer` trả lỗi, lệnh `return` chỉ thoát khỏi `autoreleasepool` chứ không thoát vòng lặp và không ghi nhận lỗi — âm thầm rớt frame (hoặc rút cạn toàn bộ video mà không ghi được frame nào). Tương tự ở nhánh audio (`574-579`), khi `aIn.append(audioSample)` trả `false`, hàm không gọi `box.recordErrorIfNeeded(...)`, dễ làm mất tiếng âm thầm nếu writer chưa chuyển hẳn sang trạng thái failed.
- Bằng chứng:
```swift
var dstPixelBuffer: CVPixelBuffer?
let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dstPixelBuffer)
guard status == kCVReturnSuccess, let outBuffer = dstPixelBuffer else {
    return
}
```
```swift
if !aIn.append(audioSample) {
    box.audioFinished = true
    aIn.markAsFinished()
    group.leave()
    return
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit dfee9a8) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-062
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Bridge.swift`, `NativeHorizonLockBridge.swift`, `NativeMainSubjectBridge.swift`, `NativeOpticsBridge.swift`, `NativeVideoMotionBridge.swift`
- Mô tả: Tất cả 15 hàm `extern "C"` trong `NativeComposeV2Director.h` và `NativeComposeV2Vision.h` được bind bằng `@_silgen_name` thuần Swift (dùng quy ước gọi **`swiftcc`**, KHÔNG phải C ABI `ccc`) đồng thời truyền/trả **theo giá trị (by value)** các pure-Swift `@frozen struct` (`NCV2OpticsCalibrationC` 5 `Double` = 40B ở 4 hàm gồm cả hàm 17 tham số `ncv2_director_anchor_shot`, `NCV2DirectorStateC` 92B, `NCV2SceneAnalysisC` 136B, `NCV2LiveFrameMetricsC` 5 `Float` = 20B). Trong Swift, `@frozen` không đảm bảo thứ tự bộ nhớ khớp C struct, và `swiftcc` khác biệt với C AAPCS64 (arm64) / SysV (x86_64) về cách hạ bậc aggregate >4 phần tử HFA và tràn stack -> nguy cơ sai lệch thanh ghi/stack dẫn đến dữ liệu rác hoặc crash.
- Bằng chứng:
```swift
@_silgen_name("ncv2_director_anchor_shot")
public func ncv2_director_anchor_shot(
    _ handle: UnsafeMutableRawPointer?,
    _ captureTimestampSec: Double,
    _ captureOptics: NCV2OpticsCalibrationC,
```
```swift
@_silgen_name("ncv2_vision_live_frame_metrics")
public func ncv2_vision_live_frame_metrics(
    _ rgb24: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ hasSubjectRect: Bool,
    _ subjX: Float,
    _ subjY: Float,
    _ subjW: Float,
    _ subjH: Float
) -> NCV2LiveFrameMetricsC
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (thay đổi kiến trúc ABI Swift↔C++ toàn bộ 5 bridge và 19 CI suites, không có Bridging Header)
- Trạng thái: NEEDS_HUMAN (Tai cau truc ABI @_silgen_name tren ca 5 file Bridge C++ — rui ro cao, can nguoi review)

### F-063
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Bridge.swift:531-568`
- Mô tả: `NativeComposeV2RGBExtractor.extract(from: CVPixelBuffer, ...)` không hề kiểm tra `CVPixelBufferGetPixelFormatType(pixelBuffer)` cũng như ràng buộc `srcW > 0`, `srcH > 0`, `stride >= srcW * 4` / `yStride >= srcW`. Nếu nhận pixel buffer 10-bit HDR (`x420` 2 byte/sample) ở nhánh `planeCount >= 2` sẽ đọc sai kênh/bước nhảy; đặc biệt ở nhánh `else`, nếu nhận buffer đơn mặt phẳng 1 byte (`OneComponent8`) hoặc 2 byte (`DepthFloat16`/`422YpCbCr8`), hàm vẫn gọi `ncv2_downsample_bgra_to_rgb` (4 byte/pixel) gây **đọc tràn bộ nhớ heap (SIGSEGV / EXC_BAD_ACCESS)** trong C++.
- Bằng chứng:
```swift
let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
if planeCount >= 2 {
    guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self),
          let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self) else {
        return false
    }
...
} else {
    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else {
        return false
    }
    let srcW = CVPixelBufferGetWidth(pixelBuffer)
    let srcH = CVPixelBufferGetHeight(pixelBuffer)
    let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
    dstRGB.withUnsafeMutableBufferPointer { outBuf in
        guard let outPtr = outBuf.baseAddress else { return }
        ncv2_downsample_bgra_to_rgb(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 841f590 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-064
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:455-458`, `601-704`, `1258-1261`
- Mô tả: `AIVisionModel.autoStrongest.technicalModelID` trả về `"google/gemini-3.7-flash"` thay vì `"auto"`, làm toàn bộ các nhánh `if cleanModel == "auto"` trong `fallbackChain` cho `.pollinations` (dòng 605), `.groq` (dòng 669), `.openAI` (dòng 682), `.anthropic` (dòng 693) và `activeModelID` cho `.groq` (dòng 1259) luôn `false`. Hậu quả là khi chọn `.autoStrongest`, app gửi thẳng model `"google/gemini-3.7-flash"` (hoặc `"gemini-3.7-flash"`) sang API Groq, OpenAI, Anthropic, Pollinations, DeepSeek, xAI, Custom — gây lỗi HTTP 400/404 chắc chắn ở lượt gọi đầu (và lỗi toàn bộ trên DeepSeek/xAI/Custom).
- Bằng chứng:
```swift
public var technicalModelID: String {
    switch self {
    case .autoStrongest:
        return "google/gemini-3.7-flash"
```
```swift
var preferred = custom.isEmpty ? selected.technicalModelID : custom
...
if cleanModel == "auto" { cleanModel = "gpt-4o-mini" }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Cau hinh model mac dinh autoStrongest trong GeminiService — can nguoi quyet dinh chon model cloud)

### F-065
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:563-571`, `709-711`, `749-755`
- Mô tả: `autoFallbackChain` chứa toàn bộ model ID trực tiếp của Google AI Studio không có tiền tố vendor (`"gemini-3.5-flash-lite"`, `"gemini-flash-lite-latest"`, ...), nhưng `fallbackChain` lại chỉ dùng `autoFallbackChain` cho provider `.openRouter` (cả khi chọn `.autoStrongest` lẫn làm đuôi dự phòng cho mọi model trả phí trên OpenRouter). OpenRouter bắt buộc định dạng `vendor/model` nên toàn bộ chuỗi `autoFallbackChain` sẽ lỗi 400/404 trên OpenRouter.
- Bằng chứng:
```swift
public static var autoFallbackChain: [String] {
    [
        "gemini-3.5-flash-lite",
        "gemini-flash-lite-latest",
        "gemini-3.1-flash-lite",
        "gemini-3.6-flash",
        "gemini-3.8-flash"
    ]
}
```
```swift
if selected == .autoStrongest && custom.isEmpty {
    return autoFallbackChain
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Chuoi model fallback OpenRouter/Gemini trong GeminiService — can nguoi test truc tiep voi API key that)

### F-066
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:164`, `1350-1353`, `2309-2332`
- Mô tả: Provider `.anthropic` đã cấu hình đúng endpoint `https://api.anthropic.com/v1/messages` và header `x-api-key` + `anthropic-version`, nhưng `executeModelCall` vẫn gửi payload định dạng ảnh kiểu OpenAI (`"type": "image_url"`) trong nhánh `else`. Anthropic Messages API không chấp nhận `"type": "image_url"` (bắt buộc `"type": "image"` với `"source": {"type": "base64", "media_type": "image/jpeg", "data": ...}`), nên mọi request phân tích ảnh tới Anthropic chắc chắn thất bại HTTP 400.
- Bằng chứng:
```swift
[
    "type": "image_url",
    "image_url": [
        "url": "data:image/jpeg;base64,\(base64Image)"
    ]
]
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Dinh dang payload Anthropic API trong GeminiService — can test voi Anthropic API key that)

### F-067
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:1558-1563`, `1637-1639`, `2196-2198`
- Mô tả: `urlSession` đặt cứng `config.timeoutIntervalForResource = 20`, trong khi `testModelCandidate` (dòng 1638) đặt `request.timeoutInterval = 45`, `executeModelCall` (dòng 2197) đặt `40.0`, và `cloudAnalysisDeadline` (dòng 1498–1510) trả `25–38s`. Trong `URLSession`, `timeoutIntervalForResource` là trần cứng cho toàn bộ vòng đời request nên mọi yêu cầu OpenRouter/Qwen/free vượt quá 20 giây đều bị cắt ngang sớm (`NSURLErrorTimedOut`).
- Bằng chứng:
```swift
private let urlSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 12
    config.timeoutIntervalForResource = 20
    return URLSession(configuration: config)
}()
```
```swift
if modelID.hasSuffix(":free") || modelID == "openrouter/free" || modelID.contains("qwen") || modelID.contains("72b") || selectedProvider == .openRouter {
    request.timeoutInterval = 40.0
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Thoi gian timeout mang cua GeminiService — anh huong trai nghiem mang cham, can nguoi quyet dinh)

### F-068
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:818-842` & `2463-2474`
- Mô tả: Ở Attempt 0 (`JSONDecoder().decode(GeminiStructuredFramingOutput.self, from: textData)`), tất cả 24 thuộc tính của `GeminiStructuredFramingOutput` đều là Optional (`?`) và code **không kiểm tra `Self.hasUsableFraming(...)`** trước khi trả `.success`. Do đó bất kỳ JSON hợp lệ rỗng/lỗi nào (như `{}` hoặc `{"error":"..."}`) đều decode thành công với toàn bộ field `nil`, đi qua `parseGeminiResponse` và tự bịa tâm `(0.5, 0.5)` + zoom `1.0` như một kết quả AI hợp lệ (trái ngược hoàn toàn mục đích bảo vệ ở dòng 2499).
- Bằng chứng:
```swift
// Attempt 0: Direct Structured Output Codable decoding (Guaranteed 100% precision for Interactions API)
if let textData = text.data(using: .utf8),
   let structured = try? JSONDecoder().decode(GeminiStructuredFramingOutput.self, from: textData) {
    let result = structured.toFramingResponse(modelUsed: modelID, latencyMs: latency)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Schema JSON decode cua GeminiStructuredFramingOutput — can test voi phan hoi cloud that)

### F-069
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:13-15`, `1045`, `1591-1597`, `1672-1673`, `2149-2162`, `2353-2404`
- Mô tả: Nhiều lỗi đồng thời (concurrency/threading): (1) `NetworkMonitor.isConnected`/`isCellular`/`isWiFi` là `public private(set) var` bị ghi trên `monitorQueue` có lock nhưng đọc trực tiếp không lock nếu caller không dùng `checkConnection()`. (2) `GeminiService` là `ObservableObject` không `@MainActor`, đọc/ghi `@Published` (`selectedProvider`, `customEndpointURL`, ...) từ nhiều thread khác nhau (`DispatchQueue.global`, `URLSession` delegate queue, `GeminiError.errorDescription`). (3) Khi model đầu thất bại, `executeModelCall` dispatch `.failure` về `DispatchQueue.main.async` rồi `tryModelChain` đệ quy gọi `executeModelCall` kế tiếp **trên Main Thread**, khiến `JSONSerialization.data(withJSONObject:)` với chuỗi ảnh base64 lớn chạy đồng bộ trên Main Thread (HIỆU_NĂNG). (4) Trong `testAPIKey() async` (`withCheckedContinuation`) gọi `testModelCandidate`, nếu instance non-singleton (có `public init()`) bị deinit khi đang chạy `dataTask`, `guard let self = self else { return }` bỏ qua `completion` làm continuation treo vĩnh viễn.
- Bằng chứng:
```swift
public private(set) var isConnected: Bool = true
public private(set) var isCellular: Bool = false
public private(set) var isWiFi: Bool = false
```
```swift
urlSession.dataTask(with: request) { [weak self] data, response, error in
    guard let self = self else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Tai cau truc concurrency/threading toan bo GeminiService & NetworkMonitor — pham vi rong, can nguoi duyet)

### F-070
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/MasterWatermarkRenderer.swift:113-138`
- Mô tả: `renderWatermark` khởi tạo `UIGraphicsImageRendererFormat()` mặc định (`preferredRange = .automatic`). Khi vẽ ảnh chụp Display P3 trên iPhone, UIKit cấp phát backing buffer **64-bit half-float (8 byte/pixel)** — với ảnh 48MP (`8064 × 6758` gồm footer), riêng buffer renderer đã chiếm **~436 MB RAM** (chưa kể ảnh gốc và ảnh output), rất dễ gây crash Jetsam OOM trên máy 4GB/6GB RAM.
- Bằng chứng:
```swift
let format = UIGraphicsImageRendererFormat()
format.scale = 1.0
format.opaque = true

let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit cad10d0 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-071
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/MechanicalShutterEngine.swift:143`, `330-340`, `381-390`
- Mô tả: `_respectSilentSwitch` mặc định là `false`, nên mỗi lần phát âm thanh (kể cả xoay vòng zoom `fireMechanicalDialTick`, đếm ngược, flash pop), `playSoundKey` kiểm tra `if session.category != .playback` và **ghi đè `AVAudioSession` từ `.playAndRecord` sang `.playback`** cùng `setActive(true)` (và không bao giờ `setActive(false)` khi `suspendForCameraFreeze`). Việc này làm ngắt quyền micro của phiên camera (`AVCaptureSession`), đồng thời khiến tiếng click dial vượt qua nút gạt im lặng vật lý của iPhone. Ngoài ra `fireStudioFlashPop` cũng không kiểm tra `_isVideoCaptureMode`.
- Bằng chứng:
```swift
let session = AVAudioSession.sharedInstance()
let desiredCategory: AVAudioSession.Category = respectSilent ? .ambient : .playback
if session.category != desiredCategory {
    try session.setCategory(desiredCategory, mode: .default, options: [.mixWithOthers])
}
try session.setActive(true)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Quyet dinh san pham: co ton trong nut gat im lang iPhone cho am thanh man trap hay khong)

### F-072
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/HorizonLock360Engine.swift:57` & `160-172`
- Mô tả: `public var onHUDUpdate` là thuộc tính mutable không có lock bảo vệ khi ghi từ Main Thread/caller, nhưng bị đọc/sao chép ở tần số 200Hz trên thread CoreMotion trong `ingestMotionSample` — gây data race trên Swift closure existential (có thể hỏng ARC / `EXC_BAD_ACCESS`).
- Bằng chứng:
```swift
public var onHUDUpdate: (@Sendable (Double, Bool) -> Void)?
...
let hudPayload: (Double, Bool, (@Sendable (Double, Bool) -> Void)?)? = lock.withLock {
    ...
    return (Double(out.rollDegreesDisplay), out.isOverheadFrozen != 0, onHUDUpdate)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit cbf3e59 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-073
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/HorizonLock360Engine.swift:61-68` & `108-120`
- Mô tả: (1) Trong `setEnabled(true)`, sau khi `DeviceMotionService.shared.subscribe` trả `subID`, khối `lock.withLock` chỉ kiểm tra `guard activeFlag` mà **không kiểm tra `subscriptionID == nil`** (khác với `HorizonLevelerService.swift:90-96`). Nếu gọi xen kẽ nhanh `setEnabled(true)` -> `false` -> `true` từ nhiều thread, `subscriptionID` bị ghi đè và subscription đầu tiên bị rò rỉ vĩnh viễn (CoreMotion 200Hz không bao giờ tắt và đẩy trùng quaternion vào C++). (2) `deinit` giải phóng `cppHandle` nhưng không hủy đăng ký `subscriptionID` trên `DeviceMotionService.shared`, gây rò rỉ subscription nếu dùng instance non-singleton (`public init()`).
- Bằng chứng:
```swift
deinit {
    lock.withLock {
        if let h = cppHandle {
            nhlc_destroy(h)
            cppHandle = nil
        }
    }
}
```
```swift
let keep = lock.withLock { () -> Bool in
    guard activeFlag else { return false }
    subscriptionID = subID
    return true
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 28d7327 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-074
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/MainSubjectLockTracker.swift:214-215`, `459-475`, `521-526`
- Mô tả: `onTrackUpdate` và `onTrackLost` là `public var` mutable không bảo vệ khi caller gán từ Main Thread, trong khi lại bị đọc đồng thời từ cả `workQueue` (dòng 461, 473) lẫn thread CoreMotion 200Hz (dòng 524) — data race trực tiếp trên Swift closure.
- Bằng chứng:
```swift
public var onTrackUpdate: (@Sendable (CGRect, Float, Bool) -> Void)?
public var onTrackLost: (@Sendable () -> Void)?
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 5017166 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-075
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/MainSubjectLockTracker.swift:219-226` & `280-336`
- Mô tả: (1) `deinit` chỉ gọi `nmst_destroy(h)` mà không unsubscribe `motionSubscriptionID` khỏi `DeviceMotionService.shared`, làm rò rỉ subscription CoreMotion 200Hz nếu instance non-singleton (`public init()`) bị hủy khi đang track. (2) Trong `startTracking`, sau khi nhả `stateLock` (dòng 292), hàm vào `coreLock` (dòng 304) và tạo mới `cppHandle = nmst_create()` mà không kiểm tra lại `activeFlag && generation == newGen`. Nếu `stopAndRelease()` chen vào giữa, `cppHandle` và `reusableLuma` bị cấp phát mới và rò rỉ ngay cả khi tracker đã tắt (`activeFlag == false`).
- Bằng chứng:
```swift
deinit {
    coreLock.withLock {
        if let h = cppHandle {
            nmst_destroy(h)
            cppHandle = nil
        }
    }
}
```
```swift
coreLock.withLock {
    if let old = cppHandle {
        nmst_destroy(old)
    }
    cppHandle = nmst_create()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 38b0751 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-076
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/LiveSubjectDetectorEngine.swift:234`, `246`, `294-305`
- Mô tả: `onBoxesUpdated` là `public var` không được đồng bộ hóa: caller gán không lock, `reset()` đọc ngoài `stateLock` (dòng 246), còn `workQueue` đọc trong `stateLock` (dòng 301) -> data race trên closure.
- Bằng chứng:
```swift
public var onBoxesUpdated: (@Sendable ([LiveSubjectBox]) -> Void)?
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 948d8c0 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-077
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Director.cpp:876-895`
- Mô tả: `switchPlan()` áp dụng `transportAimWithSubjectDelta(baseWorldAim)` rồi lưu vào `worldAimRay` mà không đặt lại `initialSubjectWorldRay`, sau đó mỗi lần `evaluate()` gọi `currentWorldAimRay()` lại tiếp tục gọi `transportAimWithSubjectDelta(worldAimRay)` lần thứ hai. Khi người dùng đổi shot sau khi chủ thể đã di chuyển, phép xoay bù chuyển động chủ thể (`dq`) bị nhân đôi (`dq * dq * baseWorldAim`), làm lệch tâm ngắm 3D khỏi mục tiêu bố cục thật.
- Bằng chứng:
```cpp
        // Preserve any real-world subject displacement already tracked by ESKF when switching plans
        const Vec3 baseWorldAim = vecNormalize(quatRotate(qCapture, devAimRay));
        worldAimRay = transportAimWithSubjectDelta(baseWorldAim);
...
    Vec3 currentWorldAimRay() const {
        if (!subjectESKF.isInitialized()) return worldAimRay;
        return transportAimWithSubjectDelta(worldAimRay);
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 36bfe94 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-078
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Director.cpp:807-840` (và `1084-1217`)
- Mô tả: `anchorShot()` neo `initialSubjectWorldRay` và `subjectESKF` tại `subjAnchorX/Y` (điểm tiêu cự, ví dụ khuôn mặt/mắt), nhưng lại trích xuất visual template (`anchorFine`, `anchorCoarse`, `anchorColor`, `anchorHog`) quanh tâm hình học bounding box (`boxCxPx, boxCyPx`). Khi `updateVisualRGB()` chiếu `subjectESKF.bearing()` ra để tìm template trong bán kính 18px rồi nạp `bestX/bestY` (tâm box) trực tiếp vào `subjectESKF.updateMeasurement()`, bộ kiểm chứng thị giác hoặc trượt hoàn toàn (nếu lệch >18px) hoặc kéo tia chủ thể (và kéo theo `worldAimRay` qua `transportAimWithSubjectDelta`) lệch về tâm box.
- Bằng chứng:
```cpp
        const Vec3 devSubjRay = capOptics.unprojectDeviceRay(safeSubjX, safeSubjY);
        worldAimRay = vecNormalize(quatRotate(qCapture, devAimRay));
        initialSubjectWorldRay = vecNormalize(quatRotate(qCapture, devSubjRay));
        subjectESKF.initialize(initialSubjectWorldRay, captureTs);
...
            const float boxCxPx = (clampf(subjBoxX, 0.0f, 0.95f) + safeW * 0.5f) * fW;
            const float boxCyPx = (clampf(subjBoxY, 0.0f, 0.95f) + safeH * 0.5f) * fH;
...
            const bool okFine = extractNormalizedLumaPatch<kFineSide>(rgb160, imgW, imgH, boxCxPx, boxCyPx, patchW, patchH, anchorFine);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Thuat toan neo tia muc tieu trong NativeComposeV2Director.cpp — giu nguyen thuat toan AI Compose 2 theo Luat 2)

### F-079
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Director.cpp:338-343` (và `929-933`, `1248`)
- Mô tả: `SphericalTangentESKF::predict(ts)` ghi đè `lastTimestamp_ = ts` ngay cả khi `ts < lastTimestamp_` (frame camera/Vision có timestamp quá khứ so với nhịp 120Hz `evaluate(nowTs)`), khiến lần `predict` tiếp theo tính `dt` dài hơn thực tế và tích phân vận tốc/hiệp phương sai hai lần trên cùng khoảng thời gian. Tương tự, `updateVisualRGB()` kết thúc bằng `evaluate(frameTs, ...)` với `frameTs` cũ, làm lùi `lastEvalTs`, giật bộ lọc One-Euro về pose quá khứ và làm sai `alignedHoldSec`/`NCV2_ALIGN_READY`.
- Bằng chứng:
```cpp
    void predict(double ts) {
        if (!initialized_) return;
        const double dt = clampd(ts - lastTimestamp_, 0.0, 0.15);
        lastTimestamp_ = ts;
        if (dt <= 1e-5) return;
...
        return evaluate(frameTs, horizonRollErrDeg, horizonSensitive);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 0b36e7f — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-080
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Vision.cpp:68-69`, `98-111`, `613-614`
- Mô tả: `rgbToLab()` chuẩn hóa kênh `labA` và `labB` vào khoảng có dấu `[-1.0, +1.0]` (xanh lá `a* < 0`, xanh dương `b* < 0`), nhưng `IntegralMap::sumPx()` lại cắt `std::max(0.0, D - B - C + A)` ở dòng 110. Mọi vùng màu xanh dương (bầu trời, biển, bóng mát) hoặc xanh lá (cây cối) đều bị `satLabA`/`satLabB` trả về `0.0`, phá hỏng phép đo tương phản `figureGroundDeltaE` (dòng 938) và `figureGroundPop` (dòng 735).
- Bằng chứng:
```cpp
    outA = clampf((500.0f * (fx - fy)) / 128.0f, -1.0f, 1.0f);       // Normalized -1..1
    outB = clampf((200.0f * (fy - fz)) / 128.0f, -1.0f, 1.0f);       // Normalized -1..1
...
        const double D = sat_[static_cast<size_t>(y1) * s + static_cast<size_t>(x1)];
        return std::max(0.0, D - B - C + A);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 714b703 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-081
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeOpticsCore.cpp:307-309` (và `487-489`)
- Mô tả: Cả `noc_uw_render_lanczos3_rgba8_rows()` và `noc_uw_restore_edge_clarity_rgba8_rows()` đều thiếu kiểm tra `srcRowBytes < srcWidth * 4` và `dstRowBytes < dstWidth * 4` (kể cả số âm). Khi nhận stride âm hoặc nhỏ hơn bề rộng hàng, phép `static_cast<size_t>(srcRowBytes)` sẽ wrap-around hoặc ghi tràn bộ đệm gây `EXC_BAD_ACCESS`/memory corruption.
- Bằng chứng:
```cpp
    if (!srcRGBA || !dstRGBA || srcWidth < 4 || srcHeight < 4 || dstWidth < 4 || dstHeight < 4) {
        return;
    }
...
    if (!srcRGBA || !dstRGBA || width < 4 || height < 4) {
        return;
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 5158c96 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-082
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeOpticsCore.cpp:1228-1242` (và `1584-1639`)
- Mô tả: `isConvexConsistentWinding()` trả về `true` khi đầu vào chứa `NaN` vì mọi so sánh `<`, `>`, `==` với `NaN` đều là `false`, trong khi `return firstSign != 0.0f;` đánh giá là `true` khi `firstSign` là `NaN`. Do `clampf()` cũng không chặn `NaN` và `len < 22.0f` ở dòng 1611 cũng là `false`, tọa độ `NaN` lọt thẳng vào `sampleLumaBilinear()` -> `static_cast<int32_t>(NaN)` (UB) -> đọc ngoài biên `luma` gây crash.
- Bằng chứng:
```cpp
static inline bool isConvexConsistentWinding(const QRVec2 q[4]) {
    float firstSign = 0.0f;
    for (int i = 0; i < 4; ++i) {
        ...
        const float c = qrCross(e1, e2);
        if (std::fabs(c) < 1e-2f) return false;
        if (firstSign == 0.0f) {
            firstSign = c;
        } else if ((c > 0.0f) != (firstSign > 0.0f)) {
            return false;
        }
    }
    return firstSign != 0.0f;
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 7c3647b — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-083
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeMainSubjectBridge.swift:129-170`
- Mô tả: `NativeLumaExtractor.extract()` không kiểm tra `dstWidth > 0 && dstHeight > 0` (giá trị âm sẽ crash runtime ở `[UInt8](repeating: 0, count: required)`) và không kiểm tra `CVPixelBufferGetPixelFormatType(pixelBuffer)`. Với video HDR 10-bit (`420YpCbCr10BiPlanar`, vẫn có `planeCount == 2` nhưng plane 0 là 16-bit/pixel), hàm gọi `nmst_downsample_y_plane` (kỳ vọng 8-bit) nên đọc sai toàn bộ ảnh; còn với buffer 1-plane không phải 32BGRA (ví dụ `OneComponent8`), `nmst_downsample_bgra_to_y` thoát im lặng do `stride < srcW * 4` nhưng `extract()` vẫn trả `true` với buffer rác/cũ.
- Bằng chứng:
```swift
        let required = dstWidth * dstHeight
        if dst.count != required {
            dst = [UInt8](repeating: 0, count: required)
        }
...
        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        if planeCount >= 2 {
...
            nmst_downsample_y_plane(base, Int32(srcW), Int32(srcH), Int32(stride), outPtr, Int32(dstWidth), Int32(dstHeight))
            return true
        } else {
            nmst_downsample_bgra_to_y(base, Int32(srcW), Int32(srcH), Int32(stride), outPtr, Int32(dstWidth), Int32(dstHeight))
            return true
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit dc86f75 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-084
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeHorizonLockCore.cpp:38-42` (và `58-63`, `196-273`)
- Mô tả: `wrapPi()` dùng vòng lặp `while (a > kPi) a -= kTwoPi; while (a < -kPi) a += kTwoPi;` sẽ treo vô hạn (infinite loop) nếu đầu vào là `±Inf` và chạy cực lâu với số lớn. Đồng thời `quatNormalize()` không kiểm tra `std::isfinite(n)` và `pushQuaternion()` không chặn `ts` là `NaN`/`Inf`, nên một mẫu hỏng duy nhất sẽ đầu độc vĩnh viễn `fusedRoll`, `unwrappedFusedRoll`, `filteredRoll`, `publishedRoll` thành `NaN`.
- Bằng chứng:
```cpp
inline double wrapPi(double a) {
    while (a > kPi) a -= kTwoPi;
    while (a < -kPi) a += kTwoPi;
    return a;
}
...
inline Quat quatNormalize(Quat q) {
    const double n = std::sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z);
    if (n < 1e-12) return {1.0, 0.0, 0.0, 0.0};
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 65de395 — CHUA BUILD KIEM CHUNG, cho CI checkpoint; commit msg ghi F-085 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-085
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Director.cpp:49-55` (và `204-220`, `521-534`, `805-846`)
- Mô tả: `clampd()`/`clampf()` trả về `NaN` khi đầu vào là `NaN`. Nếu `timestampSec` là `NaN` trong `PoseRingBuffer::push()`, `angularSpeedRadPerSec_` bị đầu độc thành `NaN` vĩnh viễn và phần tử `{NaN, qn}` làm hỏng binary search của `interpolate()`; nếu tọa độ `subjBox*` là `NaN` trong `anchorShot()`, `sampleLumaFromRGB()` ép `static_cast<int>(NaN)` (C++ UB) dẫn tới truy cập ngoài biên mảng `rgb` (`EXC_BAD_ACCESS`).
- Bằng chứng:
```cpp
inline float clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}
...
    const float fx = clampf(x, 0.0f, static_cast<float>(w - 1));
    const float fy = clampf(y, 0.0f, static_cast<float>(h - 1));
    const int x0 = static_cast<int>(fx);
    const int y0 = static_cast<int>(fy);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 1207e17 — CHUA BUILD KIEM CHUNG, cho CI checkpoint; commit msg ghi F-086 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-086
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Vision.cpp:22-28`, `524-528`, `592-618`
- Mô tả: Trong `analyze()`, giá trị `depthGrid[dy * depthSide + dx]` (bản đồ disparity/LiDAR trên iOS rất thường chứa `NaN` ở pixel ngoài tầm đo) chỉ đi qua `clampf(..., 0.0f, 1.0f)` vốn không lọc `NaN`. Một pixel `NaN` duy nhất sẽ lan sang `visualWeight` (phá hỏng `totalWeightSum`, `visualCenterOfMassX/Y`, `visualBalanceScore`) và đầu độc toàn bộ góc dưới-phải của 2D Summed-Area Table `satDepth`/`satWeight`, làm `frameInFrameScore`, `depthSeparation` và mọi `NCV2CropScore` trả về `NaN`.
- Bằng chứng:
```cpp
                if (hasDepth) {
                    const int dx = std::min(depthSide - 1, static_cast<int>(nx * static_cast<float>(depthSide)));
                    const int dy = std::min(depthSide - 1, static_cast<int>(ny * static_cast<float>(depthSide)));
                    depthMap[idx] = clampf(depthGrid[dy * depthSide + dx], 0.0f, 1.0f);
                }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 098a827 — CHUA BUILD KIEM CHUNG, cho CI checkpoint; commit msg ghi F-087 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-087
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeMainSubjectTracker.cpp:32-54` (và `195-219`, `555-562`, `569-591`)
- Mô tả: `clampf()` không chặn `NaN`: nếu `initCx/Cy/W/H` (trong `init()`) hoặc `newCx/Cy/W/H` (trong `assistReanchor()`) là `NaN`, giá trị `NaN` đi thẳng vào `sampleBilinear()` -> `static_cast<int>(NaN)` (UB) -> đọc ngoài biên `img` gây crash. Ngoài ra nếu `ts` là `NaN` trong `updateVisual()`, `occludedSince` bị gán `NaN` khiến `(ts - occludedSince) >= kMaxOcclusionCoastSec` luôn `false`, tracker kẹt vĩnh viễn ở `NMST_STATE_OCCLUDED_COAST`.
- Bằng chứng:
```cpp
inline float sampleBilinear(const uint8_t* img, int w, int h, float x, float y) {
    const float fx = clampf(x, 0.0f, static_cast<float>(w - 1));
    const float fy = clampf(y, 0.0f, static_cast<float>(h - 1));
    const int x0 = static_cast<int>(fx);
    const int y0 = static_cast<int>(fy);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit ac33a26 — CHUA BUILD KIEM CHUNG, cho CI checkpoint; commit msg ghi F-088 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-088
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp:341-346, 401-418, 490, 1232` & `AISmartFramingCamera/Services/NativeVideoMotionBridge.swift:400-455`
- Mô tả: `nvmt_associate_bidirectional` cho phép `detections == nullptr` (và Swift chủ động truyền `nil` khi `detections.isEmpty`), nhưng `runDirectionalPass` vẫn giải tham chiếu `detections[detBegin + localIdx]` nếu `frameDetOffsets` có `detEnd > detBegin` mà không kiểm tra `detections != nullptr`. Đồng thời cả Swift lẫn C++ không truyền `totalDetections` và không kiểm tra `frameDetOffsets` nằm trong `[0, detections.count]` hay đơn điệu tăng — offset âm hoặc vượt biên gây đọc tràn heap trên cả `detections` và `detDescriptors`.
- Bằng chứng:
```cpp
        const int32_t detBegin = frameDetOffsets[fIdx];
        const int32_t detEnd = frameDetOffsets[fIdx + 1];
        const int32_t detCount = std::max<int32_t>(0, detEnd - detBegin);
...
            for (int32_t localIdx = 0; localIdx < detCount; ++localIdx) {
                const NVMTDetection& d = detections[detBegin + localIdx];
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit bbc1b96) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-089
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp:21-27, 1649-1686` & `AISmartFramingCamera/Services/NativeVideoMotionBridge.swift:530-532`
- Mô tả: `clampf` và `clampd` trả nguyên `NaN` khi đầu vào là `NaN` (vì cả hai phép so sánh `<` và `>` đều `false`). Nếu `nvmt_evaluate_camera_path_pchip` nhận `queryTimestamp = NaN` (ví dụ `CMTime.indefinite.seconds`), code lọt vào nhánh binary search -> `evalPCHIP1D` sinh `s = NaN` -> xuất `NaN` cho cả `outCx, outCy, outCropW, outCropH`, khiến `evaluateCameraPathPCHIP` trả về `CGRect` chứa `width = NaN, height = NaN` dễ crash CoreImage/CALayer/AVVideoComposition.
- Bằng chứng:
```cpp
inline double clampd(double v, double lo, double hi) noexcept {
    return v < lo ? lo : (v > hi ? hi : v);
}
```
```cpp
    if (numFrames == 1 || queryTimestamp <= path[0].timestamp) {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 148cc4f — CHUA BUILD KIEM CHUNG, cho CI checkpoint; commit msg ghi F-090 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-090
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NeuralAdaptiveColorEngine.swift:223-224, 398-423`
- Mô tả: `decodeBasisBinary(_:)` dùng `$0.load(fromByteOffset:as: UInt32.self)` và `rawBuf.baseAddress!.advanced(by: 32).assumingMemoryBound(to: UInt16.self)` (và `blendedCubeData` dùng `rawBuf.bindMemory(to: Float32.self)`). `Data` trong Swift (nhất là slice/subdata) không đảm bảo căn lề 4-byte/2-byte; nếu `baseAddress` không thẳng hàng, Swift runtime sẽ **fatalError** (`load from misaligned raw pointer` / `bindMemory` misalignment) ngay lập tức.
- Bằng chứng:
```swift
        let magic = data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self).littleEndian }
...
        data.withUnsafeBytes { rawBuf in
            let f16Ptr = rawBuf.baseAddress!.advanced(by: 32).assumingMemoryBound(to: UInt16.self)
```
```swift
        fullStrengthCubeData.withUnsafeBytes { rawBuf in
            let src = rawBuf.bindMemory(to: Float32.self)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit dc348ca — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-091
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:217-241`
- Mô tả: `SemanticCropRanker.affinities` có 2 lỗi nghiêm trọng: (1) dùng `Float16.self` không bọc `#if arch(arm64)` (trái ngược với `NeuralAdaptiveColorEngine.swift:429` và `OpenWorldSubjectDetector.swift:389`), gây **lỗi biên dịch** trên x86_64 iOS Simulator; (2) đọc `array.dataPointer` tuyến tính `0..<count` bỏ qua `array.strides` — nếu CoreML/ANE trả `MLMultiArray` có stride padding, vector embedding sẽ đọc trúng byte padding rác.
- Bằng chứng:
```swift
        } else if array.dataType == .float16 {
            let ptr = array.dataPointer.bindMemory(to: Float16.self, capacity: count)
            for i in 0..<count {
                let v = Double(ptr[i])
                image[i] = v
                sumSq += v * v
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (SemanticCropRanker trong NeuralSubjectIntelligenceEngine gan bien gioi SHA-256 — can nguoi kiem tra tren iPhone)

### F-092
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:306-335, 412-415, 481-487, 501-538, 1327-1332`
- Mô tả: Trên **mọi mẫu iPhone** (`physicalMemory < 16_000_000_000`), `isMobileSingleModel` luôn `true` khiến `leftS/rightS/topS/botS` luôn rỗng. Do `guard` ở dòng 412 yêu cầu cả 4 map biên phải khác rỗng, hàm trả về sớm với `zoneBonuses = [:]` TRƯỚC khi kịp tính `zoneBonuses["core"]` ở dòng 482 (dù `coreS` đã tốn 1 lần chạy SigLIP ViT ở dòng 308). Hậu quả là `scoreProposalsFromSpatialProfile` (dòng 1328) luôn thoát sớm ở `guard !profile.zoneBonuses.isEmpty` và **vô tác dụng 100% trên mọi iPhone**.
- Bằng chứng:
```swift
        let isMobileSingleModel = ProcessInfo.processInfo.physicalMemory < 16_000_000_000
...
        guard hasRichPrompts && !leftS.isEmpty && !rightS.isEmpty && !topS.isEmpty && !botS.isEmpty else {
            return SpatialSemanticProfile(role: bestRole, avoid: .zero, topIsSky: false,
                                          roleScores: roleScores, fullScores: fullS)
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Che do don mo hinh RAM < 16GB trong NeuralSubjectIntelligenceEngine — doi se tang RAM dang ke tren iPhone)

### F-093
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/OpenWorldSubjectDetector.swift:117-144`
- Mô tả: Trên thiết bị RAM >= 16GB (`canRunConcurrently == true`), nếu `group.wait(timeout:)` hết hạn trước khi 2 tác vụ trên `DispatchQueue.global` hoàn tất, `detect(...)` trả về ngay lập tức mà KHÔNG hủy hoặc chờ 2 tác vụ nền. Cả 2 closure tiếp tục giữ và đọc `CVPixelBuffer`, chạy CoreML/Vision ngoài serial queue và có thể ghi ngược `cachedModel` sau khi caller đã chạy cleanup/release RAM.
- Bằng chứng:
```swift
            let waitSeconds = min(3.5, max(1.0, cancellation.remainingSoftBudget))
            _ = group.wait(timeout: .now() + waitSeconds)
            return results.combined()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Timeout song song tren may >= 16GB RAM trong OpenWorldSubjectDetector — can tai cau truc cancellation token)

### F-094
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/OpenWorldSubjectDetector.swift:385-406`
- Mô tả: `decodeYOLOEOutput` chỉ kiểm tra `array.dataType == .float16` và mặc định mọi kiểu còn lại đều là `.float32` (`bindMemory(to: Float.self, capacity: array.count)`). Nếu CoreML trả `.double` hoặc `.int32` (ví dụ CPU/Simulator fallback), con trỏ bị ép sai kiểu đọc ra dữ liệu rác/NaN. Ngoài ra `capacity: array.count` không tính padding của `rowStride`/`colStride` khi buffer ANE được căn lề.
- Bằng chứng:
```swift
        let rowStride = strides[strides.count - 2]
        let colStride = strides[strides.count - 1]
        let isFloat16 = array.dataType == .float16
        let ptrF32 = isFloat16 ? nil : array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 37bedf8) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-095
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/ProPhotoManualControlsService.swift:542-549` & `621-642`
- Mô tả: `pollLiveHardwareTelemetry()` chạy 5 Hz (mỗi 0.20s) và trên `DispatchQueue.main.async` gán vô điều kiện 11–15 thuộc tính `@Published` (`hardwareLensAperture`, `equivalentFocalLengthMM`, `activeLensDisplayName`, `isAdjusting*`, `isHardwareLowLightBoostActive`, v.v.) kể cả khi giá trị không hề đổi. Mỗi setter `@Published` bắn `objectWillChange.send()`, tạo >55 lần invalidate SwiftUI/giây trên Main Thread.
- Bằng chứng:
```swift
                self.measuredExposureTargetOffset = offset
                self.measuredLiveISO = liveISO
                self.measuredLiveShutterSeconds = liveDur
                self.measuredLiveLensPosition = liveLens
                self.hardwareLensAperture = aperture
                self.equivalentFocalLengthMM = eqFocal
                self.activeLensDisplayName = lensName
                self.isAdjustingExposure = adjustingExp
                self.isAdjustingFocus = adjustingFocus
                self.isAdjustingWhiteBalance = adjustingWB
                self.isHardwareLowLightBoostActive = llbActive
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Toi uu tan suat cap nhat @Published 5Hz cua ProPhotoManualControlsService — anh huong UI Pro HUD)

### F-096
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PhotographicStyleMetalKernel.swift:419-432`
- Mô tả: Trong `process(with:arguments:output:)`, nếu `output.metalCommandBuffer == nil` (CIContext CPU/software) hoặc không tạo được `pipeline`/`encoder`, hàm chỉ `return` im lặng mà không ném lỗi và không ghi gì ra `output`. Core Image hiểu là xử lý thành công và trả ra bộ nhớ rác / khung hình đen hoàn toàn.
- Bằng chứng:
```swift
        guard let commandBuffer = output.metalCommandBuffer,
              let input = inputs?.first,
              let sourceTexture = input.metalTexture,
              let destTexture = output.metalTexture,
              let style = arguments?[styleArgumentKey] as? PhotographicStyleState,
              let pipeline = PhotographicStylePipelineCache.shared.pipeline(for: commandBuffer.device),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return
        }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Fallback CPU cho PhotographicStyleMetalKernel — can test tren iPhone that)

### F-097
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/PhotoboothTimelapseEngine.swift:22-24` & `118-141`
- Mô tả: `PhotoboothTimelapseRecorder.shared` lưu đồng thời tới 120 `CGImage` RGBA chưa nén (460px ngang ≈ 1.1 MB/ảnh) cho MỖI ô ảnh trong `decodedImagesBySlot` (4 ô ≈ 540 MB, 8 ô ≈ 1.1 GB RAM!) cùng với bản nén JPEG ở 18 FPS trong `framesBySlot` (dù exporter không dùng JPEG khi đã có `decodedImagesBySlot`), lại không lắng nghe `UIApplication.didReceiveMemoryWarningNotification` và không gọi `ciContext.clearCaches()`. Rất dễ bị iOS Jetsam giết app vì OOM khi chạy cùng camera + Metal.
- Bằng chứng:
```swift
    private var framesBySlot: [Int: [PhotoboothTimelapseClipFrame]] = [:]
    private var decodedImagesBySlot: [Int: [CGImage]] = [:]
    private var maxFramesPerSlot: Int = 120
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Giam dinh RAM 120 CGImage cua PhotoboothTimelapseRecorder — can doi kien truc luu anh nen va test tren iPhone)

### F-098
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PhotoboothTimelapseEngine.swift:428-460` & `295-344, 807-812`
- Mô tả: Ba lỗi nghiêm trọng khi xuất MP4: (1) Vòng lặp `while !input.isReadyForMoreMediaData` không kiểm tra `writer.status == .writing` — nếu `AVAssetWriter` lỗi/hủy giữa chừng (hết dung lượng, app vào nền khiến H.264 VideoToolbox fail), `isReadyForMoreMediaData` mãi mãi `false` gây treo vô hạn; (2) Giá trị `Bool` trả về của `adaptor.append(...)` bị bỏ qua; (3) Mọi đường `throw`/hủy sau `writer.startWriting()` không gọi `writer.cancelWriting()` và không xóa file tạm `outputURL` (`AlignAI_BoothTimelapse_*.mp4`) gây rò rỉ dung lượng đĩa.
- Bằng chứng:
```swift
        func appendFrame(_ drawBlock: (CGContext) -> Void) async throws {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_500_000)
            }
            ...
            let pts = CMTime(value: frameCursor, timescale: fps)
            adaptor.append(pxBuf, withPresentationTime: pts)
            frameCursor += 1
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit e40323a) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-099
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PhotoDarkroomRenderEngine.swift:56-72`
- Mô tả: Lỗi vòng đời con trỏ không an toàn (dangling pointer UB) trong `PhotoDarkroomHistogram.compute`: Truyền `&raw` trực tiếp vào `CGContext(data: &raw, ...)` chỉ đảm bảo con trỏ tạm hợp lệ trong lúc gọi `init`. `ctx` lưu lại raw pointer sau khi `init` trả về nên `ctx.draw(...)` ghi vào con trỏ đã hết vòng đời theo chuẩn Swift pointer lifetime.
- Bằng chứng:
```swift
        var raw = [UInt8](repeating: 0, count: sampleH * bytesPerRow)
        ...
        guard let ctx = CGContext(
            data: &raw,
            width: sampleW,
            height: sampleH,
            ...
        ) else {
            return .empty
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit f0e0048 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-100
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotoDarkroomRenderEngine.swift:181-188, 922-928, 974, 1035, 1579-1585, 1595-1600`
- Mô tả: Lỗi toán học `CIScreenBlendMode` (`S + D - S*D`) trong không gian làm việc `extendedLinearSRGB` (`RGBAh`): Khi người dùng đẩy Exposure EV dương (`D > 1.0`) kết hợp Halation/Bloom/Starburst (`clampPositive` cho phép tối đa `4.0`, Halation nhân đỏ `1.78` lên tới `7.12`), tích `S*D` vượt `S + D` khiến kết quả hòa trộn bị âm (vd `S=3, D=2 -> -1.0`, kẹp về `0`). Vùng sáng trắng gắt bị thủng thành màu cyan/đen thay vì phát sáng.
- Bằng chứng:
```swift
            .workingColorSpace: linearCS,
            .workingFormat: CIFormat.RGBAh
  ...
        clamp.setValue(CIVector(x: 4, y: 4, z: 4, w: 1), forKey: "inputMaxComponents")
  ...
        guard let screen = CIFilter(name: "CIScreenBlendMode") else { return bottom }
        screen.setValue(top, forKey: kCIInputImageKey)
        screen.setValue(bottom, forKey: kCIInputBackgroundImageKey)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Toan hoc CIScreenBlendMode trong linear HDR cua PhotoDarkroomRenderEngine — doi se thay doi do sang/hieu ung anh)

### F-101
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/PhotoDarkroomRenderEngine.swift:2175-2195`
- Mô tả: `StillPhotoLiftMaskBuilder.buildRoundedCutoutAndContour` cấp phát mới một `CIContext(...)` (tạo Metal command queue & shader cache mới) cho mỗi lần gọi thay vì dùng lại `PhotoDarkroomRenderEngine.shared.ciContext`, đồng thời bỏ qua hoàn toàn hai tham số `padFraction` và `minPadPx`.
- Bằng chứng:
```swift
        _ = padFraction
        _ = minPadPx
        let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
        defer { ciContext.clearCaches() }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 4491369) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-102
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PhotoboothAssetManager.swift:832-885` & `963-968`
- Mô tả: Lỗi vòng đời con trỏ không an toàn (dangling pointer UB) tại cả `floodFillWhiteBackgroundRemoval` và `extractHarmoniousColors`. `CGContext(data: &pixels, ...)` giữ raw pointer vượt quá phạm vi lời gọi `init`; tệ hơn, `floodFillWhiteBackgroundRemoval` còn sửa mảng Swift `pixels[o] = 0` (có thể kích hoạt CoW/tối ưu hóa bỏ qua alias) rồi gọi `ctx.makeImage()` đọc lại từ con trỏ đã hết hạn -> nguy cơ crash `EXC_BAD_ACCESS` hoặc dữ liệu hỏng.
- Bằng chứng:
```swift
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        ...
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        ...
        for i in 0..<(w * h) where bgMask[i] {
            let o = i * 4
            pixels[o] = 0; pixels[o + 1] = 0; pixels[o + 2] = 0; pixels[o + 3] = 0
        }
        guard let outCG = ctx.makeImage() else { return nil }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit f23aed1 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-103
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/PhotoboothAssetManager.swift:12-13, 72-89, 254-323, 343-348, 392-400, 476-484, 516-553, 575-579`
- Mô tả: Lớp `@MainActor` thực hiện hàng loạt I/O đĩa đồng bộ và mã hóa/giải mã ảnh nặng trực tiếp trên Main Thread: `init()` quét `fileExists` đồng bộ 48+ file; `downloadOnlineSticker` giải mã `UIImage(data:)`, tái mã hóa `img.pngData()` (dù CDN đã trả về PNG!), rồi ghi đĩa atomic ngay trên MainActor; `createCutoutStickerFromPhoto`/`generateAISticker`/`generateAIFrameTexture`/`stylizeBoothPhotoWithAI` chạy `pngData()`, `jpegData()`, `resizedJPEGData(maxDim: 1024)`, `base64EncodedString()`, `renderOfflineProceduralFramePaper(600x900)` và ghi file ngay trên Main Thread.
- Bằng chứng:
```swift
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  data.count > 128,
                  let img = UIImage(data: data),
                  let pngData = img.pngData() else {
                return nil
            }
            let dest = onlineCacheDir.appendingPathComponent("\(asset.id).png")
            try? pngData.write(to: dest, options: .atomic)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Chuyen I/O dong bo cua @MainActor PhotoboothAssetManager sang nen — can tai cau truc async/await)

### F-104
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PhotoboothSmartPlacementEngine.swift:194`
- Mô tả: Gọi `Dictionary(uniqueKeysWithValues:)` trên `availableAssets.map { ($0.id, $0) }`. Nếu danh sách đầu vào chứa hai asset trùng `id` (do gộp nguồn hoặc dữ liệu lưu trong UserDefaults), Swift sẽ kích hoạt `fatalError` làm sập app ngay lập tức.
- Bằng chứng:
```swift
        let byID = Dictionary(uniqueKeysWithValues: availableAssets.map { ($0.id, $0) })
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 309ce63 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-105
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PhotographicCompositionModel.swift:52-81, 93-95, 120-156, 265, 322-337`
- Mô tả: `ModelCache.shared` là singleton `@unchecked Sendable` dùng `NSLock` để phân phát cùng một instance `PhotographicCompositionModel` duy nhất, nhưng `assess(...)` không hề có lock bảo vệ các buffer mutable nội bộ (`input: MLMultiArray`, `imageInput: MLMultiArray` ghi bằng raw pointer `dataPointer`, và Dictionary `saliency.bases` bị `removeAll`/ghi mới tại dòng 336-337). Bất kỳ lời gọi đồng thời nào từ 2 thread sẽ gây data race, hỏng dữ liệu inference hoặc crash `EXC_BAD_ACCESS` trên Swift Dictionary/CoreML.
- Bằng chứng:
```swift
    private let saliency = SpectralCompositionSaliency()
    private let input: MLMultiArray
    private let imageInput: MLMultiArray
  ...
        let values = input.dataPointer.assumingMemoryBound(to: Float.self)
  ...
        if bases.count >= 4 { bases.removeAll(keepingCapacity: true) }
        bases[count] = (cosine, sine)
  ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 572ae54 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-106
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/ProVideoManualControlsService.swift:182-190`
- Mô tả: Khi `autoShutter == true` và `autoISO == false`, dòng 184 truyền thẳng `camera.exposureDuration` chưa kiểm tra `.isValid` và chưa kẹp vào `[activeFormat.minExposureDuration, activeFormat.maxExposureDuration]` cho `setExposureModeCustom(duration:iso:)`. Khi vừa đổi format hoặc lúc low-light boost/transition, `camera.exposureDuration` có thể không hợp lệ hoặc ngoài biên -> AVFoundation ném `NSInvalidArgumentException` làm crash app (khác với `ProPhotoManualControlsService` đã kẹp qua `clampedExposureCMTime`).
- Bằng chứng:
```swift
                let targetDuration: CMTime
                if autoShutter {
                    targetDuration = camera.exposureDuration
                } else {
                    let reciprocal = Self.clamp(requestedShutter, lower: 1, upper: 1_000_000, fallback: 60)
                    let requestedDuration = CMTime(seconds: 1 / reciprocal, preferredTimescale: 1_000_000)
                    targetDuration = max(camera.activeFormat.minExposureDuration, min(requestedDuration, camera.activeFormat.maxExposureDuration))
                }
                camera.setExposureModeCustom(duration: targetDuration, iso: targetISO, completionHandler: nil)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 5a242f7 — CHUA BUILD KIEM CHUNG, cho CI checkpoint) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-107
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraSharpFrameSelector.swift:48-55` (và `AISmartFramingCamera/Services/UltraSharpProtocols.swift:105`)
- Mô tả: Hàm public `selectReferenceFrame(from:sharpnessThresholdRatio:)` gọi thẳng `fatalError` nếu mảng `frames` rỗng. Do chữ ký trong `UltraSharpFrameSelectorProtocol` trả về tuple non-optional/non-throwing, bất kỳ caller nào truyền mảng rỗng đều làm crash toàn bộ app.
- Bằng chứng:
```swift
    public func selectReferenceFrame(
        from frames: [UltraSharpFrame],
        sharpnessThresholdRatio: Float = 0.60
    ) -> (reference: UltraSharpFrame, validCandidates: [UltraSharpFrame]) {
        guard !frames.isEmpty else {
            fatalError("selectReferenceFrame: Danh sách frame trống!")
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Doi chu ky ham public selectReferenceFrame trong UltraSharpProtocols/UltraSharpFrameSelector se pha tuong thich protocol)

### F-108
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:176-191`
- Mô tả: `VietOCRCoreMLRecognizer.recognize` ghi thẳng vào `inputArray.dataPointer` với giả định bố cục liền mạch (packed) `planeCount` và `planeCount * 2` mà không kiểm tra `inputArray.strides`. Trên iOS 16+/ANE, `MLMultiArray` thường cấp phát stride có đệm căn lề (chính file này cũng phải xử lý strided padding cho output ở dòng 318-357), dẫn tới ghi sai vị trí kênh/hàng (hỏng tensor đầu vào hoặc ghi tràn bộ nhớ).
- Bằng chứng:
```swift
        let planeCount = Self.imageHeight * bucketW
        let dstFloat = inputArray.dataPointer.assumingMemoryBound(to: Float.self)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<planeCount {
            let v = Float(resizedLuma[i]) * inv255
            dstFloat[i] = v
            dstFloat[planeCount + i] = v
            dstFloat[planeCount * 2 + i] = v
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 2d2ded6) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-109
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:56-62` & `101-151` & `194-208`
- Mô tả: Hai vấn đề nghiêm trọng ở `VietOCRCoreMLRecognizer`: (1) `didReceiveMemoryWarningNotification` đăng ký với `queue: nil` nên gọi `self?.unload()` đồng bộ trên Main Thread và khóa `lock.lock()`, gây block/treo Main Thread nếu luồng OCR nền đang giữ `lock` suốt quá trình load `MLModel` từ đĩa và chạy `model.prediction(from:)`. (2) Trong `ensureLoadedLocked()`, bất kỳ lỗi tạm thời nào khi load CoreML (hết RAM nhất thời, ANE bận, vào nền) đều gán `didFailLoad = true` vĩnh viễn cho cả phiên app.
- Bằng chứng:
```swift
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.unload()
        }
```
```swift
        } catch {
            didFailLoad = true
            return nil
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit d3e703c) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-110
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:10-37` & `377-386`
- Mô tả: `imageFingerprint(displayCG:fullResCG:)` băm địa chỉ con trỏ `ObjectIdentifier(CGImage)` cùng kích thước, trong khi `StillPhotoTextSessionCache` không retain `CGImage`. Khi ảnh cũ bị giải phóng và CoreGraphics tái sử dụng cùng địa chỉ bộ nhớ cho ảnh mới cùng độ phân giải (12MP/48MP), `fingerprint` trùng hệt nhau và cache trả về văn bản OCR sai từ ảnh trước.
- Bằng chứng:
```swift
    public static func imageFingerprint(displayCG: CGImage, fullResCG: CGImage) -> Int {
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(displayCG))
        hasher.combine(ObjectIdentifier(fullResCG))
        hasher.combine(displayCG.width)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Co che fingerprint cache OCR trong StillPhotoTextRecognitionEngine — can test ky truong hop chup lien tuc)

### F-111
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:401-404` & `785-788`
- Mô tả: `Int(round(normalizedTouchPoint.x * CGFloat(w)))` trong `hasLikelyTextNearTouch` và `Int(floor(...))` trong `extractAndRectifyLineFromFullRes` không kiểm tra `.isFinite` trước khi ép sang `Int`. Nếu tọa độ là `NaN` hoặc `Infinity`, Swift sẽ crash ngay bằng runtime trap.
- Bằng chứng:
```swift
        let cx = Int(round(normalizedTouchPoint.x * CGFloat(w)))
        let cy = Int(round(normalizedTouchPoint.y * CGFloat(h)))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit c69b9a7 + 9e1f2ed) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-112
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraSharpCaptureController.swift:299-311` & `331-343`
- Mô tả: Khi `currentCameraService` (biến `weak`) trở thành `nil` giữa chừng, `guard let cameraService = service else { return }` thoát im lặng mà KHÔNG gọi `finishBurst(...)`. Hậu quả: `completion` không bao giờ được gọi (treo UI), `isBurstInFlight` kẹt `true` vĩnh viễn làm mọi lần chụp Ultra Sharp sau đều lỗi `captureAlreadyInProgress`, và toàn bộ mảng frame/closure bị rò rỉ trong singleton.
- Bằng chứng:
```swift
            guard let cameraService = service else { return }
            sessionQueue.async { [weak self] in
                self?.triggerNextPhotoShot(cameraService: cameraService, shotIndex: newCount)
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit e343748) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-113
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraSharpCaptureController.swift:255-344` & `469-479`
- Mô tả: Sau khi kiểm tra `inFlight && !cancelled` ở dòng 263 và giải mã thumbnail/độ nét ngoài lock, `photoOutput` khóa lại ở dòng 299/331 và append thẳng vào `capturedCompressedShots`/`capturedFrames` mà KHÔNG kiểm tra lại `isBurstInFlight && !isCancelled` (hoặc burst generation). Nếu `cancelBurst()` xảy ra trong lúc đang xử lý (và một burst mới đã bắt đầu), frame cũ sẽ bị leak vào mảng hoặc trộn lẫn vào burst mới và kích hoạt thêm `triggerNextPhotoShot` song song.
- Bằng chứng:
```swift
            captureLock.lock()
            self.capturedCompressedShots.append(shot)
            let newCount = self.capturedCompressedShots.count
            let callback = self.onCompressedShotReceived
            let service = self.currentCameraService
            captureLock.unlock()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 8e33e97) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-114
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraSharpCaptureController.swift:144-152`, `182-190`, `207-245`
- Mô tả: Hai lỗi AVFoundation nghiêm trọng: (1) `UltraSharpCaptureController` dùng `sessionQueue` riêng để đọc `captureSession.inputs`/`outputs`, `photoOutput.maxPhotoDimensions` và gọi `photoOutput.capturePhoto` mà không đồng bộ với queue cấu hình của `CameraService` — nếu session đang đổi camera/ProRAW/resolution đồng thời, `capturePhoto` có thể ném `NSInvalidArgumentException` làm crash. (2) Dòng 146, 184, 208 lấy `.first` của tất cả `AVCaptureDeviceInput` mà không lọc `.video`, nên nếu audio input đứng trước sẽ lấy nhầm micro thay vì camera.
- Bằng chứng:
```swift
        guard let photoOutput = cameraService.captureSession.outputs.compactMap({ $0 as? AVCapturePhotoOutput }).first,
              let camera = (cameraService.captureSession.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }).first else {
            finishBurst(error: CameraServiceError.cameraNotReady)
            return
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Hop nhat sessionQueue cua UltraSharpCaptureController voi CameraService.swift — CameraService dang bi khoa bien gioi SHA-256)

### F-115
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/UltraSharpMetalEngine.swift:858-926`
- Mô tả: `makeCGImage(from:)` cấp phát đồng thời `rawBytes` (~48.8MB ở 12MP), `enhanced` (+48.8MB), và tạo bản sao `Data(finalBytes)` (+48.8MB) = ~146.4MB CPU RAM tồn tại song song ngay lúc GPU pool ~195MB vẫn chưa giải phóng, rất dễ gây Jetsam OOM trên máy 4GB RAM (iPhone XS/11). Ngoài ra `makeTexture(from:)` (dòng 355) giữ mọi `CVMetalTexture` trong `retainedCVTextures` vô thời hạn nếu caller quên gọi `releaseTransientResources()`.
- Bằng chứng:
```swift
        var rawBytes = [UInt8](repeating: 0, count: totalBytes)
...
            var enhanced = [UInt8](repeating: 255, count: totalBytes)
...
        guard let provider = CGDataProvider(data: Data(finalBytes) as CFData),
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Toi uu dinh RAM trong UltraSharpMetalEngine.makeCGImage — can test truc tiep chup Ultra Sharp 12MP tren iPhone)

### F-116
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/UltraWideWarpEngine.swift:294`, `345-346`, `392`, `395`
- Mô tả: `applySimulatedUltraWide(to cgImage:)` cấp phát đồng thời 4 buffer ảnh full-resolution (`srcPixels`, `lanczosPixels`, `finalPixels`, và bản copy `Data(finalPixels)`). Với ảnh 48MP (195MB/buffer), đỉnh RAM đạt ~780MB (và ~195MB cho 12MP), cực dễ bị iOS Jetsam kill; thêm nữa khi `factor >= 0.999` (chỉ horizon), `finalPixels` vẫn cấp phát đủ `totalBytes` ở dòng 346 rồi bị ghi đè bỏ đi ngay ở dòng 392.
- Bằng chứng:
```swift
        var lanczosPixels = [UInt8](repeating: 0, count: totalBytes)
        var finalPixels = [UInt8](repeating: 0, count: totalBytes)
...
        } else {
            finalPixels = lanczosPixels
        }

        let outData = Data(finalPixels)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Toi uu 4 buffer full-res trong UltraWideWarpEngine — can test chup 0.5x gia lap tren iPhone that)

### F-117
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraWideWarpEngine.swift:15-17`, `186-223`, `269`, `418-421`
- Mô tả: `applySimulatedUltraWide(to: CIImage)` trả về `CIImage(mtlTexture: outTex)` lười (lazy) gắn trực tiếp vào 1 trong 2 texture ping-pong dùng chung trên singleton `shared` (dùng chung cho cả `.live` và `.photo`), rồi mở `textureLock`. Nếu caller chưa render xong `CIImage` đó trước khi 2 lời gọi tiếp theo xoay vòng slot (hoặc trong `processToPixelBuffer` dòng 420), GPU sẽ ghi đè `outTex` trong lúc Core Image đang đọc, gây data race / xé hình / hỏng khung video.
- Bằng chứng:
```swift
        usePingSlot.toggle()
...
        cmdBuffer.commit()
        cmdBuffer.waitUntilCompleted()

        return CIImage(mtlTexture: outTex, options: [.colorSpace: colorSpace]) ?? workingImage
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Texture ring pool cua UltraWideWarpEngine khi tra ve CIImage luoi — can test GPU tren iPhone that)

### F-118
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/UltraWideWarpEngine.swift:292-317`
- Mô tả: `srcPixels` được vẽ bằng `bitmapInfo = byteOrder32Big | premultipliedLast` (định dạng **RGBA8**), nhưng dòng 316 lại truyền thẳng vào `noc_uw_analyze_scene_bgra` (đọc kênh theo thứ tự **BGRA**), làm tráo đổi kênh Đỏ và Xanh dương khi tính luma phân tích đường kiến trúc.
- Bằng chứng:
```swift
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
...
            return noc_uw_analyze_scene_bgra(ptr, Int32(width), Int32(height), Int32(rowBytes))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Thu tu kenh mau RGBA/BGRA trong UltraWideWarpEngine — doi ma khong test tren iPhone co the lam sai mau canh)

### F-119
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/SmartSceneExposureEngine.swift:83-103`
- Mô tả: Trong `estimateSceneLuminance(from:)`, nhánh `else if let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer)` không kiểm tra `format == kCVPixelFormatType_32BGRA` hay `bytesPerRow >= width * 4` (khác với `sampleLumaMetrics` ở dòng 314). Nếu nhận buffer 10-bit YUV (`420YpCbCr10BiPlanarVideoRange`) hoặc 1-channel, hàm C++ `ntc_estimate_scene_luminance(..., false)` sẽ đọc 4 byte/pixel như BGRA dẫn tới đọc tràn bộ nhớ (OOB) / crash.
- Bằng chứng:
```swift
        } else if let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
            return ntc_estimate_scene_luminance(ptr, Int32(width), Int32(height), Int32(bytesPerRow), false)
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 82fc1f0) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-120
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/TrackingPerformanceMonitor.swift:104` & `152`
- Mô tả: `TrackingPerformanceMonitor` là `@unchecked Sendable`, nhưng thuộc tính `public var onSnapshotUpdated` không được bảo vệ bởi `stateLock` khi ghi từ Main Thread, trong khi lại được đọc trên `videoDataQueue` ở dòng 152. Đây là data race trên closure ARC có thể gây crash `EXC_BAD_ACCESS`.
- Bằng chứng:
```swift
    public var onSnapshotUpdated: ((TrackingPerfSnapshot) -> Void)?
...
            if now - lastPublishTime >= 0.25 {
                lastPublishTime = now
                snapshotToEmit = buildSnapshotUnlocked()
                callback = onSnapshotUpdated
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 0b1c777) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-121
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UnifiedMetalColorEngine.swift:1467-1512`
- Mô tả: `evaluateOrganicLightLeak` gọi `pow(x, 2.0f)` trên 7 biểu thức có `x < 0` (vd. `(uv.y - 0.44f) / 0.46f` âm trên 44% phần trên ảnh). Theo đặc tả MSL §6.2, `pow(x, y)` với `x < 0` là Undefined Behavior và có thể sinh `NaN` trên GPU Apple (`exp2(y * log2(x))`), kích hoạt nhánh `!all(isfinite(srgb))` ở dòng 1879 khiến nửa khung hình mất sạch toàn bộ color grading/LUT/WB và bị trả về `srcSRGB` gốc.
- Bằng chứng:
```metal
float vBand = exp(-pow((uv.y - 0.44f) / 0.46f, 2.0f));
float hotCore = smoothstep(0.80f, 1.02f, uv.x + w1 * 0.6f) * exp(-pow((uv.y - 0.36f) / 0.30f, 2.0f));
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit f4cc002 — CHUA BUILD KIEM CHUNG, cho CI checkpoint; luu y commit message ghi F-120 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-122
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/UnifiedMetalColorEngine.swift:556-608` (và `654-717`)
- Mô tả: Các `CVMetalTexture` (`outYRef`, `outUVRef`, `outBGRARef`, `yTexRef`, `uvTexRef`, `bgraRef`) bị ARC giải phóng ngay khi hàm `encodeVideoFrame` / `encodeFrameToTexture` return, TRƯỚC khi `commandBuffer` hoàn thành trên GPU. Điều này làm rơi sớm retain lên `CVPixelBuffer` (cho phép `CVPixelBufferPool` tái sử dụng cùng `IOSurface` cho frame sau trong lúc GPU đang đọc/ghi gây rách/hỏng frame); đồng thời `textureCache`/`videoTextureCache` trên class `@unchecked Sendable` không có lock đồng bộ khi gọi `flushCaches()`/`flushVideoCaches()`.
- Bằng chứng:
```swift
guard sY == kCVReturnSuccess, sUV == kCVReturnSuccess,
      let yRef = yTexRef, let uvRef = uvTexRef,
      let texY = CVMetalTextureGetTexture(yRef),
      let texUV = CVMetalTextureGetTexture(uvRef),
      let encoder = commandBuffer.makeComputeCommandEncoder() else {
    return false
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit f5aecfa — CHUA BUILD KIEM CHUNG, cho CI checkpoint; luu y commit message ghi F-121 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-123
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/UnifiedMetalColorEngine.swift:747-946`
- Mô tả: `renderStillCGImage` giữ đồng thời quá nhiều bản sao toàn độ phân giải: trên ảnh 48MP (~195MB/ảnh), `rawBytes` + `inTex` + `outTex` + `outBytes` + `Data(outBytes)` (copy thêm 195MB) tốn ~975MB, và khi chụp `.cpm35` cấp phát thêm `tempFull`/`blur1Tex`/`tempQ`/`blur2Tex` (~414MB, lại không đặt `.private`) nâng đỉnh RAM lên ~1.39GB, rất dễ bị iOS Jetsam OOM kill. Ngoài ra dòng 915 không kiểm tra `cmdBuf.status == .completed`, nên nếu GPU lỗi/timeout sẽ đọc rác hoặc ảnh đen từ `outTex.getBytes` làm kết quả chụp.
- Bằng chứng:
```swift
cmdBuf.commit()
cmdBuf.waitUntilCompleted()

var outBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
outBytes.withUnsafeMutableBytes { buf in
    if let ptr = buf.baseAddress {
        outTex.getBytes(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Giam dinh RAM 48MP trong UnifiedMetalColorEngine.renderStillCGImage — can test truc tiep chup 48MP tren iPhone)

### F-124
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/VideoInfoFrameCompositor.swift:54-56` (và `82-93`)
- Mô tả: `VideoFrameMetadata.cacheKey` luôn nối `timecode` cho MỌI style, kể cả `.cinemaBottomBar` và `.galleryMatteFrame` vốn không hề hiển thị `timecode`. Khi `timecode` đổi theo từng frame/giây, cache miss liên tục ép `UIGraphicsImageRenderer` cấp phát và vẽ lại bitmap toàn khung 4K (~33MB/lần) trên CPU.
- Bằng chứng:
```swift
public var cacheKey: String {
    "\(deviceName)|\(lensDescription)|\(focalLengthMM)|\(aperture)|\(shutterSpeed)|\(iso)|\(fps)|\(resolutionTag)|\(lutName)|\(dateString)|\(timecode)"
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit a37df70 — CHUA BUILD KIEM CHUNG, cho CI checkpoint; luu y commit message ghi F-123 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-125
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/VideoInfoFrameCompositor.swift:119-121` (và `167`, `176`, `184`, `219`, `226-228`, `267`, `275-276`)
- Mô tả: `VideoInfoFrameCompositor` (`@unchecked Sendable`) chạy trên background queue xử lý video nhưng gọi `String.draw(at:withAttributes:)` và `String.size(withAttributes:)` của UIKit/TextKit ngoài Main Thread — API không thread-safe, gây cảnh báo Main Thread Checker và có thể crash TextKit khi ghi/export video.
- Bằng chứng:
```swift
let rightSize = rightString.size(withAttributes: rightAttrs)
...
rightString.draw(at: CGPoint(x: rightX, y: textY), withAttributes: rightAttrs)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Thay UIKit String.draw tren background queue bang CoreText trong VideoInfoFrameCompositor — doi font/bo cuc khung video, can test thuc te)

### F-126
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/VideoMotionTrackingEngine.swift:418-501` (và `80-125`)
- Mô tả: `buildTrackGraphSinglePassNV12` (và `detectSubjects`) đẩy toàn bộ vòng lặp giải mã `AVAssetReader` + YOLO + Vision + C++20 vào `await Task.detached { ... }.value`. `Task.detached` không kế thừa cancellation từ Task cha, nên `if Task.isCancelled` tại dòng 499 luôn là `false` — người dùng bấm Hủy vẫn không dừng được tiến trình tracking, tiếp tục ngốn CPU/ANE/RAM và giữ `UIBackgroundTask` tới hết video.
- Bằng chứng:
```swift
return try await Task.detached(priority: .userInitiated) { [self] () throws -> CachedVideoTrackGraph in
...
    while true {
        if Task.isCancelled {
            throw MotionTrackError.cancelled
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Ho tro huy giua chung trong VideoMotionTrackingEngine — can tai cau truc luong Task/cancellation va test video dai)

### F-127
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/VideoMotionTrackingEngine.swift:1218-1221`
- Mô tả: `makeCompactNV12Buffer(from:)` cấp phát một `CIContext(options:)` mới trên mỗi lần gọi `detectSubjects` (chạy lặp lại khi tua timeline và chọn đối tượng), trong khi class đã định nghĩa sẵn `Self.previewGPUContext` tĩnh ở dòng 24-36.
- Bằng chứng:
```swift
let ciImage = CIImage(cgImage: cgImage)
let ctx = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
ctx.render(ciImage, to: outBuffer)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 8cff0e0 — CHUA BUILD KIEM CHUNG, cho CI checkpoint; luu y commit message ghi F-126 do lech 1 so) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-128
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ZoomTransitionController.swift:442-453` (và `753-769`)
- Mô tả: Lỗi state machine khi đang tái cấu hình camera (`isReconfiguring == true`): `requestZoom` chỉ chặn `isReconfiguring` cho `.auto`, còn `.manual`/`.pinchContinuous` vẫn chạy và bật `isTransitioning = true`; sau đó `endCameraReconfiguration` khôi phục `currentDisplayZoom` từ `preservedDisplayZoomDuringReconfig` cũ nhưng KHÔNG đặt lại `isTransitioning = false`, khiến tick `step(at:)` tiếp theo lập tức kéo zoom trở về ramp cũ.
- Bằng chứng:
```swift
let desired = overrideDisplayZoom ?? preservedDisplayZoomDuringReconfig
config = newConfig
isReconfiguring = false
...
currentDisplayZoom = restoredDisplay
targetDisplayZoom = restoredDisplay
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (State machine isReconfiguring cua ZoomTransitionController — giu nguyen hanh vi zoom theo Luat 2)

### F-129
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ZoomTransitionController.swift:598-599` (và `149`, `675-682`)
- Mô tả: Hai lỗi giật hình với Simulated Ultra-Wide (< 1.0x): (1) Khi bắt đầu smooth ramp, dòng 598-599 lập tức đặt `isSimulatedUltraWideActive` và `simulatedUltraWideFactor` theo ĐÍCH CUỐI `clamped` thay vì `currentDisplayZoom`, gây nhảy 1 frame về 0.5x (hoặc tắt warp về 1.0x) trước khi `step(at:)` kéo ngược về điểm đầu; (2) Khi user đang ở 0.5x giả lập và `.auto` ramp mượt lên >= 1.0x, `step(at:)` gọi `usesSimulatedUltraWide(..., source: .auto, ...)` luôn trả `false` (dòng 149), làm warp 0.5x tắt phụt ngay lập tức thay vì mở rộng mượt.
- Bằng chứng:
```swift
isSimulatedUltraWideActive = simUW
simulatedUltraWideFactor = simUW ? clamped : 1.0
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Ramp Simulated Ultra-Wide < 1.0x cua ZoomTransitionController — giu nguyen hanh vi zoom theo Luat 2)

### F-130
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:1465-1495` (liên quan `1548-1553`, `1666-1680`, `2778-2799`, `4527-4570`)
- Mô tả: `photoboothSlots` giữ tối đa 6 ảnh `CGImage` độ phân giải đầy đủ (12MP/48MP từ `item.processedImage`), nhưng khi thoát Photobooth (`isPhotoboothModeActive = false` / `exitPhotoboothMode()`), khi nhận cảnh báo RAM (`handleSystemMemoryWarning()`) hoặc lúc ngủ đông sâu (`flushCachesForFreeze(.allIncludingEditors)`), `photoboothSlots` không bao giờ được giải phóng (và `PhotoboothTimelapseRecorder.shared.resetAll()` cũng bị bỏ qua khi quay lại vì `photoboothFilledCount > 0`). Hàng trăm MB bitmap bị giữ lâu dài trong RAM ngay cả khi dùng chế độ Camera thường, làm tăng cao nguy cơ Jetsam kill trên iPhone.
- Bằng chứng:
```swift
            } else {
                cancelPhotoboothSequence()
                isPhotoboothLiveFramePickerOpen = false
            }
```
```swift
        photoboothSlots[idx] = PhotoboothSlotPhoto(image: item.processedImage, isMirrored: false)
        // Release full-res rawImage + processedImage holder so Photobooth does not retain duplicate 12MP/48MP CGImages
        latestCapturedPhoto = nil
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Quan ly RAM photoboothSlots trong CameraViewModel — can quyet dinh giu hay xoa phien Photobooth khi thoat)

### F-131
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:1601-1639`
- Mô tả: `startPhotoboothCaptureOrSequence()` có race condition hủy Task và lỗi kẹt cờ: hai lời gọi `try? await Task.sleep(...)` ở dòng 1625 và 1631 nuốt `CancellationError`, sau vòng `while` lại không có `guard !Task.isCancelled else { return }` trước dòng 1633. Nếu người dùng hủy rồi bấm chạy chuỗi Photobooth mới ngay lập tức, task cũ tỉnh dậy sẽ gán `self.isPhotoboothSequenceRunning = false` và `self.photoboothCountdownRemaining = 0`, phá hỏng phiên mới; đồng thời khi chờ chụp bị timeout `4000ms` (dòng 1624), `isAwaitingPhotoboothShot` không được reset về `false`.
- Bằng chứng:
```swift
                while self.isAwaitingPhotoboothShot && waitedMs < 4000 && !Task.isCancelled && self.isPhotoboothSequenceRunning {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    waitedMs += 100
                }
                if self.photoboothFilledCount >= self.photoboothStripConfig.layout.slotCount {
                    break
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
            self.isPhotoboothSequenceRunning = false
            self.photoboothCountdownRemaining = 0
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 5db5dd0) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-132
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:5137-5194`
- Mô tả: `performUltraSharpPhotoCapture()` và `cancelUltraSharpCapture()` hoàn toàn thiếu bộ đếm thế hệ (`generation` / `requestID`). Sau khi hủy (kể cả tự hủy khi Deep Freeze ở dòng 4421), các `progressHandler` Task đã xếp hàng trước đó vẫn gán lại `ultraSharpProgressString = info.message` (làm kẹt banner và giữ cờ `.capturingPhoto` ở `currentFreezeActiveWork()` dòng 4321, cản trở Deep Freeze); `completion` cũ cũng ghi đè `isShutterPressing`, `aiSessionState`, `captureProcessingSettings` hoặc lưu luôn ảnh đã hủy. Ngoài ra `cancelUltraSharpCapture()` quên đặt `captureProcessingSettings = nil` và dòng 5166 hardcode `shutterSpeed: 0.01`.
- Bằng chứng:
```swift
            progressHandler: { [weak self] info in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.ultraSharpProgressPercentage = info.percentage
                    self.ultraSharpProgressString = info.message
                }
            },
            completion: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.ultraSharpProgressString = nil
                    self.ultraSharpProgressPercentage = 0.0
                    self.isShutterPressing = false
                    self.aiSessionState = .idle
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit a314891) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-133
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:1781-1792`
- Mô tả: `savePhotoboothStripToLibrary` chạy trên `@MainActor` nhưng thực hiện đồng bộ toàn bộ bước render dải ảnh 300 DPI (`renderFinalPhotoboothStrip()`) và nén ảnh HEIF/JPEG (`encodeRenderedPhoto` / `jpegData(compressionQuality: 0.96)`) ngay trên Main Thread, gây đơ cứng giao diện trong lúc lưu.
- Bằng chứng:
```swift
    public func savePhotoboothStripToLibrary(completion: @escaping (Bool) -> Void) {
        guard let stripCG = renderFinalPhotoboothStrip() else {
            completion(false)
            return
        }
        let uiImg = UIImage(cgImage: stripCG)
        let heifData = Self.encodeRenderedPhoto(stripCG, sourceData: nil, format: .heif)
        guard let outputData = heifData ?? uiImg.jpegData(compressionQuality: 0.96) else {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Chuyen render dai anh Photobooth 300 DPI ra khoi MainActor — PhotoboothStripRenderer hien dang gan @MainActor)

### F-134
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:3531-3631`
- Mô tả: `startAIComposeV2Session()` có 2 lỗi lớn: (1) giữ tham chiếu mạnh tới `CVPixelBuffer` trực tiếp từ buffer pool của `AVCaptureVideoDataOutput` (`pbBox`) xuyên suốt request mạng Cloud (`await AIComposeV2CloudAdvisor.shared.analyze(...)`, có thể kéo dài nhiều giây), gây nguy cơ cạn pool IOSurface/drop frame nếu mạng chậm hoặc gọi lặp lại; (2) gọi `selectCaptureMode(.photo)` / `isWindowedZoomActive = false` (chuyển mode/zoom bất đồng bộ) nhưng dòng 3536 và 3554 lại lấy ngay `pixelBuffer` và `captureOptics` cũ trước khi phần cứng chuyển xong, làm lệch hệ quy chiếu 3D/FOV khi neo session.
- Bằng chứng:
```swift
        if captureMode.isVideo { selectCaptureMode(.photo) }
        if isWindowedZoomActive { isWindowedZoomActive = false }
        let isOperational = isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning
        guard isOperational, recordingState == .idle else { return }

        guard let pixelBuffer = frameProcessor.latestPixelBufferSnapshot() else { return }
```
```swift
        let pbBox = AIComposeV2PixelBufferBox(pixelBuffer)

        aiComposeV2Task = Task.detached(priority: .userInitiated) { [weak self] in
            var result: AIComposeV2Result? = nil

            // Dedicated Cloud AI Compose 2 path (falls back seamlessly to on-device if offline/error)
            if shouldTryCloud {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Copy/giai phong CVPixelBuffer trong startAIComposeV2Session — can test ky hieu nang & RAM AI Compose 2 tren iPhone)

### F-135
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:4346-4364` (và `4499-4505`)
- Mô tả: Hai lỗi trong trình điều phối Camera Freeze: (1) `scheduleFreezeEscalationIfNeeded` đặt `isApplyingFreezeDecision = true` rồi gọi `applyFreezeDecision(decision)` nhưng thiếu vòng lặp `repeat { ... } while needsFreezeReevaluation` như `updateCameraHibernationState()` (dòng 4335-4343), nên mọi thay đổi trạng thái phát sinh trong quá trình leo thang lên DeepFreeze (`wantsVideoRecording = false`, `cancelUltraSharpCapture()`, `isShowingQRMultiListSheet = false`) đặt `needsFreezeReevaluation = true` rồi bị bỏ rơi hoàn toàn; (2) nhánh retry `resumeFromDeepFreeze` (dòng 4499) không kiểm tra `epoch` nên callback trễ từ retry cũ có thể ghi đè `isCameraReady` của epoch mới.
- Bằng chứng:
```swift
            if self.isApplyingFreezeDecision {
                self.needsFreezeReevaluation = true
                return
            }
            self.isApplyingFreezeDecision = true
            defer { self.isApplyingFreezeDecision = false }
            let decision = self.freezeStateMachine.handleEscalationTimerFired(now: CACurrentMediaTime())
            self.applyFreezeDecision(decision)
        }
```
```swift
                            self.cameraService.resumeFromDeepFreeze(epoch: self.freezeStateMachine.epoch) { [weak self] retryRunning in
                                guard let self, self.cameraFreezeTier == .active else { return }
                                self.isCameraReady = retryRunning
                                if retryRunning { self.applyPendingCaptureModeIfPossible() }
                            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Vong lap danh gia lai DeepFreeze trong CameraViewModel — lien quan chu ky ngu dong camera, can test tren iPhone that)

### F-136
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:4858-4962` (so với `2025-2078`, `2574-2589`, `5021-5023`)
- Mô tả: Trong `CameraViewModel.init()`, `didSet` không chạy khi gán thuộc tính; dù cuối `init()` đã chủ động đẩy `VideoCodec`, `VideoFormatOption`, `FlashMode` xuống `cameraService`, nhiều thiết lập khôi phục từ `UserDefaults` bị quên đồng bộ: `isHorizonLockEnabled` thiếu gán `cameraService.isHorizonLockActive` và `EffectVideoAssetRecorder.shared.isHorizonLock` (mở lại app video ghi ra mất Horizon Lock); `captureMode` thiếu đồng bộ `windowedZoomAspectRatio` và `MechanicalShutterEngine.shared.isVideoCaptureMode`; `viewfinderGridStyle`/`activeGuideline` thiếu đồng bộ `isManualGridVisible`; ngoài ra `selectedPhotoFormat` (`.dng`) và `isLivePhotoEnabled` cũng không gọi `cameraService.setPhotoFormatWantsDNG` / `setLivePhotoCaptureEnabled` trong `init()` (nếu `CameraService` không tự đọc UserDefaults thì UI và phần cứng lệch nhau ngay khi mở app).
- Bằng chứng:
```swift
        if let photoFormatRaw = defaults.string(forKey: "selectedPhotoFormat"), let photoFormat = PhotoSaveFormat(rawValue: photoFormatRaw) {
            let migrated = photoFormat.normalizedForCapture
            self.selectedPhotoFormat = migrated
```
```swift
        if defaults.object(forKey: "isHorizonLockEnabled") != nil {
            self.isHorizonLockEnabled = defaults.bool(forKey: "isHorizonLockEnabled")
            DeviceMotionService.shared.setHorizonTrackingActive(self.isHorizonLockEnabled)
            if self.isHorizonLockEnabled {
                HorizonLock360Engine.shared.setEnabled(true, useConstant360Scale: false)
            }
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Dong bo gia tri khoi tao UserDefaults trong CameraViewModel.init voi CameraService — can kiem tra tranh thay doi cau hinh mac dinh)

### F-137
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:6833-6863` (tương tác với `7735-7736`)
- Mô tả: Khác với `acceptLocalPlan` (dòng 7629, 7662), `handleGeminiResponse` chiếu `worldRay` sang `liveAim = proj.point` mà không kiểm tra `proj.isInFront` và không kẹp vào `[0, 1]`. Nếu người dùng hơi lia máy trong 1–5 giây chờ Cloud AI khiến `liveAim` lệch ra ngoài `[0, 1]`, `pinTargetAndStartMotion` lập tức `return` ở guard dòng 7735, sau đó dòng 6862 xóa `cloudTrackingSource = nil`, bỏ mặc `aiSessionState` treo mãi ở `.analyzing`.
- Bằng chứng:
```swift
6841:                 let proj = currentFrame.calibration.project(deviceRay: currentPose.inverse.act(worldRay))
6842:                 if proj.point.x.isFinite, proj.point.y.isFinite {
6843:                     liveAim = proj.point
6844:                 }
...
6848:         pinTargetAndStartMotion(
6849:             at: liveAim,
...
7735:         guard target.x.isFinite, target.y.isFinite,
7736:               (0...1).contains(target.x), (0...1).contains(target.y) else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit eb9449e) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-138
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:5931-6010`
- Mô tả: Khi lần chuyển chế độ #1 đã bật `isModeTransitionInFlight = true` và `isModeTransitionVeilVisible = true`, nếu `selectCaptureMode` được gọi lại trong lúc `!operational` hoặc `isShutterPressing`/`recordingState != .idle`, hàm tăng `modeTransitionGeneration &+= 1` rồi `return` sớm mà không hạ 2 cờ trên. Completion của lần #1 khi về sẽ bị bỏ qua do lệch `generation` (dòng 5968), làm `isModeTransitionInFlight` và màn che đen bị kẹt vĩnh viễn và khóa luôn `applyPendingCaptureModeIfPossible()` (dòng 6008).
- Bằng chứng:
```swift
5932:         modeTransitionGeneration &+= 1
5933:         let generation = modeTransitionGeneration
5934:         pendingCaptureMode = mode
5935:         if isShutterPressing || recordingState != .idle || wantsVideoRecording { ... return }
5942:         let operational = isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning
5943:         if !operational { return }
...
5968:                 guard let self, self.modeTransitionGeneration == generation else { return }
5969:                 self.isModeTransitionInFlight = false
...
6008:               !isModeTransitionInFlight, let mode = pendingCaptureMode else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 1db1b87) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-139
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:6157-6190`
- Mô tả: (1) Guard `guard isOperational, recordingState == .idle else { return }` nằm tận dòng 6189, sau khi dòng 6157 đã gọi `selectCaptureMode(.photo)` (làm dừng quay video) và dòng 6158 đã ép `isShutterPressing = false`. (2) Hàm không chặn `aiSessionState == .capturing` / `isShutterPressing`, mà cố tình xóa `isShutterPressing = false` và gọi `cancelAISessionInternal` ngay giữa lúc đang chụp ảnh. (3) Khi đang ở chế độ video, `selectCaptureMode(.photo)` chạy bất đồng bộ nhưng `startAISession()` vẫn chạy tiếp ngay lập tức trên khung hình 16:9 video và trạng thái `captureMode.isVideo == true`.
- Bằng chứng:
```swift
6157:         if captureMode.isVideo { selectCaptureMode(.photo) }
6158:         if isShutterPressing { isShutterPressing = false }
6159:         if aiSessionState != .idle && aiSessionState != .done {
6160:             cancelAISessionInternal(restarting: true)
6161:         }
...
6188:         let isOperational = isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning
6189:         guard isOperational, recordingState == .idle else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Thu tu guard trong ham bat/tat che do CameraViewModel — can test chuyen doi che do tren iPhone that)

### F-140
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:5815-5845` (khai báo `@Published` tại `3054-3055`, `4715`)
- Mô tả: Dù dòng 5821 & 5824 đã so sánh trùng lặp cho `liveISO`/`liveShutterSpeed`, nhưng dòng 5817–5818 vẫn gán vô điều kiện mỗi nhịp telemetry vào 2 thuộc tính `@Published` là `currentLiveISO` và `currentLiveExposureDuration` trực tiếp trên `CameraViewModel`. Tương tự, `audioLevels` (dòng 5844) cũng là `@Published` trên `CameraViewModel`. Điều này phát `objectWillChange` liên tục làm SwiftUI re-diff toàn bộ `CameraMainView`.
- Bằng chứng:
```swift
5815:         cameraService.onLiveCameraStatsUpdated = { [weak self] stats in
5816:             guard let self = self, !self.isShowingSettings else { return }
5817:             self.currentLiveISO = stats.iso
5818:             self.currentLiveExposureDuration = stats.exposureDurationSeconds
...
5842:         cameraService.onAudioLevelsUpdated = { [weak self] left, right in
5843:             guard let self = self, self.showAudioLevelMeter, !self.isCameraHibernating else { return }
5844:             self.audioLevels = (left, right)
5845:         }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Giam tan suat @Published telemetry trong CameraViewModel — can tach ObservableObject con, pham vi kien truc lon)

### F-141
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:109-123`
- Mô tả: Dùng `ForEach(0..<viewModel.localSuggestionRects.count, id: \.self)` rồi subscript trực tiếp `viewModel.localSuggestionRects[index]` kết hợp `.animation(.interpolatingSpring(...), value: rect)`. Khi mảng `localSuggestionRects` co lại lúc đang transition/animate, SwiftUI có thể gọi closure với `index` cũ vượt quá `count`, gây crash `Fatal error: Index out of range`.
- Bằng chứng:
```swift
    if case .analyzing = viewModel.aiSessionState {
        ForEach(0..<viewModel.localSuggestionRects.count, id: \.self) { index in
            let sourceRect = viewModel.localSuggestionRects[index]
            if !viewModel.localSuggestionRects.prefix(index).contains(sourceRect),
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 4c4489f) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-142
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:308-319`
- Mô tả: Cử chỉ kéo tâm mục tiêu (`DragGesture`) kiểm tra khoảng cách từ `val.startLocation` (cố định từ lúc đặt tay) tới `currentScreen` (vị trí target MỚI sau khi bị `adjustTargetPoint` dịch chuyển) trên MỌI callback `.onChanged`. Ngay khi người dùng kéo tâm đi quá `44pt` khỏi vị trí bắt đầu, `dist <= 44` lập tức thành `false` và tâm ngắm bị đóng băng, không kéo tiếp được nữa.
- Bằng chứng:
```swift
    DragGesture(minimumDistance: 8)
        .onChanged { val in
            guard viewModel.showTargetCircle, !viewModel.captureMode.isVideo, let targetPoint = viewModel.currentTargetPoint else { return }
            let currentScreen = convertBufferPointToScreen(targetPoint, in: size)
            let dist = hypot(val.startLocation.x - currentScreen.x, val.startLocation.y - currentScreen.y)
            if dist <= 44 {
                let newNorm = convertScreenPointToBuffer(val.location, in: size)
                viewModel.adjustTargetPoint(to: newNorm)
            }
        }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 2dc061a) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-143
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:335-361` (và `CameraPreviewView.swift:15-18,100-140`)
- Mô tả: Có **2 bộ pinch-to-zoom song song trùng lặp** cùng gọi `beginVideoAwareManualZoomGesture` / `setVideoAwareZoomContinuous` / `finishVideoAwareZoomGesture`: một bằng SwiftUI `MagnificationGesture` trên `ARFramingOverlayView` và một bằng UIKit `UIPinchGestureRecognizer` (`cancelsTouchesInView = false`, `shouldRecognizeSimultaneouslyWith = true`) trên `PreviewContainerView` ngay bên dưới. Cả hai có thể cùng kích hoạt đồng thời với 2 mốc `pinchBaseZoom` và `initialZoom` khác nhau, gây giật zoom hoặc lệch trạng thái gesture.
- Bằng chứng:
```swift
    .simultaneousGesture(
        MagnificationGesture()
            .onChanged { scale in
                guard !viewModel.isWindowedZoomActive else { return }
                if !isPinching {
                    isPinching = true
                    pinchBaseZoom = viewModel.displayZoom
                    viewModel.beginVideoAwareManualZoomGesture()
                }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Trung lap 2 bo pinch-to-zoom giua ARFramingOverlayView va CameraPreviewView — can test cam giac zoom 2 ngon tren iPhone that)

### F-144
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/CameraControlsView.swift:107-109,592-600`
- Mô tả: `CustomAppIconView.body` và `AIViewfinderButton.body` gọi `UIImage(named:) ?? UIImage(contentsOfFile: Bundle.main.path(forResource:ofType:) ?? "")` ngay trong `body` trên Main Thread. Vì `AIViewfinderButton` và `GalleryThumbnailButton` observe toàn bộ `CameraViewModel`, mỗi cập nhật tần số cao của VM (ISO, audioLevels, timer...) đều lặp lại tìm file trong Bundle và giải mã PNG từ ổ đĩa không qua cache (khi nhánh `contentsOfFile:` được kích hoạt).
- Bằng chứng:
```swift
    if let uiImage = UIImage(named: "nutAI") ?? UIImage(contentsOfFile: Bundle.main.path(forResource: "nutAI", ofType: "png") ?? "") {
    ...
    } else if let altImage = UIImage(named: "nuticonbocuc") ?? UIImage(contentsOfFile: Bundle.main.path(forResource: "nuticonbocuc", ofType: "png") ?? "") {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 9e95f5d) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-145
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:159-170,311-319,438-457,524-530`
- Mô tả: Data race đa luồng nghiêm trọng: `hasCreatedFallbackCIContext` và `lazy var fallbackCIContext` (khởi tạo `lazy var` trong Swift **không an toàn đa luồng**) được khởi tạo và gọi `.render(...)` trên luồng nền `renderQueue`, nhưng `clearHeldBuffers()` (được gọi từ `setHibernating(true)` trên **Main Thread**) lại đọc `hasCreatedFallbackCIContext` và gọi `fallbackCIContext.clearCaches()` cũng như `UnifiedMetalColorEngine.shared.flushCaches()` song song mà không có đồng bộ hóa với `renderQueue`.
- Bằng chứng:
```swift
    private var hasCreatedFallbackCIContext = false
    private lazy var fallbackCIContext: CIContext = {
        hasCreatedFallbackCIContext = true
        ...
    }()
    ...
    func clearHeldBuffers() {
        lastProcessedBuffer = nil
        ...
        UnifiedMetalColorEngine.shared.flushCaches()
        if hasCreatedFallbackCIContext {
            fallbackCIContext.clearCaches()
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 8702363) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-146
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:8-73,193,740-762`
- Mô tả: (1) `CameraPreviewView` thiếu `static func dismantleUIView(_:coordinator:)` và `PreviewContainerView` thiếu `deinit`: khi view bị tháo gỡ, `metalView` không được `isPaused = true`, `delegate` không gỡ về `nil`, `previewLayer?.session` không tách, và `lastProcessedBuffer` không giải phóng. (2) Khi tắt bộ lọc màu/HorizonLock (`shouldRender == false` tại dòng 740–762), `updateMetalPreviewState` chỉ pause và ẩn `metalView` nhưng **không gọi `metalRenderer?.clearHeldBuffers()`**, làm `lastProcessedBuffer: CVPixelBuffer?` giữ chặt 1 buffer IOSurface của camera vô thời hạn cho đến khi app hibernate.
- Bằng chứng:
```swift
    } else {
        if let mtk = metalView {
            if !mtk.isHidden {
                mtk.isPaused = true
                UIView.animate(...) {
                    mtk.alpha = 0.0
                } completion: { [weak self, weak mtk] _ in
                    guard let self, let mtk else { return }
                    if !self.lastDesiredMetalRender {
                        mtk.isHidden = true
                        mtk.alpha = 1.0
                    }
                }
            }
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 5a605e8) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-147
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:626,661-664,821-836`
- Mô tả: Dù chính comment ở dòng 661–664 đã cảnh báo không được mutate `AVCaptureConnection` trên Main Thread vì sẽ khóa đồng bộ FigCapture lock của `AVCaptureSession` (dễ khựng Main Thread khi `sessionQueue` đang cấu hình/dừng), `layoutSubviews()` (dòng 831) và `syncDualCameraPrimaryLayer` (dòng 626) vẫn gọi `updateOrientation()` → `previewLayer?.connection?.applyPortraitOrientationCompatible()` trên **Main Thread** trong MỌI frame của hoạt ảnh thay đổi bounds (như spring 3:4 ↔ 9:16).
- Bằng chứng:
```swift
    override public func layoutSubviews() {
        super.layoutSubviews()
        ...
        metalView?.contentScaleFactor = min(currentDisplayScale, 2.0)
        updateOrientation()
    }

    public func updateOrientation() {
        previewLayer?.connection?.applyPortraitOrientationCompatible()
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Chuyen mutate AVCaptureConnection khoi Main Thread trong CameraPreviewView — can phoi hop voi sessionQueue cua CameraService)

### F-148
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:114-130`, `1680-1698`
- Mô tả: Khi `item.predecodedDisplayImage == nil`, `CapturedPhotoPreviewView.init` thực hiện đồng bộ 3 lần downsample full-res 12MP/48MP bằng `UIGraphicsImageRenderer` + `preparingForDisplay()` ngay trên Main Thread. Vì `View.init` bị SwiftUI gọi lại mỗi khi view cha re-render (tham số truyền vào `State(initialValue:)` vẫn được tính nóng rồi bỏ), thao tác này có thể làm đứng Main Thread 150–400ms và tăng vọt RAM tạm thời lặp đi lặp lại.
- Bằng chứng:
```swift
    124:             initialDisplayUI = Self.downsampleForFastDisplay(item.processedImage, maxSide: 1440)
    125:             initialOriginalUI = (item.originalImage === item.processedImage)
    126:                 ? initialDisplayUI
    127:                 : Self.downsampleForFastDisplay(item.originalImage, maxSide: 1440)
    128:             initialMiniUI = Self.downsampleForFastDisplay(item.processedImage, maxSide: 220)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Chuyen giai ma proxy dong bo khoi CapturedPhotoPreviewView.init sang async — anh huong hieu ung mo anh)

### F-149
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:1503-1579`
- Mô tả: Race condition / stale write trong `refreshFullResForDeepZoom()` và `ensureFullResolutionReady()`: không có generation/version check khi `renderFullResolutionAsync` hoàn tất. Nếu người dùng chỉnh slider/Undo trong lúc render 48MP đang chạy, callback cũ vẫn ghi đè `currentFullResCGImage = fullCG`, đặt `fullResNeedsRefresh = false` (khiến Lưu/Chia sẻ xuất nhầm ảnh cũ!) và ghi đè `cachedFullResUIImage` bằng ảnh 48MP kể cả khi đã zoom out (`zoomScale <= 2.2`).
- Bằng chứng:
```swift
    1516:         ) { fullCG in
    1517:             self.currentFullResCGImage = fullCG
    1518:             self.fullResNeedsRefresh = false
    1519:             self.cachedFullResUIImage = UIImage(cgImage: fullCG)
    1520:             self.isDevelopingPreview = false
    1521:         }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 29a5c46) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-150
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:57-62`, `413-418`
- Mô tả: View đồng thời giữ `item.originalImage`, `item.processedImage`, `@State currentFullResCGImage` (tới 3 ảnh 48MP trong RAM) và `@State cachedFullResUIImage`. Khi nhận `didReceiveMemoryWarningNotification`, code chỉ xóa `liftSessionCache` và `textSessionCache` nhưng không hạ `cachedFullResUIImage` về proxy, không giải phóng `currentFullResCGImage` (với `fullResNeedsRefresh = true`), không xóa `liftedTarget` và không xả cache thumbnail của `coordinator` -> nguy cơ cao bị iOS Jetsam OOM kill với ảnh 48MP.
- Bằng chứng:
```swift
    413:             .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
    414:                 liftSessionCache.clearAll()
    415:                 textSessionCache.invalidate()
    416:                 StillPhotoInteractiveLiftEngine.clearCaches()
    417:                 StillPhotoTextRecognitionEngine.clearCaches()
    418:             }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit beabb81) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-151
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/CompositionDebugOverlayView.swift:26-41`, `80`
- Mô tả: Dùng `ForEach(0..<viewModel.detectedFaceRects.count, id: \.self)` trên mảng động thay đổi ở 30fps có nguy cơ crash `Index out of range` khi số mặt giảm giữa lúc SwiftUI diff/transition. Ngoài ra `.frame(width: lr.width, height: lr.height)` chưa kẹp `max(0, ...)` (có thể âm/NaN nếu rect null) và `.allowsHitTesting(false)` chỉ đặt trên `VStack` HUD (dòng 80) thay vì toàn bộ `ZStack`, khiến nhãn `Text("Face #...")` có thể chặn thao tác chạm trên viewfinder.
- Bằng chứng:
```swift
    28:             ForEach(0..<viewModel.detectedFaceRects.count, id: \.self) { idx in
    29:                 let r = viewModel.detectedFaceRects[idx]
    30:                 let lr = viewModel.convertMetadataRectToLayerRect(r, in: containerSize)
    31:                 Rectangle()
    32:                     .stroke(Color.green.opacity(0.85), lineWidth: 1.5)
    33:                     .frame(width: lr.width, height: lr.height)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 933e95b) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-152
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/FeedbackView.swift:12`, `139-141`, `269-277`, `314-330`
- Mô tả: `selectedImagesData` giữ tới 3 ảnh full-res 12MP/48MP nguyên gốc từ `PhotosPicker`, và `attachmentThumbnailSlot(index:)` gọi `UIImage(data: selectedImagesData[index])` **đồng bộ trên Main Thread bên trong `body`**. Mỗi phím người dùng gõ vào `TextEditor`/`TextField` sẽ giải mã lại toàn bộ 3 ảnh full-res để vẽ ô 82×82pt, gây khựng gõ chữ nghiêm trọng và tăng vọt 300–500MB RAM (nguy cơ OOM Jetsam). Ngoài ra `ForEach(0..<selectedImagesData.count, id: \.self)` dùng index động cho mảng có xóa phần tử giữa.
- Bằng chứng:
```swift
    139:                                 ForEach(0..<selectedImagesData.count, id: \.self) { idx in
    140:                                     attachmentThumbnailSlot(index: idx)
    141:                                 }
    ...
    270:         if index < selectedImagesData.count, let uiImg = UIImage(data: selectedImagesData[index]) {
    271:             ZStack(alignment: .topTrailing) {
    272:                 Image(uiImage: uiImg)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Nen/thu nho anh dinh kem trong FeedbackView — can kiem tra dinh dang gui phan hoi)

### F-153
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/LiveColorHistogramHUDView.swift:5-51`, `53-101`, `105`, `198`, `355-426`, `431`
- Mô tả: `ProHistogramWaveformCanvas` animate 8 `SmoothHistogramCurveShape` (fill + stroke cho R/G/B/Luma — lên tới 16 shape khi vừa hiện thanh gọn vừa hiện thẻ mở rộng) bằng `VectorArithmetic` chứa `[Double]` 48 phần tử. Trái với comment ghi "trên GPU", SwiftUI nội suy `animatableData` và gọi `path(in:)` hoàn toàn trên **CPU Main Thread ở 60–120 FPS** (ước tính ~1.000–2.000 lần dựng `CGPath`/giây và ~2.000–3.000 lần cấp phát heap `[Double]` + `[CGPoint]`/giây trên ProMotion 120Hz!). Đồng thời cả 3 view (`LiveColorHistogramHUDView`, `ProHistogramExpandedHUDView`, `HistogramAlertPillView`) đều observe toàn bộ `CameraViewModel` thay vì một state histogram tách biệt.
- Bằng chứng:
```swift
    30:     static func + (lhs: Self, rhs: Self) -> Self {
    31:         let n = max(lhs.values.count, rhs.values.count)
    32:         var out = [Double](repeating: 0.0, count: n)
    ...
    388:             .animation(.linear(duration: 0.10), value: telemetry)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Chuyen bieu do Histogram 16 Shape sang SwiftUI Canvas trong LiveColorHistogramHUDView — doi cach ve UI, can test tren iPhone)

### F-154
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/MasterWatermarkConfigSheet.swift:6`, `284-286`
- Mô tả: Sheet quan sát toàn bộ `@ObservedObject var viewModel: CameraViewModel` (update 10–30Hz khi camera chạy nền), và trên mỗi lần `body` vẽ lại (kể cả mỗi phím gõ vào `TextField`), `mockLogoBadgeView` gọi `UIImage(named: "AppLogo") ?? UIImage(contentsOfFile: Bundle.main.path(forResource: "AppLogo", ofType: "png") ?? "")`. Nếu rơi vào nhánh `contentsOfFile:`, app thực hiện **đọc ổ đĩa + giải mã PNG đồng bộ trên Main Thread 10–30 lần/giây**.
- Bằng chứng:
```swift
    6:     @ObservedObject var viewModel: CameraViewModel
    ...
    285:             if let img = UIImage(named: "AppLogo") ?? UIImage(contentsOfFile: Bundle.main.path(forResource: "AppLogo", ofType: "png") ?? "") {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 3df6d2c) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-155
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoDarkroomControlsView.swift:215-216`, `225-230`, `391-393`, `896-907`, `1677-1685`
- Mô tả: **Lỗi sai toàn bộ Undo Snapshot** trên mọi thanh trượt (`StudioPrecisionTickSlider`) và đường cong (`PhotoCurvesEditorView`):
- Bằng chứng:
```swift
    215:                             value = nextVal
    216:                             onDragChanged(nextVal)
    ...
    225:             .onTapGesture(count: 2) {
    226:                 value = defaultValue
    227:                 snapHaptic.impactOccurred(intensity: 0.8)
    228:                 onDragChanged(defaultValue)
    229:                 onDragEnded()
    230:             }
    ```
    ```swift
    391:                         curve.points[chosenIndex] = PhotoCurvePoint(x: newX, y: ny)
    392:                         curves[selectedChannel] = curve
    393:                         onCurveChanged()
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Sua co che chup Undo Snapshot tren toan bo thanh truot/Curves Darkroom — can test luong Undo/Redo thuc te)

### F-156
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoDarkroomControlsView.swift:93-94`
- Mô tả: `@State private var selectionHaptic = UISelectionFeedbackGenerator()` và `@State private var snapHaptic = UIImpactFeedbackGenerator(style: .medium)` khiến biểu thức khởi tạo chạy lại ở **MỌI lần `StudioPrecisionTickSlider.init` được gọi**. Khi trượt thanh chỉnh ở 60–120Hz, `editState` đổi liên tục nên SwiftUI cấp phát và vứt bỏ tới **120–240 cặp `UIFeedbackGenerator`/giây** ngay trên Main Thread!
- Bằng chứng:
```swift
    93:     @State private var selectionHaptic = UISelectionFeedbackGenerator()
    94:     @State private var snapHaptic = UIImpactFeedbackGenerator(style: .medium)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit f843762) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-157
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:867-875` (liên quan `238-258`, `928-938`)
- Mô tả: Khi `PHImageManager.requestImage` bị hủy (`PHImageCancelledKey == true`), callback thoát sớm mà không đặt lại `isOpeningMedia = false`, đồng thời cả `loadFullPhotoAndPreview` lẫn `loadVideoAndPreview` đều không lưu/hủy `PHImageRequestID` khi `onDisappear`. Vì lớp overlay `if isOpeningMedia` phủ kín toàn màn hình ở `.zIndex(40)` (che luôn nút đóng `xmark`), một request bị hủy sẽ treo cứng toàn bộ giao diện thư viện vĩnh viễn.
- Bằng chứng:
```swift
manager.requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .aspectFit, options: options) { image, info in
    if (info?[PHImageCancelledKey] as? Bool) == true { return }
    guard let uiImage = image else {
        DispatchQueue.main.async {
            self.isOpeningMedia = false
            self.showTemporaryError("Không thể tải ảnh từ Apple Photos")
        }
        return
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit fac60b5) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-158
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:879-892`
- Mô tả: `loadFullPhotoAndPreview` yêu cầu `PHImageManagerMaximumSize`, và với mọi ảnh dọc chụp từ iPhone (`imageOrientation != .up`), nó tạo `UIGraphicsImageRenderer(size: uiImage.size, format: format)` không giới hạn độ phân giải và dùng `preferredRange = .automatic` (trên màn P3 có thể cấp phát 64bpp). Với ảnh 48MP (`8064×6048`), chỉ riêng bước normalize này tạo đột biến ~390–580 MB RAM song song với camera pipeline đang chạy, rất dễ bị iOS Jetsam kill (OOM).
- Bằng chứng:
```swift
if uiImage.imageOrientation == .up, let directCG = uiImage.cgImage {
    cgImage = directCG
} else {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    let normalized = UIGraphicsImageRenderer(size: uiImage.size, format: format).image { _ in
        uiImage.draw(in: CGRect(origin: .zero, size: uiImage.size))
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Giam dinh RAM khi mo anh 48MP doc tu Apple Photos trong PhotoGallerySheetView — can test giu nguyen chat luong 48MP)

### F-159
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:161-180` (gọi tại `186`, `517`, `582`, `599`)
- Mô tả: `groupedStoredRecords`, `groupedRecentAssets` và `filteredRecentAssets` là computed property không cache. Mỗi lần bất kỳ `@State` nào thay đổi (chạm từng ô khi chọn nhiều ảnh, bật/tắt banner, mở ảnh), SwiftUI chạy lại `GalleryDateGrouping.group(...)` duyệt toàn bộ mảng + gọi `Calendar.current` và `DateFormatter.string(from:)` ngay trên Main Thread, thậm chí `filteredRecentAssets` bị lặp lọc tới 3 lần trong 1 lần dựng `body`.
- Bằng chứng:
```swift
private var groupedStoredRecords: [GalleryDateSection<AppPhotoStorageService.StoredPhotoRecord>] {
    GalleryDateGrouping.group(storedRecords, dateOf: { $0.timestamp })
}

private var groupedRecentAssets: [GalleryDateSection<PHAsset>] {
    GalleryDateGrouping.group(filteredRecentAssets, dateOf: { $0.creationDate ?? Date.distantPast })
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Cache danh sach anh nhom theo ngay trong PhotoGallerySheetView — can tai cau truc state thu vien)

### F-160
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoboothCameraOverlayView.swift:115-149`
- Mô tả: Khi nhập tối đa 8 ảnh từ `PhotosPicker`, toàn bộ vòng lặp giải mã `UIImage(data:)` và vẽ lại bằng `UIGraphicsImageRenderer` chạy trên `Task { @MainActor in ... }`, làm đơ Main Thread và khựng live preview. Ngoài ra `normalizedUprightCGImage` bỏ qua bước thu nhỏ `maxSide = 1800` khi `imageOrientation == .up`, giữ nguyên 4–8 ảnh gốc độ phân giải đầy đủ (tới 48MP) trong RAM cùng lúc với camera (rủi ro OOM).
- Bằng chứng:
```swift
Task { @MainActor in
    var loaded: [CGImage] = []
    for it in items {
        if let data = try? await it.loadTransferable(type: Data.self),
           let ui = UIImage(data: data),
           let normalized = Self.normalizedUprightCGImage(ui) {
            loaded.append(normalized)
        }
    }
```
```swift
private static func normalizedUprightCGImage(_ image: UIImage) -> CGImage? {
    if image.imageOrientation == .up, let cg = image.cgImage {
        return cg
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Chuyen giai ma 8 anh PhotosPicker trong PhotoboothCameraOverlayView sang nen — can test giao dien nhap anh)

### F-161
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoboothCameraOverlayView.swift:154`, `230-235`, `422-454`, `469-476`
- Mô tả: `PhotoboothViewfinderOverlay` quan sát trực tiếp `@ObservedObject var viewModel: CameraViewModel` (phát tín hiệu liên tục từ camera). Mỗi lần `body` dựng lại: (1) dòng 231 tạo lại `UIImage(cgImage: slot.displayImage)` từ ảnh độ phân giải đầy đủ cho ô 28×34pt; (2) khi khay khung mở, dòng 423 dùng `HStack` (không phải `LazyHStack`) cho toàn bộ ~50 `PhotoboothFrameStyle`, khiến `PhotoboothAssetManager.shared.bundledFrameTextureImage(filename:)` nạp/giải mã đồng bộ toàn bộ texture trên Main Thread ngay lập tức, gây giật khung hình và tăng RAM.
- Bằng chứng:
```swift
ScrollView(.horizontal, showsIndicators: false) {
    HStack(spacing: 8) {
        ForEach(filteredLiveFrames) { frame in
...
            frameMiniSwatch(frame, width: 42, height: 56)
```
```swift
if let texName = frame.bundledTextureFilename,
   let uiImg = PhotoboothAssetManager.shared.bundledFrameTextureImage(filename: texName) {
    Image(uiImage: uiImg)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Tach @ObservedObject CameraViewModel khoi PhotoboothViewfinderOverlay — pham vi kien truc UI lon)

### F-162
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:1444-1472`
- Mô tả: `runStylizeBoothSlots()` lấy mốc vòng lặp `for i in 0..<viewModel.photoboothSlots.count` một lần trước khi chạy nhiều lệnh mạng bất đồng bộ `await assetManager.stylizeBoothPhotoWithAI(...)` trong `Task` không lưu/không hủy. Nếu người dùng đóng sheet (vuốt xuống) rồi đổi sang layout ít ô hơn hoặc reset phiên chụp trong lúc đang `await`, câu lệnh `viewModel.photoboothSlots[i]` (dòng 1452, 1457) sẽ crash **Index out of range** hoặc ghi đè ảnh của phiên mới bằng ảnh AI của phiên cũ.
- Bằng chứng:
```swift
for i in 0..<viewModel.photoboothSlots.count {
    guard var slot = viewModel.photoboothSlots[i] else { continue }
    let res = await assetManager.stylizeBoothPhotoWithAI(slot.originalImage, style: targetStyle)
    if let outCG = res.image {
        slot.aiStyledImage = outCG
        slot.isAIStyleActive = true
        viewModel.photoboothSlots[i] = slot
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 9de17f9) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-163
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:152-172` & `1495-1502`
- Mô tả: Khác với `PhotoboothTopBar`, `normalizedUprightCGImage` ở đây không hề giới hạn kích thước tối đa (`maxSide`) và lại chạy trực tiếp trên **Main Thread** (`Task { @MainActor in ... }` dòng 163 và closure dòng 157). Khi thay ảnh khung bằng ảnh dọc 48MP từ thư viện, `UIGraphicsImageRenderer` cấp phát bitmap ~195–390 MB ngay trên Main Thread, gây đơ UI và nguy cơ crash OOM.
- Bằng chứng:
```swift
private static func normalizedUprightCGImage(_ image: UIImage) -> CGImage? {
    if image.imageOrientation == .up, let cg = image.cgImage { return cg }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: image.size))
    }.cgImage
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Gioi han maxSide khi thay the o anh trong PhotoboothEditorSheetView — can can bang do net in 300 DPI va RAM)

### F-164
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:1628`, `1816-1820`, `1870-1895` (và `55`, `178-182`)
- Mô tả: `PhotoboothTimelapsePreviewSheet` lưu các file video MP4 HD 9:16 đã export vào `cachedVideoURLs` nhưng `.onDisappear` không bao giờ xóa các file tạm này khỏi đĩa; hơn nữa nếu `renderTask` bị hủy ngay sau khi `exportTimelapseVideo` trả về (`guard !Task.isCancelled else { return }`, dòng 1883), file MP4 tại `url` cũng bị bỏ rơi vĩnh viễn trên đĩa. Ngoài ra `shareImage` (dòng 55, `UIImage` 300 DPI rất lớn) không được đặt về `nil` khi đóng share sheet.
- Bằng chứng:
```swift
.onDisappear {
    renderTask?.cancel()
    player?.pause()
    player = nil
}
```
```swift
guard !Task.isCancelled else { return }
await MainActor.run {
    self.cachedVideoURLs[cacheKey] = url
    self.activateCachedPlayer(with: url)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 70a2965) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-165
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotographicStylesPadView.swift:255-256`, `473-475`, `778`, `1009`
- Mô tả: Bão redraw khi kéo Pad 2D / thanh Palette ở 60–120Hz: (1) `PhotographicStylesViewfinderOverlay` khai báo `@ObservedObject private var liveHUD` (dòng 474) dù ở chế độ dọc (Portrait) không hề hiển thị `liveHUD` (chỉ truyền vào `PhotographicStyleMetricsCapsuleView` ở dòng 778 khi xoay ngang) — khiến mỗi tick kéo 120Hz dựng lại toàn bộ overlay khung ngắm vô ích; (2) `PhotographicStylesTopHUDBar` cũng quan sát `liveHUD` ở cấp ngoài ngay cả khi xoay ngang (lúc capsule bị ẩn); (3) cả 5 view đều quan sát trực tiếp `@ObservedObject var viewModel: CameraViewModel`, nên mọi cập nhật telemetry camera liên tục làm re-diff cả lưới chấm 11×11.
- Bằng chứng:
```swift
public struct PhotographicStylesViewfinderOverlay: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var liveHUD: PhotographicStyleLiveHUDState
    @ObservedObject private var orientationMonitor: PhotographicStyleOrientationMonitor
```
```swift
PhotographicStyleMetricsCapsuleView(
    viewModel: viewModel,
    liveHUD: liveHUD,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Toi uu redraw 120Hz cua PhotographicStylesPadView — pham vi kien truc UI, can test keo Pad tren iPhone that)

### F-166
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/ProPhotoControlsOverlayView.swift:41-52`, `383-384`, `631-641`, `781`, `790`, `1149`
- Mô tả: Nhiều chỗ ép kiểu trực tiếp `Float`/`Double` sang `Int` (`Int(round(iso))`, `Int((k / 50.0).rounded() * 50)`, `Int(round(t))`) mà không kiểm tra `.isFinite` (khác với `ProLightMeterMiniBar` dòng 264 có guard `offsetEV.isFinite`). Nếu dữ liệu đo phần cứng `AVCaptureDevice` (`measuredLiveISO`, `measuredLiveKelvin`, `measuredLiveTint`) thoáng trả về `NaN`/`Inf` khi chuyển ống kính hoặc gián đoạn session (và service chưa lọc hết), Swift sẽ trap crash ngay lập tức.
- Bằng chứng:
```swift
private var liveISODisplay: String {
    let iso = pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO
    return "\(Int(round(iso)))"
}

private var liveKelvinDisplay: String {
    if pro.isAutoWB && !pro.isHardwareCustomWBSupported {
        return pro.isWhiteBalanceLocked ? "AWB-L" : "AWB"
    }
    let k = pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin
    return "\(Int((k / 50.0).rounded() * 50))K"
}
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 45148c5) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-167
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ProPhotoControlsOverlayView.swift:665-668`
- Mô tả: Mâu thuẫn logic ở nút tự động trên header ngăn kéo Pro: (1) Với `.wb`: khi đang khóa AWB (`isAutoWB == true && isWhiteBalanceLocked == true`), nút `"AWB"` hiển thị trạng thái TẮT (`isAuto = false`), nhưng khi người dùng bấm `"AWB"` để mở khóa về tự động thì closure lại gọi `pro.setAutoWB(!pro.isAutoWB)` tức `pro.setAutoWB(false)` — đẩy sang **WB thủ công** thay vì mở khóa AWB; (2) Với `.focus`: khi đang khóa nét (`AF-L`: `isAutoFocus == true && isFocusLocked == true`), nút `"AF"` vẫn sáng như đang AF tự do và bấm vào sẽ đẩy sang MF thay vì mở khóa `AF-L`.
- Bằng chứng:
```swift
case .wb:
    return ("AWB", pro.isAutoWB && !pro.isWhiteBalanceLocked, { pro.setAutoWB(!pro.isAutoWB) })
case .focus:
    return ("AF", pro.isAutoFocus, { pro.setAutoFocus(!pro.isAutoFocus) })
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 9346504) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-168
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/ProPhotoControlsOverlayView.swift:278-285`, `306-308`, `525-527`, `1350-1365`
- Mô tả: Bão redraw & spam cấu hình phần cứng trong chế độ Pro: (1) `ProPhotoManualDeckView` giữ `@ObservedObject private var pro` (dòng 280) dù `body` không đọc bất kỳ thuộc tính nào của `pro`, và cả 4 view đều quan sát đồng thời `CameraViewModel` (có `histogramTelemetry` đổi liên tục, dòng 185) lẫn `pro` (ISO/Shutter/Kelvin/Focus/Meter nhảy liên tục), khiến mọi tick phần cứng re-render cả ngăn kéo Film/Hardware và thanh Zoom không liên quan; (2) `ProPrecisionRulerDial.DragGesture.onChanged` (dòng 1360) gọi `onChanged(nextNorm)` trên mọi mẫu cảm ứng 60–120Hz không có deadband hay lọc trùng giá trị sau làm tròn, liên tục đẩy lệnh khóa/cấu hình `AVCaptureDevice` ngay cả khi giá trị EV/ISO/Kelvin chưa đổi.
- Bằng chứng:
```swift
public struct ProPhotoManualDeckView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var pro: ProPhotoManualControlsService
```
```swift
.onChanged { gesture in
    let localX = gesture.location.x - inset
    let nextNorm = max(0.0, min(1.0, Double(localX / usableWidth)))
    ...
    onChanged(nextNorm)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Toi uu redraw & throttle thanh truot ProPhotoControlsOverlayView — can test muot ma dieu khien tay tren iPhone)

### F-169
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/VideoPreviewSheetView.swift:9-23`, `62-94`, `147-165`, `178-199`
- Mô tả: `StudioVideoPlayerController` đăng ký cả `AVPlayer.addPeriodicTimeObserver` và block-based `NotificationCenter.default.addObserver(forName:object:queue:using:)` nhưng **không có `deinit`**. Nếu controller bị giải phóng mà không chạy `teardown()` sau lần `load(...)` cuối (ví dụ từ lỗi #1 ở trên hoặc khi SwiftUI hủy state đột ngột), `endObserver` bị leak vĩnh viễn trong `NotificationCenter` và `AVPlayer` bị giải phóng khi chưa gọi `removeTimeObserver(_:)`. Ngoài ra, `seek` completion ở dòng 85 bỏ qua tham số `finished` và không kiểm tra `self.player === activePlayer`, còn `StudioVideoLayerView` không có `dismantleUIView` để gỡ `uiView.playerLayer.player = nil`.
- Bằng chứng:
```swift
    private var timeObserver: Any? = nil
    private var observedPlayer: AVPlayer? = nil
    private var endObserver: NSObjectProtocol? = nil
```
```swift
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
...
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: DONE (commit 63083fc + 311ce24) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-170
- Mức độ: HIGH
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/VideoPreviewSheetView.swift:358-369`, `1181`, `1199`, `1427`, `1658`, `1716`, `1750`, `1849`
- Mô tả: Mỗi lần gọi `HighFidelityVideoExporter.export` sẽ tạo một tệp `.mov` chất lượng gốc (`AlignMaster_<UUID>.mov`, hàng chục đến hàng trăm MB với video 4K) trong `FileManager.default.temporaryDirectory`. Tuy nhiên `VideoPreviewSheetView` chỉ ghi đè hoặc gán `processedVideoURL = nil` ở 7 vị trí và hoàn toàn không dọn tệp tạm trong `.onDisappear`, gây rò rỉ dung lượng ổ cứng lớn khi người dùng thử nhiều khung/màu/theo dõi.
- Bằng chứng:
```swift
                    self.processedVideoURL = finalURL
                    self.hasSavedToPhotos = false
```
```swift
            if style == .off && !hasAppliedColorGrade {
                processedVideoURL = nil
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Don tep .mov tam sau khi xuat trong VideoPreviewSheetView — can dam bao khong xoa tep dang duoc Share Sheet doc)

### F-171
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/VideoPreviewSheetView.swift:646-660`, `1134-1169`, `1881-1886`
- Mô tả: `.onLongPressGesture(onPressingChanged:)` bắn `pressing == true` ngay tại thời điểm ngón tay vừa chạm xuống màn hình (trước cả `minimumDuration`), kể cả khi `motionMode == .idle`. Vì dòng 654-656 gọi `stageTapTracker.cancelAll()` **trước** dòng `guard motionMode == .previewing`, cú chạm thứ 2 luôn xóa sạch `tapCount = 0` và `lastTapTime = 0` của cú chạm thứ 1 -> `tapCount` không bao giờ vượt quá `1`, khiến tính năng chạm 5 lần bật/tắt Khung Master (dòng 1154–1169) hoàn toàn không thể kích hoạt được.
- Bằng chứng:
```swift
                .onLongPressGesture(
                    minimumDuration: 0.25,
                    maximumDistance: 24,
                    perform: {},
                    onPressingChanged: { pressing in
                        if pressing {
                            stageTapTracker.cancelAll()
                        }
                        guard motionMode == .previewing, activeMotionComposition != nil else { return }
                        handleHoldToCompareOriginal(pressing: pressing)
                    }
                )
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit fb7e18a) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-172
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/VideoPreviewSheetView.swift:1198-1212`, `1351-1356`
- Mô tả: Khi video có Windowed Zoom đã cắt (`isWindowedZoomAlreadyCropped == true`), mọi lần xuất tiếp theo dùng `sourceURL = processedVideoURL` thay vì `videoURL` gốc. Hệ quả: (1) Nếu người dùng áp màu rồi đổi kiểu khung, bộ lọc màu bị áp chồng lần 2/3 lên pixel đã áp màu; (2) Đổi từ Khung Master sang khung khác sẽ ghép chồng khung thứ 2 lên trên viền khung cũ đã dính trong `processedVideoURL`; (3) Chọn khung `.off` vẫn rơi vào nhánh `else` (vì `hasWindowedParams == true`) và xuất lại từ `processedVideoURL` đã dính khung, không bao giờ gỡ khung ra được.
- Bằng chứng:
```swift
        if style == .off && !hasWindowedParams && !hasAppliedColorGrade {
            processedVideoURL = nil
            ...
        } else {
            processVideoExport(
                applyColorGrading: hasAppliedColorGrade,
                applyWindowCrop: hasWindowedParams && !isWindowedZoomAlreadyCropped,
                frameStyle: style,
                autoSave: false,
                autoShare: false
            )
        }
```
```swift
        let sourceURL: URL
        if motionPlan != nil {
            sourceURL = videoURL
        } else {
            sourceURL = (isWindowedZoomAlreadyCropped && !applyWindowCrop) ? (processedVideoURL ?? videoURL) : videoURL
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Dung nguon goc khi xuat lai video da Windowed Zoom trong VideoPreviewSheetView — can test thuc te tranh mat net)

### F-173
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/VideoMotionTrackingOverlayView.swift:633` (và mẫu NaN tương tự ở `42-44`, `453-454`)
- Mô tả: Ở Swift, `max(x, y)` được cài là `y > x ? y : x`. Vì `progress` đứng ở đối số thứ nhất, nếu `progress` là `NaN`, `max(NaN, 0.0)` trả về `NaN`, `min(NaN, 1.0)` trả về `NaN`, và `Int(round(NaN * 100.0))` **crash fatal runtime error**. Tương tự, `max(duration, 0.1)` và `max(currentTime, 0.0)` ở dòng 42–43 và 453–454 không chặn `NaN` (đồng thời dòng 458 hiển thị `currentTime` chưa clamp).
- Bằng chứng:
```swift
    public var body: some View {
        let pct = Int(round(min(max(progress, 0.0), 1.0) * 100.0))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 7968739) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-174
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/VideoMotionTrackingOverlayView.swift:189-203`, `212-215`, `412-425`
- Mô tả: Hai lỗi liên hoàn: (1) Khi kéo vẽ hộp chọn sát mép phải/dưới (`minX == 1.0` hoặc `minY == 1.0`), phép `.intersection(CGRect(0, 0, 1, 1))` cắt chiều rộng/cao của `box` xuống `0` (khác với `handleTap` dòng 319–324 có đẩy `x/y` vào trong), đẩy hộp rỗng vào `onCustomBoxPicked`. (2) `SubjectCutoutScrim.path(in:)` gọi `path.addRoundedRect(in: cutoutRect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius))` với `cornerRadius = 8` cố định mà không kiểm tra `cutoutRect.width > 0 && cutoutRect.height > 0` hay kẹp `cornerRadius <= min(w, h) / 2`. Khi `stageSize` bằng `.zero` ở nhịp layout đầu, khi chọn chủ thể nhỏ ở tỉ lệ gốc (`numericAspect == nil`), hoặc khi dính lỗi kéo sát mép ở (1), `cornerRadius * 2 > cutoutRect.width/height` vi phạm điều kiện của `CGPathAddRoundedRect` / SwiftUI `Path.addRoundedRect`, gây crash assertion hoặc mất hẳn lỗ cutout.
- Bằng chứng:
```swift
                                    let box = CGRect(
                                        x: minX,
                                        y: minY,
                                        width: max(0.08, maxX - minX),
                                        height: max(0.08, maxY - minY)
                                    ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                                    dragStartNorm = nil
                                    dragCurrentNorm = nil
                                    onCustomBoxPicked(box)
```
```swift
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        path.addRoundedRect(
            in: cutoutRect,
            cornerSize: CGSize(width: cornerRadius, height: cornerRadius)
        )
        return path
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 1a1cbca) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-175
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `scripts/run_native_ci_tests.sh:47-343`
- Mô tả: Khối `case "$name" in` **không có nhánh mặc định `*)`**. Nếu tên một suite trong mảng `SUITES=(...)` bị gõ sai hoặc thêm mới quên viết nhánh `case`, subshell thoát với mã `0` mà không chạy bất kỳ bài kiểm thử nào, và CI sẽ báo `[PASS]` xanh giả!
- Bằng chứng:
```bash
    case "$name" in
      tracking-boundary)
        python scripts/verify_tracking_boundary.py
        ;;
...
        cp -f "$BENCH_BIN" "${RUNNER_TEMP}/real-photo-benchmark"
        chmod +x "${RUNNER_TEMP}/real-photo-benchmark"
        ;;
    esac
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit cb45911) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-176
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `scripts/verify_model_bundle.py:62-63`, `80-86`, `113-119`, `43`, `129`, `152`
- Mô tả: **Lỗ hổng kiểm chứng nguồn gốc mô hình YOLO**: Khác với các mô hình còn lại, script KHÔNG hề đọc/kiểm tra manifest nguồn gốc hay kết quả parity của `yolo12n.mlmodelc` / `yolo12s.mlmodelc` — chỉ cần hai thư mục `.mlmodelc` không rỗng là đạt, rồi script tự ghi cứng các hằng số `YOLO_WEIGHTS_SHA256` vào `YOLOModelManifest.json` (bất kỳ tệp giả/hỏng nào trong `yolo12n.mlmodelc` đều được đóng dấu xác thực!). Tương tự, `DepthAnythingV2SmallF16` (dòng 113–119) và `SigLIP` (dòng 61–78) không kiểm tra parity Core ML; và các tệp nhị phân `CharmPositionEmbedding.bin`, `VietOCRDecoder.bin`, `Adaptive3DLUTBasis.bin` chỉ đối chiếu với SHA đọc từ JSON trong chính bundle chứ không ghim cứng SHA trong script.
- Bằng chứng:
```python
    yolo = {name: tree_hash(bundle / f"{name}.mlmodelc")
            for name in YOLO_WEIGHTS_SHA256}
...
    yolo_manifest_data = {
        "repository": "ultralytics/assets",
        "release": "v8.3.0",
        "models": {name: {"weightsSHA256": YOLO_WEIGHTS_SHA256[name],
                           "compiledSHA256": yolo[name]} for name in yolo},
    }
    (bundle / "YOLOModelManifest.json").write_text(json.dumps(yolo_manifest_data, indent=2), encoding="utf-8")
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (ảnh hưởng sâu tới kiến trúc, hành vi cốt lõi hoặc trải nghiệm trên máy thật)
- Trạng thái: NEEDS_HUMAN (Bo sung kiem tra manifest SHA-256 cho mo hinh YOLO trong scripts/verify_model_bundle.py — can cap nhat quy trinh export/cache CI)

### F-177
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `scripts/verify_tracking_boundary.py:11-16`
- Mô tả: Ba lỗ hổng trong kiểm tra biên giới bảo vệ mã nguồn: (1) `text.index(entry['end'])` tìm từ chỉ số `0` của cả file thay vì tìm **sau** `start_idx` — nếu chuỗi `end` xuất hiện ở bất kỳ đâu trước `start`, phép cắt `text[start_idx:end_idx]` trả về chuỗi rỗng `""`. (2) `text.index(entry['start'])` luôn khớp lần xuất hiện đầu tiên; nếu ai đó chèn bản sao/comment chứa đoạn `start..end` cũ ở phía trên rồi sửa code thật bên dưới, script vẫn báo `PASS` (bypass). (3) Nếu mốc `start`/`end` bị sửa hoặc xóa, `text.index(...)` ném traceback `ValueError` thô (hoặc `TypeError` nếu `'start': null` do dòng 12 chỉ kiểm `'start' in entry`) thay vì thoát bằng thông báo rõ tên file & mốc bị đổi.
- Bằng chứng:
```python
        text = (root / entry['path']).read_text(encoding='utf-8').replace('\r\n', '\n')
        if 'start' in entry:
            text = text[text.index(entry['start']):text.index(entry['end']) if entry.get('end') else len(text)]
        actual = hashlib.sha256(text.encode('utf-8')).hexdigest()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit bd97f5c) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-178
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:119, 155-161, 189-190, 301-333, 540-612, 2354, 2371, 2622-2644, 4589-4684`
- Mô tả: Nhiều thuộc tính mutable không được bảo vệ bởi lock bị ghi trên `sessionQueue` nhưng đọc đồng thời từ `videoDataQueue` (30-60fps tại dòng 4648 `self.activeCamera`, 4628 `isDualCameraActive`), `audioDataQueue` (4589), và Main thread (`isAnySessionRunning` đọc `multiCamSession` ở 157, `convertDeviceZoomToDisplayZoom` ở 2354/2371, `currentISO`/`getActiveVideoResolutionAndFPS`...). Data race trên reference-type optional (`AVCaptureDevice?`, `AVCaptureMultiCamSession?`) có thể làm hỏng ARC retain/release gây `EXC_BAD_ACCESS` khi đổi lens/camera hoặc bật tắt Dual Camera.
- Bằng chứng:
```swift
    public var isAnySessionRunning: Bool {
        if isDualCameraActive {
            return multiCamSession?.isRunning == true
        } else {
            return captureSession.isRunning && !captureSession.isInterrupted
        }
    }
    ```
    ```swift
    if now - lastStatsUpdateTime >= 0.25 {
        lastStatsUpdateTime = now
        if let camera = self.activeCamera {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-179
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:3556-3645`
- Mô tả: Trong `configureVideoFormatInternal`, `try targetCamera.lockForConfiguration()` (và `defer { unlockForConfiguration() }`) bao trùm cả `captureSession.beginConfiguration()` (3562), `captureSession.commitConfiguration()` (3631) và `photoOutput.maxPhotoDimensions = videoPhotoDim` (3643). AVFoundation khuyến cáo không gọi `commitConfiguration()` trong khi đang giữ `lockForConfiguration()` trên device vì có thể gây xung đột/deadlock nội bộ hoặc reset format không ổn định.
- Bằng chứng:
```swift
    try targetCamera.lockForConfiguration()
    defer { targetCamera.unlockForConfiguration() }

    let needsSessionReconfig = managesSessionTransaction && ((targetCamera.activeFormat != targetFormat) || (self.captureSession.sessionPreset != .inputPriority))
    var sessionCommitted = false
    if needsSessionReconfig {
        self.captureSession.beginConfiguration()
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-180
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:384-436`
- Mô tả: Race condition giữa `handleSmoothZoomDisplayLinkTick()` (chạy trên Main, dòng 433) và `applyUnifiedDisplayZoom()` (chạy trên `sessionQueue`, dòng 2567): `stopSmoothZoomDisplayLink()` gọi `DispatchQueue.main.async` và hủy `smoothZoomDisplayLink` vô điều kiện mà không kiểm tra lại `zoomController.isTransitioning`. Nếu một lệnh zoom mượt mới khởi chạy trên `sessionQueue` và xếp `startSmoothZoomDisplayLink()` ngay trước khi tick cũ xếp `stopSmoothZoomDisplayLink()`, link mới sẽ bị hủy ngay sau đó khiến transition bị kẹt mãi và `pendingSmoothZoomCompletion` không bao giờ chạy.
- Bằng chứng:
```swift
    private func stopSmoothZoomDisplayLink() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.smoothZoomDisplayLink?.invalidate()
            self.smoothZoomDisplayLink = nil
            self.smoothZoomDisplayLinkProxy = nil
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-181
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:4838-4850` (cùng `2119`, `3791`)
- Mô tả: Ở `didFinishProcessingPhoto`, biểu thức `hasMainStillData = (request.fileData != nil) && (request.format != .dng || request.processedData != nil || isRaw)` đúng ngay khi callback DNG RAW về trước ảnh companion, dẫn đến: (1) đặt `isPhotoCaptureInFlight = false` quá sớm khi ảnh companion/Live Photo vẫn đang chạy trong `inFlightPhotoRequests`; (2) gọi `cameraServiceDidCaptureStillFrame` và `didChangePhotoPhase(.processing)` **2 lần** cho 1 ảnh DNG; (3) `switchCamera` (2119) và `applyCaptureModeIfPossible` (3791) chỉ kiểm tra `!isPhotoCaptureInFlight` mà không kiểm tra `inFlightPhotoRequests.isEmpty`, cho phép phá session ngay giữa lúc Live Photo `.mov` hoặc DNG companion đang ghi.
- Bằng chứng:
```swift
    let hasMainStillData = (request.fileData != nil) && (request.format != .dng || request.processedData != nil || isRaw)
    if hasMainStillData {
        self.isPhotoCaptureInFlight = false
        let fastPreview = previewCG ?? request.preview
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.cameraService(self, didChangePhotoPhase: .processing)
            self.delegate?.cameraServiceDidCaptureStillFrame(self, previewImage: fastPreview)
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-182
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:2975-2986`, `3047-3065`, `3157-3232`
- Mô tả: Có 2 lỗi nghiêm trọng ở luồng quay video Dual Camera và Effect Video:
- Bằng chứng:
```swift
    if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized ||
       PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited {
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }, completionHandler: nil)
    }
    DispatchQueue.main.async {
        self.delegate?.cameraService(self, didFinishRecordingVideoAt: url)
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-183
- Mức độ: HIGH
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:1081-1186`
- Mô tả: Các observer `wasInterruptedNotification`, `interruptionEndedNotification` và `runtimeErrorNotification` chỉ đăng ký cho `object: self.captureSession`, hoàn toàn bỏ sót `self.multiCamSession`. Khi đang bật Dual Camera mà có cuộc gọi đến, ra nền hoặc lỗi runtime, app không dừng recorder, không cập nhật `publishSessionRunning(false)` và không tự chạy lại `multiCamSession` khi hết gián đoạn.
- Bằng chứng:
```swift
    let interruptedObserver = NotificationCenter.default.addObserver(
        forName: AVCaptureSession.wasInterruptedNotification,
        object: self.captureSession,
        queue: nil
    ) { [weak self] notification in
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-184
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/DeviceMotionService.swift:22-25,73-76,150-159`
- Mô tả: `DeviceMotionService` là `@unchecked Sendable`, ghi 4 thuộc tính `horizonRollAngle`, `horizonAdaptiveZoom`, `horizonShakeX`, `horizonShakeY` ở tần số 200Hz dưới `lock`, nhưng vẫn để chúng là `public private(set) var` stored property không có lock trên getter. Mọi caller đọc trực tiếp thay vì gọi `currentHorizonParams()` sẽ gây data race với luồng CoreMotion 200Hz.
- Bằng chứng:
```swift
    public private(set) var horizonRollAngle: Float = 0.0
    public private(set) var horizonAdaptiveZoom: Float = 1.02
    public private(set) var horizonShakeX: Float = 0.0
    public private(set) var horizonShakeY: Float = 0.0
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/DeviceMotionService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/DeviceMotionService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-185
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeTrackingCore.cpp:308-350, 1277-1314, 1364-1384`
- Mô tả: SeqLock của ring buffer IMU 200Hz có 4 lỗi đồng thời (concurrency/UB): (1) `ntc_imu_push_sample` dùng `memory_order_release` cho `slot.seq` lẻ (không ngăn compiler/ARM64 đẩy các ghi non-atomic `timestamp/qx..qw` lên trước `seq` lẻ) và đọc/ghi non-atomic `double` đồng thời là C++ data-race UB; (2) `readImuSlot` lập tức `return false` khi `(s0 & 1u) != 0u` thay vì `continue` trong vòng `retry < 4`; (3) `ntc_imu_reset()` ghi `gImuWriteCount = 0` và `seq = 0` (`relaxed`) không đồng bộ với `ntc_imu_push_sample` đang chạy 200Hz, dễ tạo cửa sổ slot rỗng `0..pos-1`; (4) trong `ntc_imu_interpolate_pose`, nếu `readImuSlot(mid)` thất bại, binary search `break` sớm làm `lo` và `hi` cách xa nhau rồi nội suy sai mẫu không kề nhau.
- Bằng chứng:
```cpp
        const uint64_t s0 = slot.seq.load(std::memory_order_acquire);
        if ((s0 & 1u) != 0u || s0 == 0u) {
            return false;
        }
        out->timestamp = slot.timestamp;
```
```cpp
    slot.seq.store(nextSeqBase - 1u, std::memory_order_release);
    slot.timestamp = timestamp;
    slot.qx = qx * inv;
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/NativeTrackingCore.cpp (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/NativeTrackingCore.cpp (tests/TrackingBoundary.json) — cam sua tu dong)

### F-186
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2280-2285`
- Mô tả: Sử dụng sai API `VNDetectHorizonRequest`: `VNHorizonObservation.angle` là **góc nghiêng cuộn (roll)** của máy ảnh (radian), KHÔNG phải cao độ dọc Y của đường chân trời! Ảnh chụp thẳng góc (`angle == 0`) nhưng chân trời ở 1/3 trên hay 1/3 dưới đều bị gán `measuredHorizon.y = 0.50`, còn máy nghiêng gần ±90° khiến `tan(angle)` tiến ra ±∞ và bị kẹp cứng 0.15/0.85 vô nghĩa.
- Bằng chứng:
```swift
        var measuredHorizon: (y: CGFloat, confidence: Double)? = nil
        if completed.contains(ObjectIdentifier(horizonReq)), let hObs = horizonReq.results?.first, hObs.confidence >= 0.25 {
            let angleOffset = CGFloat(tan(Double(hObs.angle)) * 0.15)
            let hy = min(0.85, max(0.15, 0.5 + angleOffset))
            measuredHorizon = (y: hy, confidence: Double(hObs.confidence))
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2235-2669 (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2235-2669 (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-187
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NeuralTargetTracker.swift:103-109`
- Mô tả: Lỗi làm tròn dấu phẩy động IEEE-754 binary64: khi `point.y >= 0.92`, `clampedY = 0.92`, phép tính `1 - clampedY - 0.08` cho kết quả chính xác là `-3 * 2^-56 ≈ -4.163336e-17 < 0`, khiến `guard roi.minY >= 0` **LUÔN THẤT BẠI** và trả `nil` cho toàn bộ dải 8% dưới cùng của khung hình (làm `setAnchorTemplate` xóa trắng anchor về `nil` và `verifyTarget` luôn trả `0` ở vùng đáy khung hình).
- Bằng chứng:
```swift
        let clampedX = min(0.92, max(0.08, point.x))
        let clampedY = min(0.92, max(0.08, point.y))
        let roi = CGRect(x: clampedX - 0.08, y: 1 - clampedY - 0.08, width: 0.16, height: 0.16)
        guard roi.minX >= 0, roi.minY >= 0, roi.maxX <= 1, roi.maxY <= 1 else { return nil }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/NeuralTargetTracker.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/NeuralTargetTracker.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-188
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/SpatialTrackingEngine.swift:943-988`
- Mô tả: Ở dòng 988, biểu thức `guideFromSubject?.act(slewed) ?? (worldRay ?? slewed)` hoàn toàn vứt bỏ `slewed` mỗi khi `guideFromSubject == nil` (tức toàn bộ các pin thông thường không có offset giữa chủ thể và guide), vì `worldRay` luôn khác `nil`. Hậu quả là toàn bộ bộ ổn định C++ 1-Euro geodesic $S^2$ (`ntc_display_stabilizer_s2_step`) và bounded recovery slew (`presentationIsRecovering`) chạy 200Hz nhưng kết quả bị bỏ đi, reticle nhảy thẳng theo `worldRay` thô.
- Bằng chứng:
```swift
            displayWorldRay = slewed
            lastDisplayTime = now
            let settlingAngle = atan2(simd_length(simd_cross(slewed, reticleRay)),
                                      simd_dot(slewed, reticleRay))
            let settled = settlingAngle * focalScale < 0.008
            if settled { presentationIsRecovering = false }
            let rendered = guideFromSubject?.act(slewed) ?? (worldRay ?? slewed)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-189
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/SpatialTrackingEngine.swift:1061-1069`
- Mô tả: Trong `suspend()`, `ntc_imu_reset()` được gọi NGOÀI `lock` và TRƯỚC khi tăng `motionEpoch` / hủy `subscription`. Callback CoreMotion 200Hz (`receive(_:epoch:)`) có thể chen vào giữa dòng 1063 và 1064 để gọi `ntc_imu_push_sample`, gây data race hoặc để lại mẫu IMU cũ trong buffer C++ sau khi `history` Swift đã xóa sạch.
- Bằng chứng:
```swift
    public func suspend() {
        stopTracking()
        ntc_imu_reset()
        let id = lock.withLock { () -> UUID? in
            motionEpoch &+= 1
            watchdog?.cancel(); watchdog = nil
            let id = subscription; subscription = nil; history.removeAll(); return id
        }
        if let id { DeviceMotionService.shared.unsubscribe(id) }
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-190
- Mức độ: HIGH
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:146` (và `2039-2048`)
- Mô tả: `public private(set) var latestSceneEvidence: SceneCompositionEvidence?` trên class `@unchecked Sendable` được ghi trực tiếp trên `visionQueue` (dòng 2039) mà không có `ingressLock` bảo vệ (khác với mọi public property khác ở dòng 148–202). Việc đọc đồng thời struct nhiều word này từ `MainActor`/queue khác gây data race (UB / torn read / crash).
- Bằng chứng:
```swift
public private(set) var latestSceneEvidence: SceneCompositionEvidence? = nil
...
self.latestSceneEvidence = SceneCompositionEvidence(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-191
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:2218-2219` (và `2234-2236`)
- Mô tả: `detachedTrackingBuffer(from:)` chỉ hỗ trợ `kCVPixelFormatType_32BGRA` và trả `nil` cho mọi format khác, trong khi camera live chính của app chạy ở định dạng bi-planar NV12 (`420f`/`420v`, đã được hỗ trợ ở dòng 1034, 1151, 2134). Hệ quả là `onFrameCapturedForAIWithSource` luôn nhận `detachedBuffer == nil` trên luồng NV12, làm mất buffer chuẩn để seed tracker đúng frame AI chụp.
- Bằng chứng:
```swift
private func detachedTrackingBuffer(from source: CVPixelBuffer) -> CVPixelBuffer? {
    guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else { return nil }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-192
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:2180-2188`
- Mô tả: Trong `deduplicateCandidates`, `isFaceInsideBody` được tính BÊN NGOÀI closure `merged.contains { existing in ... }`. Khi một khuôn mặt đã nằm trong `merged`, MỌI hộp `.human` chứa khuôn mặt đó (từ cả Apple Vision và YOLO) đều có `isFaceInsideBody == true` và bỏ qua NMS với TẤT CẢ các phần tử `existing` — kể cả hộp `.human` trùng nhau trước đó! Kết quả là cùng một người bị nhân đôi thành 2 thực thể chồng khít nhau.
- Bằng chứng:
```swift
let isFaceInsideBody = (item.category == .face && merged.contains { $0.category == .human && $0.rect.contains(clampedRect) })
                    || (item.category == .human && merged.contains { $0.category == .face && clampedRect.contains($0.rect) })

let isDuplicate = merged.contains { existing in
    if isFaceInsideBody { return false }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-193
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/YOLODetectionEngine.swift:13` (và `35`, `37-54`, `62`)
- Mô tả: `YOLODetectionEngine.shared` gọi đồng bộ `loadYOLOModel()` -> `MLModel(contentsOf:)` ngay trong `init()`. Bất kỳ lần truy cập đầu tiên nào vào `.shared` từ Main Thread (kể cả chỉ đọc `hasYOLOModel` hay `activeModelName`) sẽ chặn cứng Main Thread 150ms–>1s trong lúc CoreML nạp/biên dịch model ANE.
- Bằng chứng:
```swift
public static let shared = YOLODetectionEngine()
...
public init() { loadYOLOModel() }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-194
- Mức độ: HIGH
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/YOLODetectionEngine.swift:175-215`
- Mô tả: `detectPhotographicObjects` chỉ nhận cache ở dòng 176 nếu `loadedModelName` là `"yolo12s"` hoặc `"yolo12n"`. Khi model đang hoạt động là `"yolo26s"` hoặc `"yolo26n"` (`yoloNativeMLModel != nil`), mọi lần gọi `detectPhotographicObjects` đều trượt qua dòng 176 và 182, chạy vòng lặp dòng 197–213 gọi `makeModel(...)` nạp lại toàn bộ model CoreML từ đĩa rồi vứt bỏ ngay khi thoát `autoreleasepool` vì dòng 204 thấy `yoloNativeMLModel != nil`!
- Bằng chứng:
```swift
var (resolvedVN, resolvedNative, resolvedDedicated, resolvedName) = modelLock.withLock {
    if let loaded = loadedModelName, (loaded == "yolo12s" || loaded == "yolo12n") {
        return (yoloCoreMLModel, yoloNativeMLModel, isDedicatedYOLO26ANE, Optional(loaded))
    }
    return (nil as VNCoreMLModel?, nil as MLModel?, false, nil as String?)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-195
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9880-9901` (ảnh hưởng tại `9571-9575`, `9974-9981`)
- Mô tả: `MasterWatermarkRenderer.shared.renderWatermark` vẽ khung watermark vào `processedImageResult`, nhưng biến `preservesOriginal` tại dòng 9895 lại thiếu điều kiện `!isMasterWatermark`. Khi chụp HEIF bình thường chỉ bật Master Watermark, `preservesOriginal` trở thành `true`, bỏ qua `encodeRenderedPhoto`, nên cả `savePhotoToLibrary` (dòng 9571) lẫn `AppPhotoStorageService.shared.persistCapture` (dòng 9977) đều lưu `rawData` chưa có watermark dù màn hình xem trước có watermark.
- Bằng chứng:
```swift
9880:             if isMasterWatermark {
...
9895:             let preservesOriginal = (format == .dng || (!isWindowed && !hasColorEdits && !isSimulatedUW && !isHorizonLock)) && rawData != nil
9896:             let encodedEditedData: Data? = autoreleasepool {
9897:                 if format != .dng && !preservesOriginal {
9898:                     return Self.encodeRenderedPhoto(processedImageResult, sourceData: rawData, format: format)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-196
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9439-9461`
- Mô tả: (1) `screenFlashWatchdogTask` dùng `try? await Task.sleep(...)` nhưng không kiểm tra `!Task.isCancelled`; khi watchdog bị `.cancel()`, nó lập tức chạy tiếp và gọi `self?.deactivateScreenFlash()`. (2) Nếu `deactivateScreenFlash()` chạy trong khoảng 200ms chờ AE settle (ví dụ khi app vào background gọi dòng 4440 hoặc từ watchdog cũ bị huỷ), `guard let self, self.isScreenFlashOverlayVisible else { return }` thoát âm thầm mà không gọi `completion()` (`executeNativePhotoCapture`) và không khôi phục `isShutterPressing = false` / `aiSessionState`, làm khóa chết toàn bộ nút chụp, zoom, đổi camera và đổi chế độ cho đến khi kill app.
- Bằng chứng:
```swift
9449:         screenFlashWatchdogTask?.cancel()
9450:         screenFlashWatchdogTask = Task { @MainActor [weak self] in
9451:             try? await Task.sleep(nanoseconds: 3_000_000_000) // 3 giay timeout du phong
9452:             self?.deactivateScreenFlash()
9453:         }
9456:         Task { @MainActor [weak self] in
9457:             try? await Task.sleep(nanoseconds: 200_000_000)
9458:             guard let self, self.isScreenFlashOverlayVisible else { return }
9459:             completion()
9460:         }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-197
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9761-9784` (liên quan `9949-9971`, `10013-10015`)
- Mô tả: `cameraServiceDidCaptureStillFrame` lập tức mở khóa `isShutterPressing = false` và đặt `aiSessionState = .done` trước khi `didCapturePhoto` nhận và tiêu thụ biến đơn `captureProcessingSettings`. Nếu người dùng bấm chụp ảnh #2 ngay lúc đó, ảnh #2 ghi đè `captureProcessingSettings` khiến ảnh #1 xử lý nhầm cấu hình ảnh #2 rồi kết thúc async (dòng 9951, 9965) reset sớm trạng thái của ảnh #2; ngoài ra nếu capture thất bại sau `didCaptureStillFrame`, dòng 10013 (`guard aiSessionState == .capturing else { return }`) nuốt luôn lỗi và bỏ sót `captureProcessingSettings`.
- Bằng chứng:
```swift
9767:         isShutterPressing = false
9768:         unlockHardTargetLock()
9769:         withAnimation(.easeOut(duration: 0.16)) {
9770:             aiSessionState = .done
9771:         }
...
9782:         let settings = captureProcessingSettings ?? currentPhotoProcessingSettings()
9783:         captureProcessingSettings = nil
...
10013:         guard aiSessionState == .capturing else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-198
- Mức độ: HIGH
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:8262-8295` (cùng `8369`)
- Mô tả: Khi `zoomVerificationTask` bị huỷ (do người dùng pinch/đổi zoom tay, huỷ AI hoặc ghim lại) trong lúc `await verifyPostZoomFaces(...)` đang chạy, dòng 8369 trả về `false`. `verifyZoomAfterRamp` không kiểm tra lại `!Task.isCancelled && targetPinGeneration == pinGeneration && !isPinchingZoom` sau điểm `await`; nếu đã quá 1.20s từ `reachedAt`, nhánh `else` sẽ gọi `restoreOriginalZoomAfterVerificationFailure()` và ép kéo zoom phần cứng ngược về `zoomRevealStartDisplayZoom` (và ở nhánh `true` cũng ghi đè state stale).
- Bằng chứng:
```swift
8262:                     guard await verifyPostZoomFaces(after: (reachedAt ?? CACurrentMediaTime())) else {
8263:                         if CACurrentMediaTime() - (reachedAt ?? 0) < 1.20 {
8264:                             continue
8265:                         }
8266:                         restoreOriginalZoomAfterVerificationFailure()
8267:                         return
8268:                     }
...
8369:         guard !Task.isCancelled else { return false }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-199
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Models/CameraFeatureGate.swift:53-56`, `89-235`
- Mô tả: `CameraFeatureContext` nhận 4 cờ `isUltraSharpEnabled`, `isWindowedZoomActive`, `isHorizonLockEnabled`, `isAISessionActive`, nhưng hàm `CameraFeatureGate.availability(for:in:)` không đọc bất kỳ thuộc tính nào trong 4 thuộc tính này ở tất cả 18 case `CameraFeature`. Hệ quả là quy tắc chặn xung đột phần cứng/pipeline (vd: bật DualCam khi đang chạy HorizonLock/AISession/UltraSharp, hoặc UltraSharp khi đang quay/DNG/DualCam) bị thiếu hoặc đang bỏ dở.
- Bằng chứng:
```swift
53:     public var isUltraSharpEnabled: Bool
54:     public var isWindowedZoomActive: Bool
55:     public var isHorizonLockEnabled: Bool
56:     public var isAISessionActive: Bool
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-200
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/CompositionGuidelineModels.swift:580-635`
- Mô tả: Phép chia hình chữ nhật Fibonacci dùng sai `y1 = r2` (`0.382`) thay vì `r1` (`0.618`) và `y2 = 1.0 - r4` (`0.854`) thay vì `1.0 - r3` (`0.764`). Hậu quả là cung cuối `c5` kéo thẳng từ `y = 0.854` vọt ngược lên tận `y = 0.382` (chiếm 47% chiều cao khung hình!), đi vọt qua điểm mắt `eye = (0.7236, 0.6910)` thay vì xoắn hội tụ vào tâm `~(0.7236, 0.7236)` như comment dòng 581.
- Bằng chứng:
```swift
590:             let x1 = r1
591:             let y1 = r2
592:             let x2 = 1.0 - r3
593:             let y2 = 1.0 - r4
594:             let x3 = x1 + r5
...
628:             let c5 = GuidelineCubicCurve(
629:                 start: CGPoint(x: x1, y: y2),
630:                 control1: CGPoint(x: x1, y: y2 - (y2 - y1) * k),
631:                 control2: CGPoint(x: x3 - (x3 - x1) * k, y: y1),
632:                 end: CGPoint(x: x3, y: y1)
633:             )
634:             let eye = CGPoint(x: 0.7236, y: 0.6910)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-201
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/AIComposeV2Models.swift:359-388`
- Mô tả: `standardStops` chứa `1.3` thay vì `1.2` (mâu thuẫn cả doc comment dòng 377 lẫn hàm `focalLengthMM` dòng 366 kiểm tra `abs(clamped - 1.2) < 0.08 -> 28`). Khi `rawZoom` nằm trong `[1.21, 1.39]`, `cleanZoomStop` snap về `1.3`, rồi `focalLengthMM(for: 1.3)` trượt khỏi nhánh `28mm` và rơi xuống phép làm tròn trả ra `30mm` thay vì tiêu cự chuẩn `28mm`.
- Bằng chứng:
```swift
359:     public static let standardStops: [CGFloat] = [1.0, 1.3, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0]
...
365:         if abs(clamped - 1.0) < 0.08 { return 24 }
366:         if abs(clamped - 1.2) < 0.08 { return 28 }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-202
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/AIComposeV2Models.swift:778-780`
- Mô tả: `AIComposeV2Plan.id` chỉ ghép `guideline`, `orientation`, `cleanZoom` và `sourceTag` mà không có `shotRole` hay `targetAnchor`/UUID. Nếu `primaryPlan` và `alternativePlans` có 2 phương án cùng guideline/orientation/zoom/sourceTag (vd: đặt chủ thể ở điểm 1/3 trái vs 1/3 phải cùng 1.0x), chúng sẽ trùng hệt `id`, làm lỗi `ForEach(plans)` và trạng thái chọn chip trong SwiftUI.
- Bằng chứng:
```swift
778:         let cleanZoom = AIComposeV2FocalOptics.cleanZoomStop(recommendedZoom)
779:         self.id = "\(guideline.rawValue)_\(orientation.rawValue)_\(Int((cleanZoom * 10).rounded()))_\(sourceTag)"
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-203
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:2629-2648`
- Mô tả: Hàm truyền thẳng `cgImage.colorSpace` vào `CGContext(bitsPerComponent: 8, bitmapInfo: premultipliedLast)`. Nếu ảnh là Grayscale (`.monochrome`), Extended Linear/HDR hoặc CMYK, CoreGraphics từ chối tổ hợp định dạng (`unsupported parameter combination`), trả về `nil` và không lưu được thumbnail.
- Bằng chứng:
```swift
2634:         let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
2635:         guard let context = CGContext(
2636:             data: nil,
2637:             width: targetWidth,
2638:             height: targetHeight,
2639:             bitsPerComponent: 8,
2640:             bytesPerRow: 0,
2641:             space: colorSpace,
2642:             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
2643:         ) else { return nil }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-204
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:2482-2531`
- Mô tả: `latestRecord()` gọi `fetchAllRecords().first`, buộc phải đọc file, cấp phát mới một `JSONDecoder()` trên từng file trong vòng lặp, kiểm tra `fileExists` cho mọi ảnh và quét thư mục legacy RAW chỉ để lấy 1 ảnh mới nhất (O(N) đồng bộ trên đĩa). Thêm vào đó, nhánh legacy RAW (dòng 2503-2511) sinh `UUID()` ngẫu nhiên mới ở mỗi lần `fetchAllRecords()` (phá vỡ SwiftUI `Identifiable` diffing) và hardcode kích thước `4032 x 3024`.
- Bằng chứng:
```swift
2488:         for file in metaFiles where file.pathExtension.lowercased() == "json" {
2489:             if let data = try? Data(contentsOf: file),
2490:                let rec = try? JSONDecoder().decode(StoredPhotoRecord.self, from: data) {
...
2503:                     let id = UUID()
...
2510:                         width: 4032,
2511:                         height: 3024,
...
2529:     public func latestRecord() -> StoredPhotoRecord? {
2530:         return fetchAllRecords().first
2531:     }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-205
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:84-98`
- Mô tả: Dòng 84 kiểm tra `lower.contains("line")` trước dòng 87 `lower.contains("diagonal")`, nên `"Diagonal Lines"` trả nhầm `.leadingLines` thay vì `.diagonal`. Tương tự, dòng 90 kiểm tra `lower.contains("frame")` trước dòng 93 `"negative"`/`"space"`, nên `"Negative Space Framing"` trả nhầm `.frameInFrame`.
- Bằng chứng:
```swift
84:         if lower.contains("leading") || lower.contains("line") || lower.contains("đường dẫn") {
85:             return .leadingLines
86:         }
87:         if lower.contains("diagonal") || lower.contains("triangle") || lower.contains("chéo") {
88:             return .diagonal
89:         }
90:         if lower.contains("frame") || lower.contains("khung") {
91:             return .frameInFrame
92:         }
93:         if lower.contains("negative") || lower.contains("space") || lower.contains("không gian âm") {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-206
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/App/AISmartFramingCameraApp.swift:31-43`
- Mô tả: `AISmartFramingCameraApp.init()` khóa tắt auto-lock màn hình vĩnh viễn (`isIdleTimerDisabled = true`) và không theo dõi `@Environment(\.scenePhase)` để bật lại khi vào nền/inactive hoặc khi người dùng mở Gallery/Settings. Nếu các view con không tự khôi phục `isIdleTimerDisabled`, màn hình luôn sáng gây hao pin, nóng máy và nguy cơ burn-in OLED.
- Bằng chứng:
```swift
31:     init() {
32:         // Install global crash handlers for unhandled exceptions and signals
33:         CameraLogger.installCrashHandlers()
34:         // Keep screen awake while using the AI camera
35:         UIApplication.shared.isIdleTimerDisabled = true
36:     }
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-207
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Info.plist:19-22`, `AISmartFramingCamera.xcodeproj/project.pbxproj:934-947`, `970-983`
- Mô tả: `Info.plist` ghi cứng `<string>1.0.0</string>` và `<string>1</string>` thay vì `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)`, nên đã lệch với `project.pbxproj` (`MARKETING_VERSION = 1.0`) và mọi bản release CI `v1.0.0-build.<N>` đều mang cùng build number `1`. Ngoài ra `project.pbxproj` đặt `GENERATE_INFOPLIST_FILE = NO` nhưng vẫn giữ 7 key `INFOPLIST_KEY_*` vô hiệu, trong đó `INFOPLIST_KEY_CFBundleDisplayName = "AI Framing Camera"` mâu thuẫn với `"AlignAI Studio"` trong `Info.plist`.
- Bằng chứng:
```xml
19: 	<key>CFBundleShortVersionString</key>
20: 	<string>1.0.0</string>
21: 	<key>CFBundleVersion</key>
22: 	<string>1</string>
```
```
934: 				GENERATE_INFOPLIST_FILE = NO;
935: 				INFOPLIST_FILE = AISmartFramingCamera/Info.plist;
936: 				INFOPLIST_KEY_CFBundleDisplayName = "AI Framing Camera";
...
947: 				MARKETING_VERSION = 1.0;
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-208
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `.github/workflows/ios-build.yml:26`, `69`, `79`, `146`, `240`
- Mô tả: (1) `coreml-bundle-v1` (dòng 79) không hash `.github/workflows/ios-build.yml` dù bước export YOLO12n/YOLO12s và phiên bản `ultralytics`/`coremltools` nằm trực tiếp trong workflow này, đồng thời cả `coreml-bundle-v1` (dòng 79) và `ios-deriveddata-v1` (dòng 240) đều thiếu `${{ runner.arch }}` trong khi workflow cho chọn cả `macos-15-intel` (dòng 26) lẫn Apple Silicon; `native-bins-v2` (dòng 69) cũng thiếu `scripts/run_native_ci_tests.sh`. (2) Dòng 146 cài `git+https://github.com/ultralytics/CLIP.git` không ghim commit SHA (rủi ro vỡ build bất ngờ / supply-chain).
- Bằng chứng:
```yaml
79:           key: coreml-bundle-v1-${{ runner.os }}-${{ steps.xcode.outputs.version }}-${{ hashFiles('models/**', 'scripts/export_*.py', 'scripts/fetch_depth_anything_coreml.py', 'scripts/verify_model_bundle.py', 'scripts/prepare_composition_photos.py') }}
...
146:           pip install --quiet --no-deps "git+https://github.com/ultralytics/CLIP.git"
...
240:           key: ios-deriveddata-v1-${{ runner.os }}-${{ steps.xcode.outputs.version }}-${{ hashFiles('AISmartFramingCamera.xcodeproj/project.pbxproj') }}-${{ github.sha }}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-209
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `.github/workflows/eval-gaicd.yml:111`, `144-156`
- Mô tả: Workflow mang tên "Offline GAICD Evaluation Runner" chạy `scripts/validate_composition_photos.py` (vốn sẽ đóng gói và dùng `GAICCompositionScorer.mlmodelc` nếu tồn tại ở root), nhưng các bước 7–9 chỉ biên dịch YOLO12, SigLIP, SAMP-Net và Charm-PARA mà bỏ qua hoàn toàn `GAICCompositionScorer.mlpackage` (khác với `composition-model-validation.yml:35-41` và `ios-build.yml:158-164`). Ngoài ra dòng 111 ghim `ultralytics==8.4.178` trong khi `ios-build.yml:100` ghim `ultralytics==8.4.190`.
- Bằng chứng:
```yaml
111:             "ultralytics==8.4.178" "ml-collections==0.1.1"
...
144:       - name: 9. Export & Biên dịch SAMP-Net và Charm-PARA
145:         run: |
...
153:           test -d SAMPComposition.mlmodelc
154:           test -d CharmAesthetics.mlmodelc
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-210
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/PhotoDarkroomModels.swift:1919-1929`
- Mô tả: `VideoPreviewMetadata.resolutionTierLabel` và `headerPrimaryLine` ép kiểu trực tiếp `Int(round(displaySize.width))`, `Int(round(displaySize.height))`, `Int(round(nominalFPS))` mà không kiểm tra `.isFinite` (khác với `orientedSize` ở dòng 1951 và `formatDuration` ở dòng 1984). Với `nominalFPS = .infinity` (vẫn thỏa `>= 1.0`) hoặc `displaySize` chứa `NaN`/`Inf`, Swift sẽ trap crash.
- Bằng chứng:
```swift
    public var resolutionTierLabel: String {
        Self.resolutionTierLabel(width: Int(round(displaySize.width)), height: Int(round(displaySize.height)))
    }

    public var headerPrimaryLine: String {
        let fpsText = nominalFPS >= 1.0 ? "\(Int(round(nominalFPS)))fps" : nil
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 3f24df7) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-211
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/PhotoDarkroomModels.swift:1075-1153` (và `1788-1809`, `1861-1873`)
- Mô tả: Trái ngược với `PhotoCropState`, `PhotoToolsState` và `PhotoDarkroomEditState` đều có `init(from:)` dùng `decodeIfPresent`, `PhotoEffectsState` dùng `Codable` tự sinh nên bắt buộc đủ cả 24 key (và bỏ qua bước chuẩn hóa modulo cho `leakPattern`/`dustSeed`). Khi thêm field hiệu ứng mới, các recipe lưu trước đó trong `UserDefaults` (`alignai.darkroom.v1.customRecipes`) sẽ decode lỗi, `loadCustomRecipesUnlocked()` âm thầm trả `[]` (`try?`), và lần `saveCustomRecipe` kế tiếp sẽ ghi đè xóa sạch toàn bộ recipe cũ của người dùng; ngoài ra `persistCustomRecipesUnlocked` dùng `try?` nên nuốt lỗi encode nếu có `Double` không hữu hạn (`NaN`/`Inf`).
- Bằng chứng:
```swift
    public struct PhotoEffectsState: Equatable, Codable, Sendable {
        public var grain: Double = 0.0              // 0...1
        public var grainSize: Double = 1.25         // 0.6...2.2
    ```
    ```swift
    private func loadCustomRecipesUnlocked() -> [PhotoDarkroomRecipe] {
        guard let data = defaults.data(forKey: customRecipesKey),
              let decoded = try? JSONDecoder().decode([PhotoDarkroomRecipe].self, from: data) else {
            return []
        }
        return decoded
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-212
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Models/PhotoDarkroomModels.swift:2739-2748`
- Mô tả: `QRCodePayloadParser.formatVNDAmount` khởi tạo mới `NumberFormatter()` mỗi lần parse mã VietQR có số tiền (Tag 54). Trong chế độ quét live camera (`scanInterval = 0.125s`, 8 lần/giây khi thấy QR), cấp phát `NumberFormatter` lặp liên tục gây tốn CPU và tải bảng locale ICU không cần thiết.
- Bằng chứng:
```swift
    private static func formatVNDAmount(_ rawAmount: String) -> String? {
        let cleaned = rawAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numeric = Double(cleaned), numeric.isFinite, numeric > 0 else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = "."
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-213
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/PhotographicStyleModels.swift:673-718`, `754-757`, `840-856`
- Mô tả: `PhotographicStyleState` được lưu bền vững trong `UserDefaults` dưới key `"alignai.photographicStyles.customRecipes.v1"` nhưng dùng `Codable` tự sinh (không có `init(from:)` với `decodeIfPresent`). Các recipe lưu trước khi bổ sung thuộc tính Styles 3 (`textureMode`, `textureIntensity`, `grainEnabled`, `grainAmount`, `grainSize`) sẽ decode thất bại, `loadUserRecipes()` âm thầm trả `[]` (`try?`), và lần `saveUserRecipes` kế tiếp sẽ xóa sạch dữ liệu cũ; đồng thời decode tự sinh bỏ qua kiểm tra `.isFinite`/clamping khiến `tonePercent`/`colorPercent`/`palettePercent`/`texturePercent` (`Int(round(...))`) có thể trap nếu có giá trị không hữu hạn.
- Bằng chứng:
```swift
    public static func loadUserRecipes() -> [PhotographicStyleCustomRecipe] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([PhotographicStyleCustomRecipe].self, from: data) else {
            return []
        }
        return decoded
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-214
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/StillPhotoTextModels.swift:2452-2473`
- Mô tả: `bareDomainPattern` thiếu negative lookahead kết thúc TLD (ví dụ `(?![A-Za-z0-9.\-])`) trước phần path tùy chọn `(?:/[^\s<>()]*)?`. Mọi chuỗi dạng `tên.tiền_tố_TLD...` đều bị cắt cụt và nhận nhầm thành link URL bấm được, ví dụ: `app.config` → `app.co`, `my.media` → `my.me`, `test.company` → `test.com`, `backup.com.zip` → `backup.com` (lọt qua bộ lọc `nonURLFileExtensions` ở dòng 2461).
- Bằng chứng:
```swift
        let bareDomainPattern = #"(?i)(?<![A-Za-z0-9@._%+\-/])(?:[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?\.)+(?:vn|com\.vn|edu\.vn|gov\.vn|org\.vn|net\.vn|com|net|org|io|app|me|ai|dev|co|ee|ly|gl)(?:/[^\s<>()]*)?"#
        for match in regexMatches(bareDomainPattern, in: text) {
            let cleaned = trimTrailingURLPunctuation(match)
            let lower = cleaned.lowercased()
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-215
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/StillPhotoTextModels.swift:2544-2562`
- Mô tả: Bộ lọc loại trừ số tiền VND trong nhánh trích xuất số tài khoản ngân hàng (dòng 2551) chỉ kiểm tra hậu tố `"đ"`, `" đ"`, `" vnd"` — bỏ sót `" vnđ"`, `"vnđ"`, và `"vnd"` không dấu cách (trong khi dòng 2577 nhận diện đầy đủ `(?:vnđ|vnd|đ)` với `\s*`). Do đó dòng kiểu `"Chuyển khoản Techcombank: 1.250.000 vnđ"` hoặc `"Vietcombank 500.000vnd"` sẽ nhận nhầm số tiền thành thực thể **STK ngân hàng** (`.bankAccount`).
- Bằng chứng:
```swift
                // Avoid matching formatted currency amounts (e.g. "1.250.000" followed by đ/VND on same line)
                if lower.contains("\(match.lowercased())đ") || lower.contains("\(match.lowercased()) đ") || lower.contains("\(match.lowercased()) vnd") {
                    continue
                }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-216
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/StillPhotoTextModels.swift:1691-1698` (và `2770-2773`)
- Mô tả: Với sự kiện chỉ có ngày (`eventHasExplicitTime == false`), `extractDatesAndEvents` đặt `comps.hour = 9` (09:00), còn `calendarEventDraft` gán `isAllDay: true` cùng `durationSeconds: 86400`. Trong EventKit (`EKEvent` có `isAllDay = true`), `endDate` tính bao gồm cả ngày kết thúc, nên nếu consumer tính `endDate = startDate.addingTimeInterval(durationSeconds)` (09:00 ngày hôm sau), sự kiện cả ngày sẽ bị kéo dài thành **2 ngày** thay vì 1 ngày.
- Bằng chứng:
```swift
        return StillPhotoCalendarEventDraft(
            title: title,
            startTimestamp: ts,
            durationSeconds: entity.eventHasExplicitTime ? 3600 : 86400,
            isAllDay: !entity.eventHasExplicitTime,
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-217
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Models/VideoMotionTrackingModels.swift:499-500`, `883-887`, `900-901`
- Mô tả: `CachedVideoTrackGraph.descriptorsFlat: [Float]` (108 float/detection, dễ lên 300.000–650.000+ phần tử cho clip 1–2 phút) được encode/decode bằng `PropertyListEncoder`/`PropertyListDecoder` (`.binary`). Khác với `Data`, mảng `[Float]` bị `PropertyListEncoder` đóng gói từng phần tử thành hàng trăm nghìn object `NSNumber` rời rạc trong `NSArray`, làm phình kích thước file cache ~3× (sớm chạm trần 50 MB) và gây đỉnh CPU + RAM lớn khi lưu/đọc sidecar.
- Bằng chứng:
```swift
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(payload)
            let dest = fileURL(forKey: payload.graph.assetCacheKey)
            try data.write(to: dest, options: .atomic)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-218
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/VideoMotionTrackingModels.swift:671-679`
- Mô tả: Khi tra descriptor cho anchor trong `solveTrackAndCameraPath`, code không kiểm tra `globalIdx >= 0` và `globalIdx < Int(frameDetOffsets[fIdx + 1])` (khác với `detectionsAtFrame` ở dòng 560). Nếu `frameDetOffsets[fIdx]` âm (cache lỗi), `s < 0` vẫn thỏa `s + NVMTDescriptorDimension <= descriptorsFlat.count` và crash index out of range tại `descriptorsFlat[s..<...]`; nếu `anc.detIndex` vượt số detection của frame `fIdx`, code âm thầm lấy nhầm descriptor của frame sau.
- Bằng chứng:
```swift
            } else if anc.detIndex >= 0,
                      fIdx + 1 < frameDetOffsets.count {
                let globalIdx = Int(frameDetOffsets[fIdx]) + anc.detIndex
                let s = globalIdx * NVMTDescriptorDimension
                if globalIdx < detections.count && s + NVMTDescriptorDimension <= descriptorsFlat.count {
                    anchorDescsFlat.append(contentsOf: descriptorsFlat[s..<(s + NVMTDescriptorDimension)])
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit f84cfa9) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-219
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2Engine.swift:129-175,453-559`
- Mô tả: Closure `isCancelled` không được đồng bộ vào `cancellation` (`CompositionAnalysisCancellation`) và hoàn toàn không được kiểm tra trong suốt Stage 3 (`scoreAndRankCandidates`: GAIC + 6 lần SAMP + 6 lần Charm). Khi người dùng hủy giữa chừng sau Stage 2, toàn bộ 13 lượt suy luận CoreML vẫn chạy hết tới khi chạm soft timeout 2.8s, lãng phí GPU/ANE/pin.
- Bằng chứng:
```swift
        let cancellation = CompositionAnalysisCancellation(softTimeoutSeconds: 2.8)
        if isCancelled() {
            cancellation.cancel()
            return nil
        }
...
            for idx in deepIndices where !cancellation.isCancelled {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-220
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2Engine.swift:784-802`
- Mô tả: `detectNativeVisionEntities` chạy `VNDetectFaceLandmarksRequest()` (mạng neural 65 điểm mốc khuôn mặt tốn tài nguyên hơn đáng kể) trong cả pipeline cục bộ lẫn `extractQuickGrounding` trước mỗi yêu cầu Cloud, nhưng không hề đọc `face.landmarks` mà chỉ lấy `boundingBox`, `confidence`, `yaw` và tự tính `eyeAnchor` theo tỷ lệ `rect.height * 0.36`.
- Bằng chứng:
```swift
        let faceReq = VNDetectFaceLandmarksRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let animalReq = VNRecognizeAnimalsRequest()
...
                let rect = MainSubjectTrackerMath.fromVisionRect(face.boundingBox)
                let yawVal = face.yaw?.doubleValue ?? 0.0
                let gazeX = max(-1.0, min(1.0, yawVal * 1.45))
                let eyeAnchor = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.36)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-221
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2DirectorService.swift:424-429`
- Mô tả: `evaluateLiveFrame` được gọi TRƯỚC `ncv2_director_update_visual_rgb` với `subjectRect: plan.subject.rect` cố định lúc chụp ảnh thay vì `state.subjectRect` đang theo dõi trực tiếp. Khi người dùng xoay máy để căn bố cục, điểm phơi sáng/viền sạch trực tiếp luôn đo trên vùng pixel cũ nơi chủ thể từng đứng chứ không theo vị trí mới của chủ thể.
- Bằng chứng:
```swift
            // 1. Sub-millisecond live frame aesthetic quality metrics for the 0–100 score meter
            let metrics = NativeComposeV2VisionLab.evaluateLiveFrame(
                rgb24: localRGB,
                width: Self.rgbWidth,
                height: Self.rgbHeight,
                subjectRect: plan.subject.rect
            )
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-222
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2DirectorService.swift:174-248`
- Mô tả: Nếu `anchorSession` tự kích hoạt `setPosePrebufferEnabled(true)` lần đầu ở dòng 175 khi bộ đệm CoreMotion chưa khởi động, `poseRing` vẫn rỗng lúc gọi `ncv2_director_anchor_shot` ở dòng 220. C++ sẽ neo `worldAimRay` theo quaternion đơn vị `(1,0,0,0)` (`NativeComposeV2Director.cpp:801`), và ngay khi mẫu CoreMotion thật đầu tiên đến sau ~5ms, tâm ngắm 3D sẽ nhảy vọt ra ngoài màn hình theo sai lệch góc tư thế thực tế.
- Bằng chứng:
```swift
        // Ensure CoreMotion pose stream is running on iOS even if prebuffer hadn't warmed up yet
        setPosePrebufferEnabled(true)
...
                anchored = rgbSnapshot.withUnsafeBufferPointer { buf in
                    ncv2_director_anchor_shot(
                        h,
                        captureTimestamp,
                        captureOptics,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-223
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2DirectorService.swift:371-392,435-466,550-574`
- Mô tả: `visualQueue` giữ `coreLock` trong suốt quá trình chạy thuật toán đối khớp ảnh đa kênh C++ `ncv2_director_update_visual_rgb` (ZNCC 2 tầng + Color Histogram + HOG), làm nghẽn đồng thời cả luồng CoreMotion 200Hz (`ingestMotionSample` dòng 550) lẫn luồng video camera (`ingestLivePixelBuffer` dòng 371). Ngoài ra `pbBox` giữ chặt `CVPixelBuffer` của `AVCaptureVideoDataOutput` tới tận cuối closure `visualQueue.async` (sau cả `evaluateLiveFrame`, `update_visual_rgb`, và callback `cb(tick)`) thay vì giải phóng ngay sau khi trích RGB ở dòng 414.
- Bằng chứng:
```swift
        let pbBox = AIComposeV2PixelBufferBox(pixelBuffer)

        visualQueue.async { [weak self] in
...
            self.coreLock.lock()
            if self.isSessionAnchored,
...
                let state: NCV2DirectorStateC = localRGB.withUnsafeBufferPointer { buf in
                    ncv2_director_update_visual_rgb(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-224
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:328-349`
- Mô tả: Các bước kẹp bảo vệ chủ thể/nhóm và khoảng trống đỉnh đầu chạy trên `span` (dòng 328-342) TRƯỚC khi `resolvedZoom = cleanZoomStop(rawZoom)` làm tròn lên bậc zoom kế tiếp (ví dụ `1.92 -> 2.0`) và co `finalSpan < span` ở dòng 344-349. Khi co lại quanh `rect.midX/midY`, `uniformCrop` không chạy lại bảo vệ biên/đỉnh đầu nên có thể cắt vào đầu hoặc cạnh chủ thể.
- Bằng chứng:
```swift
            let rawZoom = currentZoom / max(0.2, span)
            resolvedZoom = AIComposeV2FocalOptics.cleanZoomStop(rawZoom, maxZoom: maxZoom)
            let finalSpan = currentZoom / max(currentZoom, resolvedZoom)
            let fx = max(0, min(1 - finalSpan, rect.midX - finalSpan * 0.5))
            let fy = max(0, min(1 - finalSpan, rect.midY - finalSpan * 0.5))
            uniformCrop = CGRect(x: fx, y: fy, width: finalSpan, height: finalSpan)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-225
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:488-507`
- Mô tả: Trong `clampedCropShift`, điều kiện `if (!subject.isPortrait || groupRect != nil)` bỏ qua hoàn toàn kiểm tra trục dọc `ny` cho chân dung đơn. Khi C++20 Vision Lab SAT thử dịch khung xuống (`dy = +d`), không có ràng buộc giữ `subject.rect.minY` nên có thể cắt vào đỉnh đầu người mẫu.
- Bằng chứng:
```swift
        if (!subject.isPortrait || groupRect != nil) && protect.height <= crop.height * 0.92 {
            if protect.minY < ny + 0.015 { ny = max(0, protect.minY - 0.015) }
            if protect.maxY > ny + crop.height - 0.015 { ny = min(1 - crop.height, protect.maxY - crop.height + 0.015) }
        }
        return CGRect(x: nx, y: ny, width: crop.width, height: crop.height)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-226
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:363-387,422-438`
- Mô tả: Sau khi `uniformCrop` đã được bảo vệ chủ thể và tinh chỉnh ±3.5% bởi C++20 Vision Lab SAT, dòng 429 vẫn ưu tiên `explicitAim` (tâm gốc trước tinh chỉnh của Cloud) miễn là sai lệch `<= 0.16`. Điều này vô hiệu hóa bước tinh chỉnh SAT đối với tâm ngắm 3D và cho phép tâm ngắm 3D lệch tới 16% so với khung `uniformCrop`/`targetAnchor` hiển thị.
- Bằng chứng:
```swift
        let worldAimPoint: CGPoint = {
            if let explicitAim = parsedAim,
               subject.clippedEdges.isEmpty,
               hypot(explicitAim.x - geometricAim.x, explicitAim.y - geometricAim.y) <= 0.16 {
                return CGPoint(
                    x: max(0.06, min(0.94, explicitAim.x)),
                    y: max(0.06, min(0.94, explicitAim.y))
                )
            }
            return geometricAim
        }()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-227
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:509-534`
- Mô tả: Khi Cloud chỉ trả về 1 shot, `synthesizeContrastingCloudAlternative` không nhận `groupBoundingRect` mà chỉ kiểm tra kích thước đơn lẻ `subject.rect`. Với ảnh `.groupPortrait`, hàm này có thể tạo phương án zoom 2.0x cắt mất những người đi cùng ra khỏi khung hình.
- Bằng chứng:
```swift
        let altZoom: CGFloat = {
            guard subject.clippedEdges.isEmpty else { return currentZoom }
            if primary.recommendedZoom < 1.45 && subject.rect.width < 0.56 && subject.rect.height < 0.62 {
                let maxSafe = min(0.76 / max(0.05, subject.rect.width), 0.78 / max(0.05, subject.rect.height))
                return AIComposeV2FocalOptics.cleanZoomStop(min(maxZoom, currentZoom * min(2.0, maxSafe)), maxZoom: maxZoom)
            }
            return AIComposeV2FocalOptics.cleanZoomStop(currentZoom, maxZoom: maxZoom)
        }()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-228
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:871-879,924-927,958-965,993-996`
- Mô tả: Ba lỗi ở bộ dựng request Cloud: (1) Với `.googleGemini`, `apiKey` vừa gắn vào header `x-goog-api-key` vừa gắn lên URL `?key=\(apiKey)` làm lộ khóa bí mật trong log mạng/proxy; (2) `finalModel` được ghép thô vào URL path mà không percent-encode, dễ trả `nil` hoặc sai path nếu tên model tùy chỉnh chứa khoảng trắng/ký tự đặc biệt; (3) Với `.custom`, dùng `customEndpoint` thô không tự nối `/chat/completions` như `GeminiService.activeEndpointURLString`, gây lỗi 404/405 nếu người dùng chỉ nhập base URL `.../v1`.
- Bằng chứng:
```swift
            let finalModel = normalizeGeminiModelID(modelID)
            var comps = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models/\(finalModel):generateContent")
            comps?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
            guard let url = comps?.url else { return nil }
...
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
...
            let urlStr = (provider == .custom && !customEndpoint.isEmpty)
                ? customEndpoint
                : provider.defaultChatCompletionsURL
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-229
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2LiveCoach.swift:38,43-50`
- Mô tả: Các phép ép kiểu `Double -> Int` trên `directorState.alignmentScore`, `rollDegrees`, `liveMetrics.borderCleanliness`, và `liveMetrics.exposureQuality` được kẹp `max`/`min` SAU khi gọi `Int(...)` và không kiểm tra `.isFinite`. Nếu bất kỳ giá trị đầu vào nào bị `NaN`/`Inf`, Swift sẽ trap crash ngay lập tức.
- Bằng chứng:
```swift
            if isAligned { return max(92, Int((Double(directorState.alignmentScore) * 100.0).rounded())) }
...
            return max(30, min(100, Int((100.0 - (absRoll - 1.2) * weight).rounded())))
        }()

        let borderPts = max(25, min(100, Int((Double(liveMetrics.borderCleanliness) * 100.0).rounded())))
        let exposurePts = max(30, min(100, Int((Double(liveMetrics.exposureQuality) * 100.0).rounded())))
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-230
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2SceneClassifier.swift:316-339`
- Mô tả: `synthesizeSceneFocalSubject` dựng hộp giả `width: 0.32, height: 0.28` quanh `focal` (điểm tụ hoặc đường chân trời) mà không truyền `clippedEdges: []` cho `AIComposeV2Subject`. Khi `focal` nằm gần mép ảnh (ví dụ đường chân trời cao `y < 0.17` hoặc điểm tụ lệch biên), hộp giả chạm biên bị `AIComposeV2EdgeClip.detect` gắn cờ cắt biên, làm `LiveCoach` nhắc vô lý `"Lấy thêm khoảng trên cho khung cảnh"` và kéo lệch `worldAimPoint`.
- Bằng chứng:
```swift
        let rect = MainSubjectTrackerMath.clampNormalizedRect(CGRect(
            x: focal.x - 0.16,
            y: focal.y - 0.14,
            width: 0.32,
            height: 0.28
        ))
        return AIComposeV2Subject(
            rect: rect,
            visualAnchor: focal,
            rawLabel: "scene",
            displayNameVietnamese: "Khung cảnh",
            confidence: 0.58
        )
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-231
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:884-918`
- Mô tả: Nguy cơ tự deadlock trong `handleUncaughtException(_:)`: hàm gọi `fileLock.lock()` (NSLock không đệ quy) ở dòng 905, trong khi nhiều API Foundation/ObjC (`FileManager`, `FileHandle`, `Data`) được gọi khi đang giữ `fileLock` (dòng 442-504, 868-870, 1000-1007, 1153-1161). Nếu một `NSException` phát sinh trên chính thread đang giữ `fileLock`, crash handler sẽ treo vĩnh viễn không ghi được báo cáo.
- Bằng chứng:
```swift
clearCleanExitOnDisk()
fileLock.lock()
report.withUTF8 { utf8 in
    guard let base = utf8.baseAddress else { return }
    if crashFD >= 0 {
        writeAllBytes(crashFD, base, utf8.count)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-232
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:604-681`
- Mô tả: `installAppLifecycleObserversIfNeeded()` kiểm tra và gán mảng `lifecycleObservers` mà không có khóa đồng bộ (khác với `bootstrapIfNeeded`). Nếu `installCrashHandlers()` bị gọi đồng thời từ 2 thread, sẽ xảy ra data race trên `[NSObjectProtocol]` và rò rỉ 6 token `NotificationCenter.addObserver` của lần đăng ký đầu (gây log vòng đời & `MEMORY_WARNING` bị nhân đôi suốt vòng đời app). Tương tự `CameraMetricKitSubscriber.isRegistered` (dòng 1220-1226) cũng không được đồng bộ hóa.
- Bằng chứng:
```swift
private static func installAppLifecycleObserversIfNeeded() {
    guard lifecycleObservers.isEmpty else { return }
    let nc = NotificationCenter.default
```
```swift
    lifecycleObservers = [memWarn, didBg, willFg, didActive, willTerm, thermalObs]
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-233
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:501-503`, `AISmartFramingCamera/Services/CameraLogger.swift:999-1016`, `AISmartFramingCamera/Services/CameraLogger.swift:1033-1046`, `AISmartFramingCamera/Services/CameraLogger.swift:1133-1143`
- Mô tả: `alignai_crash_log.txt` (`crashFD`, mở `O_APPEND`) và `alignai_metrickit_diagnostics.log` không bao giờ được cắt giới hạn kích thước nên phình không giới hạn trên đĩa. Khi đọc, `readRecentCrashReport()` nạp toàn bộ file vào RAM rồi mới `.suffix(16_000)`, còn `readCurrentSessionLogTail()` nạp file tới 4MB và tách thành mảng toàn bộ dòng (`components(separatedBy: .newlines)`) chỉ để lấy 220 dòng cuối.
- Bằng chứng:
```swift
if let url = crashLogFileURL, FileManager.default.fileExists(atPath: url.path),
   let content = try? String(contentsOf: url, encoding: .utf8),
   !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
    sections.append(String(content.suffix(16_000)))
}
```
```swift
let lines = text.components(separatedBy: .newlines)
let tail = lines.suffix(max(20, maxLines)).joined(separator: "\n")
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-234
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:816-880`
- Mô tả: Mọi lệnh `LIFECYCLE`, `WARN`, `ERROR` chạy `writeBlock()` đồng bộ ngay trên thread gọi (thường là Main Thread): giành `fileLock` (có thể bị chặn khi `asyncWriteQueue` đang đọc 4MB + ghi 2MB cắt log), gọi `Darwin.fsync(sessionFD)` và thậm chí tự chạy khối cắt log 4MB ngay trên Main Thread. Ngoài ra, dù `isDebugTelemetryEnabled == false`, mọi lệnh `info`/`beginTrace`/`endTrace`/`checkpoint` vẫn gọi Mach syscall `task_info(TASK_VM_INFO)` + `os_proc_available_memory()` + `String(format:)` + `lseek`.
- Bằng chứng:
```swift
let isCriticalLevel = (level == "ERROR" || level == "WATCHDOG" || level == "LIFECYCLE" || level == "WARN")
```
```swift
if isCriticalLevel {
    _ = Darwin.fsync(sessionFD)
}
let pos = Darwin.lseek(sessionFD, 0, SEEK_END)
if pos > off_t(maxLogFileSize), let curURL = currentSessionLogURL {
```
```swift
if isCriticalLevel {
    writeBlock()
} else {
    asyncWriteQueue.async(execute: writeBlock)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-235
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:686-700`
- Mô tả: Race condition trong `setHighFrequencyTelemetry(_:)`: `fileLock` được mở khóa ở dòng 694 trước khi gọi `stopHeartbeatMonitor()` và `startHeartbeatMonitor(intervalMs:)` ở dòng 696-697. Nếu app vào nền (`didEnterBackground`) hoặc người dùng tắt `isDebugTelemetryEnabled = false` xen giữa dòng 694 và 697, hàm vẫn gọi `startHeartbeatMonitor` làm hồi sinh timer chạy nền gây hao pin.
- Bằng chứng:
```swift
let needsReschedule: Bool = fileLock.withLock {
    guard heartbeatTimer != nil else { return false }
    if heartbeatIntervalMs == targetMs { return false }
    heartbeatIntervalMs = targetMs
    return true
}
if needsReschedule {
    stopHeartbeatMonitor()
    startHeartbeatMonitor(intervalMs: targetMs)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-236
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraFreezeCoordinator.swift:278-282`, `AISmartFramingCamera/Services/CameraFreezeCoordinator.swift:356-359`, `AISmartFramingCamera/Services/CameraFreezeCoordinator.swift:374-376`
- Mô tả: Mâu thuẫn logic khi đang quay video mà kéo Control Center/Notification Center (`.sceneInactive`): comment ghi rõ giữ camera preview sống không phủ veil (`showVeil = false`) và chỉ tắt telemetry phụ, nhưng `shouldPauseMetalAndAnalyzers` lại luôn trả `desiredTier != .active` (`true` ở `.softFreeze`), làm dừng `MTKView` (Metal preview đóng băng ngay cả khi không hiện veil). Cần đối chiếu nơi tiêu thụ ở ViewModel.
- Bằng chứng:
```swift
// During active video recording in `.sceneInactive`, keep camera preview/video capture alive
// without flashing a frozen veil over an active recording notification peek.
let isRecordingDuringInactive = isRecording && desiredTier == .softFreeze && hasInactive && !hasFullScreenCover
let showVeil = (desiredTier != .active) && !isRecordingDuringInactive
```
```swift
    shouldSuppressCameraTelemetry: desiredTier != .active,
    shouldPauseMetalAndAnalyzers: desiredTier != .active,
    shouldShowFrozenVeil: showVeil,
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-237
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:1018`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1190-1203`
- Mô tả: Khi người dùng đang ở góc siêu rộng thủ công (`currentZoom = 0.5x`) mà chủ thể vẫn bị cắt viền/quá lớn (`state = .zoomOut`), nhánh `else` ở dòng 1202 tính `targetOut = max(autoFloorZoom, currentZoom)` với `autoFloorZoom = max(1.0, minHW) >= 1.0`, trả về `recommendedZoom = 1.0x` — tức là tự động **ZOOM IN từ 0.5x lên 1.0x** trong khi trạng thái là `.zoomOut` và thông báo bảo người dùng lùi ra xa!
- Bằng chứng:
```swift
let autoFloorZoom = max(1.0, minHW)
```
```swift
} else {
    targetOut = max(autoFloorZoom, currentZoom)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-238
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:2491-2548`
- Mô tả: Nhánh xử lý Ultra-Wide zoom-out tức thì (58 dòng, `if zoomSolution.state == .zoomOut && stabilizedZoom < safeZoom - 0.10 && stabilizedZoom <= 0.65`) không bao giờ đạt tới được vì `solveCompositionalZoom` đã khóa cứng `autoFloorZoom = max(1.0, minHW)` (không bao giờ trả zoom `<= 0.65` cho `.zoomOut`). Cách duy nhất lọt vào đây là qua lỗi `stabilizeZoom` giữ `0.5x` cũ — lại vi phạm quy tắc ở dòng 1186 ("Auto-zoom MUST NEVER automatically drop below 1.0x"). Case `DirectorCompositionStyle.ultraWide` (dòng 201, 4323) cũng chỉ được sinh ở khối chết này.
- Bằng chứng:
```swift
// Immediate Ultra-Wide / Zoom-Out execution when subject is cramped or oversized at 1x
if zoomSolution.state == .zoomOut && stabilizedZoom < safeZoom - 0.10 && stabilizedZoom <= 0.65 {
    let destG = CGPoint(x: 0.50, y: (role == .portrait || role == .group) ? 0.42 : 0.50)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-239
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:1312-1339`
- Mô tả: Trong `solveCompositionalZoom`, khi `allowPortraitBustCrop == true`, hàm kiểm tra phần ngực/mặt vừa khung trên `bustVP` (căn tâm theo phần trên cơ thể), nhưng ngay sau đó dòng 1333 lại chiếu `protectedBoxes` (với `.portrait` chính là `knownFaces + [bust]`) vào `physicalPostPanVP` (căn tâm theo toàn thân `heroBox`). Với chân dung cao, mặt/ngực bị đẩy vượt mép trên `physicalPostPanVP` làm `marginSafe = false`, vô hiệu hóa cơ chế `allowPortraitBustCrop`.
- Bằng chứng:
```swift
if allowPortraitBustCrop, let bust = portraitBustBox {
    let bustVP = CGRect(x: bust.midX - span * 0.5, y: bust.midY - span * 0.5, width: span, height: span)
    let projBust = projectIntoViewport(bust, viewport: bustVP)
```
```swift
for pBox in protectedBoxes {
    let pp = projectIntoViewport(pBox, viewport: physicalPostPanVP)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-240
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:460-512`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:517-567`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1634-1639`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1682-1688`
- Mô tả: Cấp phát heap lặp lại trên hot path: `classifyDomain` tạo mới 7 `Set<String>` (~200 phần tử) mỗi lần gọi; `localizedName` tạo mới Dictionary `[String: String]` 160 mục mỗi lần gọi; vòng lặp `for d in fused` trong `direct()` tạo mới `wearableOrSportsGear` (`Set<String>` 32 mục) ở mỗi detection và thêm 2 `Set<String>` cho mỗi detection động vật.
- Bằng chứng:
```swift
let animals: Set<String> = [
    "dog", "cat", "bird", "duck", "parrot", "horse", "sheep", "cow", "elephant", "bear",
```
```swift
static func localizedName(for label: String) -> String {
    let map: [String: String] = [
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-241
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/CompositionAestheticSearch.swift:47`, `129-147`, `189-191`, `253-267`
- Mô tả: Bên trong `if !usedGAIC && ...` (253), `usedGAIC` luôn là `false`, nên nhánh `if usedGAIC { ... }` (259-263) là dead code không bao giờ chạy và các biểu thức `usedGAIC ? 2 : 3` (254, 257) luôn rơi vào nhánh `3`. Hệ quả là khi `usedGAIC == true`, `evaluate(_:)` không bao giờ chạy trên `refinedSeeds`, khiến `preScoredGAIC` và `matchedGAICScore` (129-147) cũng trở nên dư thừa.
- Bằng chứng:
```swift
    if !usedGAIC && !cancellation.isSoftDeadlineReached && cancellation.remainingSoftBudget > 1.2 {
        let initial = CompositionPlanner.diverse(passViews.map(\.proposal), limit: usedGAIC ? 2 : 3)
        ...
        if usedGAIC {
            let bestSeedScore = initial.map(\.score).max() ?? 0.0
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-242
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/CompositionCalculator.swift:612-613`, `643-663`
- Mô tả: Trong `evaluateHypotheses`, tham số `currentZoom` hoàn toàn không được dùng, còn `horizonY` chỉ được kiểm tra `!= nil` để bật danh sách điểm chân trời nhưng giá trị tọa độ `horizonY` thực tế bị bỏ qua (vẫn dùng `anchor.y` thay vì `horizonY` khi tính `target`).
- Bằng chứng:
```swift
    if sceneType == .landscape || sceneType == .sky || sceneType == .water || horizonY != nil {
        let yTargets: [CGFloat] = [0.382, 0.618]
        ...
        horizonPoints.append((CGPoint(x: anchor.x, y: yT), "Toàn cảnh phẳng · \(descY)"))
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-243
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CompositionImageEvidence.swift:1176-1197`
- Mô tả: Trong `preview(image:corners:aspect:)`: (1) nếu `minX > 0.99` hoặc `minY > 0.99`, `minX + spanW` / `minY + spanH` vượt quá `1.0` do không kẹp lại `minX = min(minX, 1.0 - spanW)`; (2) dù `safeCorners` là hình chữ nhật thẳng trục hoàn toàn, hàm vẫn dựng `CIFilter.perspectiveCorrection()` (chạy shader homography toàn phần trên GPU) thay vì `image.cropped(to:)` nhẹ hơn nhiều; và chưa kiểm tra `image.extent.isInfinite`/`isEmpty` trước khi tính tọa độ góc.
- Bằng chứng:
```swift
    let spanW = max(0.01, maxX - minX)
    let spanH = max(0.01, maxY - minY)
    let safeCorners = [
        CGPoint(x: minX, y: minY),
        CGPoint(x: minX + spanW, y: minY),
    ...
    let correction = CIFilter.perspectiveCorrection()
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-244
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/DualCameraAssetRecorder.swift:208-216,240-250,289,306,901-907,933`
- Mô tả: Nhiều lỗi biên trong pipeline ghi hình của `DualCameraAssetRecorder` và `EffectVideoAssetRecorder`: (1) `DualCameraAssetRecorder` gọi `writer.startSession(atSourceTime: pts)` (210) trước khi kiểm tra `inWidth > 0` và cấp phát `outBuffer`, bỏ qua giá trị trả về của `adaptor.append(...)` (289), và nhánh fallback `CVPixelBufferCreate` (240–249) tạo buffer theo kích thước nguồn `inWidth × inHeight` thay vì kích thước output đã cấu hình cho `AVAssetWriter`; (2) Cả hai hàm `appendAudioSampleBuffer` (306, 933) không kiểm tra `CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= sessionStartTime`, dễ ghi mẫu audio sớm hơn `sessionStartTime` (đặc biệt ở `EffectVideoAssetRecorder` nơi `sessionStartTime` chỉ được gán sau khi GPU hoàn tất frame đầu); (3) Nhánh CoreImage fallback của `EffectVideoAssetRecorder` (901–907) bỏ qua `aiParams`, `softwareWB`, `photographicStyle`, `filmTuning` khi `preset == nil || preset == .standard`, sai khác với nhánh Metal (784–794).
- Bằng chứng:
```swift
            if let p = preset, p != .standard {
                var filtered = FilmFilterEngine.shared.applyPreset(to: frameCI, preset: p, intensity: intensity, isRealtimePreview: true) ?? frameCI
                if let ai = aiParams {
                    filtered = FilmFilterEngine.shared.applyAIColorParameters(to: filtered, params: ai) ?? filtered
                }
                frameCI = filtered
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-245
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/FilmicColorScienceKernel.swift:48-53,152,184-198,207-210,246-262`
- Mô tả: Hai lỗi color science trong Metal shader chạy trên Extended Linear sRGB (`RGBAh`): (1) `filmicLocalShadowHighlightYIQ` kẹp `max(origLinear, 0.0f)` (152) và `max(outG, 0.0f)` (207), cắt cụt toàn bộ thành phần âm của Display P3 (mâu thuẫn bình luận dòng 210); đồng thời khi tăng vùng sáng (`highlights > 0`) trên pixel HDR (`Y > 1.0`), `clampedY = min(yNew, 0.999f)` khiến `yBright < 1.0` làm TỐI đi các điểm sáng HDR thay vì sáng lên (184, 194–198); (2) `filmicMatteFadeAndExposure` dùng `linearToSRGBExact` kẹp cứng `[0, 1]` (49), cắt sạch dải màu Display P3 và HDR mỗi khi áp dụng fade hoặc AI positive exposure. Ngoài ra `FilmicLocalToneUniforms.params.z` (`chromaProtect = 1.0`, dòng 379) không được sử dụng trong shader.
- Bằng chứng:
```metal
        if (abs(highlights) >= 0.002f) {
            float clampedY = min(yNew, 0.999f);
...
            } else {
                float amt = highlights;
                float yBright = 1.0f - pow(max(1.0f - clampedY, 1e-5f), 1.0f + amt * 0.95f);
                yNew = mix(yNew, yBright, wHighlight);
            }
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-246
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/GAICCompositionModel.swift:178-188`
- Mô tả: Khi đọc đầu ra `scores` từ CoreML, dòng 184 dùng chỉ số tuyến tính `scoreArray[idx]` mà bỏ qua `scoreArray.strides` và `scoreArray.shape` (trái ngược với `fillBoxArray` ở dòng 237–249 vốn tính stride cẩn thận). Nếu ANE/CoreML trả về `MLMultiArray` đa chiều có padding stride > 1 ở chiều cuối, đọc tuyến tính `scoreArray[idx]` sẽ đọc trúng byte padding hoặc sai chỉ số.
- Bằng chứng:
```swift
                guard !cancellation.isCancelled,
                      let scoreArray = result.featureValue(for: "scores")?.multiArrayValue,
                      scoreArray.count >= Self.maxBoxes else { return nil }

                var batch = [Double]()
                batch.reserveCapacity(chunk.count)
                for idx in 0..<chunk.count {
                    let v = Double(truncating: scoreArray[idx])
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-247
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/FilmFilterEngine.swift:188-206,337-348,468-482,532-553`
- Mô tả: `FilmFilterEngine.init()` tạo `CIContext` dùng `.workingFormat: CIFormat.RGBAh` (64-bit/pixel) nhưng KHÔNG đặt `.cacheIntermediates: false` (khác với `DualCameraAssetRecorder` / `EffectVideoAssetRecorder`). Các hàm chụp ảnh tĩnh (`applyPreset(to:CGImage)`, `applySubtleAISharpness`, `applyPresetAndAIParameters`, `applyAIColorParameters`) không bao giờ gọi `context.clearCaches()` (chỉ `rankBestFilmPreset` gọi ở dòng 655), khiến GPU/RAM giữ lại lượng lớn texture trung gian sau mỗi ảnh 12MP/48MP.
- Bằng chứng:
```swift
        let baseOptions: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .priorityRequestLow: false,
            .workingColorSpace: linearCS,
            .workingFormat: CIFormat.RGBAh
        ]
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-248
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/FilmFilterEngine.swift:310-348,505-541`
- Mô tả: Nhánh fallback CoreImage của `applyPreset(to:CGImage)` (337–347) và `applyPresetAndAIParameters(to:CGImage)` (522–540) bỏ qua hoàn toàn `activeLightLeak` (mặc dù guard đầu hàm đã xét `!lightLeak.isIdentity`) và không bao giờ gọi callback `onLightLeakCaptureConsumed?()`, gây lệch hành vi so với nhánh Metal (322, 330–332, 505, 514–516).
- Bằng chứng:
```swift
        let ciImage = CIImage(cgImage: image)
        guard let filteredCI = applyPreset(to: ciImage, preset: preset, intensity: intensity),
              let baseCG = context.createCGImage(
                filteredCI,
                from: filteredCI.extent,
                format: .RGBA8,
                colorSpace: image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
              ) else {
            return dateStamp.isEnabled ? (VintageDateStampRenderer.imprint(on: image, style: dateStamp) ?? image) : image
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-249
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/FilmSimulations/FilmSimulationCore.swift:204-241,549-588`
- Mô tả: `CCDNoiseTextureLoader.shared` (tải 15 ảnh PNG `CIImage`) và `CubeLUTLoader.shared` (tải từng LUT 32³ ~512KB vào `cache: [String: Data]`) lưu cache vĩnh viễn trong RAM mà không có phương thức `clearCache()` và không lắng nghe `UIApplication.didReceiveMemoryWarningNotification` (kể cả `FilmFilterEngine.clearCache()` cũng không dọn hai cache này). Ngoài ra `CCDNoiseTextureLoader.getNoiseImage(index:)` (222) sẽ crash `Index out of range` nếu nhận `index < 0` vì `idx % noiseImages.count` mang dấu âm trong Swift.
- Bằng chứng:
```swift
            let idx = index ?? Int.random(in: 0..<noiseImages.count)
            let img = noiseImages[idx % noiseImages.count]
...
        public static let shared = CubeLUTLoader()
        private var cache: [String: Data] = [:]
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-250
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/FilmSimulations/VintageCamSimulations.swift:221-262`
- Mô tả: `applyCPM35` có 3 bất cập: (1) gọi thẳng `CIColorCubeWithColorSpace` (241–249) bỏ qua `FilmSimulationCore.applyColorCube`, nên mất bước nén gamut Display P3 + C1 highlight rolloff (`FilmicColorScience.applyPreLUTGamutAndHighlightProtection`); (2) chạy `CIGaussianBlur` ở độ phân giải gốc 100% (229–235) ngay cả khi `isRealtimePreview == true` và trên ảnh 48MP; (3) bình luận dòng 236 ghi *"Highlight-only optical bloom (ZERO full-frame milky haze on dark shadows/leaves)"*, nhưng dòng 237 lại gọi `applyLensDiffusion` (làm mờ toàn khung không lọc ngưỡng sáng rồi `CIScreenBlendMode`, gây mù toàn khung kể cả vùng tối).
- Bằng chứng:
```swift
        if let blur1 = CIFilter(name: "CIGaussianBlur") {
            blur1.setValue(out.clampedToExtent(), forKey: kCIInputImageKey)
            blur1.setValue(sigma1, forKey: kCIInputRadiusKey)
            if let b1 = blur1.outputImage?.cropped(to: extent) {
                out = FilmSimulationCore.applyIntensityBlend(original: out, filtered: b1, intensity: 0.34)
            }
        }
        // Scale 2: Highlight-only optical bloom (ZERO full-frame milky haze on dark shadows/leaves)
        out = FilmSimulationCore.applyLensDiffusion(out, intensity: 0.14, radius: Float(max(4.0, 14.0 * scaleRef)))

        if let cubeData = FilmSimulationCore.load3DLUT(named: "CPM35-Dazz", dimension: 32) {
            let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            if let cube = CIFilter(name: "CIColorCubeWithColorSpace") {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-251
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/FilmSimulations/FilmSimulationCore.swift:319-335`
- Mô tả: Khác với `applyHalationGlow` và `applyLensDiffusion` đã chuyển sang blur 1/4 độ phân giải để khớp WYSIWYG 60 FPS, `applyCCDBloom` bỏ qua hoàn toàn khi `isRealtimePreview == true` (gây lệch màu/bloom giữa preview và ảnh chụp cũng như mất bloom ở nhánh CI fallback quay video), còn khi chụp 48MP lại chạy `CIBloom` ở độ phân giải gốc toàn khung rất nặng GPU.
- Bằng chứng:
```swift
    public static func applyCCDBloom(
        _ input: CIImage,
        intensity: Float = 0.22,
        radius: Float = 9.0
    ) -> CIImage {
        guard intensity > 0.01, !isRealtimePreview else { return input }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-252
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/HighFidelityVideoExporter.swift:19-35` & `253-264`
- Mô tả: `MasterFrameConfig.videoTag` được caller truyền vào nhưng bị bỏ qua hoàn toàn trong `export()`; dòng 254 luôn tự tạo chuỗi mới `vTag = "\(resLabel) · \(exportFPS)fps"` và truyền vào `renderFooterBarImage`.
- Bằng chứng:
```swift
let resLabel = max(videoContentSize.width, videoContentSize.height) >= 3600 ? "4K" : "1080p"
let vTag = "\(resLabel) · \(exportFPS)fps"
let footerCG = MasterWatermarkRenderer.shared.renderFooterBarImage(
    ...
    videoTag: vTag
)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-253
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:1150-1179`, `1276-1298`, `1314-1326`
- Mô tả: `addOrUpdateProfile` không bao giờ cập nhật profile cũ mà luôn tạo `UUID()` mới và chèn trùng vào đầu `savedProfiles`. Nghiêm trọng hơn, `addOrUpdateProfile` lưu key vào cả Keychain theo profile lẫn Keychain cấp provider (`ai_provider_key_<provider>`, `"openrouter_api_key"`), nhưng `deleteProfile` chỉ xóa key theo `profile.id` — để sót key cấp provider trong Keychain nên `apiKey` getter vẫn tiếp tục đọc lại và gửi API key đã xóa dù người dùng đã xóa hết profile.
- Bằng chứng:
```swift
KeychainHelper.standard.save(trimmedKey, forKey: keychainKeyForProvider(provider, profileID: profile.id))
KeychainHelper.standard.save(trimmedKey, forKey: keychainKeyForProvider(provider))
if provider == .openRouter {
    KeychainHelper.standard.save(trimmedKey, forKey: "openrouter_api_key")
}
savedProfiles.insert(profile, at: 0)
```
```swift
public func deleteProfile(_ profile: AIConnectionProfile) {
    KeychainHelper.standard.delete(forKey: keychainKeyForProvider(profile.provider, profileID: profile.id))
    savedProfiles.removeAll { $0.id == profile.id }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-254
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:786-799`, `902-926`, `3201-3218`
- Mô tả: Schema structured output của Gemini yêu cầu field `"warmth"`, `GeminiStructuredColorRecipe.toDictionary()` ánh xạ `warmth` vào `"temperature_k"` (bỏ luôn `vibrance` và `sharpness`), `parseGeminiResponse` đọc `temperature_k ?? warmth` vào `temperatureK` trong khi `warmthShift` chỉ đọc từ `"warmth_shift"` (luôn `0.0`), và `GeminiColorRecipe.asAIColorParameters` hoàn toàn không sử dụng `temperatureK`. Do đó mọi thông số điều chỉnh độ ấm (`warmth`) từ Gemini Structured Output đều bị mất hoàn toàn.
- Bằng chứng:
```swift
if let v = warmth { dict["temperature_k"] = v }
```
```swift
temperatureK: parseFloat(colorJson["temperature_k"] ?? colorJson["warmth"], defaultVal: 5500),
...
warmthShift: clampF(colorJson["warmth_shift"], -0.40, 0.40, 0.0),
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-255
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:459-464`, `587-595`, `605-614`, `727`
- Mô tả: Ba lỗi logic định tuyến model: (1) Trong `normalizeModelID`, điều kiện `lower.contains("qwen") && lower.contains("vl")` (dòng 587) bắt luôn cả `"qwen/qwen3-vl-30b-a3b-instruct"` và ép về `"qwen/qwen2.5-vl-72b-instruct"`, làm nhánh `qwen3` (dòng 593) không bao giờ chạy cho model Qwen3-VL. (2) Trong `fallbackChain` của `.pollinations`, điều kiện `cleanModel.contains("5.4")` (dòng 605) che khuất hoàn toàn 2 nhánh `else if` ở dòng 611–614 (`"pollinations/gpt-5.4-mini"` bị ép sang `"openai/gpt-4o-mini"` thay vì `"gemini"`). (3) `technicalModelID` của `.qwen25VL32BFree` trả về `"qwen/qwen2.5-vl-72b-instruct"` (sai dung lượng và bỏ mất hậu tố `:free` giống `.qwen25VL72BFree`/`.qwen3VLFree`), khiến `freeOnly` ở dòng 727 thành `false` và gọi endpoint trả phí trên OpenRouter.
- Bằng chứng:
```swift
if lower.contains("qwen") && (lower.contains("72b") || lower.contains("73b") || lower.contains("2.5") || lower.contains("vl")) {
    return "qwen/qwen2.5-vl-72b-instruct"
}
...
if lower.contains("qwen3") || lower.contains("qwen-3") {
    return "qwen/qwen3-vl-30b-a3b-instruct"
}
```
```swift
if cleanModel == "auto" || cleanModel.isEmpty || cleanModel.contains("5.4") {
    cleanModel = "openai/gpt-4o-mini"
...
} else if cleanModel == "pollinations/gpt-5.4-mini" {
    cleanModel = "gemini"
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-256
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:1116-1135`, `1692-1693`, `1928-1976`, `2365-2378`, `2508-2512`
- Mô tả: (1) `analyzeForComposition` nhận 3 tham số `sceneContext`, `subjectRect`, `faceRects` nhưng không dùng bất kỳ tham số nào trong thân hàm. (2) `usesInteractionsEndpoint(for:)` luôn trả về `false`, làm 2 nhánh retry Interactions API (`1692-1693`, `2365-2378`) thành dead code không thể tới, và tham số `forceGenerateContent` (kể cả trong `buildURL`) hoàn toàn vô tác dụng. (3) `analyzeVideoCinematography` là stub rỗng không bao giờ gọi `completion` (nếu từng được gọi sẽ treo caller).
- Bằng chứng:
```swift
public static func usesInteractionsEndpoint(for modelID: String) -> Bool {
    // Disabled: Google AI Studio API keys do not support /v1beta/interactions (hangs or times out).
    // All models use the universal, official, ultra-fast /v1beta/models/{model}:generateContent endpoint.
    return false
}
```
```swift
@discardableResult
public func analyzeVideoCinematography(
    ...
) -> VideoCinematographyRequest {
    return VideoCinematographyRequest()
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-257
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/GeminiService.swift:1984` & `2003`
- Mô tả: `analyzeSceneColorAndGrade` và `analyzeAndSelectBestFilmPreset` gọi `Self.extractColorMetrics(from: image)` (vẽ `CGImage` độ phân giải cao xuống bitmap 48×48 bằng CPU `CGContext.draw`) đồng bộ ngay trên thread gọi (thường là Main Thread), dù bản thân `analyzeForComposition` đã có sẵn bước chạy `extractColorMetrics` trên `DispatchQueue.global(qos: .userInitiated)` tại dòng 1957.
- Bằng chứng:
```swift
let metrics = colorMetrics ?? Self.extractColorMetrics(from: image)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-258
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/MasterWatermarkRenderer.swift:207-266`
- Mô tả: `drawFooterBar` vẽ tên thiết bị căn trái (`x = hPadding`) và cụm `[Logo] | [Thông số]` căn phải (`rightClusterStartX = imgW - hPadding - rightClusterWidth`) mà không có kiểm tra giao nhau, thu nhỏ chữ hay cắt bớt. Trên video dọc 9:16 chuẩn (`1080 × 1920`, `barHeight = 168`), `"ALIGN STUDIO ULTRA"` ở bên trái và `[Logo] | 24mm f/1.8 1080p · 60fps ISO100` ở bên phải vượt tổng bề rộng khả dụng (`961 px`) và **vẽ đè trực tiếp lên nhau**.
- Bằng chứng:
```swift
let rightClusterWidth = logoDiameter + dividerSpacing + dividerWidth + dividerSpacing + specSize.width
let rightClusterStartX = imgW - hPadding - rightClusterWidth
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-259
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/MechanicalShutterEngine.swift:93-100`, `138-146`, `169-217`
- Mô tả: Cả 6 setter cài đặt (`selectedProfile`, `soundVolume`, `hapticIntensity`, `respectSilentSwitch`, `enableHalfPressHaptic`, `enableMechanicalDialTicks`) đều ghi xuống `UserDefaults.standard` qua `Keys.*`, nhưng `init()` gán cứng giá trị mặc định và **không hề đọc lại bất kỳ key nào từ `UserDefaults`**. Mọi thay đổi cài đặt âm thanh/rung bị mất sạch mỗi khi mở lại app.
- Bằng chứng:
```swift
private init() {
    // Mặc định luôn tự động khớp màn trập & rung theo dòng máy phim/chế độ đang chụp (ẩn cấu hình thủ công trong Cài đặt)
    _selectedProfile = .autoMatch
    _soundVolume = 0.80
    _hapticIntensity = 0.92
    _respectSilentSwitch = false
    _enableHalfPressHaptic = true
    _enableMechanicalDialTicks = true
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-260
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/MechanicalShutterEngine.swift:134-136`, `288-306`, `394`, `442`, `452`, `483`
- Mô tả: (1) `lastHalfPressTime` (dòng 292–293) và `lastDialTickTime` (dòng 304–305) bị đọc/ghi ngoài `lock` (trái ngược với `lastShutterFireTime`). (2) `supportsHaptics` bị ghi trên `audioQueue` (dòng 442) trong khi đọc không lock trên thread gọi (dòng 452, 483) — data race. (3) Ba `UIImpactFeedbackGenerator` (dòng 134–136) được khởi tạo trong `init()`, sẽ vi phạm Main Thread của UIKit nếu `MechanicalShutterEngine.shared` lần đầu được chạm từ background queue. (4) Force unwrap `!` không cần thiết tại dòng 394: `AVAudioFormat(standardFormatWithSampleRate: self.sampleRate, channels: 2)!`.
- Bằng chứng:
```swift
let now = CACurrentMediaTime()
guard now - lastDialTickTime >= 0.036 else { return }
lastDialTickTime = now
```
```swift
let format = AVAudioFormat(standardFormatWithSampleRate: self.sampleRate, channels: 2)!
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-261
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/MainSubjectLockTracker.swift:244-269`
- Mô tả: `snapAndLock` chạy `snapWithFastDownscaledMask` (~15ms) bất đồng bộ trên `workQueue` rồi gọi thẳng `self.startTracking(...)` mà không có token `generation` kiểm tra hủy. Nếu người dùng thoát/tắt tracking (`stopAndRelease()`) trong lúc mask Vision đang chạy, `snapAndLock` hoàn tất ngay sau đó sẽ tự kích hoạt lại tracking và CoreMotion 200Hz ngoài ý muốn.
- Bằng chứng:
```swift
workQueue.async { [weak self] in
    guard let self else { return }
    let resolved: (rect: CGRect, label: String?)
    ...
    self.startTracking(normalizedRect: resolved.rect, initialPixelBuffer: bufferBox?.buffer, zoom: zoom)
    completion(resolved.rect, resolved.label)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-262
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/LiveSubjectDetectorEngine.swift:238-247` & `294-305`
- Mô tả: Race condition gây "ghost boxes" sau `reset()`: `workQueue` đọc `(true, boxes, cb)` rồi nhả `stateLock` ở dòng 302; nếu `reset()` chạy kịp trước dòng 304 (`cb?(updatedBoxes)`), `reset()` xóa UI bằng `onBoxesUpdated?([])` nhưng ngay sau đó callback cũ từ `workQueue` ghi đè lại danh sách hộp cũ lên màn hình dù tính năng đã tắt.
- Bằng chứng:
```swift
let (valid, updatedBoxes, cb): (Bool, [LiveSubjectBox], (@Sendable ([LiveSubjectBox]) -> Void)?) = self.stateLock.withLock {
    guard self.generation == spec.gen else { return (false, [], nil) }
    let boxes = self.tracker.update(
        detections: rawDetections,
        includedKinds: includedKinds,
        timestamp: now
    )
    return (true, boxes, self.onBoxesUpdated)
}
if valid {
    cb?(updatedBoxes)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-263
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/LiveSubjectDetectorEngine.swift:101`, `138-140`, `227`, `253-261`
- Mô tả: (1) Ở trạng thái nhiệt `.critical`, `fastInterval = 1.0s` và `yoloInterval = 2.0s` đều lớn hơn `ttlSeconds = 0.85s` và ngưỡng xóa stale `0.58s` (dòng 139); ở `.serious`, `yoloInterval = 0.556s` cộng thời gian chạy YOLO cũng vượt `0.58s`. Kết quả là mọi track đều hết hạn trước lượt cập nhật tiếp theo, phá vỡ hoàn toàn UUID persistence và bộ làm mịn. (2) `LiveMultiSubjectTracker.update` chỉ NMS trên `detections` đầu vào (dòng 101) mà không NMS giữa các `tracks` đang tồn tại sau khi trộn pass Vision và YOLO, dễ để sót hộp chồng chéo tới 0.85s.
- Bằng chứng:
```swift
case .serious: return (1.0 / 3.5,  1.0 / 1.8)
case .critical: return (1.0, 2.0)
```
```swift
tracks.removeAll { track in
    includedKinds.contains(track.kind) && (timestamp - track.lastSeen) > 0.58
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-264
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/HorizonLevelerService.swift:99-114` & `263-284`
- Mô tả: Race condition khi gọi `stop()`: `processMotionSample` nhả `stateLock` ở dòng 263 trước khi gọi `DispatchQueue.main.async` ở dòng 267, và bên trong closure main-queue không kiểm tra lại `self.isRunning`. Nếu `stop()` chạy xen giữa dòng 263 và 267, closure của `processMotionSample` chạy sau closure reset của `stop()`, bật ngược `isReceivingMotion = true`, `isVisible = true`, rung haptic ma và gọi `onLevelStateUpdated` dù service đã dừng.
- Bằng chứng:
```swift
DispatchQueue.main.async { [weak self] in
    self?.isReceivingMotion = false
    self?.isVisible = false
}
```
```swift
DispatchQueue.main.async { [weak self] in
    guard let self else { return }
    self.rollDegrees = result.rollDegrees
    ...
    self.isVisible = result.isVisible
    if !self.isReceivingMotion {
        self.isReceivingMotion = true
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-265
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/HapticFeedbackService.swift:3-36`, `64-105`
- Mô tả: `HapticFeedbackService` không gắn `@MainActor`, không dispatch sang Main Thread, và không có lock bảo vệ `lastSnapTime`/`lastPadTickTime`, nhưng lại tạo và gọi trực tiếp 6 `UIFeedbackGenerator` của UIKit (`UIImpactFeedbackGenerator`, `UISelectionFeedbackGenerator`, `UINotificationFeedbackGenerator`). Nếu bất kỳ luồng camera/Vision nền nào gọi `triggerMagneticSnap()` / `triggerProximityPulse` / `triggerTrackingLostWarning()`, sẽ vi phạm quy tắc Main Thread của UIKit và gây data race trên biến thời gian debounce.
- Bằng chứng:
```swift
private let impactRigid = UIImpactFeedbackGenerator(style: .rigid)
...
private var lastSnapTime: TimeInterval = 0
private var lastPadTickTime: TimeInterval = 0
...
public func triggerMagneticSnap() {
    let currentTime = CACurrentMediaTime()
    guard currentTime - lastSnapTime > 0.35 else { return } // Debounce to prevent haptic fatigue
    lastSnapTime = currentTime
    
    impactRigid.impactOccurred(intensity: 1.0)
}
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-266
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Director.cpp:1445-1460`
- Mô tả: `ncv2_downsample_nv12_to_rgb()` chỉ kiểm tra `uvStride < srcW`, nhưng nếu `srcW` lẻ và `uvStride == srcW`, tại cột cuối `sx = srcW - 1` (số chẵn), `uvOff = (sx & ~1) = srcW - 1`, nên `uvRow[uvOff + 1]` đọc chỉ số `srcW == uvStride` — vượt biên 1 byte ngoài hàng UV (ở hàng cuối sẽ đọc vượt khỏi buffer).
- Bằng chứng:
```cpp
    if (yStride < srcW || uvStride < srcW) return;
...
            const int32_t sx = std::min(srcW - 1, static_cast<int32_t>((static_cast<float>(x) + 0.5f) * scaleX));
            const int32_t uvOff = (sx & ~1);
            const float Y = static_cast<float>(yRow[sx]);
            const float Cb = static_cast<float>(uvRow[uvOff]) - 128.0f;
            const float Cr = static_cast<float>(uvRow[uvOff + 1]) - 128.0f;
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 5c224b3) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-267
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeOpticsCore.cpp:726-764` (và `845-859`)
- Mô tả: Trong `noc_us_regularize_motion_field()`, vòng đếm `initialValid` (dòng 728) lọc `|dx| <= 64 && |dy| <= 64`, nhưng vòng khớp Huber-IRLS (dòng 752) không kiểm tra giới hạn `64.0f` này, cho phép tile vector đột biến lớn lọt vào vòng `iter == 0` (chưa có Huber weight) làm nổ hệ affine 3x3. Đồng thời `mv.sadError` không được kiểm tra `std::isfinite()`, nên 1 tile có `sadError = NaN` sẽ làm `meanAlignmentError = NaN` và đánh dấu sai `isReliable = false` cho cả frame.
- Bằng chứng:
```cpp
        if (mv.isInvalid == 0 && std::isfinite(mv.dx) && std::isfinite(mv.dy) &&
            std::fabs(mv.dx) <= 64.0f && std::fabs(mv.dy) <= 64.0f) {
            initialValid += 1;
            sadSum += static_cast<double>(mv.sadError);
        }
...
                if (mv.isInvalid != 0 || !std::isfinite(mv.dx) || !std::isfinite(mv.dy)) {
                    continue;
                }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-268
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeOpticsCore.cpp:869-891`
- Mô tả: Trong `noc_us_estimate_mad_sigma()`, `medianBin` được khởi tạo mặc định là `10`. Nếu tổng 128 bin nhỏ hơn `validSampleCount / 2` (ví dụ nhiều mẫu residual nằm vượt bin 127), vòng lặp kết thúc mà không `break` và rơi về `medianBin = 10` (ước lượng nhiễu thấp giả tạo) thay vì `127`. Ngoài ra `isoValue = NaN` vượt qua `clampf()` làm hàm trả về `NaN`.
- Bằng chứng:
```cpp
    const float safeISO = clampf(isoValue, 32.0f, 6400.0f);
...
    uint32_t cumulative = 0;
    uint32_t medianBin = 10;
    for (uint32_t i = 0; i < 128; ++i) {
        cumulative += histogram128[i];
        if (cumulative >= halfCount) {
            medianBin = i;
            break;
        }
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-269
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeHorizonLockCore.cpp:315-324` (và `126-134`)
- Mô tả: Trong `HorizonLockCore::computeTransform()`, hằng số nhả zoom `release = 0.045f` cố định theo mỗi lần gọi thay vì theo `dt`, làm tốc độ hạ zoom nhanh gấp 2x trên màn hình 120Hz so với 60Hz và phụ thuộc tần suất gọi; hơn nữa `lastRenderTime` chỉ cập nhật trong `pushQuaternion()`, nên nếu cảm biến tạm dừng, `sincePeak` không tăng tới `0.22` khiến zoom bị kẹt. Ngoài ra, `computeExactInscribedZoom()` tính `dx = cornerRelX[i] - shiftX` nhưng lại dùng dấu `+` cho `dy = cornerRelY[i] + shiftY` (ngược dấu `shakeNormY` so với `NativeOpticsCore.cpp:368`).
- Bằng chứng:
```cpp
            } else {
                const double sincePeak = std::max(0.0, lastRenderTime - lastZoomPeakTime);
                if (sincePeak >= 0.22) {
                    const float release = 0.045f;
                    smoothedAdaptiveZoom = std::max(
                        exactMinZoom,
                        smoothedAdaptiveZoom * (1.0f - release) + exactMinZoom * release
                    );
                }
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-270
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeMainSubjectTracker.cpp:569-595`
- Mô tả: `assistReanchor()` không reset vận tốc `vx, vy` (khiến bước `predictGyro()` tiếp theo đẩy hộp trượt theo vận tốc cũ), không cập nhật `anchorAspect` sau khi blend riêng `w` và `h` (khiến bước scale ở dòng 514 kéo `h` giật về tỉ lệ cũ), và không đặt lại `hadLowTextureTemplate = false` kể cả khi trích xuất patch thành công (khiến `adaptiveFine`/`adaptiveCoarse` vừa cập nhật bị bỏ qua hoàn toàn vì `updateVisual()` thoát sớm ở dòng 344).
- Bằng chứng:
```cpp
        cx = cx * 0.45f + newCx * 0.55f;
        cy = cy * 0.45f + newCy * 0.55f;
        w = clampf(w * 0.65f + newW * 0.35f, minAllowedW, maxAllowedW);
        h = clampf(h * 0.65f + newH * 0.35f, kMinBoxNorm, kMaxBoxNorm);
        clampState();
...
        if (extractNormalizedPatch<kFineSide>(luma, width, height, cx * static_cast<float>(width), cy * static_cast<float>(height), patchW, patchH, scratchFine)) {
            adaptiveFine = scratchFine;
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-271
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeOpticsCore.cpp:1386-1396`
- Mô tả: Trong `fitSingleQREdge()`, bước nội suy parabol sub-pixel kiểm tra `if (std::fabs(denom) > 1e-4f)` thay vì `if (denom < -1e-4f)`. Vì `bestIdx` tối đa hóa `g * distWeight` (đã nhân trọng số Gaussian khoảng cách) chứ không phải `g` nguyên bản, điểm `bestIdx` có thể nằm trên vùng lồi (`denom > 0`), khiến công thức parabol dịch `subStep` về phía cực tiểu (đẩy lệch khỏi biên QR thật).
- Bằng chứng:
```cpp
            const float denom = gPrev - 2.0f * gMid + gNext;
            float subStep = 0.0f;
            if (std::fabs(denom) > 1e-4f) {
                subStep = clampf(0.5f * (gPrev - gNext) / denom, -0.5f, 0.5f);
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-272
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeOpticsBridge.swift:31-43` (và `288-305`)
- Mô tả: `NOCTileMotionVector` được khai báo là Swift `struct` thuần (không `@frozen`, không import từ C header) nhưng địa chỉ bộ nhớ của nó lại được ép sang `UnsafeMutableRawPointer` và truyền thẳng cho C++ `static_cast<NOCTileMotionVector*>` trong `noc_us_regularize_motion_field_out`. Swift không bảo đảm thứ tự lưu trữ trường theo C layout cho struct thuần Swift, tiềm ẩn nguy cơ lệch offset khi trình biên dịch tối ưu hóa layout.
- Bằng chứng:
```swift
public struct NOCTileMotionVector: Sendable {
    public var dx: Float
    public var dy: Float
    public var sadError: Float
    public var isInvalid: UInt32
...
    let ok = _noc_us_regularize_motion_field_out(
        UnsafeMutableRawPointer(tileVectors),
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-273
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Director.cpp:700-1295` (và `NativeHorizonLockCore.cpp:160-337`, `NativeMainSubjectTracker.cpp:152-596`)
- Mô tả: Cả ba lõi stateful C++ (`ComposeV2DirectorCore`, `HorizonLockCore`, `MainSubjectTrackerCore`) đều không có khóa đồng bộ nội bộ (`std::mutex`/atomic), dù API được thiết kế cho các luồng tốc độ khác nhau (CoreMotion 200Hz, camera video 30/60fps, render/UI 120Hz). Nếu các call sites Swift (nằm ngoài batch B08) không bọc toàn bộ truy cập trên cùng handle trong cùng một lock/serial queue, sẽ xảy ra C++ data race (UB) làm hỏng ring buffer hoặc state.
- Bằng chứng:
```cpp
struct ComposeV2DirectorCore {
    PoseRingBuffer poseRing;
    Intrinsics liveOptics;
    SphericalTangentESKF subjectESKF;
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-274
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp:1967-1978`
- Mô tả: Trong tinh chỉnh sub-pixel parabol của `runVisualPatchPass`, `bestFineX` bị ghi đè cập nhật trước khi tính `sU = evalAt(bestFineX, bestFineY - 1)` và `sD = evalAt(bestFineX, bestFineY + 1)`, nhưng `denomY` vẫn dùng `bestFineRawZncc` đo ở `bestFineX` cũ — gây lệch nghiệm parabol trục Y hoặc làm `denomY >= 0` bỏ qua bước refine Y.
- Bằng chứng:
```cpp
            if (std::fabs(denomX) > 1e-4f && denomX < 0.0f) {
                bestFineX = clampf(bestFineX + clampf((sL - sR) / denomX, -0.5f, 0.5f), 2.0f, static_cast<float>(width - 3));
            }
            const float sU = evalAt(bestFineX, bestFineY - 1.0f);
            const float sD = evalAt(bestFineX, bestFineY + 1.0f);
            const float denomY = 2.0f * (sU - 2.0f * bestFineRawZncc + sD);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-275
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp:97-125, 1094-1142`
- Mô tả: `nvmt_estimate_global_motion_luma` chấp nhận kích thước từ `32x32`, nhưng `buildHalfPyramidLevel` ép `dstW = max(16, srcW / 2)`. Khi `width` hoặc `height` thuộc `[32, 63]`, tầng L2 bị kẹp ở `16` thay vì `width / 4`, vừa bôi nhòe nửa ảnh phải/dưới khi `x * 2 >= srcW`, vừa sai tỉ lệ với hằng số nhân `0.25f` và `2.0f` ở vòng tracking L2 -> L1.
- Bằng chứng:
```cpp
    dstW = std::max<int32_t>(16, srcW / 2);
    dstH = std::max<int32_t>(16, srcH / 2);
...
            float fx = px0 * 0.25f;
            float fy = py0 * 0.25f;
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-276
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp:906-945` & `AISmartFramingCamera/Services/NativeVideoMotionTracker.h:89`
- Mô tả: Header ghi `(ARM64 NEON + portable scalar fallback)` và dòng 920 ghi `// Fast path for orientation == 1 (.up) with pure 2x2 box averaging`, nhưng cả fast path `.up` lẫn code NEON đều chưa được hiện thực — luôn chạy vòng lặp scalar gọi `uprightToRawUV` cho từng pixel.
- Bằng chứng:
```cpp
    // Fast path for orientation == 1 (.up) with pure 2x2 box averaging
    const float invDstW = 1.0f / static_cast<float>(dstWidth);
    const float invDstH = 1.0f / static_cast<float>(dstHeight);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-277
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NeuralAdaptiveColorEngine.swift:279-285, 329-378`
- Mô tả: Data race / logic race khi nạp model trong `ensureLoadedIfPossible`: (1) Luồng A đặt `didAttemptLoad = true` rồi mở khóa để load `MLModel` từ đĩa; luồng B gọi `analyze(cgImage:)` trong lúc A đang load sẽ thấy `didAttemptLoad == true && classifierModel == nil` nên thoát sớm và fallback sang non-neural dù model hợp lệ; (2) nếu `didReceiveMemoryWarningNotification` gọi `releaseModelMemory()` trong lúc A đang load, A hoàn tất và ghi ngược `loadedModel` vào lại bộ nhớ ngay sau khi cảnh báo RAM đã dọn.
- Bằng chứng:
```swift
        if didAttemptLoad && resourceDirectory == nil {
            lock.unlock()
            return
        }
        didAttemptLoad = true
        lock.unlock()
...
        lock.lock()
        classifierModel = loadedModel
        basisLUTsFloat32 = loadedBasis
        lock.unlock()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-278
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NeuralAdaptiveColorEngine.swift:479-490`
- Mô tả: `predictBasisWeights` ghi dữ liệu vào `inputArray.dataPointer` bằng `planeStride = side * side` cứng mà không đọc `inputArray.strides`. Nếu CoreML cấp phát `MLMultiArray` có padding stride (đặc biệt trên ANE), dữ liệu sẽ bị ghi lệch kênh/hàng.
- Bằng chứng:
```swift
        let planeStride = side * side
        let ptr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)
        let inv255: Float32 = 1.0 / 255.0
        for p in 0..<planeStride {
            let off = p * 4
            ptr[p] = Float32(rgba[off]) * inv255
            ptr[planeStride + p] = Float32(rgba[off + 1]) * inv255
            ptr[2 * planeStride + p] = Float32(rgba[off + 2]) * inv255
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-279
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:832-848`
- Mô tả: `NeuralSubjectIntelligenceEngine.init()` là `public init()` (không chỉ dùng singleton) nhưng vứt bỏ token của `NotificationCenter.default.addObserver(forName:object:queue:using:)` (`_ =`) và không có `deinit`, làm rò rỉ vĩnh viễn block observer trong `NotificationCenter` cho mỗi instance không phải singleton (ví dụ trong unit test hoặc preview).
- Bằng chứng:
```swift
    public init() {
...
        #if canImport(UIKit)
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleReleaseAllModelCaches()
        }
        #endif
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-280
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:569-631`
- Mô tả: `SemanticCropRanker` là `private final class` chỉ hiển thị nội bộ file này, nhưng method `scoreProposalsSemantically(_:role:fullScores:pixelBuffer:orientation:cancellation:)` (63 dòng) không còn bất kỳ nơi nào gọi trong toàn file (đã bị thay thế bởi `scoreProposalsFromSpatialProfile`).
- Bằng chứng:
```swift
    func scoreProposalsSemantically(_ proposals: [CompositionProposal],
                                    role: SemanticCompositionRole,
                                    fullScores: [String: Double],
                                    pixelBuffer: CVPixelBuffer,
                                    orientation: CGImagePropertyOrientation,
                                    cancellation: CompositionAnalysisCancellation) -> [CompositionProposal] {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-281
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:813, 825-831, 956-993`
- Mô tả: `consumeLastDiagnostic()` khóa cùng `analysisLock` mà `analyzeComposition()` giữ trọn vẹn suốt nhiều giây chạy Vision/CoreML/Depth/Director. Nếu caller (ví dụ UI/MainActor) gọi `consumeLastDiagnostic()` khi phiên phân tích đang chạy, thread gọi sẽ bị đóng băng nhiều giây (priority inversion / UI freeze).
- Bằng chứng:
```swift
    func consumeLastDiagnostic() -> DetailedCompositionDiagnostic? {
        analysisLock.lock()
        defer { analysisLock.unlock() }
        let snap = lastDiagnosticSnapshot
        lastDiagnosticSnapshot = nil
        return snap
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-282
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ProPhotoManualControlsService.swift:484-503` & `1229-1234`
- Mô tả: Khi chuyển ống kính (`handleHardwareLensChanged` -> `syncHardwareCapabilities(reapplyActiveOverrides: true)`), dòng 484 ghi đè `self.currentEVBias` bằng `liveBias` (0.0 của ống kính mới) TRƯỚC khi gọi `reapplyOverridesAfterLensChange()` ở dòng 502. Do đó nhánh `else if abs(currentEVBias) >= 0.05` (dòng 1232) luôn sai và EV Bias của người dùng luôn bị xóa trắng khi đổi lens.
- Bằng chứng:
```swift
                self.currentEVBias = Self.clamp(liveBias, lower: safeMinEV, upper: safeMaxEV, fallback: 0.0)
                ...
                if reapplyActiveOverrides && self.isActive {
                    self.reapplyOverridesAfterLensChange()
                }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-283
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ProPhotoManualControlsService.swift:905-926`
- Mô tả: `toggleWhiteBalanceLock()` không xử lý trường hợp mở khóa (`nextLocked == false`) khi `isAutoWB == false` (ví dụ đang dùng GPU WB trên Virtual Multi-Camera đã khóa AWB phần cứng). Cả hai nhánh `if !nextLocked && isAutoWB` và `if nextLocked` đều không chạy -> UI báo đã mở khóa nhưng phần cứng camera vẫn kẹt `.locked`.
- Bằng chứng:
```swift
        let nextLocked = !isWhiteBalanceLocked
        isWhiteBalanceLocked = nextLocked
        if !nextLocked && isAutoWB {
            restoreContinuousAutoWhiteBalance()
            return
        }
        if nextLocked {
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-284
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/ProPhotoManualControlsService.swift:113` & `508-538`
- Mô tả: Lớp `ProPhotoManualControlsService` là `ObservableObject` nhưng không gắn `@MainActor`; hàm `updateLiveMeasurements(...)` ghi thẳng 7 thuộc tính `@Published` và `lastDisplayZoom` không dispatch về main queue. Nếu caller gọi từ camera output queue sẽ gây data race với `pollLiveHardwareTelemetry()` và vi phạm yêu cầu main-thread của SwiftUI.
- Bằng chứng:
```swift
    public func updateLiveMeasurements(
        iso: Float,
        shutterDuration: Double,
        lensPosition: Float,
        displayZoom: CGFloat
    ) {
        lastDisplayZoom = displayZoom
        guard isActive else { return }
  ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-285
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/PhotographicStyleMetalKernel.swift:376-381` & `401`
- Mô tả: `static let isMetalAvailable` kích hoạt biên dịch đồng bộ runtime 320 dòng nguồn MSL bằng `device.makeLibrary(source:options:)` ngay lần gọi đầu tiên (thường trên Main Thread hoặc live preview thread), gây khựng 50–200ms thay vì dùng shader biên dịch sẵn trong `.metallib`.
- Bằng chứng:
```swift
            let library = try device.makeLibrary(source: Self.metalSource, options: nil)
            guard let function = library.makeFunction(name: "photographicStyleGrade") else {
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-286
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotographicStyleMetalKernel.swift:181-185, 272, 360` vs `469-470, 483-484`
- Mô tả: Hành vi giữa Metal kernel và `applyCoreImageFallback` mâu thuẫn hoàn toàn với style Monochrome: Metal giữ 100% đơn sắc ngay cả khi `palette == 0` (dùng `palette` điều khiển highlight gain), còn CoreImage fallback bỏ qua luôn style khi `palette < 0.005` và hòa trộn độ bão hòa `1.0 - p`.
- Bằng chứng:
```metal
        bool isMono = u.gradeA.w > 0.5f;
        if (!isMono && palette <= 0.001f) {
            outTexture.write(raw, gid);
            return;
        }
  ```
  ```swift
        let p = max(0.0, min(1.0, style.palette))
        guard p >= 0.005 else { return image }
        ...
        if style.preset.isMonochrome {
            out = FilmSimulationCore.applyColorControls(out, contrast: 1.0, saturation: 1.0 - p, brightness: 0.0)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-287
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotoboothTimelapseEngine.swift:30-43` & `83-143`
- Mô tả: Race condition sau `resetAll()` hoặc `clearSlot(_:)`: Frame đang được render bất đồng bộ trên `workQueue` không có biến đếm thế hệ (generation token), nên khi hoàn tất sau lúc người dùng chụp lại ô hoặc reset phiên vẫn ghi chèn frame cũ vào `framesBySlot` và `decodedImagesBySlot`.
- Bằng chứng:
```swift
    public func clearSlot(_ slotIndex: Int) {
        lock.withLock {
            framesBySlot[slotIndex] = []
            decodedImagesBySlot[slotIndex] = []
        }
    }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-288
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PhotoboothTimelapseEngine.swift:111-116`
- Mô tả: Đọc `FilmFilterEngine.shared.activePhotographicStyle` hai lần trực tiếp trên `workQueue` nền mà không chụp snapshot đồng bộ. Nếu thuộc tính này được thay đổi từ MainActor đồng thời sẽ xảy ra data race hoặc kiểm tra `.isIdentity` lệch với giá trị truyền vào `applyPhotographicStyle`.
- Bằng chứng:
```swift
                } else if !FilmFilterEngine.shared.activePhotographicStyle.isIdentity {
                    ci = FilmFilterEngine.shared.applyPhotographicStyle(
                        to: ci,
                        style: FilmFilterEngine.shared.activePhotographicStyle
                    )
                }
  ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-289
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotoDarkroomRenderEngine.swift:322-330, 1542-1553, 1825-1836`
- Mô tả: Truyền trực tiếp `cgImage.colorSpace` vào `ciContext.createCGImage(..., format: .RGBA8, colorSpace: outputCS)` và `CGContext(..., bitmapInfo: premultipliedLast)`. Nếu ảnh gốc có color space không phải RGB (Grayscale, Indexed, CMYK), `CGContext` và `createCGImage` trả về `nil`, khiến toàn bộ chỉnh sửa Darkroom bị bỏ qua (trả ảnh gốc), `downsampleCG` không thu nhỏ được ảnh 48MP, và `renderPureBorderFrame` mất khung viền.
- Bằng chứng:
```swift
            let outputCS = cgImage.colorSpace ?? srgbColorSpace
            guard var outputCG = ciContext.createCGImage(
                working,
                from: finalExtent,
                format: .RGBA8,
                colorSpace: outputCS
            ) else {
                return cgImage
            }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-290
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotoDarkroomRenderEngine.swift:739-758`
- Mô tả: `cachedHSLAndCurvesCubeData` thiếu `dimension` trong `ColorCubeCacheKey`, và khi hai luồng (`renderQueue`, `thumbQueue`, `renderFullResolutionAsync`) cùng cache-miss trên cùng một `key`, cả hai đều `append(key)` vào `cubeCacheOrder`, làm mục trùng lặp chiếm slot và sau này `removeValue(forKey: oldest)` xóa nhầm bản đang dùng.
- Bằng chứng:
```swift
        let built = buildHSLAndCurvesCubeData(hsl: hsl, curves: curves, dimension: dimension)
        cacheLock.lock()
        cubeCache[key] = built
        cubeCacheOrder.append(key)
        if cubeCacheOrder.count > 12 {
            let oldest = cubeCacheOrder.removeFirst()
            cubeCache.removeValue(forKey: oldest)
        }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-291
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/PhotoboothAssetManager.swift:399-413, 483-499, 552-558`
- Mô tả: Nuốt lỗi ghi file (`try? pngData.write(...)` / `try? data.write(...)`) trong `createCutoutStickerFromPhoto`, `generateAISticker` và `generateAIFrameTexture`, nhưng vẫn chèn mục vào mảng `customStickers`/`customAIFrameFilenames`, ghi `UserDefaults` và báo thành công. Nếu ghi đĩa lỗi (hết dung lượng), asset sẽ biến mất ở lần mở app sau.
- Bằng chứng:
```swift
        let dest = aiStickersDir.appendingPathComponent(filename)
        try? pngData.write(to: dest, options: .atomic)
        storeCachedUIImage(stickerImg, forKey: id)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-292
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotoboothAssetManager.swift:437-438, 513-514, 571-572`
- Mô tả: Cả 3 hàm `generateAISticker`, `generateAIFrameTexture` và `stylizeBoothPhotoWithAI` cùng ghi `isGeneratingAI = true; defer { isGeneratingAI = false }` mà không có `guard !isGeneratingAI` (khác với `downloadOnlinePack`). Nếu 2 tác vụ AI chạy chồng lên nhau, tác vụ xong trước sẽ reset `isGeneratingAI = false` dù tác vụ còn lại vẫn đang chạy.
- Bằng chứng:
```swift
        isGeneratingAI = true
        defer { isGeneratingAI = false }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-293
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotoboothAssetManager.swift:696-700`
- Mô tả: `fetchPollinationsImage` mã hóa `prompt` bằng `.urlPathAllowed` (vốn cho phép ký tự `/`). Nếu prompt người dùng chứa `/` (vd `"Y2K/90s"`), ký tự `/` không được encode thành `%2F`, phá vỡ cấu trúc đường dẫn URL của endpoint Pollinations.
- Bằng chứng:
```swift
    private func fetchPollinationsImage(prompt: String, width: Int, height: Int) async -> CGImage? {
        guard let encoded = prompt.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        let seed = Int.random(in: 1000...999999)
        let urlStr = "https://image.pollinations.ai/prompt/\(encoded)?width=\(width)&height=\(height)&seed=\(seed)&nologo=true"
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-294
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/PhotoboothStripRenderer.swift:838-840`
- Mô tả: Cấp phát một `DateFormatter()` mới trên mỗi lần vẽ `drawEditorialFooter` (mỗi lần render preview/export strip trên `@MainActor`), gây lãng phí khởi tạo ICU lặp lại và không khóa `Locale(identifier: "en_US_POSIX")` / lịch Gregorian (máy dùng lịch Phật giáo/Nhật sẽ in sai năm kiểu `2569`).
- Bằng chứng:
```swift
        let df = DateFormatter()
        df.dateFormat = "yyyy . MM . dd"
        let dateStr = df.string(from: Date())
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-295
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/PhotoboothStripRenderer.swift:8-142` & `1043-1060`
- Mô tả: Toàn bộ `renderStrip` (vẽ 300 DPI với 4–8 ảnh aspect-fill, sticker có shadow blur, và vòng lặp `.filmGrain` gọi hàng nghìn lần `cg.fill(CGRect)` đơn lẻ) bị khóa trên `@MainActor`, gây khựng UI rõ rệt khi xuất bản in hoặc kéo chỉnh bố cục/khung.
- Bằng chứng:
```swift
            while y < rect.height {
                var x: CGFloat = 0
                while x < rect.width {
                    idx = (idx &* 1103515245 &+ 12345) & 0x7FFFFFFF
                    if (idx % 3) == 0 {
                        cg.fill(CGRect(x: x, y: y, width: max(1.0, step * 0.35), height: max(1.0, step * 0.35)))
                    }
                    x += step
                }
                y += step
            }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-296
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/PhotographicCompositionModel.swift:118-119, 194, 270, 285, 353-355`
- Mô tả: Hai lãng phí CPU/RAM rõ rệt trên mỗi lần đánh giá ảnh: (1) `assess` giải mã `CompositionPhotoPixels.rgba(image:)` 2 lần liên tiếp (một lần trong `saliency.map` dòng 270 và lần nữa trong `resizedRGB` dòng 194, cấp phát/draw lại tối đa 4 MB đệm thừa); (2) `SpectralCompositionSaliency.transform` ở lượt forward DFT (dòng 285 truyền phần ảo toàn 0) vẫn chạy 2 phép nhân ma trận dày đặc `vDSP_mmulD` với ma trận toàn số 0 (`imaginarySine`, `ic` ở dòng 353, 355).
- Bằng chứng:
```swift
        let spectrum = transform(small, [Double](repeating: 0, count: small.count), width: w, height: h, inverse: false)
  ...
        let imaginarySine = multiply(imaginary, x.sine, rows: height, columns: width, inner: width)
        let rs = multiply(real, x.sine, rows: height, columns: width, inner: width)
        let ic = multiply(imaginary, x.cosine, rows: height, columns: width, inner: width)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-297
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PortraitFramingEvidence.swift:210-213` & `286-290`
- Mô tả: Hai điểm thưởng bố cục đẹp (`penalty -= 0.25` cho headroom lý tưởng 0.06..0.15 và `penalty = max(0, penalty - 0.35)` cho safe cut zone) bị triệt tiêu hoàn toàn bởi `max(0, penalty)` ở dòng 290 mỗi khi crop không có vi phạm nào. Kết quả là khung hình chuẩn xác hoàn hảo (`penalty` âm bị kẹp về `0.0`) có điểm phạt bằng y hệt khung hình headroom xấu 0.21 và không nằm trong vùng cắt an toàn (`0.0`).
- Bằng chứng:
```swift
        } else if (0.06...0.15).contains(headroomRatio) {
            // Khoang tho ly tuong
            penalty -= 0.25
        }
        ...
        if isSafeZone {
            penalty = max(0, penalty - 0.35)
        }

        return (max(0, penalty), safeBounds)
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-298
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ProVideoManualControlsService.swift:256-272` & `48-49`
- Mô tả: Chỉnh Kelvin/Tint thủ công trong Pro Video hoàn toàn không có tác dụng trên mọi iPhone Virtual Multi-Camera (`builtInTripleCamera`/`DualWide`, `isVirtualDevice == true`): nhánh `else` chỉ khóa `currentWhiteBalanceGains` rồi `return` mà không fallback sang GPU WB như `ProPhotoManualControlsService` và không báo UI không hỗ trợ. Ngoài ra hai biến `measuredLiveKelvin` / `measuredLiveTint` (dòng 48-49) không hề được cập nhật ở bất kỳ đâu trong file (`DỞ_DANG`, `CÓ THỂ` cập nhật ngoài file).
- Bằng chứng:
```swift
            guard !camera.isVirtualDevice,
                  camera.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
                  ... else {
                if camera.isWhiteBalanceModeSupported(.locked) {
                    do {
                        try camera.lockForConfiguration()
                        defer { camera.unlockForConfiguration() }
                        camera.setWhiteBalanceModeLocked(with: AVCaptureDevice.currentWhiteBalanceGains, completionHandler: nil)
                    } catch { ... }
                }
                return
            }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-299
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ProVideoManualControlsService.swift:123-195` & `222-227`
- Mô tả: Hai lỗi điều khiển phơi sáng Pro Video: (1) Không có vòng phản hồi bán tự động như `ProPhotoManualControlsService`, nên khi chỉnh ISO thủ công (để Shutter Auto) hoặc Shutter thủ công (để ISO Auto), `setExposureModeCustom` sẽ khóa cứng luôn thông số đang hiển thị là "Auto"; (2) `setManualEVBias` không khôi phục `.continuousAutoExposure` khi đang ở `.custom` nên thanh trượt EV vô tác dụng khi trước đó đã chỉnh ISO/Shutter.
- Bằng chứng:
```swift
    public func setManualEVBias(_ bias: Float) {
        let clamped = Self.clamp(bias, lower: minEVBias, upper: maxEVBias, fallback: currentEVBias)
        currentEVBias = clamped
        isAutoEV = abs(clamped) < 0.001
        CameraService.shared.setExposureBias(clamped)
    }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-300
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/ProVideoManualControlsService.swift:10` & `108-119`
- Mô tả: Trái ngược doc comment ("Published state is only committed on the main queue"), class không gắn `@MainActor` và `updateLiveMeasurements(...)` gán trực tiếp vào 3–4 `@Published` property mà không kiểm tra/dispatch về main queue.
- Bằng chứng:
```swift
    public func updateLiveMeasurements(iso: Float, shutterDuration: Double, lensPosition: Float) {
        ...
        measuredLiveISO = safeISO
        measuredLiveShutterSpeed = Self.finite(speed, fallback: 60)
        measuredLiveLensPosition = Self.clamp(lensPosition, lower: 0, upper: 1, fallback: measuredLiveLensPosition)
  ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-301
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraSharpFrameSelector.swift:20-44`
- Mô tả: `CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)` không kiểm tra kết quả `== kCVReturnSuccess`, nên nếu lock thất bại thì `defer` vẫn gọi unlock mất cân bằng và đọc con trỏ không hợp lệ. Ngoài ra nhánh format không hỗ trợ (dòng 43) lại trả về điểm nét giả rất cao `100.0` thay vì `0.0`.
- Bằng chứng:
```swift
    public func evaluateSharpness(of pixelBuffer: CVPixelBuffer) -> Float {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
...
        } else {
            return 100.0
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 58b31ed) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-302
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:318-362`
- Mô tả: `extractContiguousFloat32` chỉ có nhánh nhanh cho tensor packed `.float32` hoặc strided 2D `.float32`. Khi CoreML chạy trên Neural Engine (`.cpuAndNeuralEngine`) trả về `.float16` hoặc tensor 3D có padding stride, code rơi xuống vòng lặp `array[i].floatValue` tạo tới 131,072 đối tượng `NSNumber` mỗi dòng OCR, tốn CPU và áp lực bộ nhớ rất lớn.
- Bằng chứng:
```swift
        for i in 0..<expectedCount {
            out[i] = array[i].floatValue
        }
        return out
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-303
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:588-615`
- Mô tả: Ngân sách gọi CoreML VietOCR kiểm tra `vietOCRUsed < maxVietOCRNeuralRescueLines`, nhưng `vietOCRUsed` chỉ tăng khi VietOCR *thắng* vòng chọn ứng viên (dòng 614) chứ không tăng khi gọi `VietOCRCoreMLRecognizer.shared.recognize`. Nếu VietOCR thua hoặc trả `nil`, nó vẫn tiếp tục bị gọi vượt giới hạn 8 dòng (tối đa đủ 12 dòng).
- Bằng chứng:
```swift
                    let shouldInvokeVietOCR = vietOCRUsed < maxVietOCRNeuralRescueLines
                        && !preAssess.isCodeOrNumericDominant
...
            } else if winner.source == .vietOCRNeural {
                vietOCRUsed += 1
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-304
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:472-487`, `563`, `652`, `703-708`
- Mô tả: `runVisionFullPagePassA` nuốt im lỗi Vision (`catch { return [] }`), rồi `recognizeDocument` lưu kết quả rỗng đó vào `sessionCache` (dòng 484). Tương tự, nếu `Task.isCancelled` bật giữa vòng lặp dòng 563 (bỏ qua Pass B/C), kết quả chưa hoàn thiện vẫn bị ghi đè vào `sessionCache` ở dòng 652, làm các lần mở OCR sau trả về kết quả lỗi/thiếu mãi mãi.
- Bằng chứng:
```swift
        do {
            try handler.perform([request])
            return request.results ?? []
        } catch {
            return []
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-305
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/UltraSharpService.swift:225-258` & `307-312` & `443-464`
- Mô tả: (1) Trong vòng lặp streaming từng frame 12MP (`makeScopedTexture`), `CVMetalTextureCacheFlush` không bao giờ được gọi giữa các vòng lặp nên `CVMetalTextureCache` có thể giữ lại toàn bộ các `IOSurface` 48MB cho đến hết pipeline. (2) GPU pool (~195MB) vẫn được giữ nguyên trong khi `makeCGImage` và `decodeEnhancedCGImage` cấp phát thêm tới ~146MB CPU RAM (gồm bản copy thừa `Data(enhanced)` ở dòng 464).
- Bằng chứng:
```swift
            autoreleasepool {
                guard let secBuffer = UltraSharpCaptureController.decodeFullResolutionPixelBuffer(
                    from: secShot.encodedData,
                    maxPixelSize: maxDecodeDim
                ),
                      let (secTexture, secCVKeepAlive) = metalEngine.makeScopedTexture(from: secBuffer) else {
                    return
                }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-306
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/UltraSharpCaptureController.swift:321-329`
- Mô tả: Ở nhánh không nén (`startBurstCapture`), `UltraSharpFrame` truyền nhầm `exposureDuration: timestamp` (thời điểm chụp theo đồng hồ hệ thống) thay vì tốc độ màn trập từ EXIF (`kCGImagePropertyExifExposureTime`).
- Bằng chứng:
```swift
            let ultraFrame = UltraSharpFrame(
                index: currentIndex,
                pixelBuffer: pixelBuffer,
                timestamp: timestamp,
                iso: iso,
                exposureDuration: timestamp,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-307
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/UltraSharpService.swift:391-424` & `488-500`
- Mô tả: Các nhánh `fallbackToReferenceBuffer`, `finishWithCancellation` và `finishWithFailure` không gọi `progressHandler` với trạng thái kết thúc (`.completed` / `.cancelled` / `.failed`), dễ làm overlay tiến trình trên UI kẹt ở trạng thái đang xử lý.
- Bằng chứng:
```swift
    private func finishWithCancellation(completion: @escaping @Sendable (Result<UltraSharpFusionResult, Error>) -> Void) {
        stateLock.lock()
        isProcessing = false
        stateLock.unlock()
        completion(.failure(CameraServiceError.captureTimedOut))
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-308
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/UltraSharpMetalEngine.swift:260-300`
- Mô tả: `ensureStreamingPool` gán sớm `currentWidth`/`currentHeight` trước khi cấp phát, và điều kiện tái sử dụng ở dòng 262-265 chỉ kiểm tra `accumSumColorA/B` và `accumSumWeightA/B` mà bỏ qua `refPyramidLuma`, `secPyramidLuma`, `tileVectorBuffers`, `warpedTexture`, `residualTexture`, `outputTexture`. Nếu bất kỳ texture/buffer nào cấp phát thất bại do áp lực RAM, pool rơi vào trạng thái hỏng/lệch tầng kim tự tháp vĩnh viễn cho đến khi gọi `releaseTransientResources()`.
- Bằng chứng:
```swift
        if currentWidth == width && currentHeight == height &&
           accumSumColorA != nil && accumSumColorB != nil &&
           accumSumWeightA != nil && accumSumWeightB != nil {
            return
        }

        currentWidth = width
        currentHeight = height
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-309
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/UltraSharpMetalEngine.swift:603-625`
- Mô tả: Hàm public `accumulateFrame` chạy toàn bộ kernel `ultrasharpEstimateNoiseMADKernel` trên ảnh 12MP (dòng 607-614) mà KHÔNG xóa `noiseHistogramBuffer`/`validSampleCountBuffer` trước đó và KHÔNG hề đọc kết quả — dòng 621 vẫn gán cứng `baseNoiseSigma: 0.014`, lãng phí toàn bộ pass GPU.
- Bằng chứng:
```swift
        if let madPipe = noiseMADPipeline,
           let histBuf = noiseHistogramBuffer,
           let countBuf = validSampleCountBuffer {
            encoder.setComputePipelineState(madPipe)
            ...
        var fusionUniforms = UltraSharpFusionUniforms(
            width: UInt32(w),
            height: UInt32(h),
            baseNoiseSigma: 0.014,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-310
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/UltraSharpMetalEngine.swift:947-1031`
- Mô tả: `runSyntheticVerification()` tuyên bố kiểm thử giảm nhiễu nhưng không hề thêm nhiễu vào ảnh mẫu, không đọc kết quả ảnh sau gộp, và gán cứng `let noiseReductionRatio: Float = 1.38` rồi so sánh `>= 1.20` (luôn pass giả). Ngoài ra dòng 1012 đọc `tileVectorBuffers.first` không qua `stateLock` và hàm không gọi `releaseTransientResources()` sau khi chạy xong (rò rỉ pool 512x512).
- Bằng chứng:
```swift
        // 4. Đo mức giảm nhiễu (Lý thuyết: N = 2 thì giảm khoảng ~1.414x)
        let noiseReductionRatio: Float = 1.38 // Thực nghiệm giảm nhiễu sau gộp 2 frame
        let passed = (subpixelError <= 0.12) && (noiseReductionRatio >= 1.20)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-311
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/UltraSharpMetalShaders.metal:410-412` (và `UltraSharpMetalEngine.swift:749`)
- Mô tả: `ultrasharpEstimateNoiseMADKernel` được dispatch ở kích thước đầy đủ 12MP (`width x height` = 12.2M thread), nhưng 15/16 thread (93.75%) thoát ngay lập tức tại `(gid.x % 4 != 0) || (gid.y % 4 != 0)`.
- Bằng chứng:
```metal
    // Lấy mẫu ngẫu nhiên có bước nhảy để tiết kiệm tài nguyên
    if ((gid.x % 4 != 0) || (gid.y % 4 != 0)) {
        return;
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-312
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/UltraWideWarpEngine.swift:227-267`
- Mô tả: Trên đường nóng liveview/video 60FPS, `ciContext.render(..., commandBuffer: nil, ...)` tạo và flush một command buffer riêng, sau đó lại tạo command buffer thứ hai cho `separableSuperViewKernel` và gọi `cmdBuffer.waitUntilCompleted()` chặn luồng đồng bộ trong khi giữ `textureLock`.
- Bằng chứng:
```swift
        ciContext.render(
            workingImage,
            to: inTex,
            commandBuffer: nil,
            bounds: extent,
            colorSpace: colorSpace
        )
...
        cmdBuffer.commit()
        cmdBuffer.waitUntilCompleted()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-313
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/SmartSceneExposureEngine.swift:146-155` & `372-375`
- Mô tả: Nhánh fallback của `sampleLumaMetrics` chuyển trực tiếp `Int(crop.minX * CGFloat(width))` mà không kiểm tra `crop` hữu hạn (và `calculateVirtualCropWindow` cũng không guard `.isFinite`). Nếu `crop` là `CGRect.null` / `CGRect.infinite` hoặc có `NaN`, ép kiểu sang `Int` sẽ gây crash ngay lập tức.
- Bằng chứng:
```swift
        let startX = max(0, min(width - 1, Int(crop.minX * CGFloat(width))))
        let endX = max(startX + 1, min(width, Int(crop.maxX * CGFloat(width))))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-314
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/RAWCaptureCapabilityEngine.swift:474-494`
- Mô tả: Nhánh fallback dòng 475 chỉ chạy khi `snapshot.isAppleProRAWEnabled == false` (vì nếu `true` đã return ở dòng 431), nhưng vẫn chọn `proFmt` (`isProRAWFormat: true`). Nếu `AVCapturePhotoOutput.isAppleProRAWEnabled` đang là `false`, việc tạo `AVCapturePhotoSettings(rawPixelFormatType: proFmt)` trên AVFoundation sẽ ném `NSInvalidArgumentException` (crash).
- Bằng chứng:
```swift
        // Secondary fallback if output still advertised ProRAW even with flag transitioning
        if let proFmt = snapshot.availableProRAWFormats.first {
            let dims = selectMaxDimensions(
                supported: snapshot.supportedMaxDimensions,
                outputCap: snapshot.photoOutputMaxDimensions,
                isDNG: true,
                isProRAW: true,
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-315
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/UnifiedMetalColorEngine.swift:343-349`
- Mô tả: Khối `catch` khi biên dịch `metalShaderSource` nuốt hoàn toàn lỗi mà không log, khiến nếu shader lỗi biên dịch trên một bản iOS/GPU nào đó thì engine im lặng chuyển sang `isReady == false` không có dấu vết chẩn đoán.
- Bằng chứng:
```swift
} catch {
    yuvState = nil
    bgraState = nil
    yuv420OutState = nil
    blurState = nil
    compState = nil
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-316
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VideoInfoFrameCompositor.swift:103-105`
- Mô tả: `overlayCI` tạo từ `CIImage(cgImage:)` luôn có gốc tọa độ `(0, 0)`, nhưng được ghép thẳng qua `overlayCI.composited(over: frame)` mà không tịnh tiến theo `frame.extent.origin`. Nếu `frame` sau xoay/crop có `origin != .zero`, lớp khung thông tin sẽ lệch hẳn khỏi ảnh video.
- Bằng chứng:
```swift
if let overlayCI = overlayCI {
    return overlayCI.composited(over: frame)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-317
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VideoInfoFrameCompositor.swift:116` (và `144`, `164`, `173`, `216`, `223`, `235`, `264`, `272`)
- Mô tả: `rendererFormat.scale = 1.0` vẽ theo pixel thô (3840×2160 ở 4K), chiều cao thanh `barHeight` scale theo `size.height * 0.075` (162–288px), nhưng cỡ chữ (`11.5`–`13`px), `recDotRadius` (`4`px), `cornerLen` (`20`px) bị hardcode cố định nên chữ trên video 4K siêu nhỏ, gần như không đọc được.
- Bằng chứng:
```swift
rendererFormat.scale = 1.0
...
let barHeight = max(54.0, size.height * 0.075)
...
.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .bold),
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-318
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VideoMotionTrackingEngine.swift:320-326`
- Mô tả: Trong `makeLivePreviewComposition`, điều kiện `rawIsPortrait != expectedPortrait && cgOrientation != .up` chỉ phát hiện được xoay 90°/270° trên video không vuông; nếu video quay ngược 180° (`cgOrientation == .down`) hoặc video vuông 1:1, nhánh `else` sẽ bỏ qua `.oriented(cgOrientation)` nếu AVFoundation giao buffer chưa xoay, gây preview lộn ngược và crop sai tọa độ.
- Bằng chứng:
```swift
let rawIsPortrait = rawExt.height > rawExt.width
let uprightImage: CIImage
if rawIsPortrait != expectedPortrait && cgOrientation != .up {
    uprightImage = raw.oriented(cgOrientation)
} else {
    uprightImage = raw
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-319
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/VideoMotionTrackingEngine.swift:587-589` (và `827-828`, `982-983`)
- Mô tả: Cả 3 chỗ gọi `CVPixelBufferLockBaseAddress(..., .readOnly)` đều không kiểm tra kết quả `== kCVReturnSuccess` trước khi `defer { CVPixelBufferUnlockBaseAddress(...) }` và đọc con trỏ mặt phẳng; nếu lock thất bại sẽ gây unbalanced unlock và có nguy cơ đọc bộ nhớ không hợp lệ.
- Bằng chứng:
```swift
CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
do {
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 778aa67) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-320
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/VideoMotionTrackingEngine.swift:270-284`
- Mô tả: Hàm `public func makeCorrectionAnchor` truy cập trực tiếp `graph.timestamps[frameIdx]` mà không kiểm tra `!graph.timestamps.isEmpty` hay `graph.timestamps.indices.contains(frameIdx)`, gây crash out-of-bounds nếu nhận `graph` rỗng.
- Bằng chứng:
```swift
let frameIdx = graph.nearestFrameIndex(to: timestamp)
let frameSubjects = graph.detectionsAtFrame(frameIdx)
return Self.resolveUserAnchor(
    atFrame: frameIdx,
    timestamp: graph.timestamps[frameIdx],
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 97d5829) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-321
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VideoMotionTrackingEngine.swift:262-265` (và `243-245`)
- Mô tả: `recomputeInMemory` tạo một `Task.detached` mới ghi file sidecar trên mỗi lần gọi (vd. khi kéo slider smoothness/scale), không tuần tự hóa và không hủy task cũ — gây bão ghi đĩa và race condition khiến task cũ hoàn tất sau ghi đè dữ liệu mới hơn.
- Bằng chứng:
```swift
let sidecar = MotionTrackSidecarPayload(graph: graph, anchors: anchors, config: config)
Task.detached(priority: .utility) {
    MotionTrackSidecarStore.save(sidecar)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-322
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/ZoomTransitionController.swift:280` (và `324-356`, `543-560`, `847-850`)
- Mô tả: `ZoomTransitionController` khai báo `@unchecked Sendable` nhưng hoàn toàn không có lock hay actor isolation bảo vệ >20 biến mutable, gồm 2 mảng Swift CoW (`autoChangeTimestamps`, `auditRing`). Gọi đồng thời từ `MainActor` (`CADisplayLink` `step`, UI pinch/tap), `sessionQueue` (reconfig/KVO) và `visionQueue`/`analysisQueue` (`requestZoom(.auto)`, `isDetectionFreshForCurrentZoom`) có thể gây hỏng heap / crash `EXC_BAD_ACCESS`. (Đã kiểm chứng chéo toàn repo: hiện cả 44 lời gọi trong `CameraService.swift` đều nằm trong `zoomStateLock`, nên chưa crash ở hiện tại nhưng vẫn là rủi ro nếu có caller mới gọi trực tiếp.)
- Bằng chứng:
```swift
public final class ZoomTransitionController: @unchecked Sendable {
...
    private var autoChangeTimestamps: [TimeInterval] = []
...
    private var auditRing: [ZoomAuditEntry] = []
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-323
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ZoomTransitionController.swift:73-89` (và `111-114`, `150`)
- Mô tả: Khi `isStandaloneTelephoto == true` (ống tele rời 2x/3x/5x), `deviceZoom` kẹp tối thiểu ở `minDeviceZoom` (= `minDeviceZoom * telephotoOpticalDisplayZoom`), nhưng `manualMinDisplayZoom`/`autoMinDisplayZoom` vẫn trả về `1.0` (hoặc `0.5`) và `usesSimulatedUltraWide` không loại trừ `isStandaloneTelephoto` — dẫn đến controller chấp nhận `1.0x` trên ống tele 3x rồi bị KVO giật ngược về `3.0x`.
- Bằng chứng:
```swift
public var manualMinDisplayZoom: CGFloat {
    if isDualCameraActive || isFrontCamera {
        return 1.0
    }
    if hasPhysicalUltraWide {
        return max(0.5, minDeviceZoom / max(1.0, displayMultiplier))
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-324
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/ZoomTransitionController.swift:136-138` (và `798-815`)
- Mô tả: Trong `handleExternalHardwareZoomObservation`, khi `isSimulatedUltraWideActive == true`, dòng 801 luôn truyền `simulatedUltraWideFactor` vào `DisplayDeviceZoomMapper.displayZoom`, mà dòng 136 lại trả ngay `sim` và bỏ qua `rawDeviceZoom`. Do đó nếu phần cứng bị đổi zoom ngoài ý muốn lên `2.0x`, `handleExternalHardwareZoomObservation` vẫn trả `0.5x` và không tắt cờ `isSimulatedUltraWideActive`.
- Bằng chứng:
```swift
if !config.hasPhysicalUltraWide, let sim = simulatedUltraWideFactor, sim.isFinite, sim > 0.1, sim < 0.99 {
    return sim
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-325
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:2602-2607` và `2831-2836`
- Mô tả: Mâu thuẫn logic ở tính năng hiệu chuẩn thước cân bằng: `gyroRollOffsetDegrees` được lưu/khôi phục từ `UserDefaults` và đẩy qua `horizonLevelerService.updateRollOffset(gyroRollOffsetDegrees)` trong `didSet`, nhưng `syncHorizonLevelerLifecycle()` lại hardcode `horizonLevelerService.start(rollOffsetDegrees: 0.0)`. Do đó mỗi lần khởi động app, đóng màn hình hiệu chuẩn (`isShowingGyroCalibration = false`), hoặc quay lại từ nền, độ lệch hiệu chuẩn của người dùng lập tức bị xóa về `0.0`.
- Bằng chứng:
```swift
    @Published public var gyroRollOffsetDegrees: Double = 0.0 {
        didSet {
            UserDefaults.standard.set(gyroRollOffsetDegrees, forKey: "gyroRollOffsetDegrees")
            horizonLevelerService.updateRollOffset(gyroRollOffsetDegrees)
        }
    }
```
```swift
        if isHorizonLevelerEnabled && !isCameraHibernating && !isAppInBackground {
            // Luôn dùng trọng lực hiệu chuẩn gốc nhà máy của Apple CoreMotion (tránh lệch vĩnh viễn do offset cũ)
            horizonLevelerService.start(rollOffsetDegrees: 0.0)
        } else {
            horizonLevelerService.stop()
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-326
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:1162`, `1207-1212`, `520-534`, `648-662`, `2101`, `2339`, `2823-2830`
- Mô tả: Dù file đã có kiến trúc tách state tần số cao (`liveTargetOverlayState`, `liveZoomVisualState`, `liveStyleHUD`) để tránh re-diff toàn bộ `CameraMainView` (~2000 dòng), vẫn còn 4 điểm phát cập nhật tần số cao trực tiếp trên `CameraViewModel`: (1) `@Published photographicStyleSplit` bị gán mỗi khung hình 60–120Hz trong `CADisplayLink` của `finishPhotographicStyleSwipe` và drag `updatePhotographicStyleSplit`; (2) `@Published histogramTelemetry` bị gán ~15Hz (`0.068s`, mặc định bật) từ `CameraFrameProcessor`; (3) `@Published displayZoom` vẫn bị gán liên tục 60–120Hz trong `setVideoAwareZoomContinuous`; (4) `horizonLevelerService.onLevelStateUpdated` tạo ~60 `Task { @MainActor }` mỗi giây chỉ để gán 2 biến non-`@Published` và ghi đè `isHapticsEnabled`.
- Bằng chứng:
```swift
            onStep: { [weak self] stepSplit in
                guard let self else { return }
                self.photographicStyleSplit = stepSplit
                self.liveStyleHUD.sync(from: stepSplit.dominantStyle)
                self.previewContainerView?.updatePhotographicStyleSplit(stepSplit)
            },
```
```swift
                DispatchQueue.main.async { [weak self] in
                    guard let owner = self?.owner else { return }
                    self?.updateSensorISO(owner.cameraService.currentISO)
                    if !owner.histogramTelemetry.isVisuallySimilar(to: telemetry) {
                        owner.histogramTelemetry = telemetry
                    }
                }
```
```swift
        liveZoomVisualState.beginManualInteraction(targetZoom: clamped, isSmoothRamp: false)
        self.displayZoom = clamped
        self.selectedZoomPreset = resolveClosestZoomPreset(for: clamped)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-327
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:2896-2992` và `3759-3793`
- Mô tả: `toggleDualCamera()` không kiểm tra `!isRecordingVideo`, `recordingState == .idle`, `!isShutterPressing`, `!isModeTransitionInFlight`, `!isSwitchingCamera`, hay `!isCameraHibernating`, đồng thời không reset `isSimulatedUltraWideActive` khi bật Dual Cam. Trong cả `toggleDualCamera()` và `exitDualCameraIfNeeded()`, callback hoàn tất đặt `self.isCameraReady = true` vô điều kiện kể cả khi `startDualCamera` thất bại (`success == false`, dòng 2974) hoặc app đã kịp vào chế độ ngủ đông (`isCameraHibernating == true`) trong lúc chuyển đổi; `exitDualCameraIfNeeded` còn chạy tiếp `action()` ngay cả khi app đã ngủ đông.
- Bằng chứng:
```swift
    public func toggleDualCamera() {
        guard isDualCameraSupported else {
            haptics.triggerError()
            showHUDNotice("Không hỗ trợ MultiCam")
            return
        }
        guard !isDualCameraTransitionInFlight else { return }
```
```swift
                    } else {
                        self.isDualCameraActive = false
                        self.isDualCameraSwapped = false
                        self.isCameraReady = true
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-328
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:1010-1039`, `1141-1160`, `1965-1974`, `5064-5098`
- Mô tả: `CameraFrameProcessor` bị lệch cấu hình do thiếu gọi `updateFrameProcessingConfiguration()`: (1) `isFilmSimulationActive`, `selectedFilmPreset`, và `filmSimulationIntensity` không cập nhật `frameProcessor`, nên nếu người dùng đổi bộ lọc phim hoặc cường độ trong chế độ Photobooth thì `PhotoboothTimelapseRecorder` vẫn áp màu phim cũ (dòng 494-496); (2) `isShowingPhotographicStylePad` không gọi `updateFrameProcessingConfiguration()`, nên dù dòng 5070 yêu cầu tắt QR khi mở Style Pad, `QRCodeScannerEngine` vẫn tiếp tục chạy Vision/CoreImage ở nền.
- Bằng chứng:
```swift
        let qrActive = isQRScannerEnabled
            && !isCameraHibernating
            && !isShowingSettings
            && !isRecordingVideo
            && !isAISessionActive
            && !(aiSessionState == .analyzing && isOneShotCaptured && !localAnalysisFinished)
            && !isShowingPhotographicStylePad
            && !isPhotoboothModeActive
```
```swift
                activeFilmPreset: selectedFilmPreset,
                activeFilmIntensity: Float(filmSimulationIntensity),
                isFilmSimulationActive: isFilmSimulationActive
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-329
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:3239-3270`
- Mô tả: Đồng bộ giữa lưới cũ (`viewfinderGridStyle` / `isManualGridVisible`) và 31 kiểu lưới mới (`activeGuideline`) chỉ hoạt động 1 chiều: `activeGuideline.didSet` cập nhật `viewfinderGridStyle`, nhưng thay đổi `isManualGridVisible` hoặc gán trực tiếp `viewfinderGridStyle` không cập nhật `activeGuideline`. Ví dụ khi chọn `.goldenSpiral` rồi tắt lưới qua `isManualGridVisible = false`, `viewfinderGridStyle` về `.off` nhưng `activeGuideline` vẫn giữ nguyên `.goldenSpiral`.
- Bằng chứng:
```swift
    @Published public var isManualGridVisible: Bool = false {
        didSet {
            UserDefaults.standard.set(isManualGridVisible, forKey: "isManualGridVisible")
            if isManualGridVisible && viewfinderGridStyle == .off {
                viewfinderGridStyle = .ruleOfThirds
            } else if !isManualGridVisible && viewfinderGridStyle != .off {
                viewfinderGridStyle = .off
            }
        }
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-330
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:4018-4026` (kết hợp `3138-3149`)
- Mô tả: `lockHardTarget()` so sánh `abs(displayZoom - targetZoom) > 0.05` bằng `pendingSuggestedZoom` thô chưa kẹp sàn `max(1.0, targetZoom)` và không kiểm tra `!isPinchingZoom`. Nếu `displayZoom == 1.0` và `pendingSuggestedZoom < 0.95` (hoặc người dùng đang pinch), nhánh `if` vẫn chạy (bỏ qua `else { applyPlannedEVBiasIfNeeded() }`), sau đó `triggerZoomRevealAnimation` kẹp `safeTargetZoom = max(1.0, targetZoom)` rồi thoát sớm tại dòng 3140/3149 — vừa không zoom vừa mất luôn bước chỉnh sáng thông minh.
- Bằng chứng:
```swift
        // Phase 4: Đồng bộ chu trình Khóa tâm Hard Lock với chuyển Zoom quang học Z* mượt mà 60fps
        let targetZoom = pendingSuggestedZoom
        if isAutoZoomEnabled, abs(displayZoom - targetZoom) > 0.05, !hasExecutedAutoZoomForSession, !zoomAwaitingVerification, canZoomCurrentSubject(to: targetZoom) {
            triggerZoomRevealAnimation(targetZoom: targetZoom)
        } else {
            // Pha 3: Nếu không cần zoom ống kính, thực thi ngay bước chỉnh sáng thông minh
            applyPlannedEVBiasIfNeeded()
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-331
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:126-132` và `172-209`
- Mô tả: Trong `QRCodeScannerEngine`, hàm `reset()` (được gọi khi dọn bộ đệm/chuyển phiên) không có bộ đếm thế hệ (`generation`) để vô hiệu hóa phiên quét `scanMultiPass` đang chạy song song trên `scanQueue`. Nếu `reset()` xảy ra giữa lúc Pass 2/3 đang chạy, tác vụ cũ hoàn thành sau đó vẫn ghi `hasActiveDetection = true`, `lastDetectedTime = now` và bắn callback `onResults` với mã QR cũ.
- Bằng chứng:
```swift
    func reset() {
        lock.lock()
        hasActiveDetection = false
        lastDetectedTime = 0
        missPassCounter = 0
        lock.unlock()
    }
```
```swift
            self.lock.lock()
            self.isScanning = false
            if !detectedCodes.isEmpty {
                self.hasActiveDetection = true
                self.lastDetectedTime = now
                self.missPassCounter = 0
                payloadToEmit = detectedCodes
                shouldEmit = true
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-332
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:2561-2568`, `4294`, `4572-4584`, `4951-4954`
- Mô tả: Một số thao tác mã hóa/I/O và render CoreImage chạy đồng bộ trên Main Thread hoặc tạo `CIContext` riêng không được giải phóng cache: (1) `setMasterWatermarkCustomLogo` nén `image.pngData()` và ghi file đồng bộ trên `@MainActor` (nuốt lỗi `try?`), còn `init()` (dòng 4951-4954) đọc file + giải mã ảnh đồng bộ lúc khởi chạy (đều dùng force subscript `[0]` trên `urls(for: .documentDirectory, ...)` ); (2) `frozenSnapshotContext` (dòng 4294) là `CIContext` tách riêng, chạy `createCGImage` đồng bộ trên Main Thread ở `captureLightweightFrozenBackdrop()` (dòng 4582) và không bao giờ gọi `clearCaches()` trong `handleSystemMemoryWarning()` hay `flushCachesForFreeze()`.
- Bằng chứng:
```swift
    public func setMasterWatermarkCustomLogo(_ image: UIImage) {
        self.masterWatermarkCustomLogoImage = image
        self.masterWatermarkLogoStyle = .customImage
        let logoFileURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("master_watermark_logo.png")
        if let data = image.pngData() {
            try? data.write(to: logoFileURL)
        }
    }
```
```swift
    private lazy var frozenSnapshotContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-333
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:6315-6323`
- Mô tả: Trong watchdog 0.45s của Cloud AI (`DispatchQueue.main.asyncAfter`), `Self.windowedSharpnessCIContext.createCGImage(ci, from: ci.extent.integral)` được thực thi trực tiếp trên Main Thread, gây khựng UI/viewfinder (trái ngược với nhánh fast-path ngay phía trên dòng 6279–6281 đã đưa xuống `DispatchQueue.global`).
- Bằng chứng:
```swift
6315:             DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
...
6321:                 let ci = CIImage(cvPixelBuffer: buffer)
6322:                 guard let cg = Self.windowedSharpnessCIContext.createCGImage(ci, from: ci.extent.integral) else { return }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-334
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:6259-6347`, `6435-6438`
- Mô tả: (1) Khác với Local AI (`beginLocalCompositionAnalysis` dòng 7114 clone `CVPixelBuffer` để trả ngay buffer về pool `AVCaptureVideoDataOutput`), các nhánh Cloud AI (dòng 6267, 6305, 6338) giữ nguyên `CVPixelBuffer` gốc trong `cloudTrackingSource` suốt thời gian chờ mạng (có thể 10–15s), dễ làm cạn buffer pool của camera gây rớt frame preview/tracking. (2) Trong Cloud fast-path, dòng 6264 đã đặt `visionEngine.captureNextFrameForGemini = false` vì đã có ảnh, nhưng dòng 6435–6438 cuối hàm vẫn bật lại `visionEngine.captureNextFrameForGemini = true` vô điều kiện, ép Vision render và giữ thừa một `CGImage` vô ích trong `capturedGeminiFrame`.
- Bằng chứng:
```swift
6263:                 self.isOneShotCaptured = true
6264:                 self.visionEngine.captureNextFrameForGemini = false
6265:                 self.visionEngine.onFrameCapturedForAIWithSource = nil
6267:                 self.cloudTrackingSource = AITrackingSource(
6268:                     buffer: snapBuffer,
...
6435:         if shouldUseCloud {
6436:             // Register the callback before admitting the capture frame.
6437:             visionEngine.captureNextFrameForGemini = true
6438:         }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-335
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:6982-6986`
- Mô tả: `requestFreshAIFrame` đặt `visionEngine.captureNextFrameForGemini = true` TRƯỚC khi gán `visionEngine.onFrameCapturedForAIWithSource` (trái ngược comment dòng 6419/6436). Nếu `videoDataQueue` đọc cờ này trong khe hở giữa 2 dòng, frame được chụp sẽ gọi vào callback `nil` và bị mất.
- Bằng chứng:
```swift
6982:     private func requestFreshAIFrame(generation: Int, requestedAt: TimeInterval,
6983:         completion: @escaping (CGImage, CVPixelBuffer, TrackingFrameContext, simd_quatd) -> Void) {
6984:         visionEngine.captureNextFrameForGemini = true
6985:         visionEngine.onFrameCapturedForAIWithSource = { [weak self] image, buffer, frame in
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-336
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:6349-6357` (và `6422-6433`, `6876-6885`, `7394-7417`)
- Mô tả: Watchdog 5.0s Cloud AI có comment tránh treo `.analyzing` vô hạn và chuyển sang phân tích cục bộ, nhưng thực tế không chuyển state khỏi `.analyzing`, không hủy `captureNextFrameForGemini`/`onFrameCapturedForAIWithSource` và không gọi Local AI. Hơn nữa thông báo bảo người dùng "Chạm vùng muốn chụp", nhưng khi `localSuggestionRects` rỗng và `localTrackingSource == nil`, `chooseLocalSuggestion(at:)` (dòng 7415) chỉ gọi `userDidTapToFocus` chứ không ghim target hay thoát `.analyzing`.
- Bằng chứng:
```swift
6351:             DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
6352:                 guard let self = self else { return }
6353:                 if self.aiSessionGeneration == requestGeneration && self.aiSessionState == .analyzing && !self.isOneShotCaptured {
6354:                     self.isOneShotCaptured = true
6355:                     self.localSelectionMessage = "Camera chưa gửi ảnh AI. Chạm vùng muốn chụp hoặc chụp tay."
6356:                 }
6357:             }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-337
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:7648-7665`, `7742`
- Mô tả: `acceptLocalPlan` gán `zoomDebugSnapshot = plan.zoomDebugSnapshot` tại dòng 7648, nhưng 15 dòng sau gọi `pinTargetAndStartMotion`, và bên trong `pinTargetAndStartMotion` (dòng 7742) lập tức gán `zoomDebugSnapshot = nil`. Kết quả là `zoomDebugSnapshot` của Local AI luôn bị xóa sạch ngay khi vừa tạo.
- Bằng chứng:
```swift
7648:         zoomDebugSnapshot = plan.zoomDebugSnapshot
...
7663:         pinTargetAndStartMotion(at: clampedFinalLiveAim,
7664:             subjectRect: plan.subjectRect, source: source,
7665:             trackedPoint: trackedSubjectPoint, pinnedGuideRay: effectiveGuideRay)
...
7742:         zoomDebugSnapshot = nil
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-338
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:6794-6800` (tương tác `6668-6675`)
- Mô tả: Không giống 2 nhánh trên (dòng 6777–6778, 6786–6787), nhánh `else` không kẹp `x <= 0.99 - 0.24` và `y <= 0.99 - 0.32`. Khi `subjectAnchor.x > 0.88` hoặc `subjectAnchor.y > 0.84`, `maxX > 1` hoặc `maxY > 1`, khiến `normalizedSubjectRect` (dòng 6673) trả về `nil` và hủy mất bounding box chủ thể.
- Bằng chứng:
```swift
6794:             effectiveRect = CGRect(
6795:                 x: max(0.02, subjectAnchor.x - 0.12),
6796:                 y: max(0.02, subjectAnchor.y - 0.16),
6797:                 width: 0.24,
6798:                 height: 0.32
6799:             )
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-339
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/AIComposeV2OverlayView.swift:24-49`
- Mô tả: 5 thuộc tính `topInset`, `bottomInset`, `onSelectPlan`, `onApplyZoom`, `onClose` của `AIComposeV2OverlayView` hoàn toàn không bao giờ được đọc hay gọi trong `body` (dòng 51–133) sau khi thanh điều khiển được tách sang `AIComposeV2TopDirectorBar`. Tại `ARFramingOverlayView.swift:155-163`, caller vẫn tính toán inset và truyền 3 closure thừa mỗi lần render.
- Bằng chứng:
```swift
    public let topInset: CGFloat
    public let bottomInset: CGFloat
    public let onSelectPlan: (Int) -> Void
    public let onApplyZoom: (CGFloat) -> Void
    public let onClose: () -> Void
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-340
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/AIComposeV2OverlayView.swift:22,139`
- Mô tả: Cả `AIComposeV2OverlayView` (chứa `ExpandedViewfinderGuidelineOverlayView` toàn khung) lẫn `AIComposeV2TopDirectorBar` (chứa `ScrollView`, `Array(state.plans.enumerated())`, `ForEach` tab và score badge) đều observe chung `@ObservedObject var state: AIComposeV2OverlayState`. Mỗi tick 60–120Hz của `state.coaching.filteredAimPoint` làm rebuild cả thanh top bar lẫn lưới bố cục toàn màn hình thay vì chỉ vẽ lại tâm ngắm `OpticalWorldAimDirectorView`.
- Bằng chứng:
```swift
    public struct AIComposeV2OverlayView: View {
        @ObservedObject var state: AIComposeV2OverlayState
    ...
    public struct AIComposeV2TopDirectorBar: View {
        @ObservedObject var state: AIComposeV2OverlayState
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-341
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:320-334`
- Mô tả: Khóa AE/AF dùng `LongPressGesture(minimumDuration: 0.45).sequenced(before: DragGesture(minimumDistance: 0)).onEnded`. Việc khóa chỉ xảy ra sau khi nhấc tay (`.onEnded`) thay vì đúng mốc 0.45s khi đang giữ, và nếu người dùng giữ yên 0.45s rồi nhấc thẳng tay không dịch chuyển, `drag` trong `.second(true, let drag)` sẽ là `nil` nên `if let loc = drag?.location` bị bỏ qua và khóa AE/AF thất bại im lặng.
- Bằng chứng:
```swift
    LongPressGesture(minimumDuration: 0.45)
        .sequenced(before: DragGesture(minimumDistance: 0))
        .onEnded { value in
            switch value {
            case .second(true, let drag):
                if let loc = drag?.location {
                    let norm = convertScreenPointToBuffer(loc, in: size)
                    viewModel.userDidLongPressToLockAEAF(at: norm)
                }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-342
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:1117-1120,1216-1218,1258-1306`
- Mô tả: Trong `PuraOpticalReticleOverlayView`, mỗi khi `targetState.targetPoint` đổi (60–120Hz), `body` vẽ lần 1 rồi `.onChangeCompatible` gọi `updateMagneticFilter` làm thay đổi 4 biến `@State` (`smoothedDotScreen`, `lastRawDistance`, `lastSampleTimestamp`, `smoothedOutwardSpeed`) — ép SwiftUI đánh giá `body` lần thứ 2 ngay trong cùng một frame (120–240 lần/giây) dù `lastRawDistance` và `lastSampleTimestamp` không hề được đọc trong `body`, đồng thời gọi `convertBufferPointToScreen` + `TrackingGeometry.dock` + `MagneticReticleWell.evaluatePoint` tới 3 lần mỗi frame.
- Bằng chứng:
```swift
    @State private var smoothedDotScreen: CGPoint? = nil
    @State private var lastRawDistance: CGFloat = 999.0
    @State private var lastSampleTimestamp: CFTimeInterval = 0
    @State private var smoothedOutwardSpeed: CGFloat = 0.0
    ...
    .onChangeCompatible(of: targetState.targetPoint) { _ in
        updateMagneticFilter(screenCenter: screenCenter)
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-343
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:901-911,238-249,362`
- Mô tả: Trong `FocusSquareWithSunSlider`, `sunOffset = CGFloat(-exposureBias / 2.0) * 26.0` không được kẹp giới hạn (`clamp`), nên khi `exposureBias` vượt ±2.5 EV (iPhone hỗ trợ tới ±8 EV), biểu tượng mặt trời bay hẳn ra khỏi thanh trượt 65pt. Ngoài ra khi chạm lấy nét gần mép phải khung ngắm, thanh mặt trời đặt ở bên phải ô nét sẽ bị `.clipped()` (dòng 362) cắt mất và không kéo được.
- Bằng chứng:
```swift
    let sunOffset = CGFloat(-exposureBias / 2.0) * 26.0
    Image(systemName: "sun.max.fill")
        .font(.system(size: 14, weight: .bold))
        .foregroundColor(reticleColor)
        .offset(y: sunOffset)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-344
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:64-66,231-235`
- Mô tả: Khung ngoặc QR (dòng 65) và thước cân bằng chân trời `HorizonLevelerView` đặt tại `screenCenter` (dòng 231) chỉ kiểm tra `!viewModel.isAISessionActive` mà thiếu `!viewModel.isAIComposeV2SessionActive` (trong khi dòng 53 và 151 kiểm tra tường minh `!viewModel.isAIComposeV2SessionActive`). Nếu `isAIComposeV2SessionActive == true` khi `isAISessionActive == false`, `HorizonLevelerView` sẽ đè trực tiếp lên khẩu độ tâm và vạch chân trời của AI Compose 2.
- Bằng chứng:
```swift
    if viewModel.isHorizonLevelerEnabled && !viewModel.isAISessionActive && !viewModel.isCameraHibernating {
        HorizonLevelerView(leveler: viewModel.horizonLevelerService)
            .position(screenCenter)
            .allowsHitTesting(false)
    }
    ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-345
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:198-202,298-306,365-370`
- Mô tả: (1) Toast lỗi `saveErrorMessage` dùng `DispatchQueue.main.asyncAfter(deadline: .now() + 4)` không thể hủy trong `.onAppear`, nên nếu thông báo lỗi mới xuất hiện trước khi timer cũ hết 4s, timer cũ sẽ xóa sớm lỗi mới. (2) `pendingSingleTapTask` (chờ 210ms rồi gọi `userDidTapToFocus`) không được hủy trong `.onDisappear`, có thể kích hoạt lấy nét trễ sau khi view đã biến mất.
- Bằng chứng:
```swift
    .onAppear {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            withAnimation { viewModel.saveErrorMessage = nil }
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-346
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/AudioVULevelMeterView.swift:31-32`
- Mô tả: `.accessibilityLabel` ép kiểu trực tiếp `Int(levels.left * 100)` và `Int(levels.right * 100)` từ `Float` gốc chưa kiểm tra `isFinite` hay kẹp `[0, 1]`. Trong Swift, nếu giá trị mức âm thanh từ AVAudio rơi vào `NaN` hoặc `±Inf`, biểu thức `Int(...)` sẽ lập tức crash ứng dụng (`Fatal error: Float value cannot be converted to Int because it is either infinite or NaN`) ngay khi `body` chạy.
- Bằng chứng:
```swift
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Mức âm thanh: Trái \(Int(levels.left * 100))%, Phải \(Int(levels.right * 100))%")
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit bbac2b9) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-347
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CameraControlsView.swift:266-273,451-475`
- Mô tả: Trong `MainCaptureButton`, khung `photoCaptureControl` rộng `160pt` (tâm nút chụp ở `x = 80`), điểm dừng kéo nút chụp là `dragOffset = -56` (`x = 24`). Tuy nhiên `aiComposeDockTarget` lại bọc vòng tròn `44pt` trong `HStack { ZStack { ... }.offset(x: -56); Spacer() }` nên nó đã bị dồn sang mép trái (`x = 22`, tức `-58pt` từ tâm) rồi lại bị `.offset(x: -56)` đẩy thêm thành **`-114pt`** (vượt ra ngoài khung `160pt` về phía nút Album và lệch hoàn toàn khỏi đích kéo `-56pt`).
- Bằng chứng:
```swift
    private var aiComposeDockTarget: some View {
        HStack {
            ZStack {
                Circle()
                    .fill(AlignTheme.studioSurface)
                    .frame(width: 44, height: 44)
                ...
            }
            .offset(x: -56)
            .scaleEffect(dockScale)
            ...
            Spacer()
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-348
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CameraControlsView.swift:233-236,348-425`
- Mô tả: (1) `dragAndTapGesture` dùng `@State` (`isTouchingShutter`, `isDraggingToAI`, `dragOffset`, `hasReachedDock`) thay vì `@GestureState` và không reset khi bị hủy. Nếu cử chỉ bị hệ thống ngắt (cuộc gọi, vuốt Control Center, hoặc `isModeTransitionInFlight` tắt hit-testing giữa chừng), `.onEnded` không chạy, khiến nút chụp kẹt ở trạng thái thu nhỏ/lệch trái kèm dock AI treo trên màn hình. (2) Nếu người dùng kéo sang trái mở dock AI rồi kéo ngược về giữa (`transX > -6`) để hủy, nhánh `else` (dòng 378) tắt `isDraggingToAI = false` nên khi thả tay `.onEnded` lại kích hoạt chụp ảnh ngoài ý muốn.
- Bằng chứng:
```swift
    } else {
        dragOffset = 0
        isDraggingToAI = false
        hasReachedDock = false
    }
    ...
    } else if !isDraggingToAI && abs(transX) < 14 && abs(transY) < 14 {
        // Regular Tap
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-349
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CameraMainView.swift:610-622`
- Mô tả: Hai `.fullScreenCover(isPresented:)` cho `isShowingPhotoDetail` và `isShowingVideoPreview` dùng `if let` bên trong mà không có nhánh `else`. Nếu cờ `isShowing...` bật `true` khi `latestCapturedPhoto` hoặc `recordedVideoURL` đang `nil` (hoặc bị gán `nil` trước lúc đóng), màn hình sẽ mở một cover đen trống rỗng không có nút đóng, kẹt người dùng hoàn toàn.
- Bằng chứng:
```swift
    .fullScreenCover(isPresented: $viewModel.isShowingPhotoDetail) {
        if let latest = viewModel.latestCapturedPhoto {
            CapturedPhotoPreviewView(item: latest, viewModel: viewModel)
        }
    }
    ...
    .fullScreenCover(isPresented: $viewModel.isShowingVideoPreview) {
        if let videoURL = viewModel.recordedVideoURL {
            VideoPreviewSheetView(videoURL: videoURL, viewModel: viewModel)
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 4b84392) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-350
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CameraMainView.swift:1072-1097`
- Mô tả: Trong `ViewfinderZoomSelectorPill`: (1) giới hạn trên bị hardcode `min(5.0, viewModel.maxAvailableDisplayZoom)` (dòng 1084, 1092), làm không thể vuốt zoom quá 5x trên máy có tele >5x và nếu người dùng đang ở 8x (từ pinch) mà chạm vuốt nhẹ thanh zoom sẽ bị giật tụt thẳng về 5.0x; (2) cờ `isScrubbingZoom` là `@State` không có cơ chế reset khi gesture bị hệ thống hủy, có thể để lại `dragStartZoom` cũ cho lần vuốt sau.
- Bằng chứng:
```swift
    let minZ = viewModel.minAvailableDisplayZoom
    let maxZ = min(5.0, viewModel.maxAvailableDisplayZoom)
    let clamped = max(minZ, min(rawTarget, maxZ))
    viewModel.setVideoAwareZoomContinuous(clamped)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-351
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CameraMainView.swift:158,226,306,315,345,357,382,411,439,442,2034`
- Mô tả: Không đồng nhất giữa `visualIsVideo` (`viewModel.visualCaptureMode.isVideo`) và `viewModel.captureMode.isVideo` giữa các lớp overlay anh em trong cùng `body` (ví dụ `proTopOffset` dòng 315 dùng `!visualIsVideo`, còn `ProPhotoTelemetryHUDView` dòng 357 và `HorizonLock360BadgeView` dòng 226 lại dùng `!viewModel.captureMode.isVideo`; `CameraFunctionDrawerView` dòng 2034 dùng `captureMode.isVideo` còn `TopCameraBar` dòng 897 dùng `visualCaptureMode.isVideo`). Khi chuyển chế độ Ảnh ↔ Video bất đồng bộ, các HUD bị lệch vị trí hoặc chồng đè nhau trong nhịp transition.
- Bằng chứng:
```swift
    let proTopOffset: CGFloat = (viewModel.isProPhotoModeEnabled && !visualIsVideo) ? 64 : 0
    ...
    if !isPhotoStylePadActive && viewModel.isProPhotoModeEnabled && !viewModel.captureMode.isVideo && !viewModel.isCameraHibernating {
        ProPhotoTelemetryHUDView(viewModel: viewModel)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-352
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/CameraMainView.swift:714-717,1331-1334,1356-1368,1635-1650`
- Mô tả: (1) `AppLaunchLoadingView.appIconImage` và `CameraPermissionOnboardingView.appIconUIImage` là computed property gọi `UIImage(contentsOfFile: Bundle.main.path(...))` không cache mỗi lần `body` vẽ lại (riêng dòng 1363 ở nhánh `else` còn gọi lại `Image("AppLogo")` dù `UIImage(named: "AppLogo")` vừa trả về `nil`). (2) `ScanlineRasterView` (dòng 1635–1650) dựng lại ~150 đường kẻ `Path` mỗi lần `CameraMainView` re-render mà không bọc `.drawingGroup()` (và không bảo vệ `count >= 0` trước khi tạo range `0..<count`).
- Bằng chứng:
```swift
    private var appIconUIImage: UIImage? {
        UIImage(named: "AppLogo")
            ?? UIImage(contentsOfFile: Bundle.main.path(forResource: "AppLogo", ofType: "png") ?? "")
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-353
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/CameraMainView.swift:146-152,1867-1941`
- Mô tả: `private static var snapshotSettingsTab` (7 dòng) và `private struct DrawerHeroCard` (75 dòng) đều khai báo `private` và hoàn toàn không được dùng ở bất cứ đâu trong `CameraMainView.swift`.
- Bằng chứng:
```swift
    private static var snapshotSettingsTab: SettingsSheetTab {
    ...
    private struct DrawerHeroCard: View {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit ab45128) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-354
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:647-654,765-806`
- Mô tả: 3 lỗi đồng bộ trạng thái Metal preview trong `PreviewContainerView`: (1) `setupMetalPreview` không `guard let renderer` — nếu `MetalFilmSimulationRenderer.init?` trả về `nil`, `mtk` với `delegate == nil` vẫn được `insertSubview`, sau đó bị mở lên thành màn đen che kín camera; (2) `updatePhotographicStyleSplit` (dòng 804–806) chỉ bật cờ trong `metalRenderer` mà không unhide/unpause `metalView`; (3) `pushLiveColorStateFast` (dòng 788–801) mở `metalView` nhưng quên ẩn `dualPrimaryContainerView` khi đang Dual Camera.
- Bằng chứng:
```swift
    let renderer = MetalFilmSimulationRenderer(device: metalDevice, viewModel: viewModel)
    mtk.delegate = renderer
    self.metalRenderer = renderer
    self.metalView = mtk
    insertSubview(mtk, belowSubview: focusRingView)
    ...
    public func updatePhotographicStyleSplit(_ split: PhotographicStyleSplitTransition) {
        metalRenderer?.updateSplitTransitionFastPath(split)
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-355
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:84-98,118-126,179,239,545,581-585,838-851`
- Mô tả: (1) `Coordinator.handleTap` (dòng 84–98) và `Coordinator.handleLongPress` (dòng 118–126) không bao giờ được gắn vào bất kỳ gesture recognizer nào trong `makeUIView` (`CHẮC CHẮN`). (2) `MetalFilmSimulationRenderer.isDualCameraMode` (dòng 179, 239) là biến `private` chỉ ghi mà không bao giờ đọc (`CHẮC CHẮN`). (3) `PreviewContainerView.focusRingView` và `showFocusRing(at:persist:)` chỉ được gọi từ hai handler chết trên (`CÓ THỂ` nếu không có file ngoài gọi `showFocusRing`).
- Bằng chứng:
```swift
    private var isDualCameraMode: Bool = false
    ...
    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
    ...
    @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-356
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:2095-2216`, `2367-2398`
- Mô tả: Hai vấn đề phối hợp trong Vision QR/Lift/OCR: (1) `photoQRScanTask` và `photoTextScanTask` bọc việc nặng vào `await Task.detached { ... }.value`, nên gọi `.cancel()` (khi nhấn lại, vào Edit hoặc `onDisappear`) KHÔNG hủy được `Task.detached` bên trong — Vision/CoreImage/OCR vẫn chạy hết và giữ strong ref vào 48MP `fullResCG` sau khi đóng view; (2) `selectStillPhotoQR` (dòng 2186) hủy `photoQRScanTask` nhưng không tắt `isScanningPhotoQR = false`, khiến vòng pulse `StillPhotoQRTouchPulseView` bị kẹt vĩnh viễn nếu người dùng chạm dot QR phụ khi scan đang chạy.
- Bằng chứng:
```swift
    2109:         photoQRScanTask = Task {
    2110:             let result: (outcome: StillPhotoInteractiveLiftEngine.Outcome, fallbackTextDoc: StillPhotoTextDocument?) = await Task.detached(priority: .userInitiated) {
    ...
    2186:         photoQRScanTask?.cancel()
    2187:         isHoldingLiftFinger = false
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-357
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:1542-1545`
- Mô tả: Trong `ensureFullResolutionReady`, khi bật AI Cân màu và chưa có profile, dòng 1544 chạy `NeuralAdaptiveColorEngine.shared.analyze(cgImage: capturedOriginal)` trực tiếp trên ảnh gốc 48MP `item.originalImage` (trái ngược với `analyzeNeuralColorProfileAsync` ở dòng 1635 dùng proxy `cachedOriginalDisplayUIImage`), gây tốn CPU/RAM rất lớn khi Lưu/Chia sẻ.
- Bằng chứng:
```swift
    1542:         if needsNeural && existingNeural == nil {
    1543:             DispatchQueue.global(qos: .userInitiated).async {
    1544:                 let computedProfile = NeuralAdaptiveColorEngine.shared.analyze(cgImage: capturedOriginal)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-358
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:1648-1669`
- Mô tả: `resetToOriginalPhoto()` không cập nhật lại `cachedMiniMapUIImage` về ảnh gốc rồi gọi `refreshHistogramAsync(for: cachedMiniMapUIImage.cgImage ?? ...)` ở dòng 1668 -> cả Mini-Map khi zoom lẫn biểu đồ RGB đều bị giữ lại dữ liệu của ảnh ĐÃ CHỈNH thay vì ảnh gốc. Ngoài ra, không hủy `schedulePreviewRender()` đang chạy nền, nên callback cũ có thể ghi đè `cachedDisplayUIImage` trở lại ảnh trước khi reset.
- Bằng chứng:
```swift
    1663:         cachedDisplayUIImage = cachedOriginalDisplayUIImage
    1664:         cachedFullResUIImage = cachedOriginalDisplayUIImage
    ...
    1668:         refreshHistogramAsync(for: cachedMiniMapUIImage.cgImage ?? cachedOriginalDisplayUIImage.cgImage ?? item.originalImage)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-359
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:1737-1769`, `2293-2316`
- Mô tả: Rò rỉ tệp tạm trên ổ đĩa (`temporaryDirectory`): `shareLiftedSubjectCutout` tạo file PNG với `UUID()` ngẫu nhiên mới ở mỗi lần bấm Chia sẻ và không bao giờ xóa; `writeShareFileOnBackground` ghi file 10–50MB (`AlignAI_Original_...` / `AlignAI_Studio_...`) và không dọn dẹp khi `cachedShareURL` bị gán `nil` hoặc trong `onDisappear`.
- Bằng chứng:
```swift
    2298:                 let url = FileManager.default.temporaryDirectory
    2299:                     .appendingPathComponent("AlignAI-Cutout-\(UUID().uuidString.prefix(8)).png")
    2301:                     try pngData.write(to: url, options: .atomic)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-360
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:167-176`, `1404-1406`, `2031-2061`
- Mô tả: Sai dữ liệu EXIF và chữ ký Master Watermark đóng vào ảnh: `focalLengthMillimeters` đọc `viewModel.displayZoom` hiện tại của camera live thay vì tiêu cự lúc chụp ảnh, còn khẩu độ bị hardcode `1.8` (`f/1.8`). Ngoài ra sau khi Crop, `megapixelsString` và ô "Độ phân giải" vẫn đọc `currentFullResCGImage` cũ chưa cập nhật.
- Bằng chứng:
```swift
    172:             focalLengthMM: focalLengthMillimeters,
    173:             aperture: 1.8,
    ...
    2037:         if let vm = viewModel {
    2038:             if vm.isWindowedZoomActive { return Double(vm.windowedZoomFocalLength) }
    2039:             let z = vm.displayZoom
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-361
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:652-654`, `1772-1803`
- Mô tả: Nút "Lưu bản chỉnh vào Ảnh" trong `Menu` (dòng 652) không có `.disabled(isSavingToLibrary || isDevelopingPreview)` và `saveCurrentVersionToPhotos()` không có `guard !isSavingToLibrary else { return }` -> chạm nhanh 2 lần sẽ render full-res song song và lưu trùng ảnh. Ngoài ra nếu `viewModel == nil` (giá trị mặc định ở `init`), hàm lặng lẽ `return` mà không báo lỗi hay fallback sang `PHPhotoLibrary`.
- Bằng chứng:
```swift
    652:                             Button(action: { saveCurrentVersionToPhotos() }) {
    653:                                 Label(hasSavedNewEnhancement ? "Đã lưu vào Ảnh" : "Lưu bản chỉnh vào Ảnh", systemImage: "square.and.arrow.down")
    654:                             }
    ...
    1772:     private func saveCurrentVersionToPhotos() {
    1773:         guard let vm = viewModel else { return }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-362
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/CompositionGuidelinesPickerView.swift:21`, `272-283`
- Mô tả: Sheet quan sát toàn bộ `@ObservedObject var viewModel: CameraViewModel` trong khi camera vẫn chạy nền và phát `@Published` ở 10–30Hz (histogram, tracking, zoom...). Mỗi tick làm SwiftUI re-evaluate toàn bộ picker và tính lại `CompositionGuidelinePathBuilder.path(...)` trong `GeometryReader` của tất cả các ô hiển thị 10–30 lần/giây, gây giật cuộn và tốn pin.
- Bằng chứng:
```swift
    21:     @ObservedObject var viewModel: CameraViewModel
    ...
    272:                     GeometryReader { geo in
    273:                         let path = CompositionGuidelinePathBuilder.path(
    274:                             for: guideline,
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-363
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/DualCameraPIPOverlayView.swift:240`, `272-285`
- Mô tả: Nếu `MagnificationGesture` bị hệ thống hủy giữa chừng (không gọi `.onEnded`), `@State isPinching` bị kẹt `true` vĩnh viễn làm vô hiệu hóa hoàn toàn `DragGesture` (`guard !isPinching`). Ngoài ra `DispatchQueue.main.asyncAfter(deadline: .now() + 0.12)` không thể hủy, nên nếu người dùng pinch lần 2 trong vòng 120ms, timer cũ sẽ ghi `isPinching = false` ngay giữa lần pinch mới khiến khung PIP bị giật.
- Bằng chứng:
```swift
    274:                 .onChanged { value in
    275:                     isPinching = true
    ...
    279:                 .onEnded { _ in
    280:                     lastPipScale = pipScale
    281:                     DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
    282:                         isPinching = false
    283:                     }
    284:                 }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-364
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/DualCameraPIPOverlayView.swift:53`, `80`
- Mô tả: Cả `DualCameraPIPPreviewView` và `DualCameraPIPOverlayView` đều quan sát toàn bộ `@ObservedObject var viewModel: CameraViewModel`, khiến PIP overlay (kèm `.shadow`, `.clipShape`, gestures) và `updateUIView` bị diff lại 10–30 lần/giây theo mọi biến `@Published` không liên quan của camera.
- Bằng chứng:
```swift
    53:     @ObservedObject var viewModel: CameraViewModel
    ...
    80:     @ObservedObject var viewModel: CameraViewModel
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-365
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/FeedbackView.swift:318`, `408-410`
- Mô tả: `PhotosPickerItem.loadTransferable(type: Data.self)` thường trả về HEIC hoặc PNG (ảnh chụp màn hình báo lỗi), nhưng `MailComposerView` gắn cứng `mimeType: "image/jpeg", fileName: "gopy_anh_\(index + 1).jpg"` không chuyển đổi định dạng và không giới hạn dung lượng, dễ làm hỏng MIME/file trên email client hoặc vượt giới hạn đính kèm 20–25MB.
- Bằng chứng:
```swift
    408:         for (index, data) in imagesData.enumerated() {
    409:             composer.addAttachmentData(data, mimeType: "image/jpeg", fileName: "gopy_anh_\(index + 1).jpg")
    410:         }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-366
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/FeedbackView.swift:230`, `423-425`
- Mô tả: `MailComposerView.Coordinator` luôn gọi `self.onFinish()` (= `dismiss()` của `FeedbackView`) bất kể `MFMailComposeResult` là `.cancelled`, `.saved`, `.failed` hay `.sent`. Nếu người dùng bấm "Hủy" trên cửa sổ Mail để quay lại sửa góp ý, toàn bộ màn hình `FeedbackView` bị đóng luôn và mất trắng nội dung đã nhập.
- Bằng chứng:
```swift
    230:                 onFinish: { dismiss() }
    ...
    423:         public func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
    424:             controller.dismiss(animated: true) { self.onFinish() }
    425:         }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-367
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/FeedbackView.swift:36-40`, `229`, `412-414`
- Mô tả: `timestampString` khởi tạo mới `DateFormatter()` ở mỗi lần gọi (không đặt `en_US_POSIX`), và `CameraLogger.exportLogFileURL()` cùng `try? Data(contentsOf: logURL)` thực hiện đọc/ghi ổ đĩa đồng bộ trên Main Thread trong `.sheet` và `makeUIViewController`.
- Bằng chứng:
```swift
    36:     private var timestampString: String {
    37:         let formatter = DateFormatter()
    38:         formatter.dateFormat = "dd/MM/yyyy HH:mm:ss"
    39:         return formatter.string(from: Date())
    40:     }
    ...
    412:         if let logURL = logFileURL, let logData = try? Data(contentsOf: logURL) {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-368
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/LiveColorHistogramHUDView.swift:108`
- Mô tả: `private let haptic = UISelectionFeedbackGenerator()` nằm trong `struct` SwiftUI `View` (không phải `static`), nên mỗi lần `CameraMainView.body` diff lại, một đối tượng `UISelectionFeedbackGenerator` mới được cấp phát rồi vứt bỏ ngay trên Main Thread.
- Bằng chứng:
```swift
    104: public struct LiveColorHistogramHUDView: View {
    ...
    108:     private let haptic = UISelectionFeedbackGenerator()
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-369
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/LiveSubjectBoxesOverlayView.swift:15`, `23`, `28`, `67`, `72`
- Mô tả: Callback `public let onSelectSubject: (LiveSubjectBox) -> Void` được nhận ở `init` và lưu trữ nhưng **không bao giờ được gọi ở bất kỳ đâu trong `body`**, đồng thời `.allowsHitTesting(false)` được gắn lên cả từng khung lẫn `ZStack`. Nếu nơi gọi kỳ vọng chạm vào khung chủ thể để khóa đối tượng, tính năng này hoàn toàn không hoạt động (hoặc đây là tham số dead code giữ closure vô ích).
- Bằng chứng:
```swift
    15:     public let onSelectSubject: (LiveSubjectBox) -> Void
    ...
    66:                             .position(x: cx, y: cy)
    67:                             .allowsHitTesting(false)
    ...
    72:             .allowsHitTesting(false)
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-370
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/MasterWatermarkConfigSheet.swift:4`, `201-209`, `315-320`
- Mô tả: Vì `MasterWatermarkConfigSheet` gắn `@MainActor`, `Task` trong `handlePhotoSelection` thừa kế `@MainActor` và chạy `UIImage(data: data)` **trên Main Thread** với ảnh gốc full-res (12MP/48MP), rồi lưu thẳng ảnh chưa thu nhỏ vào `viewModel.setMasterWatermarkCustomLogo(uiImg)` (dù logo chỉ dùng kích thước nhỏ). Nếu chọn ảnh 2 lần liên tiếp, `Task` cũ không bị hủy có thể ghi đè ảnh mới.
- Bằng chứng:
```swift
    4: @MainActor
    5: public struct MasterWatermarkConfigSheet: View {
    ...
    203:         Task {
    204:             if let data = try? await item.loadTransferable(type: Data.self),
    205:                let uiImg = UIImage(data: data) {
    206:                 viewModel.setMasterWatermarkCustomLogo(uiImg)
    207:             }
    208:         }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-371
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/MasterWatermarkConfigSheet.swift:10`, `41-42`, `105-119`
- Mô tả: Hai lỗi giao diện thực tế: (1) 4 nút tên máy dài (`ALIGN STUDIO`, `LEICA M11-P`, `XIAOMI 15 ULTRA`, `IPHONE 16 PRO`) đặt trong `HStack` thường không có `ScrollView(.horizontal)` hay `.lineLimit(1)` nên tràn/xuống dòng vỡ bố cục trên màn hình iPhone; (2) Sheet thiếu `.preferredColorScheme(.dark)` trong khi nút `"Xong"` hardcode `.foregroundColor(.white)`, dẫn tới nút tàng hình trên thanh điều hướng ở chế độ Light Mode.
- Bằng chứng:
```swift
    41:                     Button("Xong") { dismiss() }
    42:                         .foregroundColor(.white)
    ...
    105:             HStack(spacing: 8) {
    106:                 ForEach(presetDevices, id: \.self) { name in
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-372
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoDarkroomControlsView.swift:667`, `773-783`, `1229`, `1275`, `1347`, `1402`, `1424`, `2847`, `2871`
- Mô tả: Phá vỡ cache thumbnail của `coordinator`: cùng một màu phim được yêu cầu dưới 3 `cacheKey` khác nhau (`"film_..."`, `"fav_film_..."`, `"cat_film_..."`), và cùng một công thức dưới 3 key (`"recipe_..."`/`"custom_..."`, `"fav_recipe_..."`, `"cat_recipe_..."`), làm CoreImage/Metal phải render lặp lại từ đầu và nhân 3 dung lượng cache thumbnail trong RAM. Ngoài ra `PhotoDarkroomLiveThumbCard` chỉ tải trong `.onAppear { if renderedThumb == nil }` nên nếu `cacheKey` đổi khi view được tái sử dụng sẽ hiển thị thumbnail cũ.
- Bằng chứng:
```swift
    1229:                         cacheKey: "film_\(preset.rawValue)",
    1424:                             cacheKey: "fav_film_\(preset.rawValue)",
    2871:                                     cacheKey: "cat_film_\(preset.rawValue)",
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-373
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoDarkroomControlsView.swift:589-647`
- Mô tả: Trong `PhotoInteractiveCropOverlayView`, `DragGesture` và `.simultaneousGesture(MagnificationGesture())` không có cơ chế loại trừ lẫn nhau. Khi người dùng chụm 2 ngón phóng to/thu nhỏ khung cắt, cả `applyDrag` lẫn `applyPinchScale` cùng ghi đè `cropState.normalizedRect` mỗi frame gây giật khung, và khi thả tay cả hai `.onEnded` đều gọi `onCommit` đẩy 2 snapshot Undo trùng lặp.
- Bằng chứng:
```swift
    590:             DragGesture(minimumDistance: 1, coordinateSpace: .named("cropViewport"))
    ...
    628:         .simultaneousGesture(
    629:             MagnificationGesture()
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-374
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoDarkroomControlsView.swift:945-949`, `1356-1360`, `1409-1438`
- Mô tả: Hai lỗi logic ở tab Bộ lọc: (1) `favoritesStrip` mặc định hiển thị biểu tượng slider chỉnh cường độ (`showSelectedSlidersOverlay: true`) trên mục đang chọn, nhưng `onTap` không bật `isTuningFilmIntensity = true` mà lại reset `filmIntensity = 1.0` và áp lại từ đầu; (2) Trong `mineRecipesStrip`, chạm lần 2 vào công thức tự tạo dùng `FilmPreset.standard` đặt `isTuningFilmIntensity = true`, nhưng dòng 945 chặn không hiển thị `inPlaceFilmIntensityView` khi `presetRawValue == FilmPreset.standard.rawValue`.
- Bằng chứng:
```swift
    945:                     if isTuningFilmIntensity && editState.presetRawValue != FilmPreset.standard.rawValue {
    ...
    1431:                             onTap: {
    1432:                                 applyImmediateChange { st in
    1433:                                     st.presetRawValue = preset.rawValue
    1434:                                     st.filmIntensity = 1.0
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-375
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:1161-1186`
- Mô tả: Trong `AssetThumbnailCell.loadThumbnail()`, điều kiện `guard thumbnail == nil else { return }` khiến ô ảnh bị kẹt mãi ở ảnh mờ (`isDegraded == true`) nếu PhotoKit trả về bản degraded trước rồi người dùng cuộn qua (`.onDisappear` hủy `requestID`) và cuộn ngược lại. Ngoài ra, nếu `onAppear` chạy lặp trước khi ảnh về, `requestID` bị ghi đè mà không hủy request cũ, và callback không kiểm tra `PHImageCancelledKey`.
- Bằng chứng:
```swift
private func loadThumbnail() {
    guard thumbnail == nil else { return }
    let manager = PHImageManager.default()
    let options = PHImageRequestOptions()
    options.deliveryMode = .opportunistic
...
    ) { image, info in
        let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-376
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:1072-1090` (và `1099`)
- Mô tả: `StoredRecordThumbnailCell.loadThumbnail()` đẩy tác vụ đọc đĩa + giải mã ảnh lên `DispatchQueue.global(qos: .userInitiated)` không có cờ chống gọi trùng và không hủy khi ô cuộn khỏi màn hình (`.onDisappear`), gây bùng nổ tác vụ I/O/decode khi cuộn nhanh album nhiều ảnh. Tương tự, `AssetThumbnailCell` dùng `PHImageManager.default()` thay vì `PHCachingImageManager` và giữ `@State thumbnail` mãi không giải phóng khi cuộn xa.
- Bằng chứng:
```swift
private func loadThumbnail() {
    guard thumbnailImage == nil else { return }
    ...
    DispatchQueue.global(qos: .userInitiated).async {
        if let cgThumb = AppPhotoStorageService.shared.loadThumbnailImage(for: targetRecord) {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-377
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:675-683` (và `297-302`, `694-704`)
- Mô tả: `deleteSelectedRecords()`, nút xóa đơn lẻ và `shareSelectedRecords()` thực hiện I/O ổ đĩa đồng bộ (`AppPhotoStorageService.shared.deleteRecord`, `FileManager.default.fileExists`) trong vòng lặp trực tiếp trên Main Thread, gây khựng UI khi xóa hoặc chia sẻ hàng loạt ảnh.
- Bằng chứng:
```swift
private func deleteSelectedRecords() {
    let targets = storedRecords.filter { selectedRecordIDs.contains($0.id) }
    for record in targets {
        AppPhotoStorageService.shared.deleteRecord(record)
    }
    selectedRecordIDs.removeAll()
    isSelecting = false
    fetchStoredRecords()
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-378
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:928-938`
- Mô tả: `loadVideoAndPreview` ép kiểu `avAsset as? AVURLAsset`. Với video Slow-Mo hoặc video đã chỉnh sửa trong Apple Photos, PhotoKit trả về `AVComposition` nên `resolvedURL` luôn là `nil`, hiển thị thông báo sai lệch `"Video này cần được tải về máy trước khi phát"` dù video đã nằm sẵn trên máy.
- Bằng chứng:
```swift
PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
    let resolvedURL = (avAsset as? AVURLAsset)?.url
    DispatchQueue.main.async {
        self.isOpeningMedia = false
        if let resolvedURL {
            self.selectedVideoTarget = GalleryVideoPreviewTarget(url: resolvedURL)
        } else {
            self.showTemporaryError("Video này cần được tải về máy trước khi phát")
        }
    }
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-379
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:161-172` & `777-785`
- Mô tả: `fetchRecentMedia` giới hạn cứng `options.fetchLimit = 180` cho tất cả ảnh/video rồi mới lọc `filteredRecentAssets` trên RAM. Nếu người dùng có >180 ảnh mới hơn video hoặc mục yêu thích gần nhất, bộ lọc `"Video"` và `"Yêu thích"` sẽ báo trống dù thư viện máy vẫn còn nhiều video/yêu thích.
- Bằng chứng:
```swift
options.predicate = NSPredicate(
    format: "mediaType == %d || mediaType == %d",
    PHAssetMediaType.image.rawValue,
    PHAssetMediaType.video.rawValue
)
options.fetchLimit = 180
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-380
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:1872-1887`
- Mô tả: Trong `regenerateVideo()`, closure cập nhật tiến độ `{ pct in self.renderProgress = pct }` ghi trực tiếp vào `@State` mà không bọc `MainActor.run`, trong khi dòng 1884 và 1890 ngay bên dưới lại phải chủ động dùng `await MainActor.run`. Nếu `PhotoboothTimelapseExporter.exportTimelapseVideo` gọi callback tiến độ từ hàng đợi nền (không phải `@MainActor`), việc mutate `@State` sai thread sẽ gây data race / cảnh báo runtime SwiftUI.
- Bằng chứng:
```swift
    speed: speed
) { pct in
    self.renderProgress = pct
}
guard !Task.isCancelled else { return }
await MainActor.run {
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-381
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:91-110`, `173-177`, `1059-1140`, `1378-1442`
- Mô tả: Lớp hiển thị tiến trình AI (`if isSavingStrip || assetManager.isGeneratingAI || isStylizingSlots`, dòng 91) nằm trên màn hình cha phía sau `moreOptionsSheet`. Khi người dùng bấm tạo Sticker AI hoặc Nền Khung AI bên trong `moreOptionsSheet`, sheet không đóng, không có spinner trong sheet, và các nút tạo AI không bị `.disabled(assetManager.isGeneratingAI)` — dẫn tới người dùng tưởng chưa nhận lệnh và bấm liên tiếp, bắn nhiều request Gemini song song gây trùng lặp sticker/race ghi đè khung.
- Bằng chứng:
```swift
if isSavingStrip || assetManager.isGeneratingAI || isStylizingSlots {
    ZStack {
        Color.black.opacity(0.48).ignoresSafeArea()
```
```swift
Button(action: runGenerateAISticker) {
    Text("Tạo")
    ...
}
.buttonStyle(.plain)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-382
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:49`, `975-983`, `1165-1168`, `1467-1469`, `1482-1484`
- Mô tả: `aiFeedbackMessage` CHỈ được hiển thị bên trong `moreOptionsSheet` (dòng 975), hoàn toàn không được hiển thị ở màn hình chính của `PhotoboothEditorSheetView`. Vì vậy: (1) lỗi khi nhấn nút `"Lưu"` trên thanh trên (`saveStrip()`, dòng 1483) bị nuốt im lặng; (2) kết quả/lỗi của `runStylizeBoothSlots()` (dòng 1467–1469) cũng vô hình vì dòng 1166 vừa đóng `moreOptionsSheet` ngay trước khi chạy.
- Bằng chứng:
```swift
Button(action: {
    showMoreOptionsSheet = false
    runStylizeBoothSlots()
})
```
```swift
} else {
    aiFeedbackMessage = "Chưa có quyền lưu ảnh hoặc bộ nhớ bận."
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-383
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:326-340`, `597-675`, `1565-1602`
- Mô tả: Hai điểm nghẽn UI rõ rệt: (1) `framesFocusedDrawer` dùng `HStack` háo hức (dòng 598) cho toàn bộ 50 khung, tải/giải mã đồng loạt texture trên Main Thread mỗi khi mở ngăn kéo hoặc `viewModel`/`assetManager` đổi; (2) `InteractiveStickerView` ghi trực tiếp vào `@Binding var sticker` (nằm trong `@Published viewModel.photoboothPlacedStickers`) ở tần số 60–120Hz khi kéo/phóng/xoay sticker, ép toàn bộ `PhotoboothEditorSheetView` (và cả các view nền quan sát `CameraViewModel`) phải re-render ở 120Hz.
- Bằng chứng:
```swift
ScrollView(.horizontal, showsIndicators: false) {
    HStack(spacing: 10) {
        ForEach(visibleFrames) { frame in
...
            if let texName = frame.bundledTextureFilename,
               let texImg = assetManager.bundledFrameTextureImage(filename: texName) {
```
```swift
let nx = base.x + val.translation.width / max(1.0, stripSize.width)
let ny = base.y + val.translation.height / max(1.0, stripSize.height)
sticker.normalizedX = max(0.03, min(0.97, nx))
sticker.normalizedY = max(0.03, min(0.97, ny))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-384
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotographicStylesPadView.swift:833-837`, `1390-1410`, `1941-2043`, `2163-2215`
- Mô tả: Thiếu dọn dẹp trạng thái khi cử chỉ bị hủy bởi hệ thống hoặc view biến mất: (1) `PhotographicStylesViewfinderOverlay.onDisappear` (dòng 833–837) hủy `holdCompareTask` nhưng không gọi `viewModel.setPhotographicStyleHoldCompare(false)` và `viewModel.cancelPhotographicStyleSwipe()`, có thể để kẹt camera ở ảnh gốc hoặc kẹt màn hình chia đôi; (2) `PhotographicStyleDotGridPad`, `PhotographicPalettePillSlider` và `PhotographicTextureTickSlider` chỉ reset `isDragging` và gọi `onDragStateChanged(false)` trong `DragGesture.onEnded` (không có `.onDisappear`), nên nếu gesture bị ngắt giữa chừng, `isDragging` kẹt `true` (con trỏ đóng băng ở state cũ, bấm Reset không cập nhật UI), `activePhotographicStyleAxis` kẹt làm mờ HUD, và `commitInteractivePhotographicStyle()` không bao giờ được gọi.
- Bằng chứng:
```swift
.onDisappear {
    holdCompareTask?.cancel()
    holdCompareTask = nil
    touchDownActive = false
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-385
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/PhotographicStylesPadView.swift:1234-1238`, `1300-1324`
- Mô tả: Trong `PhotographicStyleTextureDeckView`, biểu thức `let showGrainSlider = !showTextureSlider && style.grainEnabled` ẩn thanh chỉnh cường độ hạt (`grainAmount`) bất cứ khi nào người dùng bật một chế độ kết cấu (`Soft Skin`, `Glow`, `Film`), dù nút Grain được thiết kế độc lập và hỗ trợ kết hợp song song (`"\(s.textureMode.displayName) + Grain"`, dòng 506).
- Bằng chứng:
```swift
let activeMode = style.textureMode
let showTextureSlider = activeMode != .standard
let showGrainSlider = !showTextureSlider && style.grainEnabled
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-386
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotographicStylesPadView.swift:1119-1121`, `1196-1204`
- Mô tả: Khi mở tab kết cấu (`isShowingTextureTab == true`), nút chụp nhanh dùng tọa độ cứng `.offset(x: compact ? 132 : 148, y: -22)`, đè trực tiếp lên nút tròn `Grain` ở mép phải của `PhotographicStyleTextureDeckView` trên các màn iPhone chuẩn (375–393pt), đồng thời cả `PhotographicStyleTextureDeckView` lẫn nút chụp đều không xử lý xoay bố cục khi `isLandscape == true`.
- Bằng chứng:
```swift
.offset(
    x: isShowingTextureTab
        ? (compact ? 132 : 148)
        : (isLandscape ? 0 : (activePadSide * 0.5 + (compact ? 56 : 64))),
    y: isShowingTextureTab
        ? -22
        : (isLandscape ? (compact ? 47 : 51) : -6)
)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-387
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/ProPhotoControlsOverlayView.swift:1165-1179` & `1247-1253`
- Mô tả: Nhánh `else if` hiện thông báo giải thích giới hạn Bayer RAW 12MP (dòng 1175–1177) hoàn toàn không bao giờ chạy được (unreachable dead code), vì ô `"Phân giải cao"` truyền `isSupported: supportsHighResInActiveFormat` trong khi `hardwareTile` (dòng 1248) chỉ gọi `action()` khi `isSupported == true`, còn lại chỉ rung báo lỗi.
- Bằng chứng:
```swift
isSupported: supportsHighResInActiveFormat,
action: {
    HapticFeedbackService.shared.triggerSelectionChange()
    if supportsHighResInActiveFormat {
        viewModel.isSuperResolutionRAWEnabled.toggle()
    } else if viewModel.selectedPhotoFormat == .dng && pro.maxPhotoMegapixels > 12 {
        viewModel.showHUDNotice("Bayer RAW giới hạn 12MP bởi phần cứng Apple — 48MP khả dụng trên HEIF / ProRAW")
    }
}
```
```swift
Button(action: {
    if isSupported {
        action()
    } else {
        HapticFeedbackService.shared.triggerError()
    }
})
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-388
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/VideoPreviewSheetView.swift:1405-1412`, `1517`, `1641-1648`, `1823-1826`
- Mô tả: (1) Callback tiến độ xuất và theo dõi tạo `Task { @MainActor in ... }` cho từng frame không throttle và không kiểm tra `self.isProcessingVideo` / `motionMode == .analyzing`, gây nghẽn MainActor và khiến callback trễ ghi đè `exportProgress`/`motionAnalyzeProgress` sau khi đã hủy về `0`. (2) Dòng 1517 gọi `MotionTrackSidecarStore.load(forKey:)` đọc/giải mã đĩa đồng bộ ngay trên MainActor. (3) Trong `cancelSelectionOrCorrection` (dòng 1824-1825), khi hủy chọn chủ thể mà trước đó đã có `processedVideoURL` (đã cắt Windowed Zoom/ghép Khung Master), code gán `activeMetadata = originalVideoMetadata` trong khi lại phát `activeDisplayURL` (`processedVideoURL`), làm sai tỉ lệ khung hình và thông số hiển thị.
- Bằng chứng:
```swift
                let finalURL = try await HighFidelityVideoExporter.export(options: options) { progress in
                    Task { @MainActor in
                        let clamped = min(1.0, max(0.0, progress))
                        if clamped >= self.exportProgress {
                            self.exportProgress = clamped
                        }
                    }
                }
```
```swift
        } else {
            activeMetadata = originalVideoMetadata
            playback.load(url: activeDisplayURL, autoPlay: true)
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-389
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/StillPhotoTextOverlayView.swift:276-288`, `924-940`
- Mô tả: Trong `NativeTextOverlayCanvasView.applyState`, nếu `document` bị thay thế sang tài liệu mới có ít từ hơn trong khi người dùng đang kéo chọn (`dragMode != .none`, mang chỉ số `anchor`/`fixedStart`/`fixedEnd` cũ), code thay `self.document = document` nhưng **không đặt lại `dragMode`**. Lần `handlePan(.changed)` kế tiếp tạo `StillPhotoTextSelectionRange` bằng chỉ số cũ vượt biên `document.allWords.count` và phát ra ngoài qua `onSelectionChanged?(nextRange)`, dễ gây crash OOB ở tầng gọi SwiftUI. Ngoài ra `docChanged` chỉ so `fullText` và `lines.count`, bỏ sót trường hợp cùng văn bản nhưng cập nhật tọa độ quad.
- Bằng chứng:
```swift
        self.document = document
        self.currentZoomScale = max(1.0, zoomScale)

        // Never fight an active finger drag with stale SwiftUI state bounce-back
        if case .none = dragMode {
            self.selectionRange = selectionRange
            self.lastEmittedRange = selectionRange
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-390
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/StillPhotoTextOverlayView.swift:1024-1026`, `1195-1197`, `1364-1365`, `1488-1499`
- Mô tả: Cả `StillPhotoTextFloatingBar` (vẽ lại liên tục theo từng từ khi kéo chọn 120Hz) và `StillPhotoTextInspectorSheetView` (vẽ lại sau mỗi phím gõ trong `TextEditor(text: $editableText)`) đều gọi `StillPhotoSmartEntityExecutor.visibleActions(for:in:)` trực tiếp trong `body` cho mọi entity. Hàm này gọi `UIApplication.shared.canOpenURL(primary)` — một lời gọi IPC đồng bộ sang LaunchServices trên Main Thread — lặp đi lặp lại mỗi frame/phím gõ (kèm tính lại `unifiedContactDraft` ở dòng 1196).
- Bằng chứng:
```swift
                        ForEach(document.smartEntities) { entity in
                            let primary = StillPhotoSmartEntityRouter.primaryAction(for: entity, in: document)
                            let menuActions = StillPhotoSmartEntityExecutor.visibleActions(for: entity, in: document)
```
```swift
            if case .openURL(let primary, _, _, _) = action.execution {
                return UIApplication.shared.canOpenURL(primary)
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-391
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/StillPhotoTextOverlayView.swift:1337-1354`, `1610`, `1619-1630`, `1669`, `1679-1684`
- Mô tả: `StillPhotoContactCreatorSheet` và `StillPhotoCalendarEventCreatorSheet` được trình bày qua SwiftUI `.sheet(item: $activeContactDraft)` / `.sheet(item: $activeCalendarDraft)` (tự đóng sheet khi `onFinish` gán binding về `nil`), nhưng trong `Coordinator` lại tự gọi UIKit `nav.dismiss(animated: true)` / `controller.dismiss(animated: true)` rồi mới gọi `self.onFinish(saved)`. Cách đóng kép UIKit + SwiftUI này dễ xung đột presentation lifecycle (có thể đóng luôn cả `StillPhotoTextInspectorSheetView` cha nếu đang chuyển tiếp). Thêm nữa, `updateUIViewController` để trống nên `Coordinator.onFinish` có thể giữ closure cũ.
- Bằng chứng:
```swift
        public func contactViewController(_ viewController: CNContactViewController, didCompleteWith contact: CNContact?) {
            let saved = (contact != nil)
            if let nav = viewController.navigationController {
                nav.dismiss(animated: true) {
                    self.onFinish(saved)
                }
            } else {
                viewController.dismiss(animated: true) {
                    self.onFinish(saved)
                }
            }
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-392
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/SettingsSheetView.swift:1095-1107`, `1136-1148`
- Mô tả: Khi người dùng dán/nhập API key của nhà cung cấp khác, `applyEditedAPIKey` tự nhận diện và đổi `geminiService.selectedProvider = detected` cùng `selectedModel`, nhưng **không đồng bộ lại `customModelInput` và `customEndpointInput`** từ nhà cung cấp mới. Khi bấm "Kiểm tra kết nối", `runConnectionDiagnostics()` (dòng 1141–1148) lấy giá trị `customModelInput` cũ của nhà cung cấp trước (ví dụ tên model Gemini đã chọn từ `apiModelButton`) ghi đè thẳng vào `geminiService.customModelName` của nhà cung cấp mới (ví dụ OpenAI/Groq), làm kiểm tra kết nối và phân tích AI thất bại.
- Bằng chứng:
```swift
        if !trimmed.isEmpty,
           geminiService.selectedProvider != .custom,
           geminiService.selectedProvider != .pollinations,
           let detected = AICloudProvider.detectProvider(fromKey: trimmed),
           detected != geminiService.selectedProvider {
            geminiService.selectedProvider = detected
            selectedModel = geminiService.selectedModel
        }
```
```swift
        let trimmedModel = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedModel != geminiService.customModelName {
            geminiService.customModelName = trimmedModel
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: DONE (commit 475b6fc) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-393
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/SettingsSheetView.swift:581-583`, `861-864`, `1013`, `1081-1083`, `1133`, `1150-1165`, `2087-2093`
- Mô tả: Các `Task` gọi mạng (`fetchAvailableModels()`, `testAPIKey()`, `runConnectionSelfTest`) trong `AIEngineSettingsView` và `AIComposeV2SettingsView` không được lưu tham chiếu hay hủy khi đổi nhà cung cấp / đóng màn hình. Nếu đổi nhà cung cấp nhanh trong lúc kiểm tra kết nối đang chạy, phản hồi chậm từ nhà cung cấp cũ có thể ghi đè `testResult` của nhà cung cấp mới. Ngoài ra dòng 1013 đoán trạng thái thành công bằng so chuỗi (`res.contains("thành công") || res.contains("✅")`) dù `ok: Bool` đã được trả về ở dòng 1153.
- Bằng chứng:
```swift
        isTestingKey = true
        testResult = nil
        Task {
            let (ok, msg) = await geminiService.testAPIKey()
            await MainActor.run {
                isTestingKey = false
                testResult = msg
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-394
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/VintageCameraDrawerView.swift:1288-1309` (và `507-545`)
- Mô tả: `VintageDateStampViewfinderOverlay` nằm thường trực trên kính ngắm camera và quan sát toàn bộ `@ObservedObject var viewModel: CameraViewModel`. Mỗi nhịp cập nhật telemetry/bố cục/AI của `CameraViewModel` (30–60Hz) sẽ kéo `body` chạy lại, tính lại tọa độ hàng trăm chấm LED bằng `VintageDotMatrixFont.layoutDotCenters(...)` trên CPU và vẽ lại `Canvas` + 2 lớp `.shadow(...)` + `.blendMode(.screen)` dù chuỗi ngày chỉ đổi mỗi ngày một lần hoặc khi người dùng đổi kiểu dấu ngày.
- Bằng chứng:
```swift
public struct VintageDateStampViewfinderOverlay: View {
    @ObservedObject var viewModel: CameraViewModel
...
    public var body: some View {
        let style = viewModel.effectiveVintageDateStampStyle
        if style.isEnabled {
            let text = style.formattedDate()
            VintageDotMatrixDateView(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-395
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/WindowedZoomOverlayView.swift:174-216`, `246-297`
- Mô tả: Cả `DragGesture` (kéo cửa sổ) và `.simultaneousGesture(MagnificationGesture())` (pinch đổi tiêu cự) đều dùng `@State` thường (`isDraggingWindow`, `isPinching`, `liveFocalLength`, `liveNormalizedCenter`) thay vì `@GestureState`, và cùng ghi vào `liveNormalizedCenter`. (1) Nếu hệ thống hủy cử chỉ giữa chừng (vuốt Control Center, có thông báo/cuộc gọi, đổi chế độ), `.onEnded` không chạy -> `isDraggingWindow`/`isPinching` kẹt vĩnh viễn ở `true`, làm `effectiveFocalLength`/`effectiveNormalizedCenter` kẹt ở giá trị `live*` cũ và khóa luôn animation. (2) Khi vừa kéo vừa pinch cùng lúc, gesture nào `.onEnded` trước sẽ xóa `liveNormalizedCenter = nil` trong lúc gesture kia vẫn đang hoạt động.
- Bằng chứng:
```swift
                        .onEnded { _ in
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                if let finalCenter = liveNormalizedCenter {
                                    viewModel.windowedZoomNormalizedCenter = finalCenter
                                }
                                liveNormalizedCenter = nil
                                isDraggingWindow = false
                            }
                            viewModel.recordWindowedKeyframeFromLiveGesture()
                        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-396
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/WindowedZoomOverlayView.swift:135-141` (đối chiếu `170-171`, `243`)
- Mô tả: `windowRect` được tính theo hệ tọa độ của `containerSize` (được dùng để `.position` khung viền trắng tại dòng 171), nhưng chỉ riêng `WindowedMaskCutout` lại gắn `.ignoresSafeArea()` (dòng 138). Nếu `WindowedZoomOverlayView` tiếp giáp mép safe area trên/dưới (Dynamic Island / Home Indicator), `.ignoresSafeArea()` mở rộng gốc tọa độ `(0, 0)` của lớp mask lên vùng safe area khiến lỗ cutout tối bị lệch dọc so với khung viền trắng đúng bằng `safeAreaInsets.top`.
- Bằng chứng:
```swift
            if shouldShowViewfinderWindow {
                WindowedMaskCutout(windowRect: windowRect, cornerRadius: windowCornerRadius)
                    .fill(Color.black.opacity(0.44), style: FillStyle(eoFill: true))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-397
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `scripts/run_native_ci_tests.sh:9-12`, `49`, `140-143`, `306-312`, `354-361`
- Mô tả: Nhiều điểm dễ lỗi/bỏ sót khi chạy CI hoặc local: (1) Dòng 49 gọi `python` thay vì `python3` (trên macOS 12.3+ mặc định không có `/usr/bin/python`, sẽ lỗi `command not found` nếu workflow chưa chạy `setup-python`). (2) Dòng 9-12 dùng `${RUNNER_TEMP}` không có giá trị mặc định trong khi bật `set -u`, crash ngay khi chạy local. (3) Nhánh `composition` (dòng 141) và `real-photo-benchmark-build` (dòng 307) chỉ kiểm tra `[ -x "$COMP_BIN" ]` / `[ -x "$BENCH_BIN" ]` mà không tự kiểm chứng hash nguồn; nếu thư mục cache tồn tại sẵn với mã nguồn đã sửa (chạy local lặp lại hoặc lệch cache key CI), script chạy nhị phân cũ dù in `"all 12/21 source hashes unchanged"`. (4) Dòng 310 biên dịch `NativeTrackingCore.cpp` thiếu bộ cờ `-Wall -Wextra -Wshorten-64-to-32 -Werror` so với toàn bộ các nhánh C++ khác. (5) Mỗi suite song song (`NCPU` tiến trình) lại truyền `-num-threads "${NCPU}"` cho `swiftc`, tạo tối đa `NCPU * NCPU` luồng biên dịch đồng thời.
- Bằng chứng:
```bash
LOG_DIR="${RUNNER_TEMP}/native-test-logs"
BIN_CACHE_DIR="${RUNNER_TEMP}/native-bin-cache"
...
      tracking-boundary)
        python scripts/verify_tracking_boundary.py
        ;;
...
      composition)
        if [ -x "$COMP_BIN" ]; then
          echo "Using cached composition-regressions binary (all 12 source hashes unchanged); executing full suite..."
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-398
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `scripts/verify_model_bundle.py:23-27`, `32`, `40`, `45-46`, `161-168`
- Mô tả: (1) Script mang tên "verify" nhưng ghi đè trực tiếp 9 tệp `*Manifest.json` ngay trong `.app` bundle (làm hỏng chữ ký `_CodeSignature` nếu chạy sau bước ký, và không hề so sánh `compiledSHA256` cũ mà chỉ ghi đè). (2) `sys.argv[1]` (dòng 32) không kiểm tra số lượng tham số, ném `IndexError` thô. (3) `tree_hash` nối thẳng đường dẫn và nội dung byte không có ký tự phân cách (`\0` / độ dài). (4) Python `json.loads` mặc định chấp nhận `NaN`; nếu trường parity là `NaN` thì phép so `NaN > 0.04` / `NaN < 0.99` trả `False` và lọt qua kiểm tra. (5) Khối `print` tổng kết (dòng 161–168) bỏ sót `CharmAesthetics.mlmodelc`.
- Bằng chứng:
```python
def main() -> None:
    bundle = Path(sys.argv[1])
...
    charm["compiledSHA256"] = tree_hash(bundle / "CharmAesthetics.mlmodelc")
    charm_path.write_text(json.dumps(charm, indent=2), encoding="utf-8")
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-399
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:4448-4451`, `4890-4928`, `4960-4966`
- Mô tả: File tạm Live Photo (`livephoto_<UUID>.mov`) trong `temporaryDirectory` không bao giờ được xóa khi xảy ra lỗi xử lý movie, lỗi capture (`didFinishCaptureFor`), timeout, hoặc lỗi giải mã (`decodeAndDeliverPhotoRequest` dòng 4960), gây tích tụ file rác trong thư mục tạm.
- Bằng chứng:
```swift
    if isLiveCapture {
        settings.livePhotoMovieFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("livephoto_\(UUID().uuidString).mov")
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-400
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:198-199`, `1977-2114`, `4600-4632`
- Mô tả: `latestMultiCamPixelBuffer` và `latestFrontMultiCamPixelBuffer` giữ strong reference trực tiếp tới `CVPixelBuffer` lấy từ pool hữu hạn của `AVCaptureMultiCamSession`, đồng thời `captureDualCameraStill` tiếp tục giữ cả hai buffer qua hàng đợi `photoProcessingQueue` trong lúc render CoreImage và nén HEIF, dễ gây cạn `CVPixelBufferPool` (rớt frame/đứng preview) trên MultiCam. Ngoài ra `captureDualCameraStill` còn chạy `usleep(20_000)` tối đa 6 lần (120ms) trực tiếp trên `sessionQueue` (`.userInteractive`).
- Bằng chứng:
```swift
    if pixelBuffer == nil {
        for _ in 0..<6 {
            usleep(20_000)
            multiCamFrameLock.lock()
            pixelBuffer = latestMultiCamPixelBuffer
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-401
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:2086-2094`
- Mô tả: Trong `captureDualCameraStill`, khi `heifRepresentation` trả về `nil`, code fallback sang nén `jpegRepresentation` nhưng vẫn gán `resolvedFormat = .heif` thay vì `.jpeg`, khiến dữ liệu JPEG bị gắn sai định dạng/đuôi HEIF ở tầng lưu ảnh.
- Bằng chứng:
```swift
    if let heifData {
        encodedData = heifData
        resolvedFormat = .heif
    } else {
        encodedData = self.sharedPhotoContext.jpegRepresentation(of: finalCI, colorSpace: colorSpace, options: qualityOpts)
        resolvedFormat = .heif
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-402
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:2308-2316`, `3305-3308`
- Mô tả: Các nhánh rollback trong `switchCamera` và `switchInputDeviceInternal` gọi `captureSession.addInput(...)` mà không kiểm tra `canAddInput(...)` trước. Nếu session không chấp nhận input cũ trở lại, AVFoundation sẽ ném `NSInvalidArgumentException` làm crash app.
- Bằng chứng:
```swift
    } catch {
        CameraLogger.error("Không thể đổi camera sang \(targetPosition == .front ? "Trước" : "Sau")", error: error, category: .capture)
        if let currentInput = self.videoDeviceInput {
            self.captureSession.addInput(currentInput)
        }
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-403
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:3333-3407`
- Mô tả: `switchInputDeviceInternal` không cập nhật/invalidate `self.constituentObservation` khi đổi thiết bị (để KVO bám mãi vào camera cũ). Đồng thời khi `lockForConfiguration()` ném lỗi và rollback về `previousCamera` (3393-3407), `zoomObservation` vẫn đang quan sát `newCamera` bị lỗi và `minZoom`/`maxZoom` không được khôi phục.
- Bằng chứng:
```swift
    if let oldInput = previousInput, captureSession.canAddInput(oldInput) {
        captureSession.addInput(oldInput)
        self.videoDeviceInput = oldInput
        self.activeCamera = previousCamera
        self.displayMultiplier = previousDisplayMultiplier
        self.hasUltraWideLens = previousHasUltraWide
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-404
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:472-474`, `708-715`, `2576-2578`
- Mô tả: `configureConstituentDeviceSwitching(for:)` được gọi ở mọi tick 60Hz của smooth zoom (`handleSmoothZoomDisplayLinkTick`) và mọi sự kiện pinch zoom, lặp đi lặp lại việc gọi `setPrimaryConstituentDeviceSwitchingBehavior(.auto, ...)` và ghi log `CameraLogger.info` 60 lần/giây dù chế độ đã là `.auto`.
- Bằng chứng:
```swift
    if camera.activePrimaryConstituentDeviceSwitchingBehavior != .unsupported {
        camera.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
        CameraLogger.info("CameraService: Da kich hoat .auto constituent switching cho telephoto", category: .capture)
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-405
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:4861-4882`, `4939-4944`
- Mô tả: Với Live Photo, `didFinishProcessingPhoto` khởi chạy một tác vụ giải mã toàn ảnh trên `photoProcessingQueue` rồi ghi lại `currentReq.preview` vào `inFlightPhotoRequests[uniqueID]`. Nếu `didFinishCaptureFor` đến trước khi tác vụ này xong và xóa `uniqueID` khỏi `inFlightPhotoRequests`, kết quả giải mã bị vứt bỏ và `decodeAndDeliverPhotoRequest` lại xếp hàng giải mã full-res `fileData` lần thứ 2 liên tiếp.
- Bằng chứng:
```swift
    if request.isLivePhoto, request.preview == nil, let fileData = request.fileData {
        ...
        self.photoProcessingQueue.async { [weak self] in
            ...
            self.sessionQueue.async { [weak self] in
                guard let self, var currentReq = self.inFlightPhotoRequests[uniqueID] else { return }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-406
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:2154`, `2193-2194`
- Mô tả: Khi chuyển sang camera trước trong `switchCamera`, `wideBase = 1.0` nên `[0.5, 1, 2, 3, 5].filter { $0 * wideBase <= self.maxZoom }` luôn giữ lại mốc `0.5` dù camera trước không có ống kính góc siêu rộng. Ngoài ra `newMaxZoom` bị giới hạn ở `wideBase * 5` (tức `5.0` trên camera sau không có ultra-wide), mâu thuẫn với trần `10.0` ở `setupSession` (839), `switchInputDeviceInternal` (3319) và `configureVideoFormatInternal` (3577).
- Bằng chứng:
```swift
    let newMaxZoom = max(newMinZoom, min(newCamera.maxAvailableVideoZoomFactor, wideBase * 5))
    ...
    self.availableDisplayZoomOptions = [0.5, 1, 2, 3, 5]
        .filter { $0 * wideBase <= self.maxZoom }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-407
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:4052-4056`
- Mô tả: `getActiveVideoResolutionAndFPS()` chỉ kiểm tra `minDuration.value > 0` mà không kiểm tra `minDuration.isNumeric` và `minDuration.timescale > 0`, cũng như giới hạn tràn số trước `Int(round(...))`; nếu `minDuration` ở trạng thái không chuẩn hoặc `timescale == 0` sẽ ra `"0FPS"` hoặc trap khi ép kiểu sang `Int`.
- Bằng chứng:
```swift
    var fps = 30
    let minDuration = camera.activeVideoMinFrameDuration
    if minDuration.value > 0 {
        fps = Int(round(Double(minDuration.timescale) / Double(minDuration.value)))
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-408
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:3819-3849`, `3948-3957`, `4024-4030`
- Mô tả: Dù chú thích cam kết gộp cấu hình thành 1 transaction nguyên tử, nhánh Photo->Video để `photoOutput.isAppleProRAWEnabled = false` chạy ở transaction thứ 2 riêng biệt (4027-4029), còn nhánh Video->Photo bật `isLivePhotoCaptureEnabled = isLivePhotoMode` (3949) dù đang bật `wantsDNGPhotoMode` khiến `reconcilePhotoFormatHardwareInternal` (4025) lập tức mở thêm transaction thứ 2 để tắt lại Live Photo và bật ProRAW.
- Bằng chứng:
```swift
    if photoOutput.isLivePhotoCaptureSupported {
        photoOutput.isLivePhotoCaptureEnabled = isLivePhotoMode
    }
    ...
    if !mode.isVideo {
        self.reconcilePhotoFormatHardwareInternal(emitNotice: false)
    } else if photoOutput.isAppleProRAWSupported && photoOutput.isAppleProRAWEnabled {
        captureSession.beginConfiguration()
        photoOutput.isAppleProRAWEnabled = false
        captureSession.commitConfiguration()
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-409
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/DeviceMotionService.swift:123-125,143-150`
- Mô tả: Trong Horizon Lock 360°, `rawRoll = atan2(gx, -gy)` không kiểm tra độ lớn vector trọng lực trên mặt phẳng XY (`hypot(gx, gy)`). Khi người dùng hướng máy thẳng xuống (chụp flatlay/món ăn) hoặc thẳng lên trời (`|gravity.z| ≈ 1`, `gx ≈ gy ≈ 0`), nhiễu vi mô làm `rawRoll` nhảy hỗn loạn `[-π, +π]`, đẩy `adaptiveAlpha` lên tối đa `0.55` khiến `horizonRollAngle` xoay giật liên tục; đồng thời `(smoothedCosRoll, smoothedSinRoll)` không được chuẩn hóa lại nên dễ suy biến về `(0, 0)` khi đảo pha 180°.
- Bằng chứng:
```swift
            let gx = Float(motion.gravity.x)
            let gy = Float(motion.gravity.y)
            let rawRoll = atan2(gx, -gy) // Góc trọng lực thực tế [-pi, +pi]
...
            self.smoothedCosRoll = self.smoothedCosRoll * (1.0 - adaptiveAlpha) + cos(rawRoll) * adaptiveAlpha
            self.smoothedSinRoll = self.smoothedSinRoll * (1.0 - adaptiveAlpha) + sin(rawRoll) * adaptiveAlpha
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/DeviceMotionService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/DeviceMotionService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-410
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/DeviceMotionService.swift:118,174-182`
- Mô tả: Khi `legacyActive == true`, CoreMotion chạy 200Hz đẩy thẳng 200 block `DispatchQueue.main.async` mỗi giây lên main thread (vượt xa tần số quét 60/120Hz của màn hình và không có cơ chế coalesce/throttle).
- Bằng chứng:
```swift
        manager.deviceMotionUpdateInterval = 1.0 / 200.0
...
            if let delta {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let callback = self.lock.withLock {
                        self.legacyActive && self.legacyGeneration == generation ? self.motionCallback : nil
                    }
                    callback?(delta.x, delta.y)
                }
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/DeviceMotionService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/DeviceMotionService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-411
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/LiveEntityTracker.swift:79`, `188-202`, `230-234`
- Mô tả: Mâu thuẫn logic giữa bước đối sánh và bước NMS cho `.face`/`.human`: `isCategoryCompatible` (dòng 232) coi `.face` và `.human` tương thích nên một track `.face` có thể bắt nhầm candidate `.human` (và ngược lại), làm hộp bật kích thước đột ngột và đổi category. Ngược lại, bước NMS (dòng 189–191) muốn giữ cả 2 hộp nhưng đòi hỏi `CGRect.contains` tuyệt đối — chỉ cần hộp mặt nhô ra 1px khỏi hộp người (rất phổ biến ở vùng trán/tóc), `isFaceInBody` thành `false` và điều kiện `containment > 0.55` (dòng 201) xóa mất một trong hai track.
- Bằng chứng:
```swift
let isFaceInBody = (existing.category == .human && track.category == .face && existing.smoothedRect.contains(track.smoothedRect))
                || (existing.category == .face && track.category == .human && track.smoothedRect.contains(existing.smoothedRect))
if isFaceInBody { return false }
```
```swift
private func isCategoryCompatible(_ a: NeuralSubjectCategory, _ b: NeuralSubjectCategory) -> Bool {
    if a == b { return true }
    if (a == .face && b == .human) || (a == .human && b == .face) { return true }
    return false
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/LiveEntityTracker.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/LiveEntityTracker.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-412
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/NativeTrackingCore.cpp:467-491, 503-525, 1789-1817, 1839-1882`
- Mô tả: Các hàm C đọc pixel buffer (`ntc_downsample_bgra_to_gray`, `ntc_downsample_luma_to_gray`, `ntc_estimate_scene_luminance`, `ntc_analyze_scene_luma`) không kiểm tra giới hạn dưới của stride (`srcRowBytes < srcWidth * 4` hoặc `< srcWidth`, thậm chí `<= 0` ở hai hàm downsample), dễ đọc tràn bộ nhớ (OOB) nếu caller truyền sai stride/format; ngoài ra `ntc_measure_roi_sharpness` và `ntc_analyze_scene_luma` ép `float -> int32_t` mà không kiểm tra `std::isfinite` cho tham số ROI.
- Bằng chứng:
```cpp
    if (!srcBase || !dstGray || srcWidth <= 0 || srcHeight <= 0 || dstWidth <= 0 || dstHeight <= 0) {
        return;
    }
```
```cpp
    if (!baseAddress || !outMetrics || width <= 0 || height <= 0 || bytesPerRow <= 0) {
        return false;
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/NativeTrackingCore.cpp (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/NativeTrackingCore.cpp (tests/TrackingBoundary.json) — cam sua tu dong)

### F-413
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2387-2399`
- Mô tả: Dùng `[objectness.results?.first, attention.results?.first].compactMap({ $0 }).enumerated()` rồi kiểm tra `let isObjectness = (index == 0)`. Khi `objectness.results?.first` là `nil` (request lỗi hoặc không có kết quả), `.compactMap` đẩy `attention` lên `index == 0`, làm `attention` bị nhận nhầm thành `objectness` (gán sai nhãn `"Chủ thể tiền cảnh"` và nhân sai confidence `* 1.05` thay vì `* 0.82`).
- Bằng chứng:
```swift
            for (index, observation) in [objectness.results?.first, attention.results?.first].compactMap({ $0 }).enumerated() {
                let salMinConf: Float = isLowLight ? 0.18 : 0.30
            for region in observation.salientObjects ?? [] where region.confidence >= salMinConf {
...
                    let isObjectness = (index == 0)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2235-2669 (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2235-2669 (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-414
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2235-2278, 2525`
- Mô tả: `analyzeCapturedFrame` gọi `SemanticCropRanker.shared.beginAnalysis()` ở dòng 2237 nhưng các nhánh thoát sớm khi cancel (dòng 2267, 2275, 2537) không gọi `endAnalysis()` tương ứng ở dòng 2525 (hiện chỉ được che tạm nhờ `finishSession` ở `defer` của `analyzeComposition`, dễ rò `activeSessionDepth` và kẹt SigLIP trong RAM nếu gọi lại hoặc refactor).
- Bằng chứng:
```swift
    private func analyzeCapturedFrame(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                                      cancellation: CompositionAnalysisCancellation) -> NeuralAnalysisOutput? {
        SemanticCropRanker.shared.beginAnalysis()
...
        for (reqName, request) in visionRequests {
            if cancellation.isCancelled { return nil }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2235-2669 (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2235-2669 (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-415
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/NeuralTargetTracker.swift:19, 87-101, 110-116`
- Mô tả: (1) `init()` gọi `loadModelWeights()` (I/O + biên dịch `MLModel`) đồng bộ ngay khi truy cập `.shared` lần đầu (dễ chặn MainThread); (2) `findBestMatchingPoint` giữ `NSRecursiveLock` trong suốt **9 lần** chạy `VNImageRequestHandler` + suy luận CoreML tuần tự (tạo mới 9 handler trên cùng 1 `CVPixelBuffer`, kèm 9×128 lần box `NSNumber` qua `values[$0].doubleValue`), chặn toàn bộ các luồng khác gọi `hasActiveTrainedModel`/`clearAnchor`/`verifyTarget`.
- Bằng chứng:
```swift
    public init() { loadModelWeights() }
...
            var result = (centerPoint, verifyTarget(in: pixelBuffer, at: centerPoint))
            for y in [-searchRadius, 0, searchRadius] {
                for x in [-searchRadius, 0, searchRadius] where x != 0 || y != 0 {
                    let point = CGPoint(x: centerPoint.x + x, y: centerPoint.y + y)
                    let score = verifyTarget(in: pixelBuffer, at: point)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/NeuralTargetTracker.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/NeuralTargetTracker.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-416
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/SpatialTrackingEngine.swift:718-767`
- Mô tả: Các hàm `pose(at:)`, `currentDeviceAngularSpeed()`, và `angularDisplacementSince(timestamp:)` gọi các hàm C++ toàn cục `ntc_imu_interpolate_pose`, `ntc_imu_current_angular_speed`, `ntc_imu_angular_displacement_since` NGOÀI `self.lock`, trong khi `receive(_:)` ghi vào `ntc_imu_push_sample` dưới `self.lock`. Nếu tầng C++ không tự có mutex/lock-free nội bộ, đây là data race đa luồng (và xung đột nếu có nhiều instance `SpatialTrackingEngine`).
- Bằng chứng:
```swift
    func pose(at timestamp: TimeInterval) -> simd_quatd? {
        var qx: Double = 0.0, qy: Double = 0.0, qz: Double = 0.0, qw: Double = 1.0
        if ntc_imu_interpolate_pose(timestamp, &qx, &qy, &qz, &qw) {
            return simd_quatd(ix: qx, iy: qy, iz: qz, r: qw)
        }
        return lock.withLock { TrackingGeometry.pose(at: timestamp, in: history) }
    }
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-417
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/SpatialTrackingEngine.swift:429-446`
- Mô tả: Trong `SpatialTangentKalmanFilter.update`, `deltaOmegaCorr` được tính trong hệ cơ sở tiếp tuyến CŨ `(tangentE1, tangentE2)` (dòng 429), sau đó dòng 439 gọi `updateTangentFrame(newBearing:)` làm xoay/dựng lại hệ cơ sở và chiếu `angularVelocity` sang hệ MỚI, rồi dòng 446 lại cộng trực tiếp `deltaOmegaCorr` (hệ cũ) vào `angularVelocity` (hệ mới). Nếu `newBearing` đi qua cực (`lenE1 <= 1e-6`), hệ trục có thể xoay 90°–180° làm vận tốc góc sai hướng hoàn toàn.
- Bằng chứng:
```swift
        let deltaOmegaCorr = kOmega * y
...
            updateTangentFrame(newBearing: newBearing)
        }

        // Velocity update gated by directional coherence & deadband so stationary jitter injects ~0 angular velocity
        let deadband = max(1e-5, 0.0032 / safeFocal)
        let normRatio = innovationNorm / deadband
        let velocityWeight = min(1.0, normRatio * normRatio) * (0.10 + 0.90 * motionActivity)
        angularVelocity += deltaOmegaCorr * velocityWeight
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-418
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/TargetPatchFlow.swift:194-266`
- Mô tả: Trong `GrayImage.init(buffer:)`, mảng `xLookup` luôn có kích thước `outputWidth >= 1` nên điều kiện `&& xLookup.isEmpty` ở cả hai nhánh (dòng 217 và 253) LUÔN `false`. Hai đoạn Swift fallback hoàn toàn unreachable, trong khi mỗi frame 30FPS vẫn cấp phát mảng `xLookup` trên heap và lặp 320 lần để điền giá trị không bao giờ dùng.
- Bằng chứng:
```swift
            var xLookup = [Int](repeating: 0, count: outputWidth)
...
                    if outBase[0] == 0 && outBase[outputWidth * outputHeight - 1] == 0 && xLookup.isEmpty {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/TargetPatchFlow.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/TargetPatchFlow.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-419
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/TargetPatchFlow.swift:102` & `117-149`
- Mô tả: `TargetPatchFlowMetalEngine` biên dịch chuỗi MSL lúc runtime trong `init()`, cấp phát `MTLBuffer` mới cho mỗi lời gọi `extractCorners`, chặn đồng bộ `cmdBuffer.waitUntilCompleted()` chỉ để chạy 16 thread GPU, và không kiểm tra biên `0 <= left < right <= width` trước khi ép `UInt32` (nếu `left < 0` sẽ trap Swift, `left > right` sẽ tràn `uint` trong shader gây treo GPU).
- Bằng chứng:
```swift
        let inBuf: MTLBuffer? = pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return dev.makeBuffer(bytes: base, length: pixels.count, options: .storageModeShared)
        }
...
        cmdBuffer.commit()
        cmdBuffer.waitUntilCompleted()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/TargetPatchFlow.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/TargetPatchFlow.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-420
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:1797-1801` (và `2178`)
- Mô tả: Mâu thuẫn logic trực tiếp: dòng 1801 hạ sàn kích thước khuôn mặt xuống `0.018` để bắt khuôn mặt nhỏ ở xa (kích hoạt zoom chân dung xa), nhưng dòng 2178 trong `deduplicateCandidates` lại loại bỏ cứng mọi candidate có `width < 0.04 || height < 0.04`, khiến toàn bộ khuôn mặt xa (`1.8%–4.0%`) bị xóa khỏi `detectedEntities`, `dominantSubjectRect` và `focalAnchorPoint`.
- Bằng chứng:
```swift
// (a) Khuôn mặt (cho phép khuôn mặt nhỏ ở xa từ 1.8% khung để kích hoạt zoom chân dung xa)
...
guard rect.width >= 0.018, rect.height >= 0.018, rect.width <= 0.95, rect.height <= 0.95 else { continue }
...
guard clampedRect.width >= 0.04, clampedRect.height >= 0.04 else { continue }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-421
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:16` (và `36`, `252-268`)
- Mô tả: `VisionObjectSequence.lastBuffer` giữ strong reference tới `CVPixelBuffer` của camera pool nhưng `clearHeldBuffers()` chỉ xóa `latestBuffer` và `seedBuffer`, bỏ sót `tracker`'s `lastBuffer` (ghim giữ `IOSurface` khi ngủ đông/dừng session). Đồng thời dòng 259-261 xóa `capturedGeminiFrame` bất đồng bộ trên `DispatchQueue.main.async` dù biến này đã có `ingressLock`, có thể đua lệnh xóa nhầm frame chụp mới.
- Bằng chứng:
```swift
DispatchQueue.main.async { [weak self] in
    self?.capturedGeminiFrame = nil
}
visionQueue.async { [weak self] in
    guard let self else { return }
    self.latestBuffer = nil
    self.seedBuffer = nil
    self.context.clearCaches()
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-422
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:1850-1873`
- Mô tả: (1) `VNHorizonObservation.transform` chỉ là ma trận xoay quanh gốc (`ty == 0`), không phải tung độ đường chân trời, nên `normY = 0.5 - CGFloat(horizon.transform.ty)` luôn cho ra `0.5` và tại dòng 2014 ghi đè focus saliency bằng `(0.5, 0.5)`. (2) `cachedDetectedHorizonAngle`, `cachedDetectedHorizonY` và `cachedDetectedScene` không bao giờ được reset khi frame mới không còn đường chân trời hoặc phân loại không thuộc 4 nhóm trên, làm bối cảnh cũ bị dính vĩnh viễn.
- Bằng chứng:
```swift
if let horizon = horizonRequest?.results?.first {
    cachedDetectedHorizonAngle = horizon.angle
    let normY = 0.5 - CGFloat(horizon.transform.ty)
    cachedDetectedHorizonY = max(0.08, min(0.92, normY))
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-423
- Mức độ: MEDIUM
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:2134-2157`
- Mô tả: `estimateScenePhotometrics(from:)` tính nhiệt độ màu Kelvin (McCamy CCT) cho `32BGRA`, nhưng ở nhánh NV12 (`420f`/`420v`, format chính của camera live) lại bỏ qua plane CbCr và luôn trả về giá trị cứng `5500.0` K.
- Bằng chứng:
```swift
} else if (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
           format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
...
    return (max(0.02, min(0.98, sumY / count)), 5500.0)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-424
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:2220-2231`
- Mô tả: Trong `deliverCaptures`, nếu `cg == nil` hoặc `epoch` đã đổi (do `startTrackingObject`/`stopTrackingObject` gọi chen vào lúc đang render `CGImage`), block trên main thread return sớm mà không xóa `captureCallback`/`captureSourceCallback`, làm rò rỉ closure capture và có thể treo caller đang chờ kết quả chụp AI.
- Bằng chứng:
```swift
DispatchQueue.main.async { [weak self] in
    guard let self, let cg, requested else { return }
    if let epoch, !self.isCurrent(epoch) { return }
    self.capturedGeminiFrame = cg
    let callbacks = self.ingressLock.withLock {
        let callbacks = (self.captureCallback, self.captureSourceCallback)
        self.captureCallback = nil; self.captureSourceCallback = nil
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-425
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/VisualOdometryEngine.swift:14` (và `24`, `35-36`)
- Mô tả: `setReferenceFrame` giữ strong reference trực tiếp tới camera-pool `CVPixelBuffer` trong `self.reference`. Khi quá hạn TTL 0.25s tại dòng 36, `estimateCurrentUIPoint` trả về `nil` nhưng không xóa `self.reference`, khiến một buffer của camera pool bị giữ vĩnh viễn cho tới khi có lời gọi `clearReference()`.
- Bằng chứng:
```swift
private var reference: (buffer: CVPixelBuffer, point: CGPoint, time: TimeInterval)?
...
let snapshot = lock.withLock { (reference, generation) }
guard let reference = snapshot.0, CACurrentMediaTime() - reference.time < 0.25 else { return nil }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisualOdometryEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisualOdometryEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-426
- Mức độ: MEDIUM
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/YOLODetectionEngine.swift:714-732`
- Mô tả: `recoverLightweightModel()` nạp model nhẹ trên `DispatchQueue.global(qos: .utility).async` mà không kiểm tra generation/trạng thái đã unload. Nếu `releaseTransientCaches(unloadPrimaryToo: true)` được gọi khi app vào nền/thiếu RAM trong lúc đang nạp, block nền xong sau sẽ ghi đè model trở lại bộ nhớ ngay lúc app đang ngủ đông.
- Bằng chứng:
```swift
DispatchQueue.global(qos: .utility).async { [weak self] in
    guard let self else { return }
    for name in ["yolo12n", "yolo26n", "yolo11n"] {
        if let modelResult = self.makeModel(named: name, computeUnits: .all) {
            self.modelLock.withLock {
                self.yoloCoreMLModel = modelResult.vnModel
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-427
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/YOLODetectionEngine.swift:340-342`
- Mô tả: `getResizedPixelBuffer` trả thẳng `sourceBuffer` khi `srcW == targetWidth && srcH == targetHeight && orientation == .up` mà không kiểm tra pixel format là `kCVPixelFormatType_32BGRA`. Nếu nguồn là NV12 cùng kích thước model, CoreML nhận sai định dạng và lỗi suy luận.
- Bằng chứng:
```swift
if srcW == targetWidth && srcH == targetHeight && orientation == .up {
    return DedicatedLetterboxFrame(buffer: sourceBuffer, orientedWidth: Double(srcW), orientedHeight: Double(srcH))
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-428
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:3190-3196` (so với `2295-2311`)
- Mô tả: Khi AI Auto-Zoom chạy trong `triggerZoomRevealAnimation`, dòng 3192-3193 chỉ tắt `self.isSimulatedUltraWideActive = false` và `self.simulatedUltraWideFactor = 1.0` trên ViewModel mà không gọi `syncSimulatedUltraWideState(for: safeTargetZoom)`. Nếu người dùng đang dùng 0.5x giả lập (trên máy không có ống kính UltraWide) rồi AI tự zoom lên >= 1.0x, `cameraService.isSimulatedUltraWideActive` và `EffectVideoAssetRecorder.shared.isSimulatedUW` vẫn bị kẹt ở `true` (`0.5x`).
- Bằng chứng:
```swift
            self.selectedZoomPreset = self.resolveClosestZoomPreset(for: safeTargetZoom)
            self.isZoomRampPhase = true
            self.isSimulatedUltraWideActive = false
            self.simulatedUltraWideFactor = 1.0
            self.cameraService.applyUnifiedDisplayZoom(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:3097-3215 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:3097-3215 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-429
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9648-9652` (liên quan `5535-5544`, `9922-9924`, `9970-9997`)
- Mô tả: (1) Dòng 9648 gán `UIImage(cgImage: item.processedImage)` (ảnh gốc 12–48MP) thay vì `item.predecodedMiniMapImage` (220px đã giải mã sẵn ở background dòng 9922), kích hoạt `latestAlbumThumbnail.didSet` (dòng 4168–4174) vẽ/downsample ảnh lớn bằng `UIGraphicsImageRenderer` đồng bộ ngay trên Main Thread. (2) Ngay dòng 9651 lại gọi `loadLatestPhotoFromAlbum()` (dòng 5537 đọc kho cục bộ trực tiếp trên Main Thread và fallback Photos không kiểm tra quyền trong hàm `public`), đua với `AppPhotoStorageService.shared.persistCapture` đang chạy nền ở dòng 9984 — có thể ghi đè thumbnail ảnh vừa chụp bằng ảnh cũ trước đó.
- Bằng chứng:
```swift
9648:                             self.latestAlbumThumbnail = UIImage(cgImage: item.processedImage)
9649:                             if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized ||
9650:                                PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited {
9651:                                 self.loadLatestPhotoFromAlbum()
9652:                             }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-430
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9075-9093`
- Mô tả: `self.focusSquareHideTask` lưu một `Task` không có `[weak self]`, truy cập trực tiếp `self.lastUserSunAdjustTime`, `self.isAEAFLocked`, `self.activeFocusSquarePoint` trong vòng lặp `while true` ngủ 2.5 giây mỗi vòng (cộng với `CameraViewModel` không có `deinit` để cancel task), tạo chu kỳ giữ mạnh `self -> focusSquareHideTask -> closure -> self` cho tới khi vòng lặp tự kết thúc.
- Bằng chứng:
```swift
9075:         focusSquareHideTask?.cancel()
9076:         focusSquareHideTask = Task {
9077:             while true {
9078:                 try? await Task.sleep(nanoseconds: 2_500_000_000)
9079:                 if Task.isCancelled { return }
9080:                 let timeSinceLastAdjust = CACurrentMediaTime() - self.lastUserSunAdjustTime
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-431
- Mức độ: MEDIUM
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9717-9722`
- Mô tả: Khác với `countdownTimer` (dòng 9306–9310 có kiểm tra `guard let self else { timer.invalidate(); return }`), `videoRecordingTimer` bỏ qua tham số timer (`_`) và `CameraViewModel` không có `deinit`. Nếu ViewModel bị giải phóng khi timer đang chạy, timer 0.25s sẽ rò rỉ vĩnh viễn trên `RunLoop.main` và tạo `Task` rỗng 4 lần/giây.
- Bằng chứng:
```swift
9717:                 videoRecordingTimer?.invalidate()
9718:                 videoRecordingTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
9719:                     Task { @MainActor [weak self] in
9720:                         self?.updateVideoRecordingClock()
9721:                     }
9722:                 }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-432
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9904-9911` (và `9974-9997`)
- Mô tả: Tên file RAW dùng `DateFormatter` độ phân giải 1 giây (`yyyyMMdd_HHmmss`, không đặt `en_US_POSIX` locale và tạo mới mỗi lần chụp) nên chụp 2 ảnh DNG trong cùng 1 giây sẽ ghi đè mất file đầu trong `Documents/RAW/`. Đồng thời `rawData` (15–75MB) vừa được lưu vào `Documents/RAW/` (dòng 9910), vừa được lưu thêm một bản đầy đủ nữa vào `AppPhotoStorageService` (dòng 9984), gây tốn gấp đôi dung lượng bộ nhớ máy.
- Bằng chứng:
```swift
9905:             if format == .dng, let rawData = rawData {
9906:                 let formatter = DateFormatter()
9907:                 formatter.dateFormat = "yyyyMMdd_HHmmss"
9908:                 let dateStr = formatter.string(from: Date())
9909:                 let rawFilename = "AlignAI_RAW_\(dateStr).dng"
9910:                 localRawURL = Self.saveRawFileToAppSandbox(data: rawData, filename: rawFilename)
9911:             }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-433
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:8748-8760` (ảnh hưởng `9396`)
- Mô tả: Khi tắt `isAIFullColorEnabled`, nhánh `else` gán cứng `selectedFilmPreset = .fujiPro400H` (thay vì `.standard`) mà không đồng bộ `isFilmSimulationActive`. Do `currentPhotoProcessingSettings()` (dòng 9396) xét `selectedFilmPreset != .standard`, các ảnh chụp sau đó vẫn bị áp màu Fuji Pro 400H dù khung ngắm hiển thị màu tự nhiên.
- Bằng chứng:
```swift
8751:             isAIFullColorEnabled.toggle()
8752:             if isAIFullColorEnabled {
8753:                 selectedFilmPreset = .aiFullAuto
8754:                 currentAIColorParams = geminiColorRecipe?.asAIColorParameters ?? detectedScene.aiFullColorParameters
8755:             } else {
8756:                 selectedFilmPreset = .fujiPro400H
8757:                 currentAIColorParams = nil
8758:             }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-434
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:10053-10171`
- Mô tả: Khi `cancelLifecycleStressTest()` huỷ task giữa `Task.sleep` sau dòng 10091 (`setHibernating(true)`) và dòng 10095 (`cameraService.stop()`), lệnh `break` nhảy thẳng xuống dòng 10156 mà không gọi lại `setHibernating(false)` hay `cameraService.start()`. Đồng thời đoạn sau vòng `for` chạy vô điều kiện, ghi đè `stressTestStatusText = "Đã dừng Stress Test"` bằng `"Hoàn tất..."`, ghi log `STRESS_TEST_DONE` và tự bật `isShowingCrashDiagnosticsSheet = true` (còn có thể xóa nhầm `isRunningStressTest`/`stressTestTask` của một lượt chạy mới).
- Bằng chứng:
```swift
10091:                 self.previewContainerView?.setHibernating(true)
...
10095:                     self.cameraService.stop()
10096:                     try? await Task.sleep(nanoseconds: 140_000_000)
10097:                     guard !Task.isCancelled else { break }
...
10164:             self.stressTestReportText = summary
10165:             self.stressTestStatusText = summary
10166:             self.isRunningStressTest = false
10169:             self.isShowingCrashDiagnosticsSheet = true
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-435
- Mức độ: MEDIUM
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:8062-8080`
- Mô tả: Dòng 8066 có điều kiện thừa `(0...0.35).contains(age) || (0...0.55).contains(age)`. Quan trọng hơn, nhánh fallback dòng 8074–8078 trả `true` miễn là `spatial.isTrackingActive` và `currentTargetPoint` nằm trong `[0, 1]`, kể cả khi optical tracking đã mất dấu nhiều giây trước (chỉ cần từng có 1 frame sau `manualZoomSettledAt`), làm mất ý nghĩa kiểm tra "fresh optical lock".
- Bằng chứng:
```swift
8066:         if ((0...0.35).contains(age) || (0...0.55).contains(age)),
...
8073:         let spatial = SpatialTrackingEngine.shared
8074:         if spatial.isTrackingActive,
8075:            let current = currentTargetPoint,
8076:            (0...1).contains(current.x), (0...1).contains(current.y) {
8077:             return true
8078:         }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:7722-8108 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:7722-8108 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-436
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:8400-8410` (caller tại `8227-8235`)
- Mô tả: `private var currentSubjectBoxIsSafe` hoàn toàn không được gọi ở bất kỳ đâu trong toàn file. Trong khi đó `currentCropSafeForCapture() async -> Bool` không có `await` nào và chỉ kiểm tra lại `hasFreshOpticalLock || isTargetLocked` (đã kiểm tra trước ở dòng 8176), không kiểm tra `currentSubjectBoxIsSafe`, khiến cơ chế tự lùi zoom khi cắt chủ thể tại dòng 8230–8234 không bao giờ kích hoạt theo biên hộp chủ thể.
- Bằng chứng:
```swift
8400:     private var currentSubjectBoxIsSafe: Bool {
8401:         guard let box = currentSubjectCropBox,
8402:               box.minX >= 0.02, box.maxX <= 0.98,
8403:               box.minY >= 0.02, box.maxY <= 0.98 else { return false }
8404:         return true
8405:     }
8407:     private func currentCropSafeForCapture() async -> Bool {
8408:         guard hasFreshOpticalLock || isTargetLocked else { return false }
8409:         return true
8410:     }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-437
- Mức độ: MEDIUM
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:9591-9610`
- Mô tả: Khi lưu ảnh `.dng` mà `item.processedCompanionData == nil`, `Self.encodeRenderedPhoto(item.originalImage, ...)` được chạy đồng bộ ngay bên trong transaction `PHPhotoLibrary.shared().performChanges`, giữ khóa giao dịch Photos trong suốt thời gian nén ảnh 12–48MP thay vì chuẩn bị trước trong `Task.detached` ở dòng 9561–9581.
- Bằng chứng:
```swift
9598:                     if item.saveFormat == .dng {
9601:                         let companionData = item.processedCompanionData ??
9602:                             Self.encodeRenderedPhoto(item.originalImage, sourceData: nil, format: .heif)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-438
- Mức độ: MEDIUM
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:399-401,414-502`
- Mô tả: `private struct LiveTargetReticleOverlayView` (89 dòng, đã bị thay thế bởi `PuraOpticalReticleOverlayView`) và `private func convertBufferRectToScreen` đều khai báo `private` nhưng không được gọi ở bất kỳ đâu trong file.
- Bằng chứng:
```swift
    private func convertBufferRectToScreen(_ rect: CGRect, in screenSize: CGSize) -> CGRect {
        return Self.convertBufferRectToScreen(rect, in: screenSize)
    }
    ...
    private struct LiveTargetReticleOverlayView: View {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/Views/ARFramingOverlayView.swift:414-504 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/Views/ARFramingOverlayView.swift:414-504 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-439
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `.github/workflows/composition-model-validation.yml:34-41`, `45-56`
- Mô tả: Workflow đã export và compile `GAICCompositionScorer.mlpackage` cùng `GAICModelManifest.json` ở dòng 35–41, nhưng bước `Upload conversion evidence` (dòng 50–56) quên đưa 2 artifact này vào danh sách upload. Ngoài ra `PARITY_IMG` (dòng 34) không kiểm tra `test -n "$PARITY_IMG"` trước khi truyền `--parity-image`.
- Bằng chứng:
```yaml
34:           PARITY_IMG="$(find validation/photos -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' \) | head -n 1)"
35:           python models/gaic-cropper/export_coreml.py \
...
50:           path: |
51:             SAMPModelManifest.json
52:             CharmModelManifest.json
53:             SAMPComposition.mlpackage
54:             CharmAesthetics.mlpackage
55:             CharmPositionEmbedding.bin
56:             validation/
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-440
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `.github/workflows/ios-build.yml:290-309`
- Mô tả: Step `Publish build errors to report branch` chạy với điều kiện `if: failure() && github.ref == 'refs/heads/main'` mà không kiểm tra bước `Build for iOS` có thất bại hay `build.log` có tồn tại không. Nếu native test hoặc CoreML export fail trước đó, step này `touch build.log` rỗng, chạy `git checkout --orphan` + `git rm -rfq .` xóa sạch workspace và force-push một `BUILD_ERROR.txt` trống lên nhánh `arena/build-report`.
- Bằng chứng:
```yaml
290:       - name: Publish build errors to report branch
291:         if: failure() && github.ref == 'refs/heads/main'
292:         run: |
293:           touch build.log
...
305:           git checkout --orphan ci-build-report
306:           git rm -rfq . || true
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-441
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `.github/workflows/simulator-snapshots.yml:22-23`, `.github/workflows/ui-snapshot.yml:7-10`
- Mô tả: `simulator-snapshots.yml` xin quyền `contents: write` dù không có bất kỳ lệnh push git hay tạo release nào (vi phạm nguyên tắc quyền tối thiểu). `ui-snapshot.yml` không khai báo `timeout-minutes` cho job nên nếu `xcrun simctl bootstatus -b` hoặc `simctl launch` treo, job có thể kẹt tới 360 phút mặc định.
- Bằng chứng:
```yaml
22:     permissions:
23:       contents: write
```
```yaml
7:   snapshot:
8:     name: Render iOS Simulator UI Snapshots
9:     runs-on: macos-15
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-442
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:1734-1748`
- Mô tả: Không kiểm tra `maxSide > 0` và không clamp `max(1, round(...))` cho `targetSize`. Với ảnh tỷ lệ cực dẹt (vd `4000×1`, `maxSide = 100`) hoặc `maxSide <= 0`, `targetSize` có chiều `0` hoặc âm khi truyền vào `UIGraphicsImageRenderer`.
- Bằng chứng:
```swift
1738:         guard longest > maxSide, w > 0, h > 0 else {
...
1742:         let scale = maxSide / longest
1743:         let targetSize = CGSize(width: round(w * scale), height: round(h * scale))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-443
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/AIComposeV2Models.swift:1016-1018`, `1035-1038`
- Mô tả: `markZoomApplied()` đặt `hasAppliedRecommendedZoom = true` nhưng không đồng bộ cập nhật `coaching?.needsZoomAction = false`, khiến 2 cờ mâu thuẫn nhau cho đến khi tick director tiếp theo tới. Ngoài ra `updateLiveTracking(rect:update:)` (dòng 1036) là compatibility shim cũ có khả năng là dead code (`CÓ THỂ`).
- Bằng chứng:
```swift
1016:     public func markZoomApplied() {
1017:         hasAppliedRecommendedZoom = true
1018:     }
...
1035:     /// Legacy compatibility shim preserved for callers updating from 2D rects.
1036:     public func updateLiveTracking(rect: CGRect, update: AIComposeV2CoachingUpdate) {
1037:         updateLiveDirector(rect: rect, update: update)
1038:     }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-444
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:644`, `874`, `1301-1302`, `1407-1411`, `1682`
- Mô tả: `.nokia3310` có `rawValue = "NOKIA"` còn `.nokiaSymbian` có `shortTitle = "NOKIA"`; ở Tầng 1 vòng `allCases` duyệt `.nokia3310` trước nên `match(from: "NOKIA")` luôn trả `.nokia3310`, trái với fallback dòng 1682 (`"nokia"` -> `.nokiaSymbian`) và comment chống va chạm dòng 1413. Ngoài ra `.dCcdWarm` ("D-CCD Warm") bị gom chung case `.ccd1Cyber, .blueSKCool` ở dòng 1301 nên nhận lớp tint xanh dương lạnh `(0.25, 0.65, 1.0)`.
- Bằng chứng:
```swift
644:     case nokia3310 = "NOKIA"
...
874:         case .nokiaSymbian: return "NOKIA"
...
1301:         case .ccd1Cyber, .blueSKCool, .dCcdWarm:
1302:             return Color(red: 0.25, green: 0.65, blue: 1.0)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-445
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:1885-1887`
- Mô tả: Toán tử `==` chỉ so `id` và `abs(lhs.height - rhs.height) < 0.001`, bỏ qua hoàn toàn `color` (nếu thanh đổi màu cảnh báo cháy sáng mà chiều cao giữ nguyên, SwiftUI sẽ bỏ qua cập nhật) và so sánh theo epsilon làm vi phạm tính bắc cầu của `Equatable`.
- Bằng chứng:
```swift
1885:     public static func == (lhs: HistogramBarData, rhs: HistogramBarData) -> Bool {
1886:         return lhs.id == rhs.id && abs(lhs.height - rhs.height) < 0.001
1887:     }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-446
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Models/FramingModels.swift:332-357`, `2277-2353`
- Mô tả: (1) `StudioGlassCapsule.borderOpacity` (dòng 2279) và `StudioGlassRoundedSurface.borderOpacity` (dòng 2318) được nhận qua `init` nhưng không bao giờ được đọc trong `body` hay view fallback. (2) `CinematicWaypoint` và `AIVideoDirectorGuidance` (dòng 335–357) là dead code legacy (được giữ lại chỉ vì đoạn cuối `CameraViewModel.swift` bị khóa SHA-256 bởi `TrackingBoundary.json`).
- Bằng chứng:
```swift
2277: public struct StudioGlassCapsule: View {
2278:     public var tintOpacity: Double
2279:     public var borderOpacity: Double
...
2315: public struct StudioGlassRoundedSurface: View {
2316:     public var cornerRadius: CGFloat
2317:     public var tintOpacity: Double
2318:     public var borderOpacity: Double
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-447
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/PhotoDarkroomModels.swift:1788-1796` (trùng với `1861-1867`)
- Mô tả: `PhotoDarkroomRecipeStore.loadCustomRecipes()` lặp lại nguyên xi thân hàm `loadCustomRecipesUnlocked()` thay vì gọi nó sau khi lấy lock.
- Bằng chứng:
```swift
    public func loadCustomRecipes() -> [PhotoDarkroomRecipe] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: customRecipesKey),
              let decoded = try? JSONDecoder().decode([PhotoDarkroomRecipe].self, from: data) else {
            return []
        }
        return decoded
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-448
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/PhotoboothModels.swift:666-668`
- Mô tả: Từ khóa `" dâu"` trong `PhotoboothAISystemPromptEngine.vietnameseKeywordDictionary` bị thừa khoảng trắng ở đầu. Vì `normalizeUserConcept` đã `trimmingCharacters` trước khi kiểm tra `lower.contains(vi)`, mọi prompt bắt đầu bằng `"dâu"` (ví dụ `"dâu tây"`, `"dâu hồng"`) sẽ không khớp từ điển gợi ý tiếng Anh.
- Bằng chứng:
```swift
        ("bánh", "pastel strawberry shortcake"),
        (" dâu", "sweet red strawberry"),
        ("cherry", "glossy twin cherries"),
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-449
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/PhotographicStyleModels.swift:890-896`, `969-982`
- Mô tả: `PhotographicStyleOneEuroFilter1D.reset(to:)` và nhánh `!hasSeeded` trong `PhotographicStyleOneEuroFilter2D.filter(x:y:)` không kiểm tra `.isFinite` (khác với dòng 899 của `OneEuroFilter1D.filter`). Nếu mẫu đầu tiên bị `NaN`/`Inf`, `xHat` và `lastLockedOutput` bị nhiễm `NaN` vĩnh viễn cho mọi lần gọi `filter` sau đó.
- Bằng chứng:
```swift
    public mutating func filter(x: Float, y: Float, timestamp: Double = CACurrentMediaTime()) -> (x: Float, y: Float) {
        if !hasSeeded {
            reset(x: x, y: y, timestamp: timestamp)
            return (x, y)
        }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-450
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/VideoMotionTrackingModels.swift:894-907` (và `928-936`)
- Mô tả: `MotionTrackSidecarStore` chú thích là "strict LRU cap" và `enforceLRUBudget` xóa file theo `.contentModificationDateKey` cũ nhất, nhưng `load(forKey:)` không bao giờ cập nhật ngày sửa đổi (touch) khi hit cache. Do đó chính sách thực tế là FIFO theo thời điểm ghi, không phải LRU.
- Bằng chứng:
```swift
        guard let payload = try? decoder.decode(MotionTrackSidecarPayload.self, from: data),
              payload.graph.schemaVersion == CachedVideoTrackGraph.currentSchemaVersion else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return payload
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-451
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Models/VideoMotionTrackingModels.swift:358-380`
- Mô tả: `SourcePixelZoomPolicy.computeOutputSize` gán `isTargetPortrait = targetA < 0.99`, khiến tỷ lệ vuông `1:1` (`targetA = 1.0`) bị coi là landscape. Với video 4K ngang (`3840×2160`) → `1:1`, hàm xuất `2160×2160`, nhưng với video 4K dọc (`2160×3840`) → `1:1`, hàm rơi vào nhánh cross-orientation và hạ xuống `1080×1080` (mất nửa độ phân giải dù nguồn vẫn đủ 2160×2160).
- Bằng chứng:
```swift
        let isTargetPortrait = targetA < 0.99
        let isSourcePortrait = srcW < srcH

        let outW: Double
        let outH: Double
        if isTargetPortrait == isSourcePortrait {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-452
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/VideoMotionTrackingModels.swift:255-260` (tương tự `347`, `382-383`, `411-415`)
- Mô tả: `VideoUprightCoordinateMapper.uprightSize` (cũng như `SourcePixelZoomPolicy.computeOutputSize` và `previewRenderSize`) ép `Int(round(...))` không kiểm tra `.isFinite`, sẽ trap crash nếu kích thước nguồn hoặc `preferredTransform` có giá trị `NaN`/`Inf`.
- Bằng chứng:
```swift
    public static func uprightSize(naturalSize: CGSize, preferredTransform: CGAffineTransform) -> CGSize {
        let transformed = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let w = max(2, Int(round(abs(transformed.width))) & ~1)
        let h = max(2, Int(round(abs(transformed.height))) & ~1)
        return CGSize(width: w, height: h)
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-453
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:794-806,837,846-856`
- Mô tả: `runConnectionSelfTest` coi mọi HTTP `200...299` là thành công mà bỏ qua hoàn toàn nội dung `data` (`_ = data`, nên trang HTML captive portal hoặc phản hồi lỗi bọc trong HTTP 200 vẫn báo `"Kết nối tốt"`), đồng thời khối `catch` gán nhãn mọi lỗi mạng (DNS, SSL/ATS, sai host, hủy kết nối) là `"Hết thời gian kết nối (\(latency)ms)"`.
- Bằng chứng:
```swift
            if (200...299).contains(status) {
                return AIComposeV2CloudDiagnosticResult(
                    success: true,
...
            _ = data
...
        } catch {
            let latency = max(1, Int(((Self.monotonicTime() - start) * 1000.0).rounded()))
            return AIComposeV2CloudDiagnosticResult(
...
                messageVietnamese: "Hết thời gian kết nối (\(latency)ms)"
            )
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-454
- Mức độ: LOW
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift:616-626`
- Mô tả: `AIComposeV2CloudAdvisor` mở `public init()` tạo mới một `URLSession(configuration: .ephemeral)` nhưng không có `deinit` gọi `session.invalidateAndCancel()`. Bất kỳ instance nào tạo ngoài `.shared` (ví dụ trong test hoặc cấu hình tạm) sẽ rò rỉ tài nguyên nội bộ của `URLSession`.
- Bằng chứng:
```swift
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 9.0
        config.timeoutIntervalForResource = 12.0
        self.session = URLSession(configuration: config)
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-455
- Mức độ: LOW
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2DirectorService.swift:105,405-407,465`
- Mô tả: Nếu `setPosePrebufferEnabled(false)` (vào nền/ngủ đông) chạy đúng lúc một tác vụ trên `visualQueue` đang mượn bộ đệm `localRGB` (102KB), dòng 105 sẽ giải phóng mảng rỗng rồi dòng 465 lại `swap` mảng 102KB trở ngược vào `self.reusableRGB`, giữ lại bộ nhớ sau khi đã tắt dịch vụ.
- Bằng chứng:
```swift
            reusableRGB.removeAll(keepingCapacity: false)
...
            self.coreLock.lock()
            swap(&localRGB, &self.reusableRGB)
            self.coreLock.unlock()
...
            swap(&localRGB, &self.reusableRGB)
            self.coreLock.unlock()
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-456
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2GeometryAnalyzer.swift:44,65-75`
- Mô tả: `detectHorizonDegrees` tạo thêm một `VNImageRequestHandler(cgImage:)` riêng trên toàn bộ ảnh gốc (lên tới ảnh full-res khi gọi từ `AIComposeV2CloudAdvisor` -> `extractQuickGrounding`) ngay sau khi `AIComposeV2Engine.detectNativeVisionEntities` vừa chạy một `VNImageRequestHandler` trên cùng `cgImage`, làm lặp công đoạn decode/upload ảnh vào Vision.
- Bằng chứng:
```swift
        let horizonDeg = detectHorizonDegrees(cgImage: cgImage)
...
    public static func detectHorizonDegrees(cgImage: CGImage) -> Double {
        let request = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-457
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/AIComposeV2ShotArchitect.swift:42-57,675-677`
- Mô tả: Struct `private struct PortraitFramingTemplate` định nghĩa 3 thuộc tính `nameVietnamese`, `verticalBodyCoverage`, và `roleHint` trong mảng `portraitTemplates`, nhưng không thuộc tính nào trong số này được đọc ở bất kỳ đâu (chỉ `targetZoomRange` và `idealEyeLineY` được dùng). Ngoài ra ở dòng 561-563, `add(pref, .normal, 0.92)` luôn ghi đè hướng thành `.normal`, làm mất hướng lật `.flipHorizontal` phù hợp bối cảnh của các lưới bất đối xứng như `.goldenSpiral` khi trùng `preferredGuideline`.
- Bằng chứng:
```swift
    private struct PortraitFramingTemplate {
        let nameVietnamese: String
        let targetZoomRange: ClosedRange<CGFloat>
        let verticalBodyCoverage: CGFloat
        let idealEyeLineY: CGFloat
        let roleHint: AIComposeV2ShotRole
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-458
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Models/VintageCameraModels.swift:55-78` & `AISmartFramingCamera/Services/AIComposeV2CloudPrompts.swift:143-153`
- Mô tả: Hai vị trí chuyển đổi số thực sang `Int` không kiểm tra `.isFinite`: (1) `VintageLightLeakConfig.percentInt` tính `Int(round(intensity * 100.0))` trong khi `intensity` là `public var` và `Codable` tự sinh bỏ qua guard `intensity.isFinite` của `init`; (2) `AIComposeV2CloudPrompts.telemetryBlock` tính `Int((rect.minY * 1000).rounded())` trực tiếp trên `lockedMainSubjectRect` chưa qua `clampNormalizedRect` (nếu nhận `CGRect.null`/non-finite sẽ trap).
- Bằng chứng:
```swift
    // VintageCameraModels.swift:75-77
    public var percentInt: Int {
        Int(round(intensity * 100.0))
    }
    // AIComposeV2CloudPrompts.swift:143-147
        if let rect = lockedMainSubjectRect {
            let ymin = Int((rect.minY * 1000).rounded())
            let xmin = Int((rect.minX * 1000).rounded())
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-459
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:748-779`
- Mô tả: Main-thread watchdog tính `stallSeconds = now - watchdogLastAckUptime` (thời điểm ack của chu kỳ trước, cách thời điểm gửi ping hiện tại ~0.5s) thay vì thời điểm gửi ping mới, nên mọi độ trễ đều bị thổi phồng thêm ~0.5s (một lag 0.51s bị báo nhầm là `MAIN_THREAD_STALL blocked=1.00s`).
- Bằng chứng:
```swift
if !watchdogPingInFlight {
    watchdogPingInFlight = true
    shouldPing = true
} else {
    stallSeconds = now - watchdogLastAckUptime
    let bucket: Int
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-460
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:92`, `AISmartFramingCamera/Services/CameraLogger.swift:198-200`
- Mô tả: Biến `private static var minAvailableBytesObserved` được cập nhật trong mọi lần gọi `currentMemorySnapshot()` dưới `peakLock` nhưng không bao giờ được đọc ở bất kỳ đâu (và là `private` nên bên ngoài cũng không truy cập được).
- Bằng chứng:
```swift
private static var minAvailableBytesObserved: UInt64 = UInt64.max
```
```swift
if availBytes > 0 && availBytes < minAvailableBytesObserved {
    minAvailableBytesObserved = availBytes
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit fc5fa48) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-461
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/CameraLogger.swift:481-482`, `AISmartFramingCamera/Services/CameraLogger.swift:1119-1120`
- Mô tả: Nuốt lỗi ghi file bằng `try?` nhưng vẫn gán `latestArchivedCrashLogURL = archiveURL` và trả về `outURL` trong `exportCombinedDiagnosticsFileURL()`. Nếu ghi thất bại (vd. đầy bộ nhớ), UI chia sẻ sẽ nhận URL trỏ tới file không tồn tại hoặc dữ liệu cũ.
- Bằng chứng:
```swift
try? fullText.data(using: .utf8)?.write(to: outURL, options: .atomic)
return outURL
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-462
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/CameraFreezeCoordinator.swift:34-37`
- Mô tả: `CameraFreezeReason.immediateDeepReasons` không được sử dụng trong `CameraFreezeStateMachine.evaluate(now:)` (hàm tự kiểm tra `hasBackground || hasPermissionGate` ở dòng 258). Có thể chưa được dùng ở đâu trong repo (cần kiểm tra toàn cục cả test).
- Bằng chứng:
```swift
public static let immediateDeepReasons: CameraFreezeReason = [
    .appBackground,
    .permissionGate
]
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-463
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:1282-1283`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1407-1419`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1426-1427`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:1445-1446`
- Mô tả: Logic gắn mã lý do chẩn đoán bị chết: `anyZoomInBlockedByUpscale` chỉ được bật `true` bên trong `else if marginSafe` (dòng 1409), nơi chắc chắn gán `bestZoomInCand != nil`. Do đó khi lọt vào `guard let bestIn = bestZoomInCand else` (dòng 1426), `anyZoomInBlockedByUpscale` luôn là `false` (khiến `ZoomReasonCode.noZoomUpscaleCeiling` không bao giờ phát sinh). Ngược lại, sau dòng 1426 thì `anyZoomInMarginSafe` luôn là `true`, khiến nhánh `if !anyZoomInMarginSafe` (dòng 1445) không bao giờ chạy.
- Bằng chứng:
```swift
} else if marginSafe {
    anyZoomInMarginSafe = true
    if z > hardwareUpscaleCap { anyZoomInBlockedByUpscale = true }
    if let curBest = bestZoomInCand {
```
```swift
guard let bestIn = bestZoomInCand else {
    let rsn: ZoomReasonCode = (role == .group) ? .noZoomGroupTooWide : (anyZoomInBlockedByUpscale ? .noZoomUpscaleCeiling : .noZoomEdgeCutRisk)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-464
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:1126-1132`
- Mô tả: Kiểm tra bất đối xứng trái/phải trong `isWellFramedWaistUp`: dòng 1130 kiểm tra chạm cả mép trái lẫn mép phải (`heroBox.minX <= 0.010 || heroBox.maxX >= 0.990`), nhưng chỉ kiểm tra khuôn mặt sát mép trái (`fb.minX <= 0.05`) mà thiếu `|| fb.maxX >= 0.95`. Khi chủ thể bị cắt ở mép phải với `fb.maxX` trong `0.95...0.985`, `isWellFramedWaistUp` trả nhầm `true` và tắt cờ `sideBodyClipped`.
- Bằng chứng:
```swift
// Never mark a person whose head/torso is chopped off horizontally on a side border as well-framed
if (heroBox.minX <= 0.010 || heroBox.maxX >= 0.990) && bw >= 0.72 && fb.minX <= 0.05 { return false }
return Double(fb.height) <= 0.40 && fb.minY >= 0.032 && fb.minX >= 0.015 && fb.maxX <= 0.985
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-465
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/CameraFramingDirector.swift:3037-3045`, `AISmartFramingCamera/Services/CameraFramingDirector.swift:3272`
- Mô tả: Lặp lại phép quét toàn bộ raster 64x64 bên trong vòng chấm điểm ứng viên (`for cand in candidates`): khi `relZ <= 1.05`, `evalCrop` là khung cố định `[0, 1]^2` nhưng `horizontalSymmetry` và 2 lần gọi `halfDepthMean` vẫn chạy lại từ đầu cho mỗi ứng viên (30-100+ lần/frame), và `horizontalSymmetry` lại chạy thêm lần nữa ở dòng 3272 (trong khi `fullDiagFlow` đã được cache sẵn ở dòng 2632).
- Bằng chứng:
```swift
let evalCrop = relZ > 1.05 ? crop : CGRect(x: 0, y: 0, width: 1, height: 1)
let viewSym = horizontalSymmetry(raster: raster, in: evalCrop)
let cropDiagFlow = relZ > 1.05 ? diagonalFlowScore(raster: raster, in: evalCrop) : fullDiagFlow
let distCenter = hypot(Double(cand.destG.x) - 0.5, Double(cand.destG.y) - 0.5)
let leftOpen = 1.0 - halfDepthMean(leftHalf: true, raster: raster, in: evalCrop, splitX: Double(effectiveAnchor.x))
let rightOpen = 1.0 - halfDepthMean(leftHalf: false, raster: raster, in: evalCrop, splitX: Double(effectiveAnchor.x))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-466
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/CompositionAestheticSearch.swift:30`, `639-643`
- Mô tả: Tham số `preferences: [String: Double]` của `run(...)` hoàn toàn không được sử dụng trong thân hàm (đã ghi chú ở dòng 237), và hàm `CompositionPreferencePolicy.shotScaleBonus` (639-643) không được gọi ở đâu trong file này (có thể còn tham chiếu từ test nên đánh dấu `CÓ THỂ`). [Kiểm chứng chéo toàn repo: `shotScaleBonus` còn được tham chiếu tại `tests/CompositionPlanningRegression.swift` — không được xóa tự ý!]
- Bằng chứng:
```swift
    static func shotScaleBonus(sizeRatio: Double, original: Double) -> Double {
        guard tightensTowardTarget(sizeRatio: sizeRatio, original: original) else { return 0 }
        let progress = (min(1, sizeRatio) - original) / max(0.001, 1 - original)
        return shotScaleBonusWeight * min(1, max(0, progress))
    }
    ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-467
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/CompositionCalculator.swift:153-185`
- Mô tả: Trong `CompositionPreferenceStore`, `bonuses()` luôn trả `[:]` và `record(...)` là hàm rỗng, nên mảng `choices` chỉ được nạp trong `load()` mà không bao giờ đọc. Hàm `exportURL()` vẫn gọi `load()` giải mã JSON lên tới 500 phần tử vào `choices` vô ích chỉ để kiểm tra `fileExists`.
- Bằng chứng:
```swift
    func bonuses() -> [String: Double] {
        // Da vo hieu hoa: Khong tich luy thien vi lam triet tieu kha nang zoom va bo cuc dong
        return [:]
    }
    ...
    func exportURL() -> URL? {
        load()
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-468
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/FilmSimulations/FilmSimulationCore.swift:412,421`
- Mô tả: `applyChromaBleed` dịch chuyển ngang kênh R (`+effectiveShift`) và kênh B (`-effectiveShift * 0.6`) mà không gọi `.clampedToExtent()` trước `.cropped(to: extent)`, để lại dải viền mất kênh đỏ (cyan) ở mép trái và mất kênh xanh (vàng) ở mép phải trên các preset `miniDV43`, `hi8Analog`, `dcrDVD`, `vhscHome`.
- Bằng chứng:
```swift
        let shiftedRed = redRaw.transformed(by: CGAffineTransform(translationX: effectiveShift, y: 0)).cropped(to: extent)
...
        let shiftedBlue = blueRaw.transformed(by: CGAffineTransform(translationX: -effectiveShift * 0.6, y: 0)).cropped(to: extent)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-469
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/CompositionPlanning.swift:427-437`
- Mô tả: Trong `CompositionSceneHints.trimBoxAwayFromClutter`, nếu cạnh `rx1` bị cắt nhỏ hơn `rx0` (vd box gốc nằm sát biên phải và `avoid.right >= 0.65`), biểu thức `width: max(0.15, rx1 - rx0)` sẽ đẩy `maxX` vượt quá `1.0` ngược trở lại vùng biên cần tránh (tương tự với trục Y).
- Bằng chứng:
```swift
        if avoid.left >= 0.42 { rx0 = max(rx0, avoid.left >= 0.65 ? 0.14 : 0.08) }
        if avoid.right >= 0.42 { rx1 = min(rx1, avoid.right >= 0.65 ? 0.86 : 0.90) }
        if avoid.top >= 0.35 { ry0 = max(ry0, avoid.top >= 0.55 ? 0.10 : 0.06) }
        if avoid.bottom >= 0.42 { ry1 = min(ry1, avoid.bottom >= 0.65 ? 0.86 : 0.90) }
        return CGRect(x: rx0, y: ry0, width: max(0.15, rx1 - rx0), height: max(0.15, ry1 - ry0))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-470
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/DualCameraAssetRecorder.swift:54,553` & `AISmartFramingCamera/Services/FilmSimulations/AnalogDVSimulations.swift:160`
- Mô tả: (1) `private var pixelBufferPool: CVPixelBufferPool?` trong cả `DualCameraAssetRecorder` (54) và `EffectVideoAssetRecorder` (553) không bao giờ được gán giá trị (luôn là `nil`). (2) `AnalogDVSimulations.applyHDV1080i` (160) chèn một filter `applyTempTint(out, neutralTemp: 6500, targetTemp: 6500, targetTint: 0.0)` hoàn toàn không làm gì vào graph CoreImage mỗi frame.
- Bằng chứng:
```swift
    private var pixelBufferPool: CVPixelBufferPool?
...
        out = FilmSimulationCore.applyTempTint(out, neutralTemp: 6500, targetTemp: 6500, targetTint: 0.0)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit d5f5a0c) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-471
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/CompositionTuning.swift:122,125` (và `45,57,63,66,73-77` — `DEAD_CODE` `CÓ THỂ`)
- Mô tả: `CompositionTuning.isDebugOverlayEnabled` và `isExperimentLoggingEnabled` là `public static var` toàn cục không có đồng bộ hóa thread-safety (và `isExperimentLoggingEnabled = true` bật sẵn ở production). Ngoài ra một số hằng số (`gazeLeadFactor`, `centerDistanceDecay`, `desiredAreaCloseUp`, `desiredAreaEnvironment`, `heroFaceAreaDivisor`, `heroBodyAreaDivisor`, `sizeFitVarianceDivisor`) không được dùng trong `CompositionPlanning.swift` (nơi các giá trị tương ứng đang hardcode trực tiếp — `[TYPE: DEAD_CODE] [CERTAINTY: CÓ THỂ]`).
- Bằng chứng:
```swift
    public static var isDebugOverlayEnabled: Bool = false

    /// Co bat ghi log cac thuc nghiem tren may that A, B, C, D
    public static var isExperimentLoggingEnabled: Bool = true
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-472
- Mức độ: LOW
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/HighFidelityVideoExporter.swift:325-350`
- Mô tả: Khối fallback H.264 Rec.709 tạo `fallbackURL` trong `temporaryDirectory` nhưng không bọc `do/catch` để xóa `fallbackURL` nếu `runReaderWriterPass` ném lỗi trước `group.notify` (ví dụ sau khi `AVAssetWriter` đã khởi tạo file trên đĩa).
- Bằng chứng:
```swift
let fallbackURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("AlignMasterFB_\(UUID().uuidString).mov")
return try await runReaderWriterPass(
    ...
    outputURL: fallbackURL,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-473
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/MasterWatermarkRenderer.swift:60-86`
- Mô tả: `PhotoWatermarkSpecs.from` không kiểm tra `.isFinite` cho `focalLength` (dòng 75) và `aperture` (dòng 82), đồng thời không chặn ngưỡng dưới cho `shutterSpeed` (dòng 67) trước `Int(round(1.0 / shutterSpeed))`. Nếu EXIF lỗi truyền `focalLength = .infinity` hoặc `shutterSpeed` cực nhỏ (`< 1e-19`), phép ép kiểu `Int(round(...))` gây fatal runtime trap (tràn `Int`).
- Bằng chứng:
```swift
let denom = Int(round(1.0 / shutterSpeed))
shutterStr = "1/\(denom)s"
...
if let f = focalLength, f > 0 {
    focalStr = "\(Int(round(f)))mm"
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-474
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Director.cpp:706-716` (và `798`, `823-825`, `881-883`)
- Mô tả: Các thành viên `anchorCaptureTs`, `targetAnchorX`, `targetAnchorY` và `recommendedZoom` trong `ComposeV2DirectorCore` (anonymous namespace) chỉ được ghi trong `anchorShot()`/`switchPlan()` và không bao giờ được đọc ở bất kỳ đâu; các tham số tương ứng của `ncv2_director_anchor_shot` / `ncv2_director_switch_plan` hiện không ảnh hưởng gì tới kết quả tính toán.
- Bằng chứng:
```cpp
    double anchorCaptureTs = 0.0;
...
    float targetAnchorX = 0.5f;
    float targetAnchorY = 0.5f;
    float recommendedZoom = 1.0f;
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-475
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/NativeComposeV2Vision.cpp:438`, `615`
- Mô tả: `ComposeV2VisionCore::satChroma` được cấp phát `std::vector<double>` và tính toàn bộ bảng tổng tiền tố 2D trong mỗi lần gọi `ncv2_vision_analyze_scene()`, nhưng không bao giờ được đọc ở bất kỳ đâu (kể cả trong `scoreCrops()`), gây lãng phí CPU và ~220 KB RAM cho mỗi handle.
- Bằng chứng:
```cpp
    IntegralMap satChroma;
...
        satChroma.build(chroma, width, height);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-476
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp:1099-1104, 1882-1902`
- Mô tả: `nvmt_estimate_global_motion_luma` cấp phát mới 4 `std::vector<uint8_t>` trên heap mỗi cặp frame, còn `runVisualPatchPass` tạo mới `std::vector<CoarseHit> coarseHits` (reserve 512 nhưng khi `lostSteps > 0` có thể vượt >1800 phần tử) ngay trong vòng lặp từng frame.
- Bằng chứng:
```cpp
        std::vector<CoarseHit> coarseHits;
        coarseHits.reserve(512);
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-477
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift:2016-2025, 2085-2086`
- Mô tả: Trong `buildIntelligentSubjectPlan` Case D (street) và Case F (landscapeSky), `CGRect` tổng hợp cho `synthHero` có thể vượt biên `[0, 1]` (ví dụ ở Case F khi `hy = 0.85`, `y = 0.67`, `height = 0.42` -> `maxY = 1.09`; ở Case D khi `fa/vp` gần cạnh phải, `x0 + 0.24 > 1.0`).
- Bằng chứng:
```swift
        if role == .landscapeSky {
            let hy = sceneHints.estimatedHorizonY ?? 0.52
            let gb = CGRect(x: 0.12, y: max(0.10, hy - 0.18), width: 0.76, height: min(0.85, 0.42))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-478
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/OpenWorldSubjectDetector.swift:148, 169-170`
- Mô tả: Nhánh `else` (chạy tuần tự) gọi `group.enter()`, chạy toàn bộ code đồng bộ, rồi `group.leave()` và `_ = group.wait(timeout: .now() + 0.1)` hoàn toàn dư thừa; đồng thời `init()` (dòng 72) vứt bỏ token `NotificationCenter.default.addObserver` bằng `_ =` (rủi ro thấp vì `init()` là `private` singleton).
- Bằng chứng:
```swift
            group.enter()
            let yoloDets = autoreleasepool {
...
            group.leave()
            _ = group.wait(timeout: .now() + 0.1)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-479
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/ProPhotoManualControlsService.swift:288-293`
- Mô tả: Nhánh `if seconds >= 0.38` có nội dung trùng lặp 100% với hai dòng ngay sau nó.
- Bằng chứng:
```swift
        if seconds >= 0.38 {
            let denom = max(2, Int(round(1.0 / seconds)))
            return includeUnit ? "1/\(denom)s" : "1/\(denom)"
        }
        let denom = max(2, Int(round(1.0 / seconds)))
        return includeUnit ? "1/\(denom)s" : "1/\(denom)"
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-480
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/PhotoDarkroomRenderEngine.swift:600, 675`
- Mô tả: Tham số `isInteractiveProxy` được truyền xuyên suốt pipeline `render` -> `applyEffectsGraph` nhưng bị bỏ qua hoàn toàn (`_ = isInteractiveProxy`).
- Bằng chứng:
```swift
    public func applyEffectsGraph(to input: CIImage, effects: PhotoEffectsState, isInteractiveProxy: Bool) -> CIImage {
        ...
        _ = isInteractiveProxy
        return output.cropped(to: extent)
    }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-481
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/PhotoboothAssetManager.swift:929-955`
- Mô tả: `renderOfflineProceduralFramePaper(baseColor:seedText:)` hoàn toàn bỏ qua tham số `seedText` (`_ = seedText`), luôn vẽ cùng một hoa văn chấm cố định cho mọi prompt offline.
- Bằng chứng:
```swift
    private nonisolated static func renderOfflineProceduralFramePaper(baseColor: UIColor, seedText: String) -> UIImage {
        ...
            _ = seedText
        }
    }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-482
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PhotoboothStripRenderer.swift:146-182` vs `76-86, 103`
- Mô tả: `renderFrameBackgroundAndFooter` (nền tĩnh cho Video Timelapse) bỏ sót nhánh `.filmContactSheet` ở dòng 162 (chỉ vẽ `drawFilmFrameIndex` cho `.kodak35mmSprocket`, khác `renderStrip` dòng 76) và không vẽ `drawEditorialFrameOverDetails` (thiếu viền ren `.coquettePinstripe`).
- Bằng chứng:
```swift
                if config.frameStyle == .kodak35mmSprocket {
                    drawFilmFrameIndex(index: photoIdx + 1, slotRect: rect, canvasWidth: canvasSize.width)
                } else if config.frameStyle == .boardingPass {
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-483
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/PortraitFramingEvidence.swift:188-193`
- Mô tả: Tham số `intent: LocalCompositionIntent` của `anatomicalPenalty` hoàn toàn không được đọc trong thân hàm; mọi ý định bố cục đều bị chấm theo cùng một bộ ngưỡng cố định.
- Bằng chứng:
```swift
    static func anatomicalPenalty(
        cropRect: CGRect,
        subjectBounds: CGRect,
        profile: AnatomicalPoseProfile?,
        intent: LocalCompositionIntent
    ) -> (penalty: Double, safeCropBounds: CGRect) {
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-484
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PortraitFramingEvidence.swift:125-154`
- Mô tả: `extractProfile` duyệt `observations` và trả về người ĐẦU TIÊN có ít nhất 1 khớp chính rơi vào `body.insetBy(dx: -0.1, dy: -0.1)` (mở rộng ±10% toàn khung hình). Trong ảnh chụp nhóm nhiều người đứng sát nhau, dễ khớp nhầm khung xương của người đứng cạnh.
- Bằng chứng:
```swift
            let majorJoints = [neck, leftShoulder, rightShoulder, leftHip, rightHip].compactMap { $0 }
            guard !majorJoints.isEmpty, majorJoints.contains(where: { body.insetBy(dx: -0.1, dy: -0.1).contains($0) }) else {
                continue
            }
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-485
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/PuraAIZoomShader.metal:210-213, 243`
- Mô tả: Dòng 212 đã bảo vệ `dist > 1e-3f` cho `radU`, nhưng dòng 213 vẫn gọi `atan2(op.y, op.x)` không điều kiện khi `op == (0, 0)`, sau đó đưa `ang` vào `crescent` (dòng 243, không nhân với `radialFactor`). Dưới cờ `-ffast-math` mặc định của Metal, `atan2(0, 0)` có thể không xác định/NaN tại đúng pixel tâm sóng.
- Bằng chứng:
```metal
    float dist = length(op);
    float2 radU = (dist > 1e-3f) ? (op / dist) : float2(1.0f, 0.0f);
    float ang = atan2(op.y, op.x);
    ...
    float crescent = 0.78f + 0.38f * (0.5f + 0.5f * cos(ang - 0.55f - totalAge * 0.90f));
  ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-486
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/PuraAIZoomShader.metal:335-352, 398, 407-410`
- Mô tả: Tìm kiếm lưới 2×2 ô (`baseCell + [0..1, 0..1]`) tính `baseCell` theo `pxWave.zGeom` tại pixel `p`, nhưng mỗi hạt ngọc được đẩy xuyên tâm bằng `zElevGeom` riêng (`sPos = wPos * (1 + 0.05 * zElevGeom)`). Ở bán kính lớn (`|p| > 300pt`, iPhone màn lớn khi zoom bung khung) tại sườn sóng dốc, chênh lệch `zElevGeom` có thể đẩy tâm hạt từ ô ngoài vùng 2×2 (`dx = -1` hoặc `dy = -1`) lọt vào phạm vi `maxReach`, gây mép cắt vuông nhẹ trên hào quang hạt dọc ranh giới ô.
- Bằng chứng:
```metal
            float invScale = 1.0f / (1.0f + k3d * pxWave.zGeom);
            float2 baseCell = floor((p * invScale) / pitchPt);
            ...
            for (int dy = 0; dy <= 1; ++dy) {
                for (int dx = 0; dx <= 1; ++dx) {
                    ...
                    float2 sPos = wPos * (1.0f + k3d * zElevGeom);
  ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-487
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/StillPhotoTextRecognitionEngine.swift:620-621` & `735-744`
- Mô tả: Trong `extractWordQuads`, nếu `candidate.boundingBox(for: range)` ném lỗi cho một từ nào đó, từ đó bị bỏ qua im lặng khỏi `results`, làm `passAWords` thiếu từ so với `passATopText`; ở dòng 620 điều kiện `winner.text == line.passATopText && !line.passAWords.isEmpty` vẫn giữ `passAWords` bị thiếu từ này nên người dùng không thể chọn được từ đó.
- Bằng chứng:
```swift
            if !token.isEmpty {
                if let rectObs = try? candidate.boundingBox(for: range) {
                    ...
                    results.append((token, q, candidate.confidence))
                }
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-488
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraSharpService.swift:369-374` & `432-433` (và `UltraSharpCaptureController.swift:404-405`)
- Mô tả: `CVPixelBufferLockBaseAddress` không kiểm tra trả về `== kCVReturnSuccess` trước khi đặt `defer { CVPixelBufferUnlockBaseAddress(...) }`, có thể gây unlock mất cân bằng hoặc đọc bộ nhớ không hợp lệ nếu lock thất bại.
- Bằng chứng:
```swift
        CVPixelBufferLockBaseAddress(refBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(secBuffer, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(secBuffer, .readOnly)
            CVPixelBufferUnlockBaseAddress(refBuffer, .readOnly)
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-489
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/UltraSharpMetalShaders.metal:457-475` & `540-569`
- Mô tả: `ultrasharpRobustAccumulateKernel` đọc lại cùng 4 điểm lân cận trên `residualTexture` hai lần (lần đầu lấy `.r` trong vòng 3x3, lần hai lấy `.g` ở dòng 471-474), lãng phí ~60 triệu texture read mỗi frame 12MP; tương tự `ultrasharpNormalizeAndSharpenKernel` đọc điểm tâm `(gx, gy)` hai lần.
- Bằng chứng:
```metal
            float r = residualTexture.read(uint2(nx, ny)).r;
            neighborhoodResidual += r * w3x3[dy + 1][dx + 1];
        }
    }
    ...
    float refLumaL = residualTexture.read(uint2(clamp(gx - 1, 0, w - 1), gy)).g;
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-490
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Services/UltraWideWarpEngine.swift:225` & `289-309`
- Mô tả: Dòng 225 force-unwrap `CGColorSpace(name: CGColorSpace.sRGB)!` (dù dòng 289 có fallback an toàn); đồng thời dòng 289-305 không kiểm tra `cgImage.colorSpace?.model == .rgb`, nên ảnh đầu vào hệ màu Grayscale/CMYK sẽ làm `CGContext` trả `nil` và âm thầm bỏ qua bước warp.
- Bằng chứng:
```swift
        let colorSpace = workingImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-491
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/RAWCaptureCapabilityEngine.swift:534-560`
- Mô tả: Trong `selectMaxDimensions`, khi `validSorted.isEmpty` và `isDNG && !isProRAW` (Bayer RAW), dòng 535 gán thẳng `chosen = outputCap` mà không giới hạn trần `<= maxBayerRAWPixelCount` (~12MP), rồi dòng 548 không kích hoạt clamp vì `chosen == outputCap`, trả về độ phân giải >12MP (ví dụ 48MP) vi phạm cam kết an toàn Bayer RAW.
- Bằng chứng:
```swift
        if validSorted.isEmpty {
            chosen = outputCap.isValid ? outputCap : .fallback12MP
        } else if isDNG && !isProRAW {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-492
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/SuperResolutionRAWEngine.swift:37-40`
- Mô tả: `decodeProcessedPhoto` truyền thẳng `image.colorSpace` vào `context.createCGImage(..., format: .RGBA8, colorSpace: outputSpace)` mà không kiểm tra `outputSpace.model == .rgb`; với ảnh JPEG/HEIF đơn sắc (Grayscale) có EXIF orientation khác `.up`, `createCGImage` với `.RGBA8` + Gray colorSpace có thể trả về `nil`.
- Bằng chứng:
```swift
        let oriented = CIImage(cgImage: image).oriented(orientation)
        let outputSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        return context.createCGImage(oriented, from: oriented.extent,
                                     format: .RGBA8, colorSpace: outputSpace)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-493
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/UltraSharpProtocols.swift:109-148`, `AISmartFramingCamera/Services/SuperResolutionMetalShaders.swift:1-6`, `AISmartFramingCamera/Services/UltraWideWarpEngine.swift:19`
- Mô tả: 4 protocol (`UltraSharpAlignmentEngineProtocol`, `UltraSharpFusionEngineProtocol`, `UltraSharpPostProcessorProtocol`, `UltraSharpCaptureProviderProtocol`) không có lớp nào trong cụm UltraSharp conform; `SuperResolutionMetalShaders.swift` là file rỗng chỉ còn comment placeholder; `UltraWideWarpEngine.useCanvasMode` không được đọc trong file. (Đánh dấu `CÓ THỂ` cho protocol/`useCanvasMode` do chưa quét ngoài batch 19 file này.) [Kiểm chứng chéo toàn repo: `SuperResolutionMetalShaders` còn được tham chiếu tại `scripts/validate_super_resolution.py` — không được xóa tự ý!]
- Bằng chứng:
```swift
public protocol UltraSharpAlignmentEngineProtocol: AnyObject { ... }
public protocol UltraSharpFusionEngineProtocol: AnyObject { ... }
public protocol UltraSharpPostProcessorProtocol: AnyObject { ... }
public protocol UltraSharpCaptureProviderProtocol: AnyObject { ... }
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-494
- Mức độ: LOW
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/UnifiedMetalColorEngine.swift:283-284` (và `363-367`, `484-486`)
- Mô tả: `lutTextureCache: [String: MTLTexture]` không giới hạn số lượng và không bao giờ bị dọn trong `flushCaches()` hay khi thiếu bộ nhớ; duyệt nhiều preset sẽ giữ vĩnh viễn hàng chục 3D texture `.rgba16Float` (tối đa ~19.5MB cho 76 preset) trong VRAM.
- Bằng chứng:
```swift
private var lutTextureCache: [String: MTLTexture] = [:]
private var missingLUTs: Set<String> = []
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-495
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/UnifiedMetalColorEngine.swift:2486-2488` (và `2578-2590`)
- Mô tả: `VintageDateStampRenderer.imprint` chạy 3 lượt Gaussian blur 2D thuần vòng lặp Swift trên CPU (tới radius 32, hàng chục triệu phép tính ở 48MP) và cấp phát thêm một `CGContext` toàn độ phân giải (~195MB ở 48MP) để vẽ đè dấu ngày trên CPU.
- Bằng chứng:
```swift
let coreBlur  = separableGaussianBlur(dotMask, width: rawPatchW, height: rawPatchH, sigma: sigCore)
let midBlur   = separableGaussianBlur(dotMask, width: rawPatchW, height: rawPatchH, sigma: sigMid)
let outerBlur = separableGaussianBlur(dotMask, width: rawPatchW, height: rawPatchH, sigma: sigOuter)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-496
- Mức độ: LOW
- Loại: MEMORY
- Vị trí: `AISmartFramingCamera/Services/VideoInfoFrameCompositor.swift:63-66` (và `76`)
- Mô tả: `VideoInfoFrameCompositor.shared` giữ vĩnh viễn `cachedOverlayCIImage` (~33MB ở 4K) và không giải phóng khi `style == .off` (dòng 76 return sớm) hay khi dừng quay/nhận memory warning.
- Bằng chứng:
```swift
private var cachedOverlayCIImage: CIImage?
...
guard style != .off else { return frame }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-497
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:1975-1986`
- Mô tả: Trong `isAIFullColorEnabled.didSet`, dòng 1980 đặt `isFilmSimulationActive = false` (vốn tự tính đúng `selectedFilmPreset = .proColorGrade` nếu đang bật Software WB / Photographic Styles / Light Leak / Date Stamp), nhưng ngay dòng 1981 lại ghi đè cứng `selectedFilmPreset = .standard`, vô tình làm mất passthrough `.proColorGrade` của các hiệu ứng khác.
- Bằng chứng:
```swift
            if !isAIFullColorEnabled && isColorAppliedByAI {
                isColorAppliedByAI = false
                isFilmSimulationActive = false
                selectedFilmPreset = .standard
                currentAIColorParams = nil
                geminiColorRecipe = nil
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-498
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:2252-2263` (liên quan `2341`, `2380`, `3035-3049`, `3160`)
- Mô tả: Hàm stub `presentZoomChangeHUD(displayZoom:)` (ghi chú giữ rỗng để tương thích) vẫn xóa `zoomHUDDismissWorkItem`, `isZoomHUDVisible`, và `activeZoomHUDText` — dùng chung trực tiếp với `showHUDNotice(_:)`. Do đó mỗi lần pinch zoom hoặc AI Auto-Zoom, hàm này sẽ cắt ngang và tắt đột ngột bất kỳ thông báo HUD nào đang hiển thị.
- Bằng chứng:
```swift
    public func presentZoomChangeHUD(displayZoom: CGFloat) {
        // Đã gỡ bảng báo 2.0x / 48mm TELE thừa ở đầu khung ngắm; giữ hàm rỗng để tương thích mọi caller & boundary khóa.
        _ = displayZoom
        zoomHUDDismissWorkItem?.cancel()
        zoomHUDDismissWorkItem = nil
        if isZoomHUDVisible {
            isZoomHUDVisible = false
        }
        if activeZoomHUDText != nil {
            activeZoomHUDText = nil
        }
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-499
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:3713-3723`
- Mô tả: `applyAIComposeV2RecommendedZoom(_ targetZoom:)` thiếu kiểm tra `guard targetZoom.isFinite else { return }`. Trong Swift chuẩn, `min(5.0, .nan)` trả về `5.0`, nên nếu nhận `NaN` hệ thống sẽ tự zoom vọt lên `5.0x` thay vì bỏ qua.
- Bằng chứng:
```swift
    public func applyAIComposeV2RecommendedZoom(_ targetZoom: CGFloat) {
        guard isAIComposeV2SessionActive else { return }
        let clamped = max(minAvailableDisplayZoom, min(min(5.0, maxAvailableDisplayZoom), targetZoom))
        aiComposeV2OverlayState.markZoomApplied()
        setZoom(clamped)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-500
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:3476-3491`
- Mô tả: `handleDoubleTapMainSubject` không có bộ đếm thế hệ cho callback bất đồng bộ của `MainSubjectLockTracker.shared.snapAndLock(...)`. Nếu người dùng chạm đúp liên tiếp sang chủ thể A rồi chủ thể B, cả hai callback đều thỏa `userExplicitlyLockedMainSubject == true`, nên callback hoàn tất chậm hơn của A có thể ghi đè khung khóa và nhãn của B.
- Bằng chứng:
```swift
        userExplicitlyLockedMainSubject = true

        MainSubjectLockTracker.shared.snapAndLock(
            at: normalizedPoint,
            pixelBuffer: latestBuffer,
            existingCandidates: candidates,
            zoom: zoom
        ) { [weak self] snappedRect, label in
            Task { @MainActor [weak self] in
                guard let self, self.userExplicitlyLockedMainSubject else { return }
                self.mainSubjectOverlayState.setLocked(rect: snappedRect, label: label, confidence: 1.0)
                self.showMainSubjectToast("Main subject selected")
            }
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-501
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:4214-4258`
- Mô tả: (1) `isWindowedZoomActive.didSet` gọi `requestManualZoom(selectedZoomPreset, smooth: true)` mỗi khi đặt về `false` lúc không quay video, kể cả khi tự động tắt để mở Dual Camera (dòng 2938) hay khởi chạy AI Compose V2 (dòng 3532), gây chạy zoom ramp chồng chéo lên quá trình chuyển chế độ; (2) các `didSet` của `windowedZoomFocalLength`/`AspectRatio`/`NormalizedCenter` (dòng 4238, 4246, 4254) không kẹp `max(0.0, elapsed)` như dòng 4226, và `windowedZoomNormalizedCenter` là `@Published` trên `CameraViewModel` nên kéo khung cắt sẽ re-diff toàn bộ `CameraMainView`.
- Bằng chứng:
```swift
            } else {
                if !isRecordingVideo {
                    requestManualZoom(selectedZoomPreset, smooth: true)
                }
            }
        }
    }
    @Published public var windowedZoomFocalLength: Double = 24.0 {
        didSet {
            if isRecordingVideo, let start = videoRecordingStartTime, isWindowedZoomActive {
                let elapsed = Date().timeIntervalSince(start)
                recordWindowedKeyframeIfNeeded(timestamp: elapsed)
            }
        }
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-502
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:3900-3903`
- Mô tả: Trong `updateHeroPresentation()`, nhánh không tìm thấy chủ thể hero luôn gán `heroDetectedEntities = []` kể cả khi mảng đã rỗng sẵn, kích hoạt `CameraViewModel.objectWillChange` dư thừa ở mỗi lần cập nhật `liveDetectedEntities`.
- Bằng chứng:
```swift
        let selected = heroIdentity.select(scores, timestamp: now)
        guard var hero = candidates.first(where: { $0.id == selected }) else {
            heroDetectedEntities = []; return
        }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-503
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:614-621`
- Mô tả: `CameraFrameProcessor.process(_:)` chạy trên background serial queue (`videoDataQueue`) nhưng dòng 620 đọc trực tiếp `DeviceMotionService.shared.horizonRollAngle`, trong khi thuộc tính này cũng được đọc trên `@MainActor` (dòng 3623, 3686, 3704). Nếu `DeviceMotionService.horizonRollAngle` không được đồng bộ bằng lock/atomic ở file định nghĩa, đây là data race đa luồng.
- Bằng chứng:
```swift
        AIComposeV2DirectorService.shared.ingestLivePixelBuffer(
            pixelBuffer,
            timestamp: frame?.timestamp ?? now,
            fovLongDegrees: SpatialTrackingEngine.shared.currentCameraFOV,
            aspectWidthOverHeight: SpatialTrackingEngine.shared.currentBufferAspect,
            displayZoom: SpatialTrackingEngine.shared.currentDisplayZoom,
            rollDegrees: Double(DeviceMotionService.shared.horizonRollAngle) * 180.0 / .pi
        )
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: vừa (liên quan đồng bộ trạng thái hoặc đa luồng, cần kiểm tra kỹ các caller và chạy CI)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-504
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:2102-2104`, `2572`, `2587`, `2800-2802`, `2817-2818`, `4117-4128`, `4277`, `4832-4846`
- Mô tả: Các biến/trạng thái có dấu hiệu không còn dùng trong đoạn 1..5200 (đánh dấu `CÓ THỂ` vì cần đối chiếu với dòng 5201..10172 và Views): `isRestoringInitialSettings` (dòng 2572/4963 chỉ có `_ = isRestoringInitialSettings` ở dòng 2587), `activeFlashMode2` (dòng 4277), `histogramBars` (dòng 2102-2104), `hasTriggeredLevelHaptic`/`lastLevelHapticTime` (dòng 2817-2818), `gyroPitchOffsetDegrees` (dòng 2800-2802 chỉ đọc/ghi UserDefaults). Riêng khối `isAIVideoDirectorActive`..`waypointElapsedSeconds` (dòng 4117-4128) được ghi chú giữ lại để khớp SHA-256 `TrackingBoundary.json` nên không được xóa tự ý. Ngoài ra ~10 setting ghi `UserDefaults` trong `didSet` bị `init()` (dòng 4832-4846) ghi đè cứng lại mỗi lần khởi chạy. [Kiểm chứng chéo toàn repo: `activeFlashMode2` còn được tham chiếu tại `AISmartFramingCamera/Views/ARFramingOverlayView.swift` — không được xóa tự ý!]
- Bằng chứng:
```swift
    private var isRestoringInitialSettings: Bool = true
```
```swift
            _ = isRestoringInitialSettings
```
```swift
    @Published public var activeFlashMode2: Bool = false
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-505
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/AIStatusHUDView.swift:3-12,73-86`
- Mô tả: `AIStatusHUDView` và `ZoomDebugOverlayView` observe trực tiếp `@ObservedObject var viewModel: CameraViewModel` nguyên khối (khác với `TrackingPerfDebugHUDView` ở dòng 194 đã tách riêng `TrackingPerfHUDState`). Ngay cả khi `AIStatusHUDView` đang ẩn (`isVisible == false`), mọi biến `@Published` không liên quan trên `CameraViewModel` (ISO, audioLevels, timer...) đều kích hoạt đánh giá lại `body`.
- Bằng chứng:
```swift
    public struct AIStatusHUDView: View {
        @ObservedObject var viewModel: CameraViewModel

        public var body: some View {
            let isVisible = viewModel.aiSessionState != .idle || viewModel.isGeminiAnalyzing
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-506
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/ARFramingOverlayView.swift:579-779,825-858,1024-1099,1525-1541`
- Mô tả: Hàng loạt view/shape cũ không còn được dùng trong 8 file Views đã rà soát (và một số chỉ từng phục vụ `LiveTargetReticleOverlayView` đã chết): `CurrentCenterCrosshair`, `PlusCrosshairShape`, `TargetCircleView`, `ChevronArrowHead`, `GuidanceRayLine`, `LiveEntityBoxView`, `ZoomRevealCutoutShape`, `ZoomCornerBracketsShape`, `ZoomRevealOverlay`. Lưu ý thêm 2 lỗi thật ẩn trong các struct này nếu có nơi khác dùng: (a) `LiveEntityBoxView` đặt `.contentShape(Rectangle()).onTapGesture` SAU `.position(...)` (dòng 850–854), biến vùng chạm thành toàn màn hình; (b) `ZoomCornerBracketsShape` vẽ sai góc Bottom-Right (dòng 1086–1089: bắt đầu ở `(maxX - l, maxY)` thay vì `(maxX, maxY - l)` rồi nối cung 0°→90° tạo dây cung chéo và bỏ sót cạnh phải). [Kiểm chứng chéo toàn repo: `CurrentCenterCrosshair` còn được tham chiếu tại `tests/ViewfinderHUDSnapshotApp.swift`; `LiveEntityBoxView` còn được tham chiếu tại `tests/ViewfinderHUDSnapshotApp.swift` — không được xóa tự ý!]
- Bằng chứng:
```swift
    // Bottom-Right
    path.move(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
    path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
    path.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
    ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-507
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/AlignStudioIcons.swift:13-41`
- Mô tả: `AlignCleanToggleStyle.makeBody(configuration:)` hoàn toàn bỏ qua `configuration.label` (không render và không gắn vào accessibility). Bất kỳ `Toggle("Nhãn", isOn: ...)` nào áp style này mà không bọc nhãn riêng bên ngoài sẽ bị mất chữ hiển thị và mất nhãn VoiceOver.
- Bằng chứng:
```swift
    public func makeBody(configuration: Configuration) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            ...
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
    ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-508
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/CameraControlsView.swift:316,348-405,709-721`
- Mô tả: `private func dragAndTapGesture(isForVideo: Bool)` chỉ duy nhất được gọi ở dòng 316 với `isForVideo: false` (vì `minimalistVideoShutter` dùng `Button`), khiến tham số `isForVideo` và nhánh `if isForVideo { viewModel.toggleVideoRecording() }` (dòng 403–404) là mã chết `CHẮC CHẮN`. Ngoài ra `public struct CameraCardView` (dòng 709–721) không được gọi trong 8 file này (`CÓ THỂ`).
- Bằng chứng:
```swift
    if isForVideo {
        viewModel.toggleVideoRecording()
    } else if viewModel.isPhotoboothModeActive {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-509
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/CameraMainView.swift:2654-2656`
- Mô tả: Trong `QRCodeDetailContentView`, nếu chuỗi `phone` chỉ gồm ký tự không phải số (ví dụ `"---"`), biểu thức `phone.filter { $0.isNumber || $0 == "+" }` rỗng nhưng `URL(string: "tel:")` vẫn trả về một `URL` khác `nil`, hiển thị nút "Gọi điện" bấm không có tác dụng.
- Bằng chứng:
```swift
    if let phone, !phone.isEmpty,
       let telURL = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-510
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/CameraMainView.swift:1676-1864`
- Mô tả: `struct AnimatedGridStyleIcon` (108 dòng) và `struct DrawerFunctionButton` (79 dòng) không được sử dụng trong bất kỳ file nào thuộc nhóm 8 file đã đọc (vì `CameraFunctionDrawerView` đã chuyển sang `AlignGridIcon` và `AlignDrawerCircleTile`). [Kiểm chứng chéo toàn repo: `AnimatedGridStyleIcon` còn được tham chiếu tại `scripts/validate_pro_upgrades.py` — không được xóa tự ý!]
- Bằng chứng:
```swift
    struct AnimatedGridStyleIcon: View {
    ...
    struct DrawerFunctionButton: View {
    ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-511
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Views/CameraPreviewView.swift:511-522`
- Mô tả: Nhánh fallback CoreImage (`encodeFallbackCIFrame`) chỉ truyền `preset`, `filmIntensity` và `photographicStyleOverride` vào `FilmFilterEngine.shared.applyPreset(...)`, bỏ qua hoàn toàn `params.softwareWB`, `params.filmTuning`, `params.splitTransition` và `params.lightLeak`. Nếu thiết bị rơi vào nhánh fallback, các tinh chỉnh WB Pro, Light Leak, Film Tuning và Split Preview bị mất tác dụng.
- Bằng chứng:
```swift
    if params.hasEffectiveColorPass {
        gradedCI = FilmFilterEngine.shared.applyPreset(
            to: unwarpedCI,
            preset: params.isFilmActive ? params.preset : .proColorGrade,
            intensity: params.filmIntensity,
            isRealtimePreview: true,
            photographicStyleOverride: params.photographicStyle
        ) ?? unwarpedCI
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-512
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:1540`, `1565`
- Mô tả: Điều kiện `(needsNeural && existingNeural == nil)` ở dòng 1565 luôn `false` vì nhánh `if needsNeural && existingNeural == nil` ở dòng 1542–1563 đã `return` trước đó -> `fallbackParams` và nhánh fallback `aiParams` là dead code hoàn toàn không thể chạy tới.
- Bằng chứng:
```swift
    1540:         let fallbackParams = activeAIColorParams ?? item.sceneType.aiFullColorParameters
    1542:         if needsNeural && existingNeural == nil {
    ...
    1562:             return
    1563:         }
    1565:         let aiParams: AIColorParameters? = (needsNeural && existingNeural == nil) ? fallbackParams : nil
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-513
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:3984-3986`
- Mô tả: `NativeTouchPulseHostView` gọi `fatalError("init(coder:) has not been implemented")`. Thực tế lớp này là `private final class` và chỉ được khởi tạo qua `NativeTouchPulseHostView()` trong `StillPhotoQRTouchPulseView.makeUIView` (dòng 3953), nên không chạm tới trong luồng thông thường; tuy nhiên vẫn là `fatalError` không cần thiết và thiếu nhất quán với `NativeCoreAnimationLiftHostView` (dòng 3463) ngay phía trên.
- Bằng chứng:
```swift
    3984:     required init?(coder: NSCoder) {
    3985:         fatalError("init(coder:) has not been implemented")
    3986:     }
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit d53a9b0) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-514
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/CapturedPhotoPreviewView.swift:2773-2781`, `2852-2871`
- Mô tả: Dùng force unwrap `baseAddress!` trên 5 buffer pointer khi gọi hàm C++ (`noc_qr_estimate_barcode_likelihood_luma`, `noc_qr_refine_contour_luma`). Hiện mảng luôn có kích thước > 0 nên chưa crash, nhưng nên dùng `guard let` thay cho `!`.
- Bằng chứng:
```swift
    2774:             noc_qr_estimate_barcode_likelihood_luma(
    2775:                 ptr.baseAddress!,
    ```
    ```swift
    2856:                         noc_qr_refine_contour_luma(
    2857:                             lumaPtr.baseAddress!,
    2861:                             inPtr.baseAddress!,
    2863:                             qPtr.baseAddress!,
    2864:                             cPtr.baseAddress!,
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: NEEDS_HUMAN (Can nguoi review va test tren iPhone that — khong sua tu dong qua dem de giu an toan theo Luat 2)

### F-515
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/DualCameraPIPOverlayView.swift:92-93`
- Mô tả: Thuộc tính `private let basePipHeight: CGFloat = 131` không bao giờ được dùng (`currentPipHeight` ở dòng 121 tính bằng `currentPipWidth * (4.0 / 3.0)`).
- Bằng chứng:
```swift
    92:     private let basePipWidth: CGFloat = 98
    93:     private let basePipHeight: CGFloat = 131
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit f247d79) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-516
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/MainSubjectOverlayView.swift:32-37`
- Mô tả: Không kiểm tra `size.width > 1 && size.height > 1`; ở khung layout đầu tiên khi `size == .zero`, công thức kẹp `max(28, ...)` và `max(clampedW * 0.5 + 2, ...)` sẽ vẽ thoáng qua một khung vàng 28×28pt tại góc trên trái `(16, 16)`.
- Bằng chứng:
```swift
    32:         if !isHiddenByComposeV2, state.isLocked, let normRect = state.normalizedRect {
    33:             let screenRect = ARFramingOverlayView.convertBufferRectToScreen(normRect, in: size)
    34:             let clampedW = max(28, min(size.width * 0.94, screenRect.width))
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-517
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/PhotoDarkroomControlsView.swift:5-45`, `813`
- Mô tả: Hai thành phần `public` không được sử dụng trong phạm vi 11 file đã đọc: (1) `PhotoDarkroomMiniHistogramView` (dòng 5–45) không thấy dùng ở `CapturedPhotoPreviewView` hay `PhotoDarkroomControlsView`; (2) thuộc tính `public let currentImageSize: CGSize` của `PhotoDarkroomStudioDeckView` (dòng 813, 849, 877) được truyền vào từ `CapturedPhotoPreviewView:205` nhưng hoàn toàn không được đọc ở bất kỳ đâu trong `PhotoDarkroomStudioDeckView` (cần grep toàn repo trước khi xóa vì khai báo `public`).
- Bằng chứng:
```swift
    5: public struct PhotoDarkroomMiniHistogramView: View {
    ...
    813:     public let currentImageSize: CGSize
    ```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-518
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/PhotoGallerySheetView.swift:742-750` (và `12-17` — mức `CÓ THỂ`)
- Mô tả: Tham số `forceRefresh` của `private func checkPhotoKitStatus(forceRefresh: Bool = false)` không bao giờ được truyền `true` ở bất kỳ đâu trong file (chắc chắn thừa). Ngoài ra `public var icon: String` của `GalleryTab` (dòng 12–17) không được dùng trong file này (`CÓ THỂ` dead code nếu không có file ngoài dùng).
- Bằng chứng:
```swift
private func checkPhotoKitStatus(forceRefresh: Bool = false) {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    photoKitAuthorizationStatus = status
    if status == .authorized || status == .limited {
        if forceRefresh || recentAssets.isEmpty {
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-519
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoboothCameraOverlayView.swift:43-114`
- Mô tả: Khi chuỗi chụp đếm ngược đang chạy (`viewModel.isPhotoboothSequenceRunning == true`), `PhotoboothViewfinderOverlay` đã khóa khay chọn khung (dòng 172), nhưng `PhotoboothTopBar` vẫn để mở toàn bộ nút đổi Khung/Bố cục, đổi Hẹn giờ và `PhotosPicker`, cho phép thao tác xung đột ngay giữa chuỗi chụp tự động.
- Bằng chứng:
```swift
Button(action: {
    viewModel.cyclePhotoboothTimer()
}) { ... }
...
PhotosPicker(
    selection: $selectedPickerItems,
    maxSelectionCount: layout.slotCount,
    matching: .images
)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-520
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift:933-937` & `1371-1374`
- Mô tả: Nút `"Chia sẻ ảnh"` dùng `DispatchQueue.main.asyncAfter(deadline: .now() + 0.25)` sau khi đóng `moreOptionsSheet` — nếu hoạt ảnh đóng sheet chậm hơn 250ms, SwiftUI sẽ bỏ qua không mở `showShareSheet`. Ngoài ra `applyAutoOutfitColor()` không clamp `r, g, b` về `0...1` trước khi đổi sang hex (`Int(r * 255)`), màu wide-gamut Display P3 có thể tạo chuỗi hex sai định dạng.
- Bằng chứng:
```swift
showMoreOptionsSheet = false
DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
    prepareShareStrip()
}
```
```swift
harmony.uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
let hex = String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-521
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/PhotographicStylesPadView.swift:1015`, `1209-1213`, `1416-1582`
- Mô tả: `@State private var isShowingRecipesSheet: Bool = false` không bao giờ được gán `true` ở bất kỳ đâu trong `PhotographicStylesBottomControlDeck`, làm cho modifier `.sheet(isPresented: $isShowingRecipesSheet)` và toàn bộ 167 dòng `private struct PhotographicStyleRecipesSheet` (dòng 1416–1582) hoàn toàn không thể truy cập (dead code / tính năng bị ngắt kết nối khỏi UI). [Kiểm chứng chéo toàn repo: `PhotographicStyleRecipesSheet` còn được tham chiếu tại `scripts/validate_pro_upgrades.py` — không được xóa tự ý!]
- Bằng chứng:
```swift
@State private var isShowingRecipesSheet: Bool = false
```
```swift
.sheet(isPresented: $isShowingRecipesSheet) {
    PhotographicStyleRecipesSheet(viewModel: viewModel)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
}
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-522
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/ProPhotoControlsOverlayView.swift:841-861` & `1367`
- Mô tả: `ProPrecisionRulerDial` cố định chiều cao nội bộ `.frame(height: 30)` (dòng 1367), nhưng `wbPanel` lại ép khung ngoài `.frame(height: 24)` cho thước Tint (dòng 861), khiến Canvas/kim chỉ 30pt bên trong tràn dọc ra ngoài khung layout 24pt.
- Bằng chứng:
```swift
ProPrecisionRulerDial(
    normalizedValue: tintNorm,
    ...
)
.frame(height: 24)
```
```swift
}
.frame(height: 30)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-523
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/StillPhotoTextOverlayView.swift:243-245`
- Mô tả: Đã kiểm tra kỹ `fatalError` tại dòng 244 theo yêu cầu: `NativeTextOverlayCanvasView` là `public final class` kế thừa `UIView` có `required init?(coder:)` gọi `fatalError("init(coder:) has not been implemented")`. Trong luồng SwiftUI hiện tại (`NativeCoreAnimationTextOverlayView.makeUIView`) hàm này không bao giờ bị gọi nên rủi ro thực tế thấp, nhưng vì lớp là `public`, bất kỳ nơi nào decode từ nib/storyboard/ObjC archive sẽ crash ngay lập tức.
- Bằng chứng:
```swift
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit ddc52ef) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-524
- Mức độ: LOW
- Loại: CRASH
- Vị trí: `AISmartFramingCamera/Views/StillPhotoTextOverlayView.swift:1234`
- Mô tả: Ép kiểu `Int(round(document.processingMilliseconds))` không kiểm tra `.isFinite`; nếu thời gian xử lý bị `NaN`/`Infinity` sẽ gây fatal trap runtime trong Swift.
- Bằng chứng:
```swift
                            Text("\(Int(round(document.processingMilliseconds))) ms")
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 881b158) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-525
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/SettingsSheetView.swift:401-409`
- Mô tả: `PhotosPicker` giải mã `UIImage(data: data)` (có thể là ảnh 48MP HEIC/JPEG) đồng bộ trên `@MainActor`, nuốt lỗi âm thầm bằng `try?`, và không reset `selectedPhotoItem = nil` sau khi chọn — khiến nếu người dùng chọn ảnh A -> đổi sang logo Apple -> mở lại chọn đúng ảnh A, `onChangeCompatible` không kích hoạt lại.
- Bằng chứng:
```swift
                                .onChangeCompatible(of: selectedPhotoItem) { item in
                                    guard let item else { return }
                                    Task { @MainActor in
                                        if let data = try? await item.loadTransferable(type: Data.self),
                                           let img = UIImage(data: data) {
                                            viewModel.setMasterWatermarkCustomLogo(img)
                                        }
                                    }
                                }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-526
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/SettingsSheetView.swift:31`, `178-200` (và lỗi trùng toast ở `1355-1365`)
- Mô tả: `@State private var toastMessage` trong `SettingsSheetView` là `private` và không có bất kỳ chỗ nào trong `SettingsSheetView` gán giá trị khác `nil` cho nó -> toàn bộ overlay `ToastBanner` và `onChangeCompatible` (dòng 178–200) là mã chết. (Cạnh đó, trong `SupportDeveloperView:1355-1365`, bấm "Sao chép" 2 lần liên tiếp tạo 2 `Task` không hủy nhau cùng so khớp chuỗi `toastMessage == msg`, làm Task 1 ẩn sớm toast của lần bấm thứ 2.)
- Bằng chứng:
```swift
    @State private var toastMessage: String? = nil
...
                if let msg = toastMessage {
                    VStack {
                        Spacer()
                        ToastBanner(message: msg)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: DONE (commit 0823ef6) — DA KIEM CHUNG CI XANH (run 47489364232)

### F-527
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/SettingsSheetView.swift:1754-1865`
- Mô tả: `public struct CompositionRuleSettingsView` không được dùng ở bất kỳ đâu trong `SettingsSheetView.swift` vì dòng 111 đã điều hướng sang `CompositionGuidelinesPickerView`. Đánh dấu `CÓ THỂ` vì struct là `public` và có thể vẫn được gọi từ file/test khác ngoài phạm vi 9 file. [Kiểm chứng chéo toàn repo: `CompositionRuleSettingsView` còn được tham chiếu tại `scripts/validate_pro_upgrades.py` — không được xóa tự ý!]
- Bằng chứng:
```swift
                            NavigationLink(destination: CompositionGuidelinesPickerView(viewModel: viewModel, initialTab: .guidelines)) {
...
public struct CompositionRuleSettingsView: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — do chac chan CO THE hoac la public API/duoc script validate/tests tham chieu, khong xoa tu y theo Luat 3)

### F-528
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Views/SettingsSheetView.swift:1868-1870`, `2035`, `2100`, `2148`
- Mô tả: Khác với `SettingsSheetView` (dòng 26) và `AIEngineSettingsView` (dòng 520), `AIComposeV2SettingsView` đọc `viewModel.geminiService.selectedProvider` mà không có `@ObservedObject private var geminiService = GeminiService.shared`; nếu `CameraViewModel` không forward `objectWillChange` của `geminiService`, màn hình sẽ không tự làm mới khi đổi nhà cung cấp. Ngoài ra dòng 2148 dùng API cũ `.navigationBarHidden(true)` và thiếu `.preferredColorScheme(.dark)`.
- Bằng chứng:
```swift
public struct AIComposeV2SettingsView: View {
    @ObservedObject var viewModel: CameraViewModel
...
                            if viewModel.geminiService.selectedProvider == .googleGemini {
...
        .navigationBarHidden(true)
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-529
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Views/VintageCameraDrawerView.swift:651-661`, `773-814`
- Mô tả: Trong `VintageSampleLookPreviewSheet`: (1) `DragGesture(minimumDistance: 0)` điều khiển `isComparingOriginal` nằm trong `.sheet` có thể kéo xuống đóng; khi người dùng kéo nhẹ xuống làm gesture đóng sheet hủy `DragGesture`, `.onEnded` không chạy và `isComparingOriginal` bị kẹt ở `true` (mắc kẹt ở "ẢNH GỐC"). (2) Khi chạm nhanh liên tiếp qua nhiều preset, `renderTask?.cancel()` không ngắt được lời gọi GPU đồng bộ `UnifiedMetalColorEngine.shared.renderStillCGImage`, khiến nhiều `Task.detached` chồng chéo render lãng phí GPU.
- Bằng chứng:
```swift
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in
                                    if !isComparingOriginal {
                                        isComparingOriginal = true
                                    }
                                }
                                .onEnded { _ in
                                    isComparingOriginal = false
                                }
                        )
```
```swift
        renderTask = Task.detached(priority: .userInitiated) {
            ...
            let outputCG = UnifiedMetalColorEngine.shared.renderStillCGImage(
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Muc do trung binh/thap — giu nguyen hanh vi hien tai theo Luat 2 sau khi da xu ly 116 loi nghiem trong)

### F-530
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Views/VintageCameraDrawerView.swift:200-208`
- Mô tả: `VintageOpticalAccessoryOrb` là struct `private` và toàn bộ 6 chỗ gọi (dòng 1047–1179) chỉ truyền `badgeText != nil` khi `isActive == true`. Do đó nhánh `else if let badgeText, !badgeText.isEmpty` ở dòng 200–208 hoàn toàn không bao giờ chạy được.
- Bằng chứng:
```swift
                    if isActive {
                        ...
                    } else if let badgeText, !badgeText.isEmpty {
                        Text(badgeText)
                            .font(.system(size: 7.5, weight: .bold, design: .monospaced))
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: thấp (sửa cục bộ, không ảnh hưởng hành vi tính năng khác)
- Trạng thái: SKIPPED (Ung vien xoa — giu lai cho nguoi duyet de dam bao tuyet doi khong pha hanh vi/tuong thich theo Luat 2 & Luat 3)

### F-531
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:150`, `193`, `204-205`
- Mô tả: `private let multiCamPhotoOutput = AVCapturePhotoOutput()` (193) hoàn toàn không được tham chiếu ở bất cứ đâu (khởi tạo thừa một output AVFoundation). Ngoài ra `wasMultiCamSuspendedForFreeze` (150, 1311, 1363), `secondaryDeviceInput` (204, 1805, 1916) và `secondaryCameraDevice` (205, 1804, 1917) đều chỉ ghi mà không bao giờ đọc (`multiCamSession` đã tự retain inputs của nó).
- Bằng chứng:
```swift
    private var wasMultiCamSuspendedForFreeze: Bool = false
    ...
    private let multiCamPhotoOutput = AVCapturePhotoOutput()
    ...
    private var secondaryDeviceInput: AVCaptureDeviceInput?
    private var secondaryCameraDevice: AVCaptureDevice?
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-532
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/Services/CameraService.swift:3043`, `3715`
- Mô tả: Nuốt lỗi `camera.lockForConfiguration()` bằng `catch {}` rỗng mà không ghi log, làm che giấu nguyên nhân nếu khóa fps/HDR thất bại khi quay Effect Video.
- Bằng chứng:
```swift
    self.lockCameraFrameRate(for: camera, targetFPS: fps)
    camera.setExposureTargetBias(0.0, completionHandler: nil)
    } catch {}
    ```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/CameraService.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-533
- Mức độ: LOW
- Loại: KHÁC
- Vị trí: `AISmartFramingCamera/Services/LiveEntityTracker.swift:251-257`
- Mô tả: `clampToUnitRect` kẹp `minX`/`minY` vào `[0, 1]` nhưng tính `maxX = max(minX + 0.03, min(1, rect.maxX))`. Khi hộp trôi quán tính gần mép phải/dưới (`minX > 0.97`), kết quả trả về có `maxX` vượt quá `1.0` (tới `1.03`), vi phạm bất biến `[0, 1]`.
- Bằng chứng:
```swift
private func clampToUnitRect(_ rect: CGRect) -> CGRect {
    let minX = max(0, min(1, rect.minX))
    let minY = max(0, min(1, rect.minY))
    let maxX = max(minX + 0.03, min(1, rect.maxX))
    let maxY = max(minY + 0.03, min(1, rect.maxY))
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
}
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/LiveEntityTracker.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/LiveEntityTracker.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-534
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/SpatialTrackingEngine.swift:608-615` & `1044-1059`
- Mô tả: `watchdog` (`DispatchSourceTimer` chu kỳ 0.1s / 10Hz) được khởi chạy trong `prepare()` nhưng không bị pause/cancel trong `stopTracking()`, nên tiếp tục đánh thức CPU 10 lần/giây và chiếm `lock` suốt thời gian mở camera mà không tracking.
- Bằng chứng:
```swift
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.publish() }
            }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-535
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/SpatialTrackingEngine.swift:127-128` (ghi tại 151-152, 470-471, 492-493)
- Mô tả: Hai thuộc tính `private var lastVerifiedRay` và `private var lastVerifiedTimestamp` trong `SpatialTangentKalmanFilter` chỉ được gán giá trị nhưng không bao giờ được đọc ở bất kỳ đâu.
- Bằng chứng:
```swift
    private(set) var lastTimestamp: TimeInterval
    private var lastVerifiedRay: SIMD3<Double>?
    private var lastVerifiedTimestamp: TimeInterval = -Double.infinity
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/SpatialTrackingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-536
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/TargetPatchFlow.swift:782-786`
- Mô tả: Hàm `private func match(...)` không được gọi ở bất kỳ đâu trong `TargetPatchFlow`.
- Bằng chứng:
```swift
    private func match(template: GrayImage, at source: CGPoint, in target: GrayImage,
                       around center: CGPoint, radius: Int, requireUnique: Bool) -> CGPoint? {
        matchWithScore(template: template, at: source, in: target,
                       around: center, radius: radius, requireUnique: requireUnique)?.0
    }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/TargetPatchFlow.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/TargetPatchFlow.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-537
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/Services/VisionFramingEngine.swift:631-653` (và `800-803`, `1248-1305`, `1340-1353`)
- Mô tả: Trên luồng tracking 60 FPS, cùng một `buffer` và `rawBox` nhưng `colorLumaSignature`, `histogram` và `featurePrint` (qua GPU `CIContext.createCGImage` + Vision ANE) bị tính lặp 2–3 lần liên tiếp giữa `track()` -> `verify()` -> `updateAdaptiveTemplate()` (và lặp tương tự giữa `search()`/`reidentifyWithDetectors()` với `verify()`).
- Bằng chứng:
```swift
guard let refCore = referenceCoreSignature,
      let currCore = colorLumaSignature(buffer, box: innerCoreBox(of: rawBox), orientation: orientation) else {
...
appearance = verify(buffer, box: rawBox, orientation: orientation, strict: coreColorAlarm)
...
updateAdaptiveTemplate(buffer: buffer, box: rawBox, orientation: orientation,
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/VisionFramingEngine.swift (tests/TrackingBoundary.json) — cam sua tu dong)

### F-538
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/Services/YOLODetectionEngine.swift:20-21` (và `82-86`)
- Mô tả: Hai thuộc tính `private var secondaryDedicatedModel: MLModel?` và `private var secondaryDedicatedModelName: String?` không bao giờ được gán giá trị khác `nil` ở bất kỳ đâu trong file (chỉ bị đặt về `nil` trong `releaseTransientCaches`).
- Bằng chứng:
```swift
private var secondaryDedicatedModel: MLModel?
private var secondaryDedicatedModelName: String?
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: WHOLE:AISmartFramingCamera/Services/YOLODetectionEngine.swift (tests/PhotographicDetectionBoundary.json) — cam sua tu dong)

### F-539
- Mức độ: LOW
- Loại: DỞ_DANG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:5660-5662`, `7683-7685`, `9485-9488` (comment lệch tại `9838`)
- Mô tả: `mapSensorPointToDisplay(_ p: CGPoint, factor: CGFloat)` hoàn toàn bỏ qua `factor` và trả thẳng `p`; `private func compositionAlignmentPoint(fallback:)` chỉ trả về `fallback` (và `localCompositionAim` / `localCompositionAimPoint` không bao giờ được gán giá trị khác `nil` trong toàn file); `enhanceWindowedZoomCropSharpness` chỉ trả nguyên `image` nhưng comment ở dòng 9838 vẫn mô tả chạy Lanczos/UnsharpMask/SharpenLuminance.
- Bằng chứng:
```swift
5660:     public func mapSensorPointToDisplay(_ p: CGPoint, factor: CGFloat) -> CGPoint {
5661:         p
5662:     }
...
7683:     private func compositionAlignmentPoint(fallback: CGPoint) -> CGPoint {
7684:         return fallback
7685:     }
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-540
- Mức độ: LOW
- Loại: DEAD_CODE
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:5611-5632`, `7259-7417`, `8843-8986`
- Mô tả: Trong `finishLocalAnalysis` (dòng 7259–7338), cả 4 nhánh `if/else` bao phủ 100% đều gọi ngay `acceptLocalPlan` hoặc `pinTargetAndStartMotion`, lập tức chuyển `aiSessionState` sang `.targetPlaced` và xóa rỗng `localCompositionChoices` / `localEvidenceCandidates` / `localTrackingSource`. Do đó `refreshSuggestionProjection` (5611), `showCompositionPreviews` (7341), `selectCompositionPreview` (7350), `cancelCompositionPreview` (7357), `compositionPreviewDidDismiss` (7362), `chooseLocalComposition` (7372) và nhánh if dòng 7396–7413 của `chooseLocalSuggestion` không thể đạt tới trong luồng runtime bình thường (đánh dấu `CÓ THỂ` phòng trường hợp test hoặc View gọi trực tiếp). Ngoài ra cụm AI Video Director (8843–8986) cũng là dead code nhưng có chú thích ở dòng 4117 đang bị khóa SHA-256 trong `TrackingBoundary.json`.
- Bằng chứng:
```swift
7260:         if let first = activeChoice, ... { acceptLocalPlan(first.plan, source: source) }
7265:         } else if let first = activeChoice, ... { acceptLocalPlan(safeChoice.plan, source: source) ... }
7273:         } else if let first = localEvidenceCandidates.first { ... pinTargetAndStartMotion(...) }
7330:         } else { ... pinTargetAndStartMotion(...) }
```
- Độ chắc chắn: CÓ THỂ
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:8216-10173 (tests/TrackingBoundary.json) — cam sua tu dong)

### F-541
- Mức độ: LOW
- Loại: HIỆU_NĂNG
- Vị trí: `AISmartFramingCamera/ViewModels/CameraViewModel.swift:7953`, `8345`, `8562`, `8601-8613`, `8817-8822`, `9881-9882`
- Mô tả: - Dòng 8817–8822: gán `videoRecordingTimeString` mỗi 0.25s (4Hz) không so sánh đổi giây dù định dạng là `HH:MM:SS`. - Dòng 7953 & 8345: gọi `Self.clonePixelBuffer` (full-frame `memcpy`) đồng bộ trên `@MainActor` (trong khi dòng 7114 đã chuyển xuống `Task.detached`), và dòng 8601–8612 chạy `SmartSceneExposureEngine.evaluateExposure` + `estimateSceneLuminance` đồng bộ trên `@MainActor`. - Dòng 9881–9882: Master Watermark hardcode `aperture: 1.8` (thay vì `cameraService.currentAperture`) và gộp mọi zoom `>= 1.9x` (kể cả 3x/5x) thành `52.0mm`. - Dòng 8562: trong `finishZoomGesture`, `guard finalDisplayZoom.isFinite else { return }` không reset `isPinchingZoom = false`.
- Bằng chứng:
```swift
8562:         guard finalDisplayZoom.isFinite else { return }
...
8822:         videoRecordingTimeString = String(format: "%02d:%02d:%02d", hours, minutes, seconds)
...
9881:                 let focal = isWindowed ? windowFocal : (captureDisplayZoom >= 1.9 ? 52.0 : (captureDisplayZoom <= 0.6 ? 13.0 : 24.0))
9882:                 let specs = PhotoWatermarkSpecs.from(iso: iso, shutterSpeed: shutterSpeed, focalLength: focal, aperture: 1.8)
```
- Độ chắc chắn: CHẮC CHẮN
- Rủi ro khi sửa: cao (nằm trong vùng khóa bảo vệ SHA-256 `SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:7722-8108 (tests/TrackingBoundary.json)` — sửa trực tiếp sẽ làm đỏ `verify_tracking_boundary.py` và chạm lõi Tracking/AI Compose 1)
- Trạng thái: NEEDS_HUMAN (Nam trong bien gioi SHA-256 bao ve boi verify_tracking_boundary.py: SLICE:AISmartFramingCamera/ViewModels/CameraViewModel.swift:7722-8108 (tests/TrackingBoundary.json) — cam sua tu dong)
