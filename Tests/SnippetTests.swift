import ApplicationServices
import SwiftUI
import XCTest
@testable import Capyko

private final class SnippetDefaults: UserDefaults, @unchecked Sendable {
    var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@MainActor
final class SnippetTests: XCTestCase {
    func testExactLiteralReplacementAtCaretAndUTF16() async throws {
        let snippet = Snippet(trigger: "(приветствие)", replacement: "Здравствуйте, как ваши дела?\n{имя} (приветствие)")
        let text = "👋 (ПРИВЕТСТВИЕ)"
        let match = try XCTUnwrap(Snippet.match(text, caret: text.utf16.count, in: [snippet]))
        XCTAssertEqual(match.range.location, 3)
        XCTAssertEqual(match.text, snippet.replacement)
        let editor = NSTextView()
        editor.string = text + "!"
        editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        SnippetController.expand(in: editor, snippets: [snippet])
        XCTAssertEqual(editor.string, "👋 " + snippet.replacement + "!")
    }

    func testRejectsOversizePartialSelectionAndDisabled() async {
        var item = Snippet(trigger: "(x)", replacement: "text")
        for text in ["(x", "(x) ", "(y)", String(repeating: "a", count: 67) + "(x)"] {
            XCTAssertNil(Snippet.match(text, caret: text.utf16.count, in: [item]))
        }
        let editor = NSTextView()
        editor.string = "(x)!"
        editor.setSelectedRange(NSRange(location: 3, length: 1))
        SnippetController.expand(in: editor, snippets: [item])
        XCTAssertEqual(editor.string, "(x)!")
        item.enabled = false
        XCTAssertNil(Snippet.match("(x)", caret: 3, in: [item]))
    }

    func testExternalAccessRejectsPasswordsUnknownAndSecureInput() async {
        for role in [kAXTextAreaRole, kAXTextFieldRole] {
            XCTAssertFalse(SnippetAccessibility.supported(role: role, subrole: kAXSecureTextFieldSubrole, secureInput: false))
            XCTAssertFalse(SnippetAccessibility.supported(role: role, subrole: "AXUnknown", secureInput: false))
            XCTAssertFalse(SnippetAccessibility.supported(role: role, subrole: nil, secureInput: true))
        }
        XCTAssertFalse(SnippetAccessibility.supported(role: nil, subrole: nil, secureInput: false))
        XCTAssertFalse(SnippetAccessibility.supported(role: kAXTextFieldRole, subrole: nil, secureInput: false))
        XCTAssertTrue(SnippetAccessibility.supported(role: kAXTextAreaRole, subrole: nil, secureInput: false))
        XCTAssertTrue(SnippetAccessibility.supported(role: kAXTextFieldRole, subrole: kAXSearchFieldSubrole, secureInput: false))
        let editor = NSTextView()
        editor.isFieldEditor = true
        XCTAssertFalse(SnippetController.eligible(editor))
        final class SecureField: NSSecureTextField, NSTextViewDelegate {}
        let password = SecureField()
        editor.delegate = password
        XCTAssertFalse(SnippetController.eligible(editor))
    }

    func testCreateEditDisableDuplicateDeleteAndReopen() async throws {
        let store = SnippetDefaults()
        let controller = SnippetController(store: store)
        XCTAssertFalse(controller.local)
        XCTAssertFalse(controller.external)
        controller.local = true
        let first = Snippet(trigger: " имя ", replacement: "Роман")
        try controller.save(first)
        let reopened = SnippetController(store: store)
        XCTAssertTrue(reopened.local)
        XCTAssertFalse(reopened.external)
        var saved = try XCTUnwrap(reopened.items.first)
        XCTAssertEqual(saved.trigger, "(имя)")
        saved.replacement = "Роман\n👋"
        saved.enabled = false
        try reopened.save(saved)
        XCTAssertThrowsError(try reopened.save(Snippet(trigger: "(Имя)", replacement: "Дубликат"))) {
            XCTAssertEqual($0 as? SnippetIssue, .duplicate)
        }
        for name in ["", "()", "((два))", "(не закрыта", "x y", String(repeating: "д", count: 65)] {
            XCTAssertNil(Snippet.canonical(name))
        }
        XCTAssertThrowsError(try reopened.save(Snippet(trigger: "test", replacement: " \n")))
        let final = SnippetController(store: store)
        XCTAssertEqual(final.items, [saved])
        try final.delete(saved)
        XCTAssertTrue(SnippetController(store: store).items.isEmpty)
    }

    func testCorruptStoreDoesNotOverwrite() async {
        let store = SnippetDefaults()
        let original = Data([0, 1, 2])
        store.set(original, forKey: "snippets.v1")
        let controller = SnippetController(store: store)
        XCTAssertTrue(controller.unavailable)
        XCTAssertThrowsError(try controller.save(.example))
        XCTAssertEqual(store.object(forKey: "snippets.v1") as? Data, original)
    }
}
