import SwiftUI

@MainActor @Observable
final class CameraControls {
    @ObservationIgnored weak var scanner: CameraTranslateViewController?
    var available = false
    var capturing = false
    var torch = false
    var zoom = "1×"
    var downloadTitle: String?
    var downloading = false
}

private struct ScannerSurface: UIViewControllerRepresentable {
    let state: AppState
    let controls: CameraControls

    func makeUIViewController(context: Context) -> CameraTranslateViewController {
        let scanner = CameraTranslateViewController(appState: state)
        scanner.controls = controls
        controls.scanner = scanner
        return scanner
    }

    func updateUIViewController(_ scanner: CameraTranslateViewController, context: Context) {}
}

struct CameraScreen: View {
    @Bindable var state: AppState
    @State private var controls = CameraControls()
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        let compact = height == .compact
        let layout = compact ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout())
        layout {
            ScannerSurface(state: state, controls: controls)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    VStack {
                        if let title = controls.downloadTitle {
                            Button(controls.downloading ? "正在下载…" : title) {
                                controls.scanner?.liveDownloadPackTapped()
                            }.buttonStyle(.glass).disabled(controls.downloading)
                        }
                        if let message = state.toastMessage {
                            Text(message).font(.footnote).padding(10).glassEffect()
                        }
                    }.padding(.top)
                }
                .overlay(alignment: .bottom) { languages.padding(.bottom, 10) }
                .overlay(alignment: .topTrailing) {
                    Button(controls.zoom) { controls.scanner?.zoomToggleTapped() }
                        .buttonStyle(.glass).controlSize(.small).labelStyle(.titleOnly).disabled(!controls.available)
                        .accessibilityLabel("缩放 \(controls.zoom)")
                        .padding(12)
                }
            let actions = compact ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            actions {
                Button("相册", systemImage: "photo.on.rectangle") { controls.scanner?.albumTapped() }
                Spacer()
                Button {
                    controls.scanner?.shutterTapped()
                } label: {
                    Circle().fill(.white).frame(width: 56, height: 56).padding(5)
                        .overlay(Circle().stroke(.white, lineWidth: 3))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("拍照翻译")
                .disabled(!controls.available || controls.capturing)
                .opacity(controls.available && !controls.capturing ? 1 : 0.45)
                Spacer()
                Button(controls.torch ? "关闭手电筒" : "打开手电筒",
                       systemImage: controls.torch ? "flashlight.on.fill" : "flashlight.off.fill") {
                    controls.scanner?.flashTapped()
                }.disabled(!controls.available).tint(controls.torch ? .yellow : .white)
            }
            .buttonStyle(.glass).controlSize(.large).labelStyle(.iconOnly)
            .padding(compact ? .vertical : .horizontal, 16)
        }
        .padding(.bottom, 8)
        .background(.black).environment(\.colorScheme, .dark).tint(.white)
    }

    private var languages: some View {
        HStack {
            Menu(state.cameraSourceLanguage.shortName) {
                Picker("源语言", selection: $state.cameraSourceLanguage) {
                    ForEach(TranslationLanguage.sourceLanguages) { Text($0.displayName).tag($0) }
                }
            }
            Button("互换语言", systemImage: "arrow.left.arrow.right") { state.swapCameraLanguages() }
                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            Menu(state.cameraTargetLanguage.shortName) {
                Picker("目标语言", selection: $state.cameraTargetLanguage) {
                    ForEach(TranslationLanguage.concreteLanguages) { Text($0.displayName).tag($0) }
                }
            }
        }
        .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).glassEffect()
    }
}
