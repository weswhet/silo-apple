import Foundation
import Observation

/// Poster URLs for catalog items, looked up once each. History entries carry
/// only an item ID, so the Recently Watched grid asks the catalog for each
/// item's artwork. A failed lookup is remembered as "no poster" for the rest
/// of the session instead of being retried for every redraw.
@MainActor
@Observable
final class ArtworkStore {
    private(set) var posters: [String: URL] = [:]
    @ObservationIgnored private var attempted: Set<String> = []

    func poster(for itemID: String) -> URL? {
        posters[itemID]
    }

    func load(itemID: String, client: DashAPIClient, profileID: String?) async {
        guard let profileID, attempted.insert(itemID).inserted else { return }
        do {
            let artwork = try await client.itemArtwork(itemID: itemID, profileID: profileID)
            if let url = artwork.portraitPosterURL {
                posters[itemID] = url
            }
        } catch is CancellationError {
            // The tile scrolled away; let the next appearance try again.
            attempted.remove(itemID)
        } catch {
            // Keep the item marked as attempted: it has no poster we can read.
        }
    }

    func reset() {
        posters = [:]
        attempted = []
    }
}
