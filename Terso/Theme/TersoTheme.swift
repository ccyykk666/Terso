import SwiftUI
import UIKit

enum TersoTheme {
    // Primary Cobalt Indigo (#1B6EF3 light / #4B91FF dark)
    static let cobalt = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 75/255, green: 145/255, blue: 255/255, alpha: 1)
                : UIColor(red: 27/255, green: 110/255, blue: 243/255, alpha: 1)
        }
    )

    static let cobaltSoft = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 75/255, green: 145/255, blue: 255/255, alpha: 0.18)
                : UIColor(red: 27/255, green: 110/255, blue: 243/255, alpha: 0.12)
        }
    )

    // Engine Status Dots
    static let engineAppleAI = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 142/255, green: 125/255, blue: 255/255, alpha: 1)
                : UIColor(red: 110/255, green: 92/255, blue: 230/255, alpha: 1)
        }
    )

    static let engineSystem = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 1)
                : UIColor(red: 30/255, green: 142/255, blue: 90/255, alpha: 1)
        }
    )

    static let engineCustom = cobalt

    static let warning = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 255/255, green: 159/255, blue: 10/255, alpha: 1)
                : UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 1)
        }
    )

    static let danger = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 255/255, green: 69/255, blue: 58/255, alpha: 1)
                : UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1)
        }
    )

    static let favoriteGold = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 255/255, green: 214/255, blue: 10/255, alpha: 1)
                : UIColor(red: 229/255, green: 160/255, blue: 0/255, alpha: 1)
        }
    )

    static let pageBackground = Color(.systemGroupedBackground)
    static let cardSurface = Color(.secondarySystemGroupedBackground)
    static let nestedSurface = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 44/255, green: 44/255, blue: 46/255, alpha: 1)
                : UIColor(red: 245/255, green: 246/255, blue: 250/255, alpha: 1)
        }
    )

    static let horizontalPadding: CGFloat = 16
    static let mainCardRadius: CGFloat = 26
    static let groupCardRadius: CGFloat = 22
    static let nestedCardRadius: CGFloat = 18
}
