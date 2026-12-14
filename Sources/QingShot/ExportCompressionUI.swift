import AppKit
import SwiftUI

enum ExportCompressionCapsuleStyle {
    case inlineBar
    case compactPopover
}

struct ExportCompressionCapsule: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var model: ShotModel
    @ObservedObject var exportStore: ExportPreferencesStore
    @ObservedObject var estimator: ExportSizeEstimator
    let style: ExportCompressionCapsuleStyle
    var arrowEdge: Edge = .top

    @State private var showPopover = false

    init(
        model: ShotModel,
        style: ExportCompressionCapsuleStyle,
        arrowEdge: Edge = .top
    ) {
        self.model = model
        self.exportStore = model.exportStore
        self.estimator = model.exportEstimator
        self.style = style
        self.arrowEdge = arrowEdge
    }

    private var effectiveSettings: ExportSettings {
        model.effectiveExportSettings
    }

    private var presentation: ExportCapsulePresentation {
        ExportCapsulePresenter.evaluate(settings: effectiveSettings, isOpaque: estimator.isOpaque)
    }

    private var estimateText: String {
        ExportCapsulePresenter.formatEstimatedBytes(estimator.estimatedBytes)
    }

    private var isOverridden: Bool {
        model.exportQualityOverride != nil && model.exportQualityOverride != exportStore.settings.clampedQuality
    }

    private var qualityBinding: Binding<Double> {
        Binding(
            get: { Double(effectiveSettings.clampedQuality) },
            set: { newValue in
                let snapped = ExportSettings.clampQuality(Int(newValue.rounded()))
                model.exportQualityOverride = snapped
            }
        )
    }

    var body: some View {
        Group {
            switch style {
            case .inlineBar:
                inlineBarBody
            case .compactPopover:
                compactPopoverButton
            }
        }
        .popover(isPresented: $showPopover, arrowEdge: arrowEdge) {
            ExportCompressionPopover(
                model: model,
                exportStore: exportStore,
                estimator: estimator
            )
        }
    }

    private var inlineBarBody: some View {
        HStack(spacing: 7) {
            Button {
                showPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isOverridden ? Theme.accent : Theme.textSecondary)
                    Text(presentation.badgeText)
                        .font(Theme.Typography.mono(10.5, weight: isOverridden ? .semibold : .medium))
                        .foregroundStyle(isOverridden ? Theme.accent : Theme.textPrimary)
                }
            }
            .buttonStyle(.plain)
            .fixedSize()

            if !presentation.isSliderDisabled {
                Slider(value: qualityBinding, in: 10...100, step: 5)
                    .controlSize(.mini)
                    .tint(Theme.accent)
                    .frame(width: 68)
            }

            Text(estimateText)
                .font(Theme.Typography.mono(10.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .opacity(estimator.isEstimating ? 0.55 : 1.0)
                .fixedSize()
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(isOverridden ? Theme.accentTint : Theme.control)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(isOverridden ? Theme.accentRing : Theme.borderHairline, lineWidth: 0.5)
        )
        .fixedSize()
        .help(L("本次输出压缩与预估大小（不改默认设置）"))
    }

    private var compactPopoverButton: some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isOverridden ? Theme.accent : Theme.textSecondary)
                Text(presentation.badgeText)
                    .font(Theme.Typography.mono(10.5, weight: isOverridden ? .semibold : .medium))
                    .foregroundStyle(isOverridden ? Theme.accent : Theme.textPrimary)
                Text("·")
                    .foregroundStyle(Theme.textTertiary)
                Text(estimateText)
                    .font(Theme.Typography.mono(10.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .opacity(estimator.isEstimating ? 0.55 : 1.0)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(isOverridden ? Theme.accentTint : Theme.control)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(isOverridden ? Theme.accentRing : Theme.borderHairline, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L("本次输出压缩与预估大小（不改默认设置）"))
    }
}

struct ExportCompressionPopover: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var model: ShotModel
    @ObservedObject var exportStore: ExportPreferencesStore
    @ObservedObject var estimator: ExportSizeEstimator

    private var effectiveSettings: ExportSettings {
        model.effectiveExportSettings
    }

    private var presentation: ExportCapsulePresentation {
        ExportCapsulePresenter.evaluate(settings: effectiveSettings, isOpaque: estimator.isOpaque)
    }

    private var estimateText: String {
        ExportCapsulePresenter.formatEstimatedBytes(estimator.estimatedBytes)
    }

    private var qualityBinding: Binding<Double> {
        Binding(
            get: { Double(effectiveSettings.clampedQuality) },
            set: { newValue in
                model.exportQualityOverride = ExportSettings.clampQuality(Int(newValue.rounded()))
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L("输出压缩"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(estimateText)
                    .font(Theme.Typography.mono(11.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .opacity(estimator.isEstimating ? 0.55 : 1.0)
            }

            HStack(spacing: 6) {
                Button {
                    model.exportQualityOverride = ExportSettings.clampQuality(effectiveSettings.clampedQuality - 5)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(Theme.control)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(presentation.isSliderDisabled || effectiveSettings.clampedQuality <= ExportSettings.minQuality)

                Slider(value: qualityBinding, in: 10...100, step: 1)
                    .controlSize(.small)
                    .tint(Theme.accent)
                    .disabled(presentation.isSliderDisabled)

                Button {
                    model.exportQualityOverride = ExportSettings.clampQuality(effectiveSettings.clampedQuality + 5)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(Theme.control)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(presentation.isSliderDisabled || effectiveSettings.clampedQuality >= ExportSettings.maxQuality)

                Text(verbatim: "\(effectiveSettings.clampedQuality)%")
                    .font(Theme.Typography.mono(11, weight: .semibold))
                    .foregroundStyle(presentation.isSliderDisabled ? Theme.textTertiary : Theme.textPrimary)
                    .frame(width: 36, alignment: .trailing)
            }

            HStack(spacing: 6) {
                Text(presentation.badgeText)
                    .font(Theme.Typography.mono(10.5, weight: .semibold))
                    .foregroundStyle(presentation.mode == .transparentPNG ? Theme.warning : Theme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(presentation.mode == .transparentPNG ? Theme.control : Theme.accentTint)
                    .clipShape(Capsule())
                Spacer()
                if model.exportQualityOverride != nil && model.exportQualityOverride != exportStore.settings.clampedQuality {
                    Button {
                        model.exportQualityOverride = nil
                    } label: {
                        Text(L("恢复默认 ({0}%)", "\(exportStore.settings.clampedQuality)"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(L("100% = 无损 PNG · 仅本次截图生效，不改默认设置"))
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(width: 276)
        .background(Theme.panel)
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }
}
