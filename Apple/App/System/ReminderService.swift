import Foundation
import UserNotifications
#if os(iOS)
import UIKit
#endif

private final class ReminderPresentation: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

@MainActor
final class ReminderService {
    static let shared = ReminderService()
    private let copies = AppleReminderCopies()
    private let center = UNUserNotificationCenter.current()
    private let presentation = ReminderPresentation()
    private static let prefix = "toodle.remind."
    private var queued: [Toodle]?
    private var running: Task<Void, Never>?

    private init() {
        if center.delegate == nil { center.delegate = presentation }
    }

    func usesAppleReminder(_ task: Toodle) -> Bool { copies.linked.contains(task.id) }

    func requestNotifications() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func setAppleReminder(_ enabled: Bool, for task: Toodle) async throws {
        guard enabled || usesAppleReminder(task) else { return }
        try await copies.requestAccess()
        // Permission prompts suspend the main actor. Use the latest saved task.
        if enabled {
            guard let current = Store.shared.tasks.first(where: { $0.id == task.id }) else {
                throw ReminderError.deleted
            }
            try copies.update(current)
            cancel([Self.prefix + task.id])
        } else {
            try copies.remove(task.id)
        }
        await reconcile(Store.shared.tasks)
    }

    // Coalesce simultaneous scene, editor and intent updates. Only one writer
    // may await notification-center operations; the newest full state wins.
    func reconcile(_ tasks: [Toodle]) async {
        #if os(iOS)
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        #endif
        // A storage failure can present as an empty list. Don't treat that as
        // an instruction to erase the user's reminders.
        guard !tasks.isEmpty || Store.shared.error == nil else { return }
        queued = tasks
        if let running {
            await running.value
            return
        }
        let worker = Task {
            while let batch = queued {
                queued = nil
                reconcileCopies(batch)
                await reconcileNotifications(batch)
            }
            running = nil
        }
        running = worker
        await worker.value
    }

    private func reconcileCopies(_ tasks: [Toodle]) {
        guard !copies.linked.isEmpty, copies.authorized else { return }
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        for id in copies.linked {
            do {
                if let task = byID[id] {
                    try copies.update(task)
                } else {
                    try copies.remove(id)
                }
            } catch {
                if Store.shared.error == nil {
                    Store.shared.error = "Couldn’t update a linked Apple reminder. Check access and the linked list."
                }
            }
        }
    }

    static func upcoming(_ tasks: [Toodle], excluding linked: Set<String>, now: Date) -> [(id: String, fire: Date)] {
        tasks.compactMap { task -> (id: String, fire: Date)? in
            guard !task.done, !linked.contains(task.id), let fire = task.remindAt, fire > now else { return nil }
            return (task.id, fire)
        }.sorted { ($0.fire, $0.id) < ($1.fire, $1.id) }
    }

    private func cancel(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    private func reconcileNotifications(_ tasks: [Toodle]) async {
        let pending = await center.pendingNotificationRequests()
        let owned = pending.filter { $0.identifier.hasPrefix(Self.prefix) }
        let enabled = UserDefaults.standard.bool(forKey: "notificationsEnabled")
        let status = await center.notificationSettings().authorizationStatus
        guard queued == nil else { return }
        let allowed = enabled && (status == .authorized || status == .provisional)
        let capacity = max(0, 64 - (pending.count - owned.count))
        let plan = Self.upcoming(tasks, excluding: copies.linked, now: .now).prefix(allowed ? capacity : 0)
        let wanted = Set(plan.map { Self.prefix + $0.id })
        cancel(owned.map(\.identifier).filter { !wanted.contains($0) })

        let delivered = await center.deliveredNotifications()
        let keep = Set(tasks.filter { !$0.done && $0.remindAt != nil }.map { Self.prefix + $0.id })
        let stale = delivered.map(\.request.identifier).filter {
            $0.hasPrefix(Self.prefix) && (!allowed || !keep.contains($0) || wanted.contains($0))
        }
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for (id, fire) in plan {
            guard queued == nil else { return }
            guard fire > .now else { continue }
            let identifier = Self.prefix + id
            let existing = owned.first { $0.identifier == identifier }
            let components = calendar.dateComponents(
                [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: fire
            )
            if (existing?.trigger as? UNCalendarNotificationTrigger)?.dateComponents == components { continue }
            let content = UNMutableNotificationContent()
            content.title = "Toodle-Do"
            content.body = "You have a task reminder."
            content.sound = .default
            content.userInfo = ["taskID": id]
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
            do {
                try await center.add(request)
            } catch {
                cancel([identifier])
                if Store.shared.error == nil { Store.shared.error = "Couldn’t schedule a task notification." }
            }
        }
    }
}
