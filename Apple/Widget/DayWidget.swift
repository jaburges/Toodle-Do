import AppIntents
import SwiftUI
import WidgetKit

struct QueueCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Queue completion"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Task ID")
    var id: String

    init() {}
    init(id: String) { self.id = id }

    func perform() async throws -> some IntentResult {
        guard let day = WidgetSnapshot.read(),
              day.next?.id == id || day.today.contains(where: { $0.id == id }) else {
            throw WidgetError.unavailable
        }
        if !WidgetSnapshot.pending().contains(id) {
            try WidgetSnapshot.enqueue(id)
        }
        return .result()
    }

    enum WidgetError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Unlock and open Toodle-Do to refresh tasks." }
    }
}

private struct DayEntry: TimelineEntry {
    let date: Date
    let day: WidgetSnapshot.Day?
    let pending: Set<String>
}

private struct DayProvider: TimelineProvider {
    func placeholder(in context: Context) -> DayEntry {
        let sample = WidgetSnapshot.Row(id: "sample", title: "Plan the day", deadline: nil, dueAt: nil)
        return DayEntry(date: .now, day: .init(date: Toodle.dateKey(), next: sample,
                                               today: [sample], count: 1), pending: [])
    }

    private func entry() -> DayEntry {
        DayEntry(date: .now, day: WidgetSnapshot.read(), pending: WidgetSnapshot.pending())
    }

    func getSnapshot(in context: Context, completion: @escaping (DayEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DayEntry>) -> Void) {
        let current = entry()
        let midnight = Calendar.current.dateInterval(of: .day, for: current.date)?.end
        let retry = current.date.addingTimeInterval(current.day == nil ? 900 : 3600)
        completion(Timeline(entries: [current], policy: .after(min(midnight ?? retry, retry))))
    }
}

private struct DayView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DayEntry
    private let today = URL(string: "toodledo://today")!
    private let add = URL(string: "toodledo://add")!

    private func link(_ row: WidgetSnapshot.Row) -> URL {
        URL(string: "toodledo://task")!.appending(path: row.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(family == .systemSmall ? "Next up" : "My Day", systemImage: "sun.max.fill")
                    .font(.headline).foregroundStyle(.teal)
                Spacer()
                if family == .systemMedium {
                    if let count = entry.day?.count {
                        Text(count, format: .number).font(.subheadline.monospacedDigit()).privacySensitive()
                    }
                    Link(destination: add) {
                        Image(systemName: "plus.circle.fill").font(.title2)
                    }.accessibilityLabel("Add a task")
                }
            }
            if let day = entry.day {
                if family == .systemSmall, let row = day.next {
                    Spacer(minLength: 0)
                    title(row).font(.body.weight(.medium)).lineLimit(3).privacySensitive()
                    HStack {
                        completion(row)
                        deadline(row)
                    }
                } else if family == .systemMedium, !day.today.isEmpty {
                    ForEach(day.today) { row in
                        HStack(spacing: 6) {
                            completion(row)
                            Link(destination: link(row)) {
                                HStack {
                                    title(row).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    deadline(row)
                                }.privacySensitive()
                            }
                        }
                    }
                } else {
                    Spacer(minLength: 0)
                    Text(family == .systemSmall ? "Add a task" : "All clear for today")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Unlock and open Toodle-Do to refresh.").font(.subheadline)
            }
            Spacer(minLength: 0)
        }
        .widgetURL(destination)
        .containerBackground(.background, for: .widget)
    }

    private func title(_ row: WidgetSnapshot.Row) -> Text {
        guard let priority = row.priority else { return Text(row.title) }
        return Text("\(Text(priority.capitalized).bold()) · \(row.title)")
    }

    private var destination: URL {
        guard family == .systemSmall, let day = entry.day else { return today }
        return day.next.map(link) ?? add
    }

    @ViewBuilder private func completion(_ row: WidgetSnapshot.Row) -> some View {
        if entry.pending.contains(row.id) {
            Label("Queued", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
                .accessibilityHint("Open Toodle-Do to apply.")
        } else {
            Button(intent: QueueCompletionIntent(id: row.id)) {
                Image(systemName: "circle").font(.title3).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(row.title)")
            .accessibilityHint("Applies when you next open Toodle-Do.")
            .privacySensitive()
        }
    }

    @ViewBuilder private func deadline(_ row: WidgetSnapshot.Row) -> some View {
        Group {
            if let key = row.deadline, key < Toodle.dateKey(entry.date) {
                Text("Overdue").foregroundStyle(.red)
            } else if let due = row.dueAt, Calendar.current.isDate(due, inSameDayAs: entry.date) {
                Text(due, style: .time)
            } else if let key = row.deadline {
                Text(key == Toodle.dateKey(entry.date) ? "Today" : key)
            }
        }.font(.caption).lineLimit(1).privacySensitive()
    }
}

@main
struct DayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: DayProvider()) { entry in
            DayView(entry: entry)
        }
        .configurationDisplayName("Next up & My Day")
        .description("See your next task or today’s list. Open Toodle-Do to apply queued completions.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
