import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Bound every operation to the originating application and text element. Never fall back to
/// reading the whole value, changing the pasteboard, simulating keys or replacing the document.
@MainActor
enum SnippetAccessibility {
    static func supported(role: String?, subrole: String?, secureInput: Bool) -> Bool {
        guard !secureInput else { return false }
        // Plain text areas have no subrole. A generic single-line field may conceal credentials.
        return (role == kAXTextAreaRole && subrole == nil)
            || (role == kAXTextFieldRole && subrole == kAXSearchFieldSubrole)
    }

    static func expand(in pid: pid_t, snippets: [Snippet]) {
        guard pid > 0, pid != getpid(), AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let field = focused(app) else { return }
        AXUIElementSetMessagingTimeout(field, 0.08)
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == pid else { return }

        func safe() -> Bool {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !IsSecureEventInputEnabled(), let current = focused(app), CFEqual(current, field),
                  value(field, kAXEnabledAttribute) as? Bool == true,
                  value(field, kAXFocusedAttribute) as? Bool == true else { return false }
            var subrole: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
            guard status == .attributeUnsupported || status == .noValue
                    || (status == .success && subrole is String) else { return false }
            return supported(role: value(field, kAXRoleAttribute) as? String,
                             subrole: subrole as? String, secureInput: IsSecureEventInputEnabled())
        }

        guard safe(), writable(field, kAXSelectedTextRangeAttribute), writable(field, kAXSelectedTextAttribute),
              let caret = selection(field), caret.length == 0, caret.location >= 3 else { return }
        let count = min(caret.location, Snippet.lookBehind)
        let range = NSRange(location: caret.location - count, length: count)
        guard let suffix = string(field, range), suffix.utf16.count == count,
              let match = Snippet.match(suffix, caret: caret.location, in: snippets),
              safe(), selection(field) == caret, select(field, match.range) else { return }

        // AX selection and insertion are separate operations. Revalidate the exact field and
        // range. On rejection restore only our own unchanged selection, never somebody else's.
        guard safe(), selection(field) == match.range,
              let token = string(field, match.range), token.utf16.elementsEqual(suffix.utf16.suffix(match.range.length)),
              !IsSecureEventInputEnabled(),
              AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString,
                                           match.text as CFString) == .success else {
            if safe(), selection(field) == match.range { _ = select(field, caret) }
            return
        }
    }

    private static func focused(_ app: AXUIElement) -> AXUIElement? {
        guard let result = value(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    private static func value(_ field: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, key as CFString, &result) == .success else { return nil }
        return result
    }

    private static func writable(_ field: AXUIElement, _ key: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(field, key as CFString, &result) == .success && result.boolValue
    }

    private static func selection(_ field: AXUIElement) -> NSRange? {
        var range = CFRange()
        guard let result = value(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(result) == AXValueGetTypeID(),
              AXValueGetValue(result as! AXValue, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func encoded(_ range: NSRange) -> AXValue? {
        var raw = CFRange(location: range.location, length: range.length)
        return AXValueCreate(.cfRange, &raw)
    }

    private static func select(_ field: AXUIElement, _ range: NSRange) -> Bool {
        guard let encoded = encoded(range) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, encoded) == .success
    }

    private static func string(_ field: AXUIElement, _ range: NSRange) -> String? {
        var result: CFTypeRef?
        guard let request = encoded(range), AXUIElementCopyParameterizedAttributeValue(
            field, kAXStringForRangeParameterizedAttribute as CFString, request, &result
        ) == .success else { return nil }
        return result as? String
    }
}
