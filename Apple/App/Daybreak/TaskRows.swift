import SwiftUI

struct TaskRows: View {
    @EnvironmentObject private var store: Store
    @AppStorage("leftSwipe") private var left = RowAction.delete
    @AppStorage("rightSwipe") private var right = RowAction.complete
    @State private var showCompleted = false
    let tasks: [Toodle]
    let open: (Toodle) -> Void
    let action: (Toodle, RowAction) -> Void
    let page: (Int) -> Void

    private var active: [Toodle] { tasks.filter { !$0.done } }
    private var finished: [Toodle] { tasks.filter(\.done) }

    var body: some View {
        List {
            if active.isEmpty {
                ContentUnavailableView("All clear", systemImage: "checkmark.circle",
                                       description: Text("Use + to add a task."))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listPaging(page)
            }
            ForEach(active) { task in row(task) }
            if !finished.isEmpty {
                DisclosureGroup("Completed · \(finished.count)", isExpanded: $showCompleted) {
                    ForEach(finished) { task in row(task) }
                }
                .foregroundStyle(.secondary)
            }
            if store.connected {
                Section { ProposalBanner() }
            }
            #if os(iOS)
            Section {
                Color.clear.frame(height: 330)
                    .listPaging(page)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityHidden(true)
            }
            #endif
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .contentMargins(.top, 5, for: .scrollContent)
        .refreshable { await store.sync() }
        #else
        .listStyle(.inset(alternatesRowBackgrounds: false))
        .padding(.horizontal, 12)
        #endif
    }

    private func row(_ task: Toodle) -> some View {
        HStack(spacing: 12) {
            Button { action(task, .complete) } label: {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(task.done ? Color.accentColor : .secondary)
                    .frame(minWidth: 26, minHeight: 44)
            }
            .accessibilityLabel(task.done ? "Reopen \(task.title)" : "Complete \(task.title)")
            Button { open(task) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.title).font(.body.weight(.medium)).strikethrough(task.done)
                        .foregroundStyle(task.done ? .secondary : .primary)
                        .multilineTextAlignment(.leading)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { metadata(task) }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 4) { metadata(task) }
                    }.font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6).contentShape(Rectangle())
            }
            if task.priority != "normal" {
                let color: Color = task.priority == "low" ? .secondary : .red
                Text(task.priority.capitalized).font(.caption2.bold()).foregroundStyle(color)
                    .padding(.vertical, 4).padding(.horizontal, 6)
                    .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
            }
            Button { action(task, .star) } label: {
                Image(systemName: task.starred ? "star.fill" : "star")
                    .foregroundStyle(task.starred ? Color.orange : .secondary)
                    .frame(minHeight: 40)
            }.accessibilityLabel(task.starred ? "Remove star" : "Star task")
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Edit", systemImage: "pencil") { open(task) }
            actionButton(.complete, task)
            actionButton(.star, task)
            actionButton(.delete, task)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: left != .none) { actionButton(left, task) }
        .swipeActions(edge: .leading, allowsFullSwipe: right != .none) { actionButton(right, task) }
        .accessibilityAction(named: "Delete task") { action(task, .delete) }
    }

    @ViewBuilder private func metadata(_ task: Toodle) -> some View {
        if let list = store.lists.first(where: { $0.id == task.listId }) { ListBadge(list: list) }
        if let due = task.dueAt {
            Text(due, format: .dateTime.month(.abbreviated).day().hour().minute())
                .foregroundStyle(!task.done && due < .now ? Color.red : .secondary)
        } else if let day = task.dueDate {
            Text(day).foregroundStyle(!task.done && day < Toodle.dateKey() ? Color.red : .secondary)
        }
        if !task.steps.isEmpty {
            Text("\(task.steps.filter(\.done).count)/\(task.steps.count) steps").foregroundStyle(.secondary)
        }
        if task.remindAt != nil { Image(systemName: "bell").accessibilityLabel("Reminder") }
    }

    @ViewBuilder private func actionButton(_ kind: RowAction, _ task: Toodle) -> some View {
        switch kind {
        case .delete:
            Button("Delete", systemImage: "trash", role: .destructive) { action(task, .delete) }
        case .complete:
            Button(task.done ? "Reopen" : "Complete", systemImage: task.done ? "arrow.uturn.left" : "checkmark") {
                action(task, .complete)
            }.tint(.teal)
        case .star:
            Button(task.starred ? "Unstar" : "Star", systemImage: "star") { action(task, .star) }.tint(.orange)
        case .none: EmptyView()
        }
    }
}

extension View {
    // Only non-task surfaces install this recognizer. Row swipes belong to List.
    @ViewBuilder func listPaging(_ page: @escaping (Int) -> Void) -> some View {
        #if os(iOS)
        self.contentShape(Rectangle()).simultaneousGesture(
            DragGesture(minimumDistance: 22).onEnded { value in
                let distance = value.translation.width
                guard value.startLocation.x > 16, abs(distance) > 48,
                      abs(distance) > 1.5 * abs(value.translation.height) else { return }
                page(distance < 0 ? 1 : -1)
            }
        )
        #else
        self
        #endif
    }
}
