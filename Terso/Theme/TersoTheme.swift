import SwiftUI
import UIKit

enum TersoTheme {
    // MARK: - UIKit Adaptive Colors

    static let uiCobalt = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 94/255, green: 144/255, blue: 224/255, alpha: 1) // #5E90E0
            : UIColor(red: 46/255, green: 95/255, blue: 168/255, alpha: 1)  // #2E5FA8
    }

    static let uiCobaltSoft = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 94/255, green: 144/255, blue: 224/255, alpha: 0.18)
            : UIColor(red: 46/255, green: 95/255, blue: 168/255, alpha: 0.11)
    }

    static let uiEngineAppleAI = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 142/255, green: 125/255, blue: 255/255, alpha: 1)
            : UIColor(red: 110/255, green: 92/255, blue: 230/255, alpha: 1)
    }

    static let uiEngineSystem = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 1)
            : UIColor(red: 30/255, green: 142/255, blue: 90/255, alpha: 1)
    }

    static let uiEngineCustom = uiCobalt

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

    static let cobalt = Color(uiColor: uiCobalt)
    static let cobaltSoft = Color(uiColor: uiCobaltSoft)
    static let engineAppleAI = Color(uiColor: uiEngineAppleAI)
    static let engineSystem = Color(uiColor: uiEngineSystem)
    static let engineCustom = cobalt
    static let warning = Color(uiColor: uiWarning)
    static let danger = Color(uiColor: uiDanger)
    static let favoriteGold = Color(uiColor: uiFavoriteGold)
    static let pageBackground = Color(uiColor: uiPageBackground)
    static let cardSurface = Color(uiColor: uiCardSurface)
    static let nestedSurface = Color(uiColor: uiNestedSurface)

    // MARK: - Metrics

    static let horizontalPadding: CGFloat = 16
    static let mainCardRadius: CGFloat = 24
    static let groupCardRadius: CGFloat = 20
    static let nestedCardRadius: CGFloat = 16
}
