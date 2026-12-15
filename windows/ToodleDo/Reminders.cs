using System.Windows;
using CommunityToolkit.WinUI.Notifications;
using ToodleDo.Core;
using Windows.UI.Notifications;

namespace ToodleDo;

public partial class MainWindow
{
    private const string ReminderGroup = "toodle";
    private string? activationError;
    internal void NotificationError(string message) => activationError = message;

    private void ScheduleReminders()
    {
        try
        {
            var options = workspace.Settings;
            var notifier = ToastNotificationManagerCompat.CreateToastNotifier();
            var (active, wanted) = ReminderPlan.Build(workspace.State, DateTimeOffset.UtcNow);
            foreach (var toast in notifier.GetScheduledToastNotifications().Where(n => n.Group == ReminderGroup))
            {
                if (!wanted.Remove(toast.Tag)) notifier.RemoveFromSchedule(toast);
            }
            var history = ToastNotificationManagerCompat.History;
            foreach (var toast in history.GetHistory().Where(n => n.Group == ReminderGroup && !active.ContainsKey(n.Tag)))
                history.Remove(toast.Tag, ReminderGroup);

            foreach (var (key, item) in wanted)
            {
                var xml = new ToastContentBuilder()
                    .AddArgument("reminder", key)
                    .AddText(options.ShowTitles ? item.Title : "You have a task reminder")
                    .AddButton(new ToastButton().SetContent("Snooze 10 min").AddArgument("action", "snooze"))
                    .AddButton(new ToastButton().SetContent("Done").AddArgument("action", "done"))
                    .GetXml();
                var when = item.RemindAt!.Value;
                if (when <= DateTimeOffset.UtcNow) when = DateTimeOffset.UtcNow.AddSeconds(1);
                notifier.AddToSchedule(new ScheduledToastNotification(xml, when) { Group = ReminderGroup, Tag = key });
            }
            Alerts.Text = !options.Notifications ? "" : activationError ??
                (notifier.Setting == NotificationSetting.Enabled ? "" : "Allow Toodle-Do in Windows notification settings.");
        }
        catch (Exception ex) { Alerts.Text = $"Windows reminders unavailable: {ex.Message}"; }
    }

    internal void ActivateReminder(string arguments)
    {
        if (!workspace.Settings.Notifications) return;
        var args = ToastArguments.Parse(arguments);
        if (!args.TryGetValue("reminder", out string key)) return;
        var now = DateTimeOffset.UtcNow;
        var plan = ReminderPlan.Build(workspace.State, now);
        if (!plan.Active.TryGetValue(key, out var item)) return;
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        if (args.TryGetValue("action", out string action))
        {
            if (plan.Action(key, action, now) is { } changed) Change(item, changed);
        }
        else if (IsEnabled) EditTask(item);
    }
}
