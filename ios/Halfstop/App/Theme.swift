import SwiftUI

/// Black camera surfaces, white type, and one warm yellow that marks what is active or right.
enum Theme {
    static let background = Color.black
    static let accent = Color(red: 0.961, green: 0.812, blue: 0.227)        // #F5CF3A
    /// Pale accent for guides that are not yet lined up.
    static let accentPale = Color(red: 0.961, green: 0.812, blue: 0.227).opacity(0.55)
    /// Fill behind an active circular control.
    static let accentFill = Color(red: 0.961, green: 0.812, blue: 0.227).opacity(0.2)
    /// Fill behind an inactive circular control.
    static let control = Color(white: 0.16)
    static let raised = Color(white: 0.12)
    static let paper = Color.white
    static let mist = Color(white: 0.6)
}
