import SwiftUI

struct HistoryTab: View {
    @Environment(DashSession.self) private var session
    @State private var model = HistoryModel()
    @State private var userID: String?
    @State private var completion: CompletionFilter = .all
    @State private var selectedID: String?

    /// Wide enough for the list and details side by side: iPad, and the
    /// iPhone Duo's open display.
    private static let splitMinimumWidth: CGFloat = 700

    var body: some View {
        NavigationStack {
            WidthReader { width in
                if width >= Self.splitMinimumWidth {
                    HStack(spacing: 0) {
                        historyList(selectable: true)
                            .frame(width: min(440, width * 0.45))
                        Divider().ignoresSafeArea()
                        detailPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    historyList(selectable: false)
                }
            }
            .navigationTitle("History")
            .navigationDestination(for: AdminPlaybackHistoryEntry.self) { entry in
                HistoryDetailView(entry: entry)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    UserFilterMenu(userID: $userID)
                    Menu {
                        Picker("Show", selection: $completion) {
                            ForEach(CompletionFilter.allCases) { filter in
                                Text(filter.label).tag(filter)
                            }
                        }
                    } label: {
                        Label(completion.label, systemImage: completion == .all
                              ? "line.3.horizontal.decrease.circle"
                              : "line.3.horizontal.decrease.circle.fill")
                    }
                }
            }
        }
        .task(id: HistoryModel.Filters(userID: userID, completed: completion.queryValue)) {
            selectedID = nil
            await model.reload(
                client: session.client,
                filters: .init(userID: userID, completed: completion.queryValue)
            )
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let selectedID, let entry = model.entries.first(where: { $0.id == selectedID }) {
            HistoryDetailView(entry: entry)
                .id(entry.id)
        } else {
            ContentUnavailableView("Select a Play", systemImage: "clock.arrow.circlepath")
        }
    }

    @ViewBuilder
    private func historyList(selectable: Bool) -> some View {
        if model.entries.isEmpty, let error = model.error {
            LoadErrorView(error: error) { reload() }
        } else if model.entries.isEmpty, !model.hasLoaded || model.isLoading {
            ProgressView("Loading history…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.entries.isEmpty {
            ContentUnavailableView(
                "No Plays",
                systemImage: "clock",
                description: Text("Nothing matches these filters yet.")
            )
        } else {
            List(selection: selectable ? $selectedID : .constant(nil)) {
                ForEach(model.days, id: \.title) { day in
                    Section(day.title) {
                        ForEach(day.entries) { entry in
                            row(entry, selectable: selectable)
                        }
                    }
                }
                if model.hasMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .task { await model.loadMore(client: session.client) }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { reload() }
        }
    }

    @ViewBuilder
    private func row(_ entry: AdminPlaybackHistoryEntry, selectable: Bool) -> some View {
        if selectable {
            HistoryRow(entry: entry, showsUser: userID == nil)
                .tag(entry.id)
        } else {
            NavigationLink(value: entry) {
                HistoryRow(entry: entry, showsUser: userID == nil)
            }
        }
    }

    private func reload() {
        Task {
            await model.reload(
                client: session.client,
                filters: .init(userID: userID, completed: completion.queryValue)
            )
        }
    }
}

struct HistoryRow: View {
    let entry: AdminPlaybackHistoryEntry
    var showsUser = true

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entry.completed ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                .foregroundStyle(entry.completed ? .green : .secondary)
                .font(.body)
                .padding(.top, 2)
                .accessibilityLabel(entry.completed ? "Finished" : "Unfinished")

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.primaryTitle)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let secondary = entry.secondaryTitle {
                    Text(secondary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(DashFormat.joined([
                    showsUser ? entry.viewerName : nil,
                    entry.clientDisplayName,
                ]) ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 4) {
                Text(entry.endedAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(DashFormat.duration(entry.watchedSeconds))
                    .font(.caption.monospacedDigit())
                Badge(text: entry.method.label, color: entry.method.color)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
