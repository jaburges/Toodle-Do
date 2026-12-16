using System.Text.Json.Nodes;

namespace ToodleDo.Core;

public sealed record Preferences
{
    public string Name { get; init; } = "Owner";
    public string? Photo { get; init; }
    public string Endpoint { get; init; } = "";
    public string Token { get; init; } = "";
    // Optional Cloudflare Access service token. Blank when the server is not behind Access.
    public string AccessClientId { get; init; } = "";
    public string AccessClientSecret { get; init; } = "";
    public string DefaultList { get; init; } = "personal";
    public bool Notifications { get; init; }
    public bool ShowTitles { get; init; }
}

public sealed record Snapshot(TaskList[] Lists, Todo[] Tasks, Field[] Fields)
{
    public static Snapshot Initial => new(
        [new("work", "Work", "ocean", Version: 1), new("personal", "Personal", "iris", Version: 1),
         new("home", "Home", "honey", Version: 1)], [], []);

    public Entity? Find(string collection, string id) => collection switch
    {
        "lists" => Lists.FirstOrDefault(x => x.Id == id),
        "tasks" => Tasks.FirstOrDefault(x => x.Id == id),
        "fields" => Fields.FirstOrDefault(x => x.Id == id),
        _ => throw new InvalidDataException("Unknown collection.")
    };

    public Snapshot Replace(string collection, string id, Entity? entity)
    {
        T[] Updated<T>(T[] items) where T : Entity
        {
            if (entity == null) return items.Where(x => x.Id != id).ToArray();
            return items.Any(x => x.Id == id)
                ? items.Select(x => x.Id == id ? (T)entity : x).ToArray()
                : [.. items, (T)entity];
        }

        return collection switch
        {
            "lists" => this with { Lists = Updated(Lists) },
            "tasks" => this with { Tasks = Updated(Tasks) },
            "fields" => this with { Fields = Updated(Fields) },
            _ => throw new InvalidDataException("Unknown collection.")
        };
    }
}

public sealed record Change(string Collection, string Id, string Method, int Version, JsonObject? Body, string Key)
{
    public bool SameTarget(Change other) => Collection == other.Collection && Id == other.Id;
}

public sealed record State(Snapshot Data, Preferences Settings, Change[] Pending)
{
    public static State Initial => new(Snapshot.Initial, new(), []);
}

public sealed record Conflict(Change Attempt, Entity? Local, Entity? Remote, string Reason);

// Called from a single dispatcher. Only network requests yield. Persist each transition before
// publishing it, so an interrupted push replays exactly the same body, version and key.
public sealed class Workspace(State initial, Action<State> persist)
{
    public State State { get; private set; } = initial;
    public Snapshot Data => State.Data;
    public Preferences Settings => State.Settings;
    public Conflict? Conflict { get; private set; }
    public bool Syncing { get; private set; }

    private void Commit(State next)
    {
        persist(next);
        State = next;
    }

    public void Configure(Preferences settings)
    {
        if (settings.Endpoint != Settings.Endpoint && Settings.Endpoint != "")
            throw new InvalidOperationException("A workspace belongs to one server. See the README before changing servers.");
        if (Syncing && (settings.Token != Settings.Token || settings.AccessClientId != Settings.AccessClientId
            || settings.AccessClientSecret != Settings.AccessClientSecret))
            throw new InvalidOperationException("Wait for sync to finish before changing credentials.");
        Commit(State with { Settings = settings });
    }

    public void Edit(Entity? before, Entity? after)
    {
        var item = before ?? after ?? throw new ArgumentException("Missing item.");
        var collection = item switch
        {
            TaskList => "lists", Todo => "tasks", Field => "fields",
            _ => throw new ArgumentException("Unknown item.")
        };
        var current = Data.Find(collection, item.Id);
        if (before != null && current != null &&
            JsonNode.DeepEquals(Wire.Object(before with { Version = current.Version }), Wire.Object(current)))
        {
            before = current;
            if (after != null) after = after with { Version = current.Version };
        }
        if (before != current || after != null && (after.GetType() != item.GetType() || item.Id != after.Id))
            throw new InvalidOperationException("This item changed. Reopen the current version before editing.");
        if (Conflict?.Attempt is { } blocked && blocked.Id == item.Id && blocked.Collection == collection)
            throw new InvalidOperationException("Resolve the conflict on this item first.");
        if (after == null && before is TaskList && Data.Tasks.Any(t => t.ListId == item.Id))
            throw new InvalidOperationException("Move or delete the tasks first. Only empty lists can be removed.");
        if (after is Todo t && (string.IsNullOrWhiteSpace(t.Title) || t.Title.Length > 4096 || Data.Find("lists", t.ListId) == null
            || t.DueDate != null && t.DueAt != null))
            throw new ArgumentException("Choose a list, enter a title and use only one deadline.");

        var body = after == null ? null : Wire.Object(after);
        body?.Remove("version");
        if (before != null && body != null)
        {
            var original = Wire.Object(before);
            foreach (var name in body.Select(x => x.Key).ToArray())
                if (JsonNode.DeepEquals(body[name], original[name])) body.Remove(name);
            if (body.Count == 0) return;
        }
        var change = new Change(collection, item.Id, before == null ? "POST" : after == null ? "DELETE" : "PATCH",
            before?.Version ?? 0, body, Wire.Id());
        Commit(State with { Data = Data.Replace(collection, item.Id, after), Pending = [.. State.Pending, change] });
    }

    private void Accept(Change sent, Entity? saved)
    {
        var remaining = State.Pending[1..];
        var index = Array.FindIndex(remaining, sent.SameTarget);
        var data = Data;
        if (index < 0) data = Data.Replace(sent.Collection, sent.Id, saved);
        else if (saved != null)
        {
            // Advance only after our own successful write, never from a newer GET.
            remaining[index] = remaining[index] with { Version = saved.Version };
            if (data.Find(sent.Collection, sent.Id) is { } local)
                data = data.Replace(sent.Collection, sent.Id, local with { Version = saved.Version });
        }
        Commit(State with { Data = data, Pending = remaining });
    }

    public async Task Sync(Api api, CancellationToken cancellation = default)
    {
        if (Syncing || Conflict != null) return;
        Syncing = true;
        try
        {
            while (State.Pending.FirstOrDefault() is { } next)
            {
                try
                {
                    Accept(next, await api.Send(next, cancellation));
                }
                catch (Rejected e)
                {
                    var remote = await api.Find(next, cancellation);
                    if (remote == null && next.Method == "DELETE" && e.Status == 404)
                    {
                        Accept(next, null);
                        continue;
                    }
                    Conflict = new(next, Data.Find(next.Collection, next.Id), remote, e.Message);
                    return;
                }
            }
            var snapshot = await api.Pull(cancellation);
            // A local mutation may have been queued during any of the GETs.
            if (State.Pending.Length == 0) Commit(State with { Data = snapshot });
        }
        finally { Syncing = false; }
    }

    public void Resolve(bool keepMine)
    {
        var conflict = Conflict ?? throw new InvalidOperationException("No conflict.");
        var failed = conflict.Attempt;
        var others = State.Pending.Where(x => !x.SameTarget(failed)).ToArray();
        var chosen = keepMine ? conflict.Local : conflict.Remote;
        var remote = conflict.Remote;
        if (keepMine && remote == null && chosen is Todo task && failed.Method != "POST")
        {
            // Deleted IDs are tombstoned on the service. Restore a copy, not the old identity.
            var copy = task with { Id = Wire.Id(), Version = 0 };
            var create = Wire.Object(copy);
            create.Remove("version");
            Commit(State with
            {
                Data = Data.Replace("tasks", task.Id, null).Replace("tasks", copy.Id, copy),
                Pending = [.. others, new Change("tasks", copy.Id, "POST", 0, create, Wire.Id())]
            });
            Conflict = null;
            return;
        }
        if (keepMine && (chosen != null || remote != null))
        {
            var body = chosen == null ? null : Wire.Object(chosen);
            body?.Remove("version");
            if (remote != null && body != null)
            {
                // Reapply only explicitly edited properties, retaining other devices' changes.
                var properties = State.Pending.Where(failed.SameTarget)
                    .SelectMany(op => op.Body?.Select(p => p.Key) ?? []).ToHashSet();
                var merged = Wire.Object(remote);
                foreach (var key in body.Select(x => x.Key).ToArray())
                {
                    if (key == "id" || !properties.Contains(key)) body.Remove(key);
                    else merged[key] = body[key]?.DeepClone();
                }
                chosen = Wire.Read(failed.Collection, merged);
            }
            var replacement = failed with
            {
                Method = chosen == null ? "DELETE" : remote == null ? "POST" : "PATCH",
                Version = remote?.Version ?? 0, Key = Wire.Id(), Body = body
            };
            // A later edit can refer to a newly queued list/definition. Keep its prerequisite first.
            var last = Array.FindLastIndex(State.Pending, failed.SameTarget);
            var preceding = State.Pending[..last].Count(x => !x.SameTarget(failed));
            others = [.. others[..preceding], replacement, .. others[preceding..]];
        }
        Commit(State with { Pending = others, Data = Data.Replace(failed.Collection, failed.Id, chosen) });
        Conflict = null;
    }
}
