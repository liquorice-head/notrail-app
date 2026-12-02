import XCTest

extension XCUIElement {
    /// Prime the Simulator transition from software to hardware input without
    /// editing the document. Real keyboard navigation is verified separately.
    @MainActor func typeHardwareKey(_ key: String, modifierFlags: XCUIElement.KeyModifierFlags = []) {
        typeKey(XCUIKeyboardKey.shift.rawValue, modifierFlags: [])
        typeKey(key, modifierFlags: modifierFlags)
    }
}
