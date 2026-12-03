//
//  CompositionGuidelinesPickerView.swift
//  AISmartFramingCamera
//
//  Clean Flat Dark Composition Rules & 31-Guideline Grouped Picker.
//  Follows clean-ui-form-craft: neutral dark surfaces, single warm accent, zero colored borders,
//  zero gradients, zero lock/paywall clutter, crisp vector thumbnails rendered directly via SwiftUI Path.
//

import SwiftUI
import UIKit

public enum CompositionPickerTab: String, CaseIterable, Identifiable {
    case guidelines = "Khung ngắm"
    case rules = "Quy tắc AI"

    public var id: String { rawValue }
}

public struct CompositionGuidelinesPickerView: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: CompositionPickerTab
    @State private var selectedCategory: CompositionGuidelineCategory = .gridsAndLines

    private let canvasColor = Color(red: 0.063, green: 0.063, blue: 0.071)
    private let surfaceColor = Color(red: 0.118, green: 0.118, blue: 0.128)
    private let activeFillColor = Color(red: 0.175, green: 0.175, blue: 0.188)
    private let accentColor = Color(red: 0.96, green: 0.92, blue: 0.62)

    private let gridColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    public init(
        viewModel: CameraViewModel,
        initialTab: CompositionPickerTab = .guidelines
    ) {
        self.viewModel = viewModel
        self._selectedTab = State(initialValue: initialTab)
    }

    public var body: some View {
        ZStack {
            canvasColor.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                segmentedTabBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                if selectedTab == .guidelines {
                    guidelinesTabContent
                } else {
                    compositionRulesTabContent
                }
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if viewModel.activeGuideline.isVisible {
                selectedCategory = viewModel.activeGuideline.category
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        ZStack {
            Text("Bố cục & Khung ngắm")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundColor(.white)

            HStack {
                AlignCircularBackButton {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    dismiss()
                }
                .accessibilityLabel("Đóng")

                Spacer()

                if selectedTab == .guidelines && viewModel.activeGuideline.isVisible {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        viewModel.selectCompositionGuideline(.off)
                    } label: {
                        Text("Tắt lưới")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.76))
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    // MARK: - 2-Tab Switcher (Khung ngắm | Quy tắc AI)

    private var segmentedTabBar: some View {
        HStack(spacing: 4) {
            ForEach(CompositionPickerTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                        .foregroundColor(isSelected ? .black : .white.opacity(0.66))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.white : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(surfaceColor)
        )
    }

    // MARK: - Tab 1: 31 Photographic Guidelines Across 5 Categories

    private var guidelinesTabContent: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                // Category Jump Bar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(CompositionGuidelineCategory.allCases) { category in
                            let isCurrent = selectedCategory == category
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                selectedCategory = category
                                withAnimation(.easeInOut(duration: 0.24)) {
                                    proxy.scrollTo(category.id, anchor: .top)
                                }
                            } label: {
                                VStack(spacing: 6) {
                                    Text(category.shortTabTitle)
                                        .font(.system(size: 13.5, weight: isCurrent ? .semibold : .regular))
                                        .foregroundColor(isCurrent ? .white : .white.opacity(0.46))

                                    Rectangle()
                                        .fill(isCurrent ? accentColor : Color.clear)
                                        .frame(height: 2)
                                        .cornerRadius(1)
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .padding(.top, 2)

                Divider()
                    .background(Color.white.opacity(0.08))

                // Quick Flip Control when an asymmetric guideline is selected
                if viewModel.activeGuideline.supportsOrientationFlip {
                    HStack(spacing: 12) {
                        Text("\(viewModel.activeGuideline.englishName) · \(viewModel.activeGuidelineOrientation.shortLabel)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white.opacity(0.76))
                            .lineLimit(1)

                        Spacer()

                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            viewModel.cycleGuidelineOrientation()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                    .font(.system(size: 11.5, weight: .medium))
                                Text("Xoay hướng")
                                    .font(.system(size: 12.5, weight: .medium))
                            }
                            .foregroundColor(.white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.10))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.03))
                }

                // Grouped 3-Column Vector Grid
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(CompositionGuidelineCategory.allCases) { category in
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(category.rawValue)
                                        .font(.system(size: 15.5, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.94))

                                    Text(category.displayNameVietnamese)
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundColor(.white.opacity(0.42))
                                }

                                LazyVGrid(columns: gridColumns, spacing: 14) {
                                    ForEach(category.guidelines) { guideline in
                                        guidelineTile(guideline)
                                    }
                                }
                            }
                            .id(category.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 36)
                }
            }
        }
    }

    private func guidelineTile(_ guideline: CompositionGuideline) -> some View {
        let isSelected = viewModel.activeGuideline == guideline
        let previewOrientation: CompositionGuidelineOrientation =
            isSelected ? viewModel.activeGuidelineOrientation : .normal

        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if isSelected {
                viewModel.selectCompositionGuideline(.off)
            } else {
                selectedCategory = guideline.category
                viewModel.selectCompositionGuideline(guideline)
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? activeFillColor : surfaceColor)

                    GeometryReader { geo in
                        let path = CompositionGuidelinePathBuilder.path(
                            for: guideline,
                            in: geo.size,
                            orientation: previewOrientation,
                            inset: 14
                        )
                        path.stroke(
                            isSelected ? accentColor : Color.white.opacity(0.76),
                            style: StrokeStyle(lineWidth: isSelected ? 1.45 : 1.05, lineCap: .round, lineJoin: .round)
                        )
                    }

                    if isSelected {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 7, height: 7)
                            .padding(8)
                    }
                }
                .aspectRatio(1.0, contentMode: .fit)

                Text(guideline.englishName)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : .white.opacity(0.72))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(guideline.englishName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Tab 2: Classic AI Composition Rules (Preserves 100% AI Compose 1 Control)

    private var compositionRulesTabContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if viewModel.isAIComposeV2BetaEnabled {
                    Text("AI Compose 2 Beta đang bật — AI sẽ tự chọn khung tối ưu trong toàn bộ 31 khung ngắm theo bối cảnh.")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.white.opacity(0.56))
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 12)
                }

                ForEach(Array(CompositionRule.allCases.enumerated()), id: \.element.id) { index, rule in
                    ruleRow(rule)

                    if index < CompositionRule.allCases.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 0.6)
                            .padding(.leading, 54)
                            .padding(.trailing, 18)
                    }
                }
            }
            .padding(.bottom, 36)
        }
    }

    private func ruleRow(_ rule: CompositionRule) -> some View {
        let isSelected = viewModel.activeCompositionRule == rule
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            viewModel.activeCompositionRule = rule
        } label: {
            HStack(spacing: 14) {
                Image(systemName: rule.iconName)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundColor(isSelected ? .white.opacity(0.95) : .white.opacity(0.52))
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 3) {
                    Text(rule.displayNameVietnamese)
                        .font(.system(size: 15.5, weight: isSelected ? .medium : .regular))
                        .foregroundColor(.white.opacity(isSelected ? 0.96 : 0.86))
                        .lineLimit(1)

                    Text(rule.descriptionVietnamese)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.42))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(accentColor)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(minHeight: 58, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
