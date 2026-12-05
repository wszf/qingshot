import AppKit
import SwiftUI

@MainActor private final class ColorPanelTarget: NSObject {
    var onColor: ((NSColor) -> Void)?
    @objc func colorChanged(_ sender: NSColorPanel) { onColor?(sender.color) }
}

struct ToolbarDivider: View {
    var height: CGFloat = 18
    var horizontalPadding: CGFloat = 7

    var body: some View {
        Rectangle()
            .fill(Theme.borderSeparator)
            .frame(width: 1, height: height)
            .padding(.horizontal, horizontalPadding)
    }
}

struct ToolbarIconButton: View {
    let icon: String
    let tooltip: String
    var isActive: Bool = false
    var isDisabled: Bool = false
    var size: CGFloat = 30
    var iconSize: CGFloat = 14.5
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .frame(width: size, height: size)
                .foregroundStyle(
                    isActive
                        ? Theme.accent
                        : (hovering && !isDisabled ? Theme.textPrimary : Theme.textSecondary)
                )
                .background(
                    isActive
                        ? Theme.accentTint
                        : (hovering && !isDisabled ? Theme.control : Color.clear)
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .strokeBorder(isActive ? Theme.accentRing : Color.clear, lineWidth: 0.5)
                )
                .opacity(isDisabled ? 0.34 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(tooltip)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct GeometricTextGlyph: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            var path = Path()
            // Top bar with subtle serifs
            path.move(to: CGPoint(x: w * 0.16, y: h * 0.24))
            path.addLine(to: CGPoint(x: w * 0.16, y: h * 0.15))
            path.addLine(to: CGPoint(x: w * 0.84, y: h * 0.15))
            path.addLine(to: CGPoint(x: w * 0.84, y: h * 0.24))
            // Vertical stem
            path.move(to: CGPoint(x: w * 0.50, y: h * 0.15))
            path.addLine(to: CGPoint(x: w * 0.50, y: h * 0.85))
            // Base serif
            path.move(to: CGPoint(x: w * 0.34, y: h * 0.85))
            path.addLine(to: CGPoint(x: w * 0.66, y: h * 0.85))
            context.stroke(
                path,
                with: .foreground,
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 15, height: 15)
    }
}

struct AnnotationToolGroup: View {
    @ObservedObject var model: ShotModel
    var buttonSize: CGFloat = 30

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(MarkTool.allCases.enumerated()), id: \.element.id) { index, tool in
                if tool == .text {
                    CustomToolButton(
                        tooltip: "\(tool.label) (\(index + 1))",
                        isActive: model.tool == tool,
                        size: buttonSize
                    ) {
                        model.tool = tool
                    } content: {
                        GeometricTextGlyph()
                    }
                } else {
                    ToolbarIconButton(
                        icon: tool.icon,
                        tooltip: "\(tool.label) (\(index + 1))",
                        isActive: model.tool == tool,
                        size: buttonSize,
                        iconSize: 14.5
                    ) {
                        model.tool = tool
                    }
                }
            }
        }
        .fixedSize()
    }
}

private struct CustomToolButton<Glyph: View>: View {
    let tooltip: String
    var isActive: Bool
    var size: CGFloat = 30
    let action: () -> Void
    @ViewBuilder let content: () -> Glyph
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content()
                .frame(width: size, height: size)
                .foregroundStyle(isActive ? Theme.accent : (hovering ? Theme.textPrimary : Theme.textSecondary))
                .background(isActive ? Theme.accentTint : (hovering ? Theme.control : Color.clear))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .strokeBorder(isActive ? Theme.accentRing : Color.clear, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct AnnotationColorControls: View {
    @ObservedObject var model: ShotModel
    var height: CGFloat = 30
    private let presets = Theme.annotationPresets

    var body: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { hex in
                colorButton(hex)
            }
            MoreColorButton(model: model, height: height, isCustomSelected: !matchesAnyPreset)
        }
        .padding(.horizontal, 2)
        .fixedSize()
    }

    private var matchesAnyPreset: Bool {
        presets.contains { matches(NSColor(hex: $0)) }
    }

    private func colorButton(_ hex: UInt32) -> some View {
        let nsColor = NSColor(hex: hex)
        let swiftColor = Color(nsColor: nsColor)
        let selected = matches(nsColor)
        return Button {
            model.color = swiftColor
        } label: {
            ZStack {
                if selected {
                    Circle()
                        .stroke(swiftColor, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                    Circle()
                        .stroke(Theme.hudSolid, lineWidth: 2)
                        .frame(width: 17, height: 17)
                }
                Circle()
                    .fill(swiftColor)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(Color.black.opacity(0.18), lineWidth: 0.5))
            }
            .frame(width: 20, height: height)
        }
        .buttonStyle(.plain)
        .help(L("颜色"))
    }

    private func matches(_ color: NSColor) -> Bool {
        guard let a = NSColor(model.color).usingColorSpace(.deviceRGB),
              let b = color.usingColorSpace(.deviceRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.02
            && abs(a.greenComponent - b.greenComponent) < 0.02
            && abs(a.blueComponent - b.blueComponent) < 0.02
    }
}

struct MoreColorButton: View {
    @ObservedObject var model: ShotModel
    var height: CGFloat = 30
    var isCustomSelected: Bool = false
    @State private var target = ColorPanelTarget()

    var body: some View {
        Button(action: openPanel) {
            ZStack {
                if isCustomSelected {
                    Circle()
                        .stroke(model.color, lineWidth: 1.5)
                        .frame(width: 21, height: 21)
                    Circle()
                        .stroke(Theme.hudSolid, lineWidth: 2)
                        .frame(width: 18, height: 18)
                }
                Circle()
                    .fill(AngularGradient(
                        colors: [
                            Color(nsColor: NSColor(hex: 0xFF4D4F)),
                            Color(nsColor: NSColor(hex: 0xF5A623)),
                            Color(nsColor: NSColor(hex: 0x18B87A)),
                            Color(nsColor: NSColor(hex: 0x2F80ED)),
                            Color(nsColor: NSColor(hex: 0x9B51E0)),
                            Color(nsColor: NSColor(hex: 0xFF4D4F))
                        ],
                        center: .center
                    ))
                    .frame(width: 15, height: 15)
                    .overlay(Circle().stroke(Color.black.opacity(0.18), lineWidth: 0.5))
                Image(systemName: "plus")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 0.5)
            }
            .frame(width: 21, height: height)
        }
        .buttonStyle(.plain)
        .help(L("更多颜色"))
    }

    private func openPanel() {
        target.onColor = { model.color = Color(nsColor: $0) }
        let panel = NSColorPanel.shared
        panel.setTarget(target)
        panel.setAction(#selector(ColorPanelTarget.colorChanged(_:)))
        panel.color = NSColor(model.color)
        panel.isContinuous = true
        panel.orderFront(nil)
    }
}

struct AnnotationWidthControls: View {
    @ObservedObject var model: ShotModel
    var buttonWidth: CGFloat = 26
    var buttonHeight: CGFloat = 30
    private let widths: [(value: CGFloat, dot: CGFloat, label: String)] = [
        (3, 4, L("细")),
        (5, 7, L("中")),
        (9, 10, L("粗"))
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(widths, id: \.value) { item in
                widthButton(item.value, dot: item.dot, label: item.label)
            }
        }
        .fixedSize()
    }

    private func widthButton(_ width: CGFloat, dot: CGFloat, label: String) -> some View {
        let selected = abs(model.lineWidth - width) < 0.1
        return WidthDotButton(
            dotSize: dot,
            selected: selected,
            buttonWidth: buttonWidth,
            buttonHeight: buttonHeight,
            tooltip: label
        ) {
            model.lineWidth = width
        }
    }
}

private struct WidthDotButton: View {
    let dotSize: CGFloat
    let selected: Bool
    let buttonWidth: CGFloat
    let buttonHeight: CGFloat
    let tooltip: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(selected ? Theme.accent : (hovering ? Theme.textPrimary : Theme.textSecondary))
                .frame(width: dotSize, height: dotSize)
                .frame(width: buttonWidth, height: buttonHeight)
                .background(selected ? Theme.accentTint : (hovering ? Theme.control : Color.clear))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .strokeBorder(selected ? Theme.accentRing : Color.clear, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct AnnotationUndoGroup: View {
    @ObservedObject var model: ShotModel
    var buttonSize: CGFloat = 30

    var body: some View {
        HStack(spacing: 2) {
            ToolbarIconButton(
                icon: "arrow.uturn.backward",
                tooltip: L("撤销 ⌘Z"),
                isDisabled: model.undoStack.isEmpty,
                size: buttonSize,
                iconSize: 13.5
            ) {
                model.undo()
            }
            ToolbarIconButton(
                icon: "arrow.uturn.forward",
                tooltip: L("重做 ⇧⌘Z"),
                isDisabled: model.redoStack.isEmpty,
                size: buttonSize,
                iconSize: 13.5
            ) {
                model.redo()
            }
        }
        .fixedSize()
    }
}
