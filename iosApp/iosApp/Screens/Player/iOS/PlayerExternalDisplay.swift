#if os(iOS)
import Observation
import SwiftUI

/// Where the player's picture goes when an external display is connected: a
/// TV or monitor on a cable, display glasses on USB-C, or AirPlay screen
/// mirroring.
///
/// iOS mirrors the device screen until the app presents content of its own
/// on the display. From iOS 27 the player declares that content as a scene
/// accessory. The system shows it only while the player is on screen, so the
/// rest of the app keeps mirroring, and the device keeps the controls.
///
/// The engine draws on the `AetherPlayerView` bound last, and the device's
/// surface binds again on every SwiftUI update. So while the display shows
/// the picture (`isPresented`), the device must not mount a surface at all.
@MainActor
@Observable
final class PlayerExternalDisplay {
    private static let enabledKey = "player.externalDisplay.enabled"

    /// The viewer wants the picture on an external display when one is
    /// connected. On by default; the player's display button turns it off,
    /// and the choice carries to the next video.
    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.enabledKey) }
    }

    /// The system can present the accessory: a display is connected.
    fileprivate(set) var isAvailable = false

    /// The accessory's content is on the external display and owns the video
    /// surface.
    fileprivate(set) var isPresented = false

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// Scene accessories are an iOS 27 API, and an iPhone or iPad app running
    /// on a Mac has no external display scene to receive.
    static var isSupported: Bool {
        guard #available(iOS 27, *) else { return false }
        return !ProcessInfo.processInfo.isiOSAppOnMac
    }
}

extension View {
    /// Offers `picture` to the system as full-screen content for a connected
    /// external display while this view is on screen.
    @ViewBuilder
    func playerExternalDisplay<Picture: View>(
        _ display: PlayerExternalDisplay,
        @ViewBuilder picture: @escaping () -> Picture
    ) -> some View {
        if #available(iOS 27, *), PlayerExternalDisplay.isSupported {
            modifier(PlayerExternalDisplayAccessory(display: display, picture: picture))
        } else {
            self
        }
    }
}

@available(iOS 27, *)
private struct PlayerExternalDisplayAccessory<Picture: View>: ViewModifier {
    @Bindable var display: PlayerExternalDisplay
    let picture: () -> Picture

    func body(content: Content) -> some View {
        content.sceneAccessory {
            ExternalNonInteractiveAccessory(isEnabled: $display.isEnabled) {
                picture()
                    // The content's own lifecycle is the presentation: it
                    // appears once its window is on the display and goes when
                    // the display disconnects or the accessory is turned off.
                    .onAppear { display.isPresented = true }
                    .onDisappear { display.isPresented = false }
            }
            .onAvailabilityChange { available in
                display.isAvailable = available
            }
        }
    }
}

/// Stands in for the picture on the device while it plays on an external
/// display.
struct PlayerExternalDisplayPlaceholder: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "display")
                .font(.system(size: 36, weight: .regular))
                .accessibilityHidden(true)
            Text(.playerExternalDisplayPlaying)
                .font(.system(size: 15, weight: .semibold))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white.opacity(0.7))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player.external-display.placeholder")
    }
}
#endif
