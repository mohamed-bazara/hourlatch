@preconcurrency import ApplicationServices
import Foundation

/// An `AXUIElement` that may be handed to the Accessibility worker queue.
/// AX elements are immutable references to remote UI objects; the AX client API can be called
/// from any thread. We never write attributes (in particular never `AXEnhancedUserInterface`
/// or `AXManualAccessibility`).
struct AXElementRef: @unchecked Sendable, Hashable {
    let element: AXUIElement

    static func == (lhs: AXElementRef, rhs: AXElementRef) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

/// Attribute, role and subrole names used by the readers.
enum AXName {
    static let focusedWindow = kAXFocusedWindowAttribute as String
    static let focusedUIElement = kAXFocusedUIElementAttribute as String
    static let windows = kAXWindowsAttribute as String
    static let title = kAXTitleAttribute as String
    static let document = kAXDocumentAttribute as String
    static let role = kAXRoleAttribute as String
    static let subrole = kAXSubroleAttribute as String
    static let description = kAXDescriptionAttribute as String
    static let help = kAXHelpAttribute as String
    static let value = kAXValueAttribute as String
    static let children = kAXChildrenAttribute as String
    static let url = "AXURL"

    static let secureTextFieldSubrole = kAXSecureTextFieldSubrole as String
    static let webAreaRole = "AXWebArea"
    static let toolbarRole = kAXToolbarRole as String
    static let buttonRole = kAXButtonRole as String
    static let menuButtonRole = kAXMenuButtonRole as String
    static let popUpButtonRole = kAXPopUpButtonRole as String
    static let staticTextRole = kAXStaticTextRole as String
}

extension AXUIElement {
    /// Reads one attribute. Returns the raw value and the AX error code.
    func copyValue(_ attribute: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(self, attribute as CFString, &value)
        return (error == .success ? value : nil, error)
    }

    /// String attribute, nil when missing or empty.
    func string(_ attribute: String) -> String? {
        AXValueCast.string(copyValue(attribute).value)
    }

    /// Child element attribute (e.g. focused window).
    func element(_ attribute: String) -> AXUIElement? {
        AXValueCast.element(copyValue(attribute).value)
    }

    /// Up to `limit` children (or other element-array attribute) in a single round trip.
    func elements(_ attribute: String = AXName.children, limit: Int) -> [AXUIElement] {
        guard limit > 0 else { return [] }
        var values: CFArray?
        let error = AXUIElementCopyAttributeValues(self, attribute as CFString, 0, limit, &values)
        guard error == .success, let array = values as? [AnyObject] else { return [] }
        return array.compactMap { AXValueCast.element($0) }
    }

    /// Several attributes in one round trip. Missing attributes come back as nil.
    func values(_ attributes: [String]) -> (values: [CFTypeRef?], error: AXError) {
        var result: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            self, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &result
        )
        guard error == .success, let array = result as? [AnyObject], array.count == attributes.count else {
            return (Array(repeating: nil, count: attributes.count), error)
        }
        return (array.map { $0 as CFTypeRef }, error)
    }
}

/// Type-checked conversions of AX attribute values.
enum AXValueCast {
    static func string(_ value: CFTypeRef?) -> String? {
        guard let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        let string = (value as! CFString) as String
        return string.isEmpty ? nil : string
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// AXURL / AXDocument values may be a CFURL or a string.
    static func urlString(_ value: CFTypeRef?) -> String? {
        guard let value else { return nil }
        if CFGetTypeID(value) == CFURLGetTypeID() {
            let string = ((value as! CFURL) as URL).absoluteString
            return string.isEmpty ? nil : string
        }
        return string(value)
    }
}
