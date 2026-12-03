#if os(iOS)
import XCTest
@testable import Silo

@MainActor
final class PlayerExternalDisplayTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let name = "PlayerExternalDisplayTests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return suite
    }

    func testConnectedDisplayShowsThePictureByDefault() throws {
        let display = PlayerExternalDisplay(defaults: try defaults())

        XCTAssertTrue(display.isEnabled)
        XCTAssertFalse(display.isPresented)
    }

    /// Each video opens a new player, so the viewer's choice to keep the
    /// picture on the device has to outlive the one they made it in.
    func testTurningTheDisplayOffCarriesToTheNextPlayer() throws {
        let defaults = try defaults()
        PlayerExternalDisplay(defaults: defaults).isEnabled = false

        XCTAssertFalse(PlayerExternalDisplay(defaults: defaults).isEnabled)
    }
}
#endif
