import AppIntents
import XCTest
@testable import jaz

/// What the built app tells iOS about its shortcuts: Shortcuts, Siri and the
/// Action Button read these files, not the code.
final class AppShortcutsMetadataTests: XCTestCase {
    private struct Metadata: Decodable {
        struct Shortcut: Decodable {
            let actionIdentifier: String
        }

        struct Action: Decodable {
            let openAppWhenRun: Bool
            let supportedModes: Int?
            let isDiscoverable: Bool
            let systemProtocols: [String]
        }

        let autoShortcuts: [Shortcut]?
        let autoShortcutProviderMangledName: String?
        let actions: [String: Action]
    }

    func testTheAppOffersStartDictationTalkToJazAndOpenPrimaryBot() throws {
        let app = try metadata(in: Bundle.main.bundleURL)
        let shortcuts = try XCTUnwrap(app.autoShortcuts)

        XCTAssertEqual(shortcuts.map(\.actionIdentifier), ["StartDictationIntent", "StartJazVoiceIntent", "OpenJazIntent"])
        XCTAssertNotNil(app.autoShortcutProviderMangledName)
    }

    func testTheWidgetExtensionOffersNoShortcutsOfItsOwn() throws {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let widgets = try metadata(in: plugins.appending(path: "JazWidgets.appex"))

        XCTAssertEqual(widgets.autoShortcuts?.count ?? 0, 0, "A second provider registers every shortcut twice")
        XCTAssertNil(widgets.autoShortcutProviderMangledName)
        let control = try XCTUnwrap(widgets.actions["TalkToJazIntent"])
        assertBackgroundVoice(control)
        XCTAssertNotNil(widgets.actions["ControlDictationIntent"], "The Live Activity still stops and sends")
    }

    func testStartDictationMayRecordAndStartItsLiveActivityOutsideJaz() throws {
        let dictation = try XCTUnwrap(metadata(in: Bundle.main.bundleURL).actions["StartDictationIntent"])

        XCTAssertFalse(dictation.openAppWhenRun)
        XCTAssertTrue(dictation.isDiscoverable)
        XCTAssertTrue(dictation.systemProtocols.contains("com.apple.link.systemProtocol.AudioRecording"))
        XCTAssertTrue(dictation.systemProtocols.contains("com.apple.link.systemProtocol.SessionStarting"), "Without it iOS refuses the Live Activity, and with it the microphone")
    }

    func testTalkToJazCanRecordAndStartItsLiveActivityWithoutOpeningJaz() throws {
        let app = try metadata(in: Bundle.main.bundleURL)
        let startVoice = try XCTUnwrap(app.actions["StartJazVoiceIntent"])
        XCTAssertTrue(startVoice.isDiscoverable)
        assertBackgroundVoice(startVoice)

        let talkToJaz = try XCTUnwrap(app.actions["TalkToJazIntent"])
        XCTAssertFalse(talkToJaz.isDiscoverable)
        assertBackgroundVoice(talkToJaz)
        let backgroundModes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        XCTAssertEqual(backgroundModes?.contains("audio"), true)
    }

    private func assertBackgroundVoice(_ action: Metadata.Action, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(action.openAppWhenRun, file: file, line: line)
        XCTAssertEqual(action.supportedModes, IntentModes.background.rawValue, file: file, line: line)
        XCTAssertTrue(action.systemProtocols.contains("com.apple.link.systemProtocol.AudioRecording"), file: file, line: line)
        XCTAssertTrue(action.systemProtocols.contains("com.apple.link.systemProtocol.SessionStarting"), file: file, line: line)
    }

    private func metadata(in bundle: URL) throws -> Metadata {
        let file = bundle.appending(path: "Metadata.appintents/extract.actionsdata")
        return try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: file))
    }
}
