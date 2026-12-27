import AppKit
import SwiftUI

/// macOS 14 / 15 / 26 跨版本界面兼容扩展：
/// 在 macOS 26 上使用原生液态玻璃与最新修饰符，在 macOS 14 / 15 上自动降级为克制的半透明材质与标准样式。
extension View {
    /// 自适应圆形玻璃背景
    @ViewBuilder
    func adaptiveGlassCircle(interactive: Bool = true) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .circle)
            } else {
                self.glassEffect(.regular, in: .circle)
            }
        } else {
            self
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        }
    }

    /// 自适应胶囊玻璃背景
    @ViewBuilder
    func adaptiveGlassCapsule(interactive: Bool = true) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                self.glassEffect(.regular, in: .capsule)
            }
        } else {
            self
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        }
    }

    /// 自适应圆角矩形玻璃背景
    @ViewBuilder
    func adaptiveGlassRect(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            self
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        }
    }

    /// 自适应玻璃按钮样式
    @ViewBuilder
    func adaptiveGlassButtonStyle() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// 自适应隐藏顶部滚动边缘线
    @ViewBuilder
    func adaptiveScrollEdgeHiddenTop() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }

    /// 自适应柔和顶部滚动边缘效果
    @ViewBuilder
    func adaptiveScrollEdgeSoftTop() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// 自适应窗口厚材质背景
    @ViewBuilder
    func adaptiveWindowThickMaterial() -> some View {
        if #available(macOS 15.0, *) {
            self.containerBackground(.thickMaterial, for: .window)
        } else {
            self.background(.thickMaterial)
        }
    }

    /// 自适应链接手型指针
    @ViewBuilder
    func adaptiveLinkPointer() -> some View {
        if #available(macOS 15.0, *) {
            self.pointerStyle(.link)
        } else {
            self
        }
    }

    /// 自适应监听顶部安全区高度（工具栏覆盖高度）；macOS 14 兜底避免读到 0 导致正文顶进工具栏。
    @ViewBuilder
    func adaptiveTopSafeAreaInset(onChange: @escaping (CGFloat) -> Void) -> some View {
        if #available(macOS 15.0, *) {
            self.onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) { _, top in
                onChange(top)
            }
        } else {
            self.background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { onChange(Self.resolvedTopInset(proxy.safeAreaInsets.top)) }
                        .onChange(of: proxy.safeAreaInsets.top) { _, top in
                            onChange(Self.resolvedTopInset(top))
                        }
                }
            )
        }
    }

    private static func resolvedTopInset(_ measured: CGFloat) -> CGFloat {
        if measured > 1 { return measured }
        if let window = NSApp.keyWindow {
            let titlebarHeight = window.frame.height - window.contentLayoutRect.height
            if titlebarHeight > 1 { return titlebarHeight }
        }
        return 52
    }
}

/// 辅助按系统版本配置 `NSHostingController`
extension NSHostingController {
    func applyAdaptiveSceneBridging() {
        if #available(macOS 15.0, *) {
            sceneBridgingOptions = [.toolbars, .title]
        }
    }
}
