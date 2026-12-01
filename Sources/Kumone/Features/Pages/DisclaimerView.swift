import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - 免责声明固定文案

/// 免责声明文案集中存放，供「首次启动弹窗」「设置-详情页」复用，保证文字一致。
enum DisclaimerContent {
    static let title = "使用免责声明"
    /// @AppStorage key：记录用户是否已同意（Bool，不用枚举）。
    static let acceptedKey = "wellmusic.disclaimerAccepted"

    static let intro = "欢迎使用 Kumone。"
    static let leadIn = "使用本软件前，请仔细阅读以下声明："

    /// 前 5 条：启动弹窗与设置详情页共用。
    static let commonItems: [String] = [
        "本软件仅供个人学习、研究与交流使用，请勿用于任何商业用途。",
        "本软件所展示的音乐内容均来自第三方平台或用户本地资源，版权归原权利人所有。",
        "请您在使用过程中遵守相关法律法规及各音乐平台服务条款，合法获取与使用音乐资源。",
        "因不当使用本软件而产生的任何版权纠纷、账号封禁或其他法律责任，均由使用者自行承担，与本软件开发者无关。",
        "本软件按「现状」提供，不保证服务不中断、不保证内容永久可用。",
    ]

    /// 启动弹窗的完整 6 条（第 6 条保持不变）。
    static let launchItems: [String] = commonItems + [
        "继续使用即表示您已充分理解并同意上述全部条款。"
    ]

    /// 设置详情页的完整 6 条（第 6 条替换为版权规避条款；该页无同意/不同意按钮）。
    static let detailItems: [String] = commonItems + [
        "本软件仅提供技术聚合服务，不存储、不上传任何音乐资源；所有音乐内容均来自第三方平台或用户本地，如涉及版权问题，请联系相关平台或权利人，开发者不承担连带责任。"
    ]

    /// 启动弹窗正文（原生 alert message，纯文本，居中）。
    static var launchMessage: String {
        var s = intro + "\n" + leadIn + "\n"
        s += launchItems.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return s
    }
}

// MARK: - 免责声明详情页（设置入口 push 进入，纯文字展示，无任何按钮/图标）

struct DisclaimerDetailView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(DisclaimerContent.intro)
                    .font(.headline)
                Text(DisclaimerContent.leadIn)
                ForEach(Array(DisclaimerContent.detailItems.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(index + 1).")
                            .fontWeight(.bold)
                        Text(item)
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        #if os(iOS)
        .background(Color(.systemGroupedBackground))
        #endif
        .navigationTitle(DisclaimerContent.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 首次启动免责声明弹窗（iOS 原生 alert 样式，仅 iOS）

#if os(iOS)
struct DisclaimerModalView: View {
    @AppStorage(DisclaimerContent.acceptedKey) private var accepted: Bool = false
    @State private var secondsRemaining = 10
    private let totalSeconds = 10
    @State private var timer: Timer?

    private var countdownFinished: Bool { secondsRemaining <= 0 }

    private var agreeButtonTitle: String {
        countdownFinished ? "同意并继续" : "同意并继续 (\(secondsRemaining)s)"
    }

    var body: some View {
        ZStack {
            // 全屏毛玻璃遮罩背景
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Spacer(minLength: 0)

                // 顶部：盾牌图标 + 标题
                VStack(spacing: 12) {
                    Image(systemName: "shield.checkmark")
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    Text(DisclaimerContent.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.primary)
                }

                // 中间：圆角卡片，条款左对齐、可滚动（Beans Music 风格）
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(DisclaimerContent.intro)
                            .fontWeight(.semibold)
                        Text(DisclaimerContent.leadIn)
                        ForEach(Array(DisclaimerContent.launchItems.enumerated()), id: \.offset) { index, item in
                            Text("\(index + 1). \(item)")
                        }
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineSpacing(4)
                    .multilineTextAlignment(.leading)
                    .padding(18)
                }
                .frame(maxHeight: UIScreen.main.bounds.height * 0.42)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .fill(.ultraThinMaterial.opacity(0.9))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(0.25), lineWidth: 1)
                )
                .padding(.horizontal, 24)

                Spacer(minLength: 0)

                // 底部：两个通栏按钮纵向堆叠
                VStack(spacing: 12) {
                    Button {
                        accepted = true
                    } label: {
                        Text(agreeButtonTitle)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background {
                                Group {
                                    if countdownFinished {
                                        Theme.accentGradient
                                    } else {
                                        Color.gray.opacity(0.4)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(!countdownFinished)
                    .opacity(countdownFinished ? 1 : 0.5)

                    Button {
                        // 不同意：直接退出应用
                        exit(0)
                    } label: {
                        Text("不同意")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
        }
        .onAppear { startTimer() }
        .onDisappear { timer?.invalidate() }
    }

    private func startTimer() {
        timer?.invalidate()
        secondsRemaining = totalSeconds
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            if secondsRemaining > 0 {
                secondsRemaining -= 1
            }
            if secondsRemaining <= 0 {
                t.invalidate()
                timer = nil
            }
        }
    }
}
#endif
