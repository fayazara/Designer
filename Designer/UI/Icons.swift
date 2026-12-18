import AppKit
import SwiftUI

// The app's icons are Hugeicons (https://hugeicons.com, MIT), compiled into custom symbols in
// Assets.xcassets/Hugeicons by Scripts/hugeicons.swift, so they scale with the font and take
// tints like SF Symbols. Code still names icons by their SF Symbol name; these helpers draw the
// Hugeicon that stands in for it (see `Hugeicons.symbols`), or the SF Symbol when there isn't one.

enum AppIcon {
    static func hugeicon(for name: String) -> String? { Hugeicons.symbols[name] }
}

extension Image {
    /// The app's icon for an SF Symbol name: its Hugeicon, or the SF Symbol.
    init(icon name: String) {
        if let hugeicon = AppIcon.hugeicon(for: name) { self.init(hugeicon) } else { self.init(systemName: name) }
    }
}

extension NSImage {
    /// The app's icon for an SF Symbol name: its Hugeicon, or the SF Symbol.
    convenience init?(icon name: String, accessibilityDescription: String? = nil) {
        if let hugeicon = AppIcon.hugeicon(for: name) {
            self.init(symbolName: hugeicon, bundle: .main, variableValue: 0)
            self.accessibilityDescription = accessibilityDescription
        } else {
            self.init(systemSymbolName: name, accessibilityDescription: accessibilityDescription)
        }
    }
}

// Built from Label's own image initialisers so menus and toolbars can still lift the image out.
extension Label where Title == Text, Icon == Image {
    init(_ titleKey: LocalizedStringKey, icon: String) {
        if let hugeicon = AppIcon.hugeicon(for: icon) { self.init(titleKey, image: hugeicon) } else { self.init(titleKey, systemImage: icon) }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, icon: String) {
        if let hugeicon = AppIcon.hugeicon(for: icon) { self.init(title, image: hugeicon) } else { self.init(title, systemImage: icon) }
    }
}
