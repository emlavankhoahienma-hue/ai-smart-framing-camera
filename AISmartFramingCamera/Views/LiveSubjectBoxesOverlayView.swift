//
//  LiveSubjectBoxesOverlayView.swift
//  AISmartFramingCamera
//
//  Slim, optical camera-native multi-subject detection overlay (Faces · Pets · Objects).
//  Observes ONLY `LiveSubjectBoxesOverlayState` so live detections never trigger `CameraMainView` re-diffs.
//

import SwiftUI

public struct LiveSubjectBoxesOverlayView: View {
    @ObservedObject var state: LiveSubjectBoxesOverlayState
    public let size: CGSize
    public let isEnabled: Bool
    public let onSelectSubject: (LiveSubjectBox) -> Void

    private let primaryAccent = Color(red: 0.96, green: 0.85, blue: 0.25)

    public init(
        state: LiveSubjectBoxesOverlayState,
        size: CGSize,
        isEnabled: Bool,
        onSelectSubject: @escaping (LiveSubjectBox) -> Void
    ) {
        self.state = state
        self.size = size
        self.isEnabled = isEnabled
        self.onSelectSubject = onSelectSubject
    }

    public var body: some View {
        if isEnabled && !state.boxes.isEmpty {
            ZStack {
                ForEach(state.boxes) { box in
                    let screenRect = ARFramingOverlayView.convertBufferRectToScreen(box.rect, in: size)
                    if screenRect.width >= 18, screenRect.height >= 18 {
                        let w = max(24, min(size.width * 0.94, screenRect.width))
                        let h = max(24, min(size.height * 0.94, screenRect.height))
                        let cx = max(w * 0.5 + 2, min(size.width - w * 0.5 - 2, screenRect.midX))
                        let cy = max(h * 0.5 + 2, min(size.height - h * 0.5 - 2, screenRect.midY))
                        let bracketLen = max(8, min(14, min(w, h) * 0.26))
                        let strokeColor: Color = box.kind == .face
                            ? primaryAccent.opacity(0.92)
                            : Color.white.opacity(box.isPrimary ? 0.88 : 0.62)

                        CornerBracketsShape(bracketLength: bracketLen)
                            .stroke(
                                strokeColor,
                                style: StrokeStyle(lineWidth: box.isPrimary ? 1.15 : 0.95, lineCap: .round, lineJoin: .round)
                            )
                            .frame(width: w, height: h)
                            .shadow(color: Color.black.opacity(0.42), radius: 1.2, y: 0.5)
                            .overlay(alignment: .topLeading) {
                                Text(box.label)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.92))
                                    .lineLimit(1)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                            .fill(Color.black.opacity(0.54))
                                    )
                                    .offset(x: 0, y: -19)
                            }
                            .position(x: cx, y: cy)
                            .allowsHitTesting(false)
                            .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.88), value: screenRect)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}
