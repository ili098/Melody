#if os(iOS)
import SwiftUI

/// 「设置 → 播放诊断」：把当前播放链路一次性摊开，复制发给开发者即可定位。
struct PlaybackDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "正在收集…" : text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle("播放诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Platform.copyToPasteboard(string: text)
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(text.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("复制的是一段纯文本，不含账号信息。播放不了时把它整段发出来即可。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
            }
        }
        .onAppear {
            text = PlaybackDiagnosticsExport.makeReport()
        }
    }
}
#endif
