#if os(iOS)
import SwiftUI

/// Apple Music 风格的彩色背景：取封面主色，几团大色块叠在一起做模糊，
/// 对应原项目的 `ColorfulBackground`（那边是 Metal shader，这里用 SwiftUI 渐变等价实现）。
struct AppleMusicStyleBackground: View {
    let colors: [Color]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Color.black
                ForEach(Array(colors.prefix(3).enumerated()), id: \.offset) { index, color in
                    Circle()
                        .fill(color)
                        .frame(width: max(w, h) * 1.25)
                        .blur(radius: 120)
                        .offset(offset(for: index, size: geo.size))
                        .opacity(0.9)
                }
                // 压暗，保证白色文字对比度
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.05),
                        Color.black.opacity(0.35),
                        Color.black.opacity(0.62),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .animation(.easeInOut(duration: 0.6), value: colors.map(\.description).joined())
        }
        .ignoresSafeArea()
    }

    private func offset(for index: Int, size: CGSize) -> CGSize {
        switch index {
        case 0: return CGSize(width: -size.width * 0.35, height: -size.height * 0.28)
        case 1: return CGSize(width: size.width * 0.40, height: -size.height * 0.05)
        default: return CGSize(width: 0, height: size.height * 0.38)
        }
    }
}
#endif
