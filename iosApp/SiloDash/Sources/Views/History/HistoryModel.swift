import Foundation
import Observation

enum CompletionFilter: String, CaseIterable, Identifiable {
    case all, completed, partial

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All Plays"
        case .completed: return "Finished"
        case .partial: return "Unfinished"
        }
    }

    var queryValue: Bool? {
        switch self {
        case .all: return nil
        case .completed: return true
        case .partial: return false
        }
    }
}

/// Paged playback history for one set of filters. Changing a filter starts
/// a new generation; pages from an older one are dropped when they arrive.
@MainActor
@Observable
final class HistoryModel {
    private(set) var entries: [AdminPlaybackHistoryEntry] = []
    private(set) var hasMore = false
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var error: Error?

    private let pageSize: Int
    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var filters = Filters(userID: nil, completed: nil)

    struct Filters: Equatable {
        let userID: String?
        let completed: Bool?
    }

    init(pageSize: Int = 50) {
        self.pageSize = pageSize
    }

    /// Loads the first page. A filter change clears the list at once; a
    /// refresh with the same filters keeps it on screen until the new page
    /// arrives.
    func reload(client: DashAPIClient?, filters: Filters) async {
        generation += 1
        if filters != self.filters || !hasLoaded {
            entries = []
            hasLoaded = false
        }
        self.filters = filters
        cursor = nil
        hasMore = false
        error = nil
        await loadPage(client: client, generation: generation, replacing: true)
    }

    func loadMore(client: DashAPIClient?) async {
        guard hasMore, !isLoading else { return }
        await loadPage(client: client, generation: generation, replacing: false)
    }

    private func loadPage(client: DashAPIClient?, generation: Int, replacing: Bool) async {
        guard let client else { return }
        isLoading = true
        do {
            let page = try await client.playbackHistory(
                userID: filters.userID,
                completed: filters.completed,
                cursor: replacing ? nil : cursor,
                limit: pageSize
            )
            guard generation == self.generation else { return }
            if replacing {
                entries = page.items
            } else {
                let known = Set(entries.map(\.id))
                entries.append(contentsOf: page.items.filter { !known.contains($0.id) })
            }
            cursor = page.page?.nextCursor
            hasMore = page.page?.hasMore == true && cursor != nil
            hasLoaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            guard generation == self.generation else { return }
            if replacing { entries = [] }
            self.error = error
            hasLoaded = true
        }
        if generation == self.generation { isLoading = false }
    }

    /// Entries grouped by the day they ended, newest first.
    var days: [(title: String, entries: [AdminPlaybackHistoryEntry])] {
        let calendar = Calendar.current
        var result: [(title: String, entries: [AdminPlaybackHistoryEntry])] = []
        var currentDay: Date?
        for entry in entries {
            let day = calendar.startOfDay(for: entry.endedAt)
            if day == currentDay {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append((DashFormat.dayTitle(entry.endedAt), [entry]))
                currentDay = day
            }
        }
        return result
    }
}
