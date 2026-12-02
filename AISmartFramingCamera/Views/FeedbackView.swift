import SwiftUI
import UIKit
import MessageUI
import PhotosUI

// MARK: - Clean Native Feedback View (Zero AI Fluff, Matte Dark Form)
public struct FeedbackView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var feedbackText: String = ""
    @State private var contactEmail: String = ""
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var selectedImagesData: [Data] = []
    @State private var showMailComposer = false
    @State private var showNoMailAlert = false
    @State private var toastMessage: String? = nil
    @FocusState private var focusedField: FocusField?

    private enum FocusField {
        case description
        case email
    }

    private let maxCharLimit = 500
    private let maxPhotoCount = 3
    private let recipientEmail = "cskhgopyalignai@gmail.com"
    private let canvasColor = Color(red: 0.063, green: 0.063, blue: 0.071)
    private let fieldColor = Color(red: 0.115, green: 0.115, blue: 0.125)
    private let ctaFillColor = Color(red: 0.96, green: 0.95, blue: 0.80)

    private var appVersionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var timestampString: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM/yyyy HH:mm:ss"
        return formatter.string(from: Date())
    }

    public init() {}

    public var body: some View {
        ZStack {
            canvasColor.ignoresSafeArea()

            VStack(spacing: 0) {
                // Clean Header Bar matching Settings & About
                ZStack {
                    Text("Góp ý & Hỗ trợ")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundColor(.white)

                    HStack {
                        AlignCircularBackButton {
                            dismiss()
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 8)

                Divider()
                    .background(Color.white.opacity(0.08))

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        // 1. Issue / Suggestion Text Editor
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 3) {
                                Text("Mô tả vấn đề hoặc góp ý của bạn")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundColor(.white.opacity(0.92))
                                Text("*")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(Color(red: 0.92, green: 0.34, blue: 0.34))
                            }

                            ZStack(alignment: .topLeading) {
                                if feedbackText.isEmpty {
                                    Text("Mô tả chi tiết lỗi hoặc đề xuất của bạn (tối đa \(maxCharLimit) ký tự)")
                                        .font(.system(size: 14))
                                        .foregroundColor(Color.white.opacity(0.32))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 14)
                                        .lineSpacing(3)
                                        .allowsHitTesting(false)
                                }

                                TextEditor(text: $feedbackText)
                                    .focused($focusedField, equals: .description)
                                    .scrollContentBackground(.hidden)
                                    .font(.system(size: 14.5))
                                    .foregroundColor(.white.opacity(0.94))
                                    .padding(.horizontal, 10)
                                    .padding(.top, 8)
                                    .padding(.bottom, 26)
                                    .frame(minHeight: 160)
                                    .onChangeCompatible(of: feedbackText) { newValue in
                                        if newValue.count > maxCharLimit {
                                            feedbackText = String(newValue.prefix(maxCharLimit))
                                        }
                                    }

                                VStack {
                                    Spacer()
                                    HStack {
                                        Spacer()
                                        Text("\(feedbackText.count)/\(maxCharLimit)")
                                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                                            .foregroundColor(Color.white.opacity(0.34))
                                            .padding(.trailing, 12)
                                            .padding(.bottom, 8)
                                    }
                                }
                                .allowsHitTesting(false)
                            }
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(fieldColor)
                            )
                        }

                        // 2. Photo Upload Row (Zero empty ghost boxes — only real thumbnails + dashed '+' slot)
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 6) {
                                Text("Ảnh đính kèm")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundColor(.white.opacity(0.92))
                                Text("(\(selectedImagesData.count)/\(maxPhotoCount))")
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(Color.white.opacity(0.40))
                            }

                            HStack(spacing: 12) {
                                ForEach(0..<selectedImagesData.count, id: \.self) { idx in
                                    attachmentThumbnailSlot(index: idx)
                                }

                                if selectedImagesData.count < maxPhotoCount {
                                    addPhotoSlotButton
                                }
                            }
                        }

                        // 3. Optional Contact Email
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Thông tin liên hệ")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundColor(.white.opacity(0.92))

                            TextField(
                                "",
                                text: $contactEmail,
                                prompt: Text("Email (không bắt buộc)").foregroundColor(Color.white.opacity(0.32))
                            )
                            .focused($focusedField, equals: .email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .font(.system(size: 14.5))
                            .foregroundColor(.white.opacity(0.94))
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(fieldColor)
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 22)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)

                // 4. Bottom Primary Submit Button
                VStack(spacing: 0) {
                    Button(action: submitFeedback) {
                        Text("Gửi phản hồi")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(isSubmitDisabled ? Color.white.opacity(0.34) : Color.black)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(isSubmitDisabled ? Color.white.opacity(0.10) : ctaFillColor)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isSubmitDisabled)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, 22)
                }
            }

            if let msg = toastMessage {
                VStack {
                    Spacer()
                    ToastBanner(message: msg)
                        .padding(.bottom, 86)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Xong") {
                    focusedField = nil
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
            }
        }
        .sheet(isPresented: $showMailComposer) {
            MailComposerView(
                recipient: recipientEmail,
                subject: "Góp ý Align - \(timestampString) - v\(appVersionString)",
                body: buildEmailBody(),
                imagesData: selectedImagesData,
                logFileURL: CameraLogger.exportLogFileURL(),
                onFinish: { dismiss() }
            )
        }
        .alert("Chưa cấu hình ứng dụng Mail", isPresented: $showNoMailAlert) {
            Button("Mở ứng dụng thư mặc định") { openFallbackMailto() }
            Button("Sao chép email hỗ trợ") { copySupportEmail() }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Thiết bị chưa đăng nhập Apple Mail. Bạn có thể mở ứng dụng thư mặc định hoặc sao chép email hỗ trợ \(recipientEmail).")
        }
    }

    private var addPhotoSlotButton: some View {
        PhotosPicker(
            selection: $selectedPhotoItems,
            maxSelectionCount: max(1, maxPhotoCount - selectedImagesData.count),
            matching: .images
        ) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(fieldColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 1.0, dash: [4, 3.5]))
                    )

                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .light))
                    .foregroundColor(Color.white.opacity(0.46))
            }
            .frame(width: 82, height: 82)
        }
        .buttonStyle(.plain)
        .onChangeCompatible(of: selectedPhotoItems) { newItems in
            handlePickedPhotos(newItems)
        }
    }

    @ViewBuilder
    private func attachmentThumbnailSlot(index: Int) -> some View {
        if index < selectedImagesData.count, let uiImg = UIImage(data: selectedImagesData[index]) {
            ZStack(alignment: .topTrailing) {
                Image(uiImage: uiImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 82, height: 82)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        if index < selectedImagesData.count {
                            selectedImagesData.remove(at: index)
                        }
                    }
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.black.opacity(0.74)))
                }
                .buttonStyle(.plain)
                .padding(5)
                .accessibilityLabel("Xóa ảnh đính kèm")
            }
            .frame(width: 82, height: 82)
        }
    }

    private var isSubmitDisabled: Bool {
        feedbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitFeedback() {
        focusedField = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if MFMailComposeViewController.canSendMail() {
            showMailComposer = true
        } else {
            showNoMailAlert = true
        }
    }

    private func handlePickedPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await MainActor.run {
                        if selectedImagesData.count < maxPhotoCount {
                            selectedImagesData.append(data)
                        }
                    }
                }
            }
            await MainActor.run {
                selectedPhotoItems = []
            }
        }
    }

    private func copySupportEmail() {
        UIPasteboard.general.string = recipientEmail
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("Đã sao chép email: \(recipientEmail)")
    }

    private func showToast(_ msg: String) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            toastMessage = msg
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation(.easeInOut(duration: 0.22)) {
                if toastMessage == msg {
                    toastMessage = nil
                }
            }
        }
    }

    private func buildEmailBody() -> String {
        let trimmedEmail = contactEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let contactLine = trimmedEmail.isEmpty ? "Không cung cấp" : trimmedEmail
        return """
        --- GÓP Ý TỪ NGƯỜI DÙNG ---
        \(feedbackText)

        Liên hệ phản hồi: \(contactLine)
        Phiên bản app: v\(appVersionString)
        Thiết bị: \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)
        Thời gian: \(timestampString)
        Số ảnh đính kèm: \(selectedImagesData.count)
        """
    }

    private func openFallbackMailto() {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = recipientEmail
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Góp ý Align - \(timestampString)"),
            URLQueryItem(name: "body", value: String(buildEmailBody().prefix(1800)))
        ]
        if let url = components.url {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - Multi-attachment MailComposerView
public struct MailComposerView: UIViewControllerRepresentable {
    let recipient: String
    let subject: String
    let body: String
    let imagesData: [Data]
    let logFileURL: URL?
    let onFinish: () -> Void

    public init(recipient: String, subject: String, body: String, imagesData: [Data], logFileURL: URL?, onFinish: @escaping () -> Void) {
        self.recipient = recipient
        self.subject = subject
        self.body = body
        self.imagesData = imagesData
        self.logFileURL = logFileURL
        self.onFinish = onFinish
    }

    public func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    public func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = context.coordinator
        composer.setToRecipients([recipient])
        composer.setSubject(subject)
        composer.setMessageBody(body, isHTML: false)

        for (index, data) in imagesData.enumerated() {
            composer.addAttachmentData(data, mimeType: "image/jpeg", fileName: "gopy_anh_\(index + 1).jpg")
        }

        if let logURL = logFileURL, let logData = try? Data(contentsOf: logURL) {
            composer.addAttachmentData(logData, mimeType: "text/plain", fileName: "align_log.txt")
        }
        return composer
    }

    public func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}

    public class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        public func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            controller.dismiss(animated: true) { self.onFinish() }
        }
    }
}
