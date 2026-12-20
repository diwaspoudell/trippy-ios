import SwiftUI
import UIKit

/// Trippy's one accent colour, the same as AccentColor in the app's assets, for the widgets
/// and Live Activity (which have no asset catalog of their own).
extension Color {
    static let trippy = Color(uiColor: UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 0.31, green: 0.82, blue: 0.773, alpha: 1) : UIColor(red: 0.055, green: 0.486, blue: 0.482, alpha: 1)
    })
}
