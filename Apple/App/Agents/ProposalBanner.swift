import Combine
import SwiftUI

struct ProposalBanner: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        if store.connected {
            ConnectedProposalBanner(store: store)
        } else {
            EmptyView()
        }
    }
}

private struct ConnectedProposalBanner: View {
    @StateObject private var pending: PendingCount
    @State private var reviewing = false

    init(store: Store) {
        _pending = StateObject(wrappedValue: PendingCount(store: store))
    }

    var body: some View {
        if pending.count > 0 || reviewing {
            Button {
                reviewing = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tray.full.fill").font(.title2).foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Review Proposals").font(.headline)
                        Text("^[\(pending.count) pending suggestion](inflect: true)")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.teal)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.teal.opacity(0.10))
            .sheet(isPresented: $reviewing, onDismiss: { pending.refresh() }) {
                ProposalInboxView()
            }
        } else {
            EmptyView()
        }
    }
}

// A task on an empty List row may never appear. Observe the initial connection
// and completed syncs independently of whether the row currently has content.
@MainActor
private final class PendingCount: ObservableObject {
    @Published private(set) var count = 0
    private let store: Store
    private var subscription: AnyCancellable?
    private var request: Task<Void, Never>?

    init(store: Store) {
        self.store = store
        subscription = store.$syncing.removeDuplicates().filter { !$0 }.sink { [weak self] _ in
            self?.refresh()
        }
    }

    func refresh() {
        request?.cancel()
        request = Task { [weak self, store] in
            // Only the inbox needs to render full operation payloads.
            struct Entry: Decodable { let id: String }
            let proposals = try? Wire.decode([Entry].self, await store.request("GET", "/v1/proposals"))
            guard !Task.isCancelled else { return }
            self?.count = proposals?.filter { Wire.validID($0.id) }.count ?? 0
        }
    }
}
