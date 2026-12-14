import SwiftUI

/// Colours used by the app itself (the system accent colour stays for buttons and switches).
enum Theme {
    /// "Selected": a quiet light grey instead of the loud system blue.
    static let selection = Color(white: 0.72)
    /// Background of a selected row.
    static let selectionFill = Color(white: 0.72).opacity(0.20)
}
