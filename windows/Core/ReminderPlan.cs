using System.Security.Cryptography;
using System.Text;

namespace ToodleDo.Core;

// Keep notification identity independent of record revision: a harmless sync acknowledgement
// must not re-arm an alert, and a stale button must never complete a rescheduled task.
public sealed record ReminderPlan(Dictionary<string, Todo> Active, Dictionary<string, Todo> Scheduled)
{
    public static ReminderPlan Build(State state, DateTimeOffset now)
    {
        if (!state.Settings.Notifications) return new([], []);
        var active = state.Data.Tasks.Where(t => !t.Done && t.RemindAt.HasValue)
            .ToDictionary(t => Key(t, state.Settings.ShowTitles));
        var future = active.Where(x => x.Value.RemindAt > now)
            .OrderBy(x => x.Value.RemindAt).Take(64).ToDictionary();
        return new(active, future);
    }

    private static string Key(Todo item, bool titles)
    {
        var identity = FormattableString.Invariant($"{item.Id}:{item.RemindAt?.ToUnixTimeSeconds()}:{(titles ? item.Title : "")}");
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)))[..16];
    }

    public Todo? Action(string key, string action, DateTimeOffset now)
    {
        if (!Active.TryGetValue(key, out var task)) return null;
        return action switch
        {
            "done" => task with { Done = true },
            "snooze" => task with { RemindAt = now.AddMinutes(10) },
            _ => null
        };
    }
}
