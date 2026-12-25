import SwiftUI

@MainActor @Observable
final class PhotoControls {
    var hidden = false
    var original = false
    var showingAI = false
    var translating = false
    var needsPack = false
    var downloading = false
    var packTitle = "下载离线语言包"
    var progress: String?
}

struct PhotoActions: View {
    let controls: PhotoControls
    let state: AppState
    let compare: () -> Void
    let translate: () -> Void
    let menu: () -> Void
    let download: () -> Void

    var body: some View {
        if !controls.hidden {
            VStack(spacing: 12) {
                if let message = state.toastMessage {
                    Text(message).font(.footnote).padding(10).glassEffect()
                }
                if let progress = controls.progress {
                    HStack { ProgressView(); Text(progress) }.padding(10).glassEffect()
                } else if controls.needsPack {
                    Button(controls.downloading ? "下载中…" : controls.packTitle, action: download)
                        .disabled(controls.downloading)
                }
                ViewThatFits(in: .horizontal) {
                    buttons.fixedSize(horizontal: true, vertical: false)
                    buttons.labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.glass).controlSize(.large)
        }
    }

    private var buttons: some View {
        HStack {
            Button(controls.original ? "译文" : "原图", systemImage: "eye", action: compare)
            Button(controls.translating ? "停止" : (controls.showingAI ? "AI 译文" : "AI 翻译"),
                   systemImage: controls.translating ? "stop.fill" : "sparkles", action: translate)
                .accessibilityIdentifier("terso.cameraAITranslateButton")
            Button("菜单识别", systemImage: "menucard", action: menu)
                .accessibilityIdentifier("terso.cameraAnalyzeMenuButton")
        }.font(.subheadline.weight(.semibold))
    }
}
