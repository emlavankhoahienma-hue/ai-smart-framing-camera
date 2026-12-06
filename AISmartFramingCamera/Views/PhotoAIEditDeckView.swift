//
//  PhotoAIEditDeckView.swift
//  AISmartFramingCamera
//
//  Clean flat monochrome Darkroom bottom deck for AI Brush Erase & Prompt Edit ("Sửa AI").
//  - Zero text truncation on narrow screens (fixed-width Brush/Eraser pills + sleek custom hairline brush-size scrubber)
//  - Zero system UISlider clutter, zero colored borders, zero AI glow/badges
//  - Empty prompt -> "Xóa" (Object Removal); Non-empty prompt -> "Áp dụng" (Prompt Edit)
//

import SwiftUI
import UIKit

public struct PhotoAIEditDeckView: View {
    @Binding public var strokes: [PhotoAIBrushStroke]
    @Binding public var isEraser: Bool
    @Binding public var normalizedRadius: CGFloat
    @Binding public var isAdjustingBrushSize: Bool
    @Binding public var promptText: String

    public let isProcessing: Bool
    public let hasConfiguredProviderKey: Bool
    public let appliedPatchCount: Int
    public let onApply: () -> Void
    public let onCancel: () -> Void

    @FocusState private var isPromptFocused: Bool

    private let minRadius: CGFloat = 0.016
    private let maxRadius: CGFloat = 0.125

    public init(
        strokes: Binding<[PhotoAIBrushStroke]>,
        isEraser: Binding<Bool>,
        normalizedRadius: Binding<CGFloat>,
        isAdjustingBrushSize: Binding<Bool>,
        promptText: Binding<String>,
        isProcessing: Bool,
        hasConfiguredProviderKey: Bool,
        appliedPatchCount: Int,
        onApply: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self._strokes = strokes
        self._isEraser = isEraser
        self._normalizedRadius = normalizedRadius
        self._isAdjustingBrushSize = isAdjustingBrushSize
        self._promptText = promptText
        self.isProcessing = isProcessing
        self.hasConfiguredProviderKey = hasConfiguredProviderKey
        self.appliedPatchCount = appliedPatchCount
        self.onApply = onApply
        self.onCancel = onCancel
    }

    private var hasPaintStroke: Bool {
        strokes.contains(where: { !$0.isEraser && !$0.points.isEmpty })
    }

    private var trimmedPrompt: String {
        promptText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var primaryActionTitle: String {
        trimmedPrompt.isEmpty ? "Xóa" : "Áp dụng"
    }

    private var canRunAI: Bool {
        hasPaintStroke && hasConfiguredProviderKey && !isProcessing
    }

    public var body: some View {
        VStack(spacing: 10) {
            // Row 1: Brush / Eraser Toggle + Sleek Hairline Size Scrubber + Stroke Undo / Clear
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    toolSegment(symbol: "paintbrush.pointed", title: "Bút", isActive: !isEraser) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        isEraser = false
                    }
                    toolSegment(symbol: "eraser", title: "Tẩy", isActive: isEraser) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        isEraser = true
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.10, green: 0.10, blue: 0.11))
                )
                .disabled(isProcessing)

                // Sleek custom hairline brush-size scrubber (replaces clunky system UISlider)
                brushSizeScrubber
                    .frame(maxWidth: .infinity)
                    .disabled(isProcessing)

                // Compact borderless stroke actions (Undo stroke + Clear mask)
                HStack(spacing: 4) {
                    Button(action: {
                        guard !strokes.isEmpty else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        strokes.removeLast()
                    }) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundColor((!strokes.isEmpty && !isProcessing) ? .white : Color.white.opacity(0.24))
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color(red: 0.10, green: 0.10, blue: 0.11))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(strokes.isEmpty || isProcessing)
                    .accessibilityLabel("Hoàn tác nét vẽ")

                    Button(action: {
                        guard !strokes.isEmpty else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        strokes.removeAll()
                    }) {
                        Image(systemName: "trash")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundColor((!strokes.isEmpty && !isProcessing) ? Color.white.opacity(0.84) : Color.white.opacity(0.24))
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color(red: 0.10, green: 0.10, blue: 0.11))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(strokes.isEmpty || isProcessing)
                    .accessibilityLabel("Xóa nét đã tô")
                }
            }
            .padding(.horizontal, 16)

            // Row 2: Clean Prompt Input + Solid White Primary CTA ("Xóa" / "Áp dụng" / "Hủy")
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    if isProcessing {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.72)
                    }

                    TextField(
                        "",
                        text: $promptText,
                        prompt: Text(isProcessing ? "Đang xử lý vùng đã tô..." : "Mô tả sửa (để trống để Xóa)")
                            .foregroundColor(Color.white.opacity(0.38))
                    )
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundColor(.white)
                    .tint(.white)
                    .submitLabel(.done)
                    .focused($isPromptFocused)
                    .disabled(isProcessing)
                    .onSubmit {
                        isPromptFocused = false
                    }

                    if !promptText.isEmpty && !isProcessing {
                        Button(action: { promptText = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundColor(Color.white.opacity(0.38))
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Xóa mô tả")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(red: 0.10, green: 0.10, blue: 0.11))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
                )

                if isProcessing {
                    Button(action: {
                        isPromptFocused = false
                        onCancel()
                    }) {
                        Text("Hủy")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(minWidth: 66, minHeight: 42)
                            .padding(.horizontal, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color(red: 0.16, green: 0.16, blue: 0.18))
                            )
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: {
                        isPromptFocused = false
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onApply()
                    }) {
                        Text(primaryActionTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(canRunAI ? .black : Color.white.opacity(0.34))
                            .frame(minWidth: 70, minHeight: 42)
                            .padding(.horizontal, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(canRunAI ? Color.white : Color(red: 0.12, green: 0.12, blue: 0.13))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canRunAI)
                }
            }
            .padding(.horizontal, 16)

            if !hasConfiguredProviderKey {
                Text("Cần thêm khóa Pollinations hoặc Gemini trong Cài đặt · Động cơ AI")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.46))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 6)
    }

    private func toolSegment(symbol: String, title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(isActive ? .black : Color.white.opacity(0.68))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(isActive ? Color.white : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var brushSizeScrubber: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.white.opacity(0.42))
                .frame(width: 4.5, height: 4.5)

            GeometryReader { geo in
                let trackW = max(1, geo.size.width)
                let norm = min(1.0, max(0.0, (normalizedRadius - minRadius) / max(1e-5, maxRadius - minRadius)))
                let thumbX = norm * trackW

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(height: 2.5)

                    Capsule()
                        .fill(Color.white.opacity(isProcessing ? 0.35 : 0.90))
                        .frame(width: max(2.5, thumbX), height: 2.5)

                    Circle()
                        .fill(Color.white.opacity(isProcessing ? 0.40 : 1.0))
                        .frame(width: isAdjustingBrushSize ? 16 : 13, height: isAdjustingBrushSize ? 16 : 13)
                        .position(x: min(trackW - 6.5, max(6.5, thumbX)), y: geo.size.height * 0.5)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !isProcessing else { return }
                            if !isAdjustingBrushSize {
                                isAdjustingBrushSize = true
                            }
                            let frac = min(1.0, max(0.0, value.location.x / trackW))
                            normalizedRadius = minRadius + frac * (maxRadius - minRadius)
                        }
                        .onEnded { _ in
                            isAdjustingBrushSize = false
                        }
                )
            }
            .frame(height: 34)

            Circle()
                .fill(Color.white.opacity(0.84))
                .frame(width: 9.5, height: 9.5)
        }
    }
}
