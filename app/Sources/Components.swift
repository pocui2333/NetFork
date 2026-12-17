import Cocoa
import SwiftUI

extension View {
    @ViewBuilder
    func hideFocusRing() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}

// 自绘开关，避免 macOS 26 弹窗中的滑块消失。
struct CapsuleSwitch: View {
    @Binding var isOn: Bool
    var onColor: Color = .blue
    var disabled: Bool = false

    var body: some View {
        Button {
            guard !disabled else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? onColor : Color.secondary.opacity(0.28))
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, x: 0, y: 0.8)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1.0)
        .hideFocusRing()
    }
}

struct ControlCenterRow<Content: View>: View {
    let content: Content
    var disabled: Bool = false
    var action: (() -> Void)? = nil

    @State private var isHovered = false

    init(disabled: Bool = false, action: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.disabled = disabled
        self.action = action
        self.content = content()
    }

    var body: some View {
        Group {
            if let action = action {
                Button(action: action) {
                    rowBody
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .hideFocusRing()
            } else {
                rowBody
            }
        }
    }

    private var rowBody: some View {
        HStack(spacing: 10) {
            content
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered && !disabled ? Color.primary.opacity(0.08) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }
}

struct NetForkCard<Content: View>: View {
    let content: Content
    var padding: CGFloat = 4

    init(padding: CGFloat = 4, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct NetForkLogoBadge: View {
    var size: CGFloat = 28

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size + 4, height: size + 4)
    }
}
