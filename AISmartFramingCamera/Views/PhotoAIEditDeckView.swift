//
//  PhotoAIEditDeckView.swift
//  AISmartFramingCamera
//
//  Clean monochrome Darkroom bottom deck for AI Brush Erase & Prompt Edit ("Sửa AI").
//  Strictly follows Align Studio flat dark monochrome design:
//    - Neutral black/graphite surfaces (#000000, #1C1C1E), hairline 0.5pt neutral dividers
//    - Zero colored borders, zero neon/purple/rainbow glows, zero decorative badges
//    - Empty prompt -> "Xóa" (Object Removal); Non-empty prompt -> "Áp dụng" (Prompt Edit)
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

    private var helperText: String {
        if !hasConfiguredProviderKey {
            return "Thêm khóa Pollinations hoặc Gemini trong Cài đặt · Động cơ AI"
        }
        if isProcessing {
            return "Đang xử lý vùng đã tô..."
        }
        if !hasPaintStroke {
            return "Tô trực tiếp lên ảnh vùng muốn xóa hoặc sửa"
        }
        if appliedPatchCount > 0 {
            return "Đã sửa \(appliedPatchCount) vùng · Giữ nguyên độ phân giải gốc"
        }
        return trimmedPrompt.isEmpty
            ? "Để trống ô mô tả để xóa vật thể tự nhiên"
            : "Chỉ gửi vùng đã tô · Giữ nguyên phần còn lại"
    }

    public var body: some View {
        VStack(spacing: 8) {
            // Row 1: Brush / Eraser mode + Brush Size Slider + Stroke Undo / Clear
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    toolToggleButton(title: "Bút", isActive: !isEraser) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        isEraser = false
                    }
                    toolToggleButton(title: "Tẩy", isActive: isEraser) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        isEraser = true
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                )
                .disabled(isProcessing)

                // Compact neutral brush diameter slider
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.white.opacity(0.62))
                        .frame(width: 5, height: 5)
                    Slider(
                        value: $normalizedRadius,
                        in: 0.016...0.125,
                        onEditingChanged: { editing in
                            isAdjustingBrushSize = editing
                        }
                    )
                    .tint(.white)
                    .disabled(isProcessing)
                    Circle()
                        .fill(Color.white.opacity(0.88))
                        .frame(width: 11, height: 11)
                }
                .padding(.horizontal, 4)

                // Stroke Undo (removes last brush/eraser stroke)
                Button(action: {
                    guard !strokes.isEmpty else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    strokes.removeLast()
                }) {
                    StudioOpticalIconView(
                        .undo,
                        size: 18,
                        color: (!strokes.isEmpty && !isProcessing) ? .white : Color.white.opacity(0.28)
                    )
                    .frame(width: 36, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                    )
                }
                .buttonStyle(.plain)
                .disabled(strokes.isEmpty || isProcessing)
                .accessibilityLabel("Hoàn tác nét vẽ")

                // Clear all strokes
                Button(action: {
                    guard !strokes.isEmpty else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    strokes.removeAll()
                }) {
                    Text("Xóa nét")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor((!strokes.isEmpty && !isProcessing) ? Color.white.opacity(0.84) : Color.white.opacity(0.28))
                        .padding(.horizontal, 9)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                        )
                }
                .buttonStyle(.plain)
                .disabled(strokes.isEmpty || isProcessing)
            }
            .padding(.horizontal, 16)

            // Row 2: Single clean dark TextField + Primary Monochrome CTA ("Xóa" / "Áp dụng" / "Hủy")
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    TextField(
                        "",
                        text: $promptText,
                        prompt: Text("Mô tả cần sửa (để trống để Xóa)...")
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
                        Button(action: {
                            promptText = ""
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundColor(Color.white.opacity(0.42))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Xóa nội dung mô tả")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                )

                if isProcessing {
                    Button(action: {
                        isPromptFocused = false
                        onCancel()
                    }) {
                        Text("Hủy")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color(red: 0.18, green: 0.18, blue: 0.20))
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
                            .foregroundColor(canRunAI ? .black : Color.white.opacity(0.36))
                            .padding(.horizontal, 16)
                            .frame(minWidth: 68, minHeight: 42)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(canRunAI ? Color.white : Color(red: 0.14, green: 0.14, blue: 0.15))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canRunAI)
                }
            }
            .padding(.horizontal, 16)

            // Row 3: Quiet monochrome guidance line (zero badges, zero loud colors)
            Text(helperText)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundColor(Color.white.opacity(isProcessing ? 0.64 : 0.44))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 16)
        }
        .padding(.vertical, 4)
    }

    private func toolToggleButton(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                .foregroundColor(isActive ? .black : Color.white.opacity(0.68))
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(isActive ? Color.white : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
