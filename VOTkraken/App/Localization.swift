import Foundation
import SwiftUI

/// Text in the user's language, for places that need a `String`. The Spanish text is the key.
func tr(_ key: String.LocalizationValue) -> String { String(localized: key) }

/// Translates a title that lives in a variable.
func tr(title: String) -> String { String(localized: String.LocalizationValue(title)) }

extension Text {
    /// Translates a title that lives in a variable, such as the raw value of an enum.
    init(title: String) { self.init(LocalizedStringKey(title)) }
}
