import AVFoundation
import SwiftUI
import UIKit

/// Full-screen high-contrast paper order card designed to show directly to restaurant staff.
/// Displays large original dish names, quantities, polite opening phrase, and slow clear speech playback.
final class StaffOrderCardViewController: UIViewController {
    private let appState: AppState
    private let dishes: [MenuDishItem]
    private let quantities: [UUID: Int]
    private let originalLanguage: TranslationLanguage
    private let originalCurrencyCode: String?
    private let targetCurrencyCode: String
    private var previousBrightness: CGFloat?

    init(
        appState: AppState,
        dishes: [MenuDishItem],
        quantities: [UUID: Int],
        originalLanguage: TranslationLanguage,
        originalCurrencyCode: String?,
        targetCurrencyCode: String
    ) {
        self.appState = appState
        self.dishes = dishes
        self.quantities = quantities
        self.originalLanguage = originalLanguage
        self.originalCurrencyCode = originalCurrencyCode
        self.targetCurrencyCode = targetCurrencyCode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TersoTheme.uiOrderCardPaper

        let host = UIHostingController(rootView: StaffOrderCardView(
            appState: appState,
            dishes: dishes,
            quantities: quantities,
            originalLanguage: originalLanguage,
            originalCurrencyCode: originalCurrencyCode,
            targetCurrencyCode: targetCurrencyCode,
            onClose: { [weak self] in
                self?.appState.speechSynthesizer.stop()
                self?.dismiss(animated: true)
            }
        ))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let screen = view.window?.windowScene?.screen {
            previousBrightness = screen.brightness
            if screen.brightness < 0.80 {
                screen.brightness = 0.80
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appState.speechSynthesizer.stop()
        if let prev = previousBrightness, let screen = view.window?.windowScene?.screen {
            screen.brightness = prev
        }
    }
}

private struct StaffOrderCardView: View {
    @Bindable var appState: AppState
    let dishes: [MenuDishItem]
    let quantities: [UUID: Int]
    let originalLanguage: TranslationLanguage
    let originalCurrencyCode: String?
    let targetCurrencyCode: String
    let onClose: () -> Void

    private var totalPortions: Int {
        dishes.reduce(0) { $0 + (quantities[$1.id] ?? 1) }
    }

    private var totalOriginalPrice: Double {
        dishes.reduce(0) { acc, dish in
            acc + (dish.originalPrice ?? 0) * Double(quantities[dish.id] ?? 1)
        }
    }

    private var speakAllText: String {
        var parts: [String] = []
        if let opening = originalLanguage.staffOrderOpeningPhrase {
            parts.append(opening)
        }
        for dish in dishes {
            let count = quantities[dish.id] ?? 1
            parts.append("\(dish.originalName) \(count)")
        }
        return parts.joined(separator: "。 ")
    }

    var body: some View {
        let isSpeakingAll = appState.speechSynthesizer.speakingIdentifier == "staff.all"
        let origInfo = originalCurrencyCode.map { CurrencyInfo.info(for: $0) }
        let targetInfo = CurrencyInfo.info(for: targetCurrencyCode)
        let convertedTotal: Double? = {
            guard let origCode = originalCurrencyCode, totalOriginalPrice > 0, let rates = appState.exchangeRates else {
                return nil
            }
            return rates.convert(amount: totalOriginalPrice, from: origCode, to: targetInfo.code)
        }()

        VStack(spacing: 0) {
            // Top bar
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color(uiColor: .secondarySystemFill)))
                }
                .accessibilityLabel("关闭")

                Spacer()

                Button {
                    appState.speechSynthesizer.toggleSpeak(
                        speakAllText,
                        language: originalLanguage,
                        identifier: "staff.all",
                        rate: AVSpeechUtteranceDefaultSpeechRate * 0.90
                    )
                } label: {
                    Label(isSpeakingAll ? "停止" : "朗读全部", systemImage: isSpeakingAll ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(TersoTheme.accent)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .background(Capsule().fill(TersoTheme.accentSoft))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let opening = originalLanguage.staffOrderOpeningPhrase {
                        Text(opening)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(TersoTheme.accent)
                            .padding(.horizontal, 24)
                            .padding(.top, 8)
                            .padding(.bottom, 16)
                        Divider()
                            .padding(.horizontal, 24)
                    }

                    ForEach(dishes) { dish in
                        let qty = quantities[dish.id] ?? 1
                        let speakID = "staff.\(dish.id.uuidString)"
                        let isSpeaking = appState.speechSynthesizer.speakingIdentifier == speakID

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(dish.originalName)
                                    .font(.system(size: 26, weight: .bold))
                                    .foregroundStyle(.primary)
                                Text(dish.translatedName)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text("×\(qty)")
                                .font(.system(size: 22, weight: .bold).monospacedDigit())
                                .foregroundStyle(TersoTheme.accent)

                            Button {
                                appState.speechSynthesizer.toggleSpeak(
                                    dish.originalName,
                                    language: originalLanguage,
                                    identifier: speakID,
                                    rate: AVSpeechUtteranceDefaultSpeechRate * 0.90
                                )
                            } label: {
                                Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2")
                                    .font(.system(size: 18))
                                    .foregroundStyle(TersoTheme.accent)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("朗读")
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 18)

                        Divider()
                            .padding(.horizontal, 24)
                    }
                }
            }

            Divider()

            // Footer total bar
            HStack(alignment: .firstTextBaseline) {
                Text("共 \(totalPortions) 份")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                if let origInfo, totalOriginalPrice > 0 {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(origInfo.format(totalOriginalPrice))
                            .font(.system(size: 22, weight: .bold).monospacedDigit())
                            .foregroundStyle(.primary)
                        if let converted = convertedTotal, origInfo.code != targetInfo.code {
                            Text("≈ \(targetInfo.format(converted))")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
        .background(TersoTheme.orderCardPaper.ignoresSafeArea())
    }
}
