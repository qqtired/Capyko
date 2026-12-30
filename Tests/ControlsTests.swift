import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Capyko

private final class ShortcutDefaults: UserDefaults, @unchecked Sendable {
    var storage: [String: Any] = [:]
    override func array(forKey key: String) -> [Any]? { storage[key] as? [Any] }
    override func set(_ value: Any?, forKey key: String) { storage[key] = value }
}

@MainActor
final class FakeShortcuts: ShortcutRegistering {
    var onPress: ((HotAction) -> Void)?
    var blocked: [ShortcutKey] = []
    var registered: [HotAction: ShortcutKey] = [:]
    var attempts = 0

    func register(_ key: ShortcutKey, for action: HotAction) throws(ShortcutError) {
        attempts += 1
        guard !blocked.contains(key), !registered.values.contains(key) else { throw .occupied }
        registered[action] = key
    }

    func unregister(_ action: HotAction) { registered[action] = nil }
    func stop() { registered.removeAll() }
}

@MainActor
final class ControlsTests: XCTestCase {
    func testAlternatePanelShortcutIsIndependentAndCanBeCleared() async throws {
        let fake = FakeShortcuts(), defaults = ShortcutDefaults()
        let center = ShortcutCenter(defaults: defaults, registrar: fake)
        let primary = ShortcutKey(kVK_ANSI_Z, .option)
        let secondary = ShortcutKey(kVK_ANSI_Z, [.control, .option])
        center.start()
        defer { center.stop() }
        try center.assign(primary, to: .shelf)
        try center.assign(secondary, to: .alternateShelf)
        XCTAssertEqual(fake.registered[.shelf], primary)
        XCTAssertEqual(fake.registered[.alternateShelf], secondary)
        XCTAssertThrowsError(try center.assign(primary, to: .alternateShelf))
        XCTAssertEqual(fake.registered[.alternateShelf], secondary)
        center.stop()
        let restored = ShortcutCenter(defaults: defaults, registrar: fake)
        restored.start()
        defer { restored.stop() }
        XCTAssertEqual(restored.label(.shelf), "⌥Z")
        XCTAssertEqual(restored.label(.alternateShelf), "⌃⌥Z")
        try restored.assign(nil, to: .alternateShelf)
        XCTAssertFalse(restored.isActive(.alternateShelf))
        XCTAssertEqual(fake.registered[.shelf], primary)
    }

    private let shelf = ShortcutKey(kVK_ANSI_V, [.shift, .command])
    private let fallback = ShortcutKey.shelfFallback

    func testStartAndStopAreIdempotent() async {
        let fake = FakeShortcuts()
        let center = ShortcutCenter(defaults: ShortcutDefaults(), registrar: fake)
        var actions: [HotAction] = []
        center.onPress = { actions.append($0) }
        center.start()
        center.start()
        XCTAssertEqual(fake.attempts, 3)
        XCTAssertEqual(center.label(.shelf), "⇧⌘V")
        XCTAssertEqual(center.label(.stack), "⇧⌘C")
        XCTAssertEqual(center.label(.nextStack), "⌃⌥⌘N")
        XCTAssertEqual(shelf.carbonFlags, UInt32(shiftKey | cmdKey))
        XCTAssertFalse(center.isConfigured(.nextBoard))
        fake.onPress?(.stack)
        center.stop()
        center.stop()
        fake.onPress?(.shelf)
        XCTAssertEqual(actions, [.stack])
        XCTAssertTrue(fake.registered.isEmpty)
        XCTAssertFalse(center.isActive(.shelf))
    }

    func testTemporaryFallbackDoesNotOverwriteChoice() async {
        let defaults = ShortcutDefaults()
        let fake = FakeShortcuts()
        fake.blocked = [shelf]
        let center = ShortcutCenter(defaults: defaults, registrar: fake)
        center.start()
        XCTAssertEqual(center.label(.shelf), "⌥⇧⌘V")
        XCTAssertTrue(center.isActive(.shelf))
        XCTAssertTrue(center.shelfNotice?.contains("⌥⇧⌘V") == true)
        XCTAssertNil(center.unavailable[.shelf])
        XCTAssertTrue(defaults.storage.isEmpty)
        center.stop()
        fake.blocked = []
        let reopened = ShortcutCenter(defaults: defaults, registrar: fake)
        reopened.start()
        XCTAssertEqual(fake.registered[.shelf], shelf)
        XCTAssertNil(reopened.shelfNotice)
    }

    func testRetryWhenBothShelfKeysWereOccupied() async {
        let fake = FakeShortcuts()
        fake.blocked = [shelf, fallback]
        let center = ShortcutCenter(defaults: ShortcutDefaults(), registrar: fake)
        center.start()
        XCTAssertNotNil(center.unavailable[.shelf])
        XCTAssertFalse(center.isActive(.shelf))
        XCTAssertTrue(center.isActive(.stack))
        fake.blocked = [shelf]
        center.retry(.shelf)
        XCTAssertNil(center.unavailable[.shelf])
        XCTAssertEqual(fake.registered[.shelf], fallback)
        fake.blocked = []
        center.retry(.shelf)
        XCTAssertEqual(fake.registered[.shelf], shelf)
        XCTAssertNil(center.shelfNotice)
    }

    func testExplicitAssignmentWinsOverFallbackAndClearingSurvivesRestart() async throws {
        let defaults = ShortcutDefaults()
        let fake = FakeShortcuts()
        let center = ShortcutCenter(defaults: defaults, registrar: fake)
        center.start()
        try center.assign(fallback, to: .nextBoard)
        center.beginRecording(.stack)
        center.record(.init(kVK_Delete, []))
        center.stop()
        fake.blocked = [shelf]
        let reopened = ShortcutCenter(defaults: defaults, registrar: fake)
        reopened.start()
        XCTAssertFalse(reopened.isActive(.shelf))
        XCTAssertEqual(fake.registered[.nextBoard], fallback)
        XCTAssertFalse(reopened.isConfigured(.stack))
        XCTAssertNil(fake.registered[.stack])
    }

    func testRecorderHandlesExistingBindingsAndFailedReplacement() async {
        let defaults = ShortcutDefaults()
        let fake = FakeShortcuts()
        fake.blocked = [fallback]
        let center = ShortcutCenter(defaults: defaults, registrar: fake)
        var pressed: [HotAction] = []
        center.onPress = { pressed.append($0) }
        center.start()
        center.beginRecording(.shelf)
        fake.onPress?(.stack)
        XCTAssertEqual(center.recordingError, .duplicate(.stack))
        XCTAssertTrue(pressed.isEmpty)
        center.record(fallback)
        XCTAssertEqual(center.recordingError, .occupied)
        XCTAssertEqual(fake.registered[.shelf], shelf)
        XCTAssertTrue(defaults.storage.isEmpty)
        center.record(.init(kVK_Escape, []))
        XCTAssertNil(center.recording)
        fake.onPress?(.shelf)
        XCTAssertEqual(pressed, [.shelf])
        center.beginRecording(.shelf)
        XCTAssertFalse(center.record(.init(kVK_Tab, [])))
        XCTAssertNil(center.recording)
        center.beginRecording(.shelf)
        center.record(.init(kVK_ANSI_8, [.option, .command, .capsLock]))
        XCTAssertEqual(center.label(.shelf), "⌥⌘8")
        XCTAssertNil(center.recording)
    }

    func testEditingShortcutsNeverReachRegistrarEvenFromPreferences() async {
        let defaults = ShortcutDefaults()
        defaults.storage["shortcut.latest"] = [kVK_ANSI_C, Int(NSEvent.ModifierFlags.control.rawValue)]
        let fake = FakeShortcuts()
        let center = ShortcutCenter(defaults: defaults, registrar: fake)
        center.start()
        XCTAssertFalse(center.isActive(.latest))
        center.beginRecording(.plain)
        for code in [kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_A, kVK_ANSI_Z] {
            for flag: NSEvent.ModifierFlags in [.command, .control] {
                center.record(.init(code, flag))
                XCTAssertEqual(center.recordingError, .reserved)
            }
        }
        center.record(.init(kVK_ANSI_K, [.shift]))
        XCTAssertEqual(center.recordingError, .missingModifier)
        center.record(.init(999, [.command]))
        XCTAssertEqual(center.recordingError, .unsupported)
        XCTAssertEqual(fake.attempts, 3)
        XCTAssertFalse(center.isActive(.plain))
    }
}

extension ControlsTests {
    func testWelcomeRebindingKeepsTheExistingKeyOnConflictAndPersistsRetry() async throws {
        let system = FakeShortcuts(), store = ShortcutDefaults()
        let center = ShortcutCenter(defaults: store, registrar: system)
        let x = ShortcutKey(kVK_ANSI_X, .option)
        let z = ShortcutKey(kVK_ANSI_Z, .option)
        let replacement = ShortcutKey(kVK_ANSI_B, [.command, .option])
        system.blocked = [z]
        center.start()
        try center.assign(x, to: .shelf)
        center.beginRecording(.shelf)
        XCTAssertTrue(center.record(z))
        XCTAssertEqual(center.recordingError, .occupied)
        XCTAssertEqual(system.registered[.shelf], x)
        XCTAssertTrue(center.record(.init(kVK_Escape, [])))
        XCTAssertNil(center.recording)
        XCTAssertEqual(center.label(.shelf), "⌥X")
        center.beginRecording(.shelf)
        XCTAssertTrue(center.record(replacement))
        XCTAssertNil(center.recordingError)
        XCTAssertNil(center.recording)
        center.stop()
        let reopened = ShortcutCenter(defaults: store, registrar: system)
        reopened.start()
        defer { reopened.stop() }
        XCTAssertEqual(system.registered[.shelf], replacement)
    }
}
