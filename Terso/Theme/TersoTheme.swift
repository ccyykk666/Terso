import SwiftUI
import UIKit

enum TersoTheme {
    // MARK: - UIKit Adaptive Colors (Quiet Paper & Ink + Steel Teal)

    static let uiAccent = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 58/255, green: 196/255, blue: 216/255, alpha: 1) // #3AC4D8
            : UIColor(red: 44/255, green: 110/255, blue: 133/255, alpha: 1) // #2C6E85
    }

    /// Backwards-compatible alias used across existing views.
    static let uiCobalt = uiAccent

    static let uiAccentSoft = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 58/255, green: 196/255, blue: 216/255, alpha: 0.16)
            : UIColor(red: 44/255, green: 110/255, blue: 133/255, alpha: 0.12)
    }

    static let uiCobaltSoft = uiAccentSoft

    static let uiTargetPlaceholder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 58/255, green: 196/255, blue: 216/255, alpha: 0.36)
            : UIColor(red: 44/255, green: 110/255, blue: 133/255, alpha: 0.36)
    }

    static let uiSwapButtonBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 10/255, green: 10/255, blue: 10/255, alpha: 1)
            : UIColor(red: 242/255, green: 242/255, blue: 247/255, alpha: 1)
    }

    static let uiSwapButtonBorder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.10)
            : UIColor.separator
    }

    static let uiTagWarningText = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 255/255, green: 179/255, blue: 64/255, alpha: 1) // #FFB340
            : UIColor(red: 179/255, green: 75/255, blue: 18/255, alpha: 1)  // #B34B12
    }

    static let uiTagWarningFill = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 255/255, green: 159/255, blue: 10/255, alpha: 0.16)
            : UIColor(red: 217/255, green: 107/255, blue: 39/255, alpha: 0.12)
    }

    static let uiTagPositiveText = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 50/255, green: 215/255, blue: 75/255, alpha: 1)  // #32D74B
            : UIColor(red: 37/255, green: 115/255, blue: 71/255, alpha: 1)  // #257347
    }

    static let uiTagPositiveFill = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 50/255, green: 215/255, blue: 75/255, alpha: 0.16)
            : UIColor(red: 46/255, green: 125/255, blue: 79/255, alpha: 0.12)
    }

    static let uiOrderCardPaper = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 17/255, green: 18/255, blue: 20/255, alpha: 1)    // #111214
            : UIColor(red: 250/255, green: 249/255, blue: 246/255, alpha: 1) // #FAF9F6
    }

    static let uiEngineAppleAI = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 142/255, green: 125/255, blue: 255/255, alpha: 1)
            : UIColor(red: 110/255, green: 92/255, blue: 230/255, alpha: 1)
    }

    static let uiEngineSystem = uiTagPositiveText
    static let uiEngineCustom = uiAccent

    static let uiWarning = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 255/255, green: 159/255, blue: 10/255, alpha: 1)
            : UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 1)
    }

    static let uiDanger = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 255/255, green: 69/255, blue: 58/255, alpha: 1)
            : UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1)
    }

    static let uiFavoriteGold = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 255/255, green: 214/255, blue: 10/255, alpha: 1)
            : UIColor(red: 229/255, green: 160/255, blue: 0/255, alpha: 1)
    }

    static let uiPageBackground = UIColor.systemGroupedBackground
    static let uiCardSurface = UIColor.secondarySystemGroupedBackground
    static let uiNestedSurface = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 44/255, green: 44/255, blue: 46/255, alpha: 1)
            : UIColor(red: 245/255, green: 246/255, blue: 250/255, alpha: 1)
    }

    // MARK: - SwiftUI Adaptive Colors

    static let accent = Color(uiColor: uiAccent)
    static let cobalt = accent
    static let accentSoft = Color(uiColor: uiAccentSoft)
    static let cobaltSoft = accentSoft
    static let targetPlaceholder = Color(uiColor: uiTargetPlaceholder)
    static let swapButtonBackground = Color(uiColor: uiSwapButtonBackground)
    static let swapButtonBorder = Color(uiColor: uiSwapButtonBorder)
    static let tagWarningText = Color(uiColor: uiTagWarningText)
    static let tagWarningFill = Color(uiColor: uiTagWarningFill)
    static let tagPositiveText = Color(uiColor: uiTagPositiveText)
    static let tagPositiveFill = Color(uiColor: uiTagPositiveFill)
    static let orderCardPaper = Color(uiColor: uiOrderCardPaper)
    static let engineAppleAI = Color(uiColor: uiEngineAppleAI)
    static let engineSystem = Color(uiColor: uiEngineSystem)
    static let engineCustom = accent
    static let warning = Color(uiColor: uiWarning)
    static let danger = Color(uiColor: uiDanger)
    static let favoriteGold = Color(uiColor: uiFavoriteGold)
    static let pageBackground = Color(uiColor: uiPageBackground)
    static let cardSurface = Color(uiColor: uiCardSurface)
    static let nestedSurface = Color(uiColor: uiNestedSurface)

    // MARK: - Metrics

    static let horizontalPadding: CGFloat = 16
    static let mainCardRadius: CGFloat = 28
    static let groupCardRadius: CGFloat = 20
    static let nestedCardRadius: CGFloat = 16
}

/// Restrained, native tactile feedback helper reserved for meaningful UI moments.
@MainActor
enum TersoHaptics {
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func light() {
        lightGenerator.impactOccurred()
        lightGenerator.prepare()
    }

    static func medium() {
        mediumGenerator.impactOccurred()
        mediumGenerator.prepare()
    }

    static func selection() {
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    static func success() {
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }

    static func warning() {
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }

    static func error() {
        notificationGenerator.notificationOccurred(.error)
        notificationGenerator.prepare()
    }
}
