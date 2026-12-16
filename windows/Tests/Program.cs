using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using ToodleDo.Core;

var options = new Preferences { Endpoint = "http://127.0.0.1:8765", Token = Wire.Id() };
var original = new Todo("t", "work", "Original", 4)
{
    DueDate = new(2026, 12, 14), Priority = "low", Starred = true, TimeZone = "America/Los_Angeles",
    RemindAt = DateTimeOffset.Parse("2026-12-15T01:23:45-08:00"), Fields = new() { ["code"] = "007" },
    Links = [new("Outlook", "Work", "cal", "event", "0002", null)], Steps = [new("k", "Read brief")]
};
var snapshot = Snapshot.Initial with { Tasks = [original] };
var initial = new State(snapshot, options, []);
var passed = 0;
void Check(bool result, string name)
{
    if (!result) throw new Exception($"FAILED: {name}");
    Console.WriteLine($"PASS: {name}");
    passed++;
}

static bool Rejects(Action action)
{
    try { action(); return false; }
    catch (ArgumentException) { return true; }
    catch (InvalidOperationException) { return true; }
}

static HttpResponseMessage Json(object data) => new(HttpStatusCode.OK)
    { Content = JsonContent.Create(data, options: Wire.Json) };
static HttpResponseMessage Lists(HttpRequestMessage request, Snapshot data) =>
    request.RequestUri!.AbsolutePath switch
    {
        "/v1/lists" => Json(data.Lists),
        "/v1/tasks" => Json(data.Tasks),
        "/v1/fields" => Json(data.Fields),
        _ => throw new Exception("Unexpected API path.")
    };

Check(Wire.Object(original)["remindAt"]!.ToString() == "2026-12-15T09:23:45Z", "UTC instant normalization");
Check(Rejects(() => Wire.Endpoint("http://example.com")) && Rejects(() => Wire.Endpoint("https://me@example.com"))
    && Wire.Endpoint("https://example.com/tasks").AbsolutePath == "/tasks/", "TLS, no URL credentials and prefix support");
var now = DateTimeOffset.Parse("2026-12-15T09:00:00-08:00");
var alertState = initial with { Settings = options with { Notifications = true } };
var reminders = ReminderPlan.Build(alertState, now.AddDays(-1));
var key = reminders.Scheduled.Single().Key;
Check(ReminderPlan.Build(initial, now.AddDays(-1)).Scheduled.Count == 0 &&
    ReminderPlan.Build(alertState, now).Scheduled.Count == 0 && key.Length == 16, "reminders opt in and never reschedule past alerts");
var snoozed = reminders.Action(key, "snooze", now)!;
var rescheduled = ReminderPlan.Build(alertState with { Data = snapshot with { Tasks = [snoozed] } }, now);
Check(snoozed.RemindAt == now.AddMinutes(10) && rescheduled.Scheduled.Count == 1 &&
    rescheduled.Action(key, "done", now) == null, "snooze replaces schedule and rejects stale activation");
var completed = reminders.Action(key, "done", now)!;
Check(completed.Done && ReminderPlan.Build(alertState with { Data = snapshot with { Tasks = [completed] } }, now)
    .Active.Count == 0, "Done removes active alert");
Check(original.Visible("today", now) && original.Day == null && original.Visible("important", now)
    && !(original with { Done = true }).Visible("today", now), "overdue visibility independent of day, priority and star");
Check(original.Matches("007") && original.Matches("brief") && original.Matches("0002"), "field, step and reference search");
var zone = TimeZoneInfo.FindSystemTimeZoneById("America/Los_Angeles");
Check(Rejects(() => LocalTime.Parse("2026-03-08 02:30", zone)) &&
    Rejects(() => LocalTime.Parse("2026-11-01 01:15", zone)), "DST gap and ambiguous hour rejected");
Check(new Field("a", "A", "date").Valid("2028-02-29") && !new Field("b", "B", "number").Valid("12,4") &&
    !new Field("c", "C", "checkbox").Valid("yes") && !Field.WebUrl("file:///tmp/a"), "typed fields and safe web links");
var store = new Workspace(initial, _ => { });
Check(Rejects(() => store.Edit(snapshot.Lists[0], null)) &&
    Rejects(() => store.Edit(original, original with { DueAt = now })), "nonempty lists and mutually exclusive deadlines");
var failing = new Workspace(initial, _ => throw new InvalidOperationException("Disk full"));
Check(Rejects(() => failing.Edit(original, null)) && failing.State == initial, "failed persistence leaves state unchanged");

store.Edit(original, original with { RemindAt = null });
var pending = store.State.Pending.Single();
Check(pending.Body!.Count == 1 && pending.Body.ContainsKey("remindAt") && pending.Body["remindAt"] == null,
    "PATCH contains only changed property and preserves explicit null");
var restored = JsonSerializer.Deserialize<State>(JsonSerializer.Serialize(store.State, Wire.Json), Wire.Json)!;
Check(restored.Pending.Single().Key == pending.Key && restored.Data.Tasks.Single().Links[0].ObjectId == "0002",
    "store roundtrip retains idempotency key and string IDs");
store = new Workspace(restored, _ => { });
var remote = original with { Version = 5, Notes = "From another device" };
using var conflictClient = new HttpClient(new Handler(request =>
{
    if (request.Method == HttpMethod.Get) return Json(remote);
    Check(request.Method == HttpMethod.Patch && request.RequestUri!.AbsolutePath == "/v1/tasks/t"
        && request.Headers.Authorization?.Parameter == options.Token && request.Headers.GetValues("If-Match").Single() == "4"
        && request.Headers.GetValues("Idempotency-Key").Single() == pending.Key, "wire authentication, version and retry key");
    return new HttpResponseMessage(HttpStatusCode.PreconditionFailed) { Content = JsonContent.Create(new { detail = "stale" }) };
}));
await store.Sync(new Api(conflictClient, options));
Check(store.Conflict?.Reason == "stale" && store.Data.Tasks.Single().RemindAt == null && store.State.Pending.Length == 1,
    "stale write pauses without overwriting either copy");
store.Resolve(true);
Check(store.Data.Tasks.Single().Notes == remote.Notes && store.State.Pending.Single() is { Version: 5, Body.Count: 1 }
    && store.State.Pending.Single().Key != pending.Key, "explicit keep mine rebases only edited properties");

store = new Workspace(restored, _ => { });
await store.Sync(new Api(conflictClient, options));
store.Resolve(false);
Check(store.Data.Tasks.Single().Notes == remote.Notes && store.State.Pending.Length == 0, "use server discards local edit");

store = new Workspace(State.Initial, _ => { });
var local = new Todo("new", "home", "Capture offline");
store.Edit(null, local);
store.Edit(local, local with { Done = true });
var incoming = local with { Done = true, Version = 2 };
var attempts = 0;
using var retryClient = new HttpClient(new Handler(request =>
{
    if (request.Method == HttpMethod.Post)
    {
        if (attempts++ == 0) throw new HttpRequestException("Connection lost after POST");
        return Json(local with { Version = 1 });
    }
    if (request.Method == HttpMethod.Patch)
    {
        Check(request.Headers.GetValues("If-Match").Single() == "1", "offline edit chained to actual POST version");
        return Json(incoming);
    }
    return Lists(request, snapshot with { Tasks = [incoming] });
}));
var retryApi = new Api(retryClient, options);
var originalKey = store.State.Pending[0].Key;
try { await store.Sync(retryApi); } catch (HttpRequestException) { }
Check(store.State.Pending[0].Key == originalKey && store.Data.Tasks.Single().Done, "lost response retains optimistic completion");
await store.Sync(retryApi);
Check(store.State.Pending.Length == 0 && store.Data.Tasks.Single() is { Done: true, Version: 2 }, "retry and pull converge");
using var duringPull = new HttpClient(new Handler(request =>
{
    if (request.RequestUri!.AbsolutePath == "/v1/tasks") store.Edit(null, original with { Version = 0 });
    return Lists(request, Snapshot.Initial);
}));
await store.Sync(new Api(duringPull, options));
Check(store.Data.Tasks.Length == 2 && store.State.Pending.Length == 1, "local capture during GET survives snapshot race");

var accessOptions = options with
{
    AccessClientId = "0123456789abcdef0123456789abcdef.access", AccessClientSecret = new string('5', 64)
};
string? Header(HttpRequestMessage request, string name) =>
    request.Headers.TryGetValues(name, out var values) ? values.Single() : null;
var seen = new List<(string Method, string? Bearer, string? Id, string? Secret)>();
var accessTask = new Todo("access", "home", "Behind Access");
using var accessClient = new HttpClient(new Handler(request =>
{
    seen.Add((request.Method.Method, request.Headers.Authorization?.Parameter,
        Header(request, "CF-Access-Client-Id"), Header(request, "CF-Access-Client-Secret")));
    if (request.Method == HttpMethod.Post) return Json(accessTask with { Version = 1 });
    if (request.Method == HttpMethod.Patch) return Json(accessTask with { Version = 2, Done = true });
    return request.RequestUri!.AbsolutePath == "/v1/tasks/access" ? Json(accessTask with { Version = 1 })
        : Lists(request, Snapshot.Initial with { Tasks = [accessTask with { Version = 2, Done = true }] });
}));
store = new Workspace(State.Initial with { Settings = accessOptions }, _ => { });
store.Edit(null, accessTask);
store.Edit(accessTask, accessTask with { Done = true });
await store.Sync(new Api(accessClient, store.Settings));
await new Api(accessClient, store.Settings).Find(new Change("tasks", "access", "PATCH", 1, null, Wire.Id()),
    CancellationToken.None);
Check(seen.Select(s => s.Method).Distinct().Order().SequenceEqual(["GET", "PATCH", "POST"]) && seen.All(s =>
    s.Bearer == options.Token && s.Id == accessOptions.AccessClientId && s.Secret == accessOptions.AccessClientSecret),
    "Access service-token headers accompany the bearer token on every request");
seen.Clear();
store = new Workspace(State.Initial, _ => { });
await store.Sync(new Api(accessClient, options));
Check(seen.Count == 3 && seen.All(s => s.Bearer == options.Token && s.Id == null && s.Secret == null),
    "blank Access settings send no Access headers");
Check(Wire.Access(" id.access ", " secret ") == ("id.access", "secret") && Wire.Access("", " ") == ("", "")
    && Rejects(() => Wire.Access("id.access", "")) && Rejects(() => Wire.Access("", "secret"))
    && Rejects(() => Wire.Access("id access", "secret")), "Access token requires both halves without spaces");

static HttpResponseMessage Page(HttpStatusCode code, string body, string type = "text/html", params (string, string)[] headers)
{
    var response = new HttpResponseMessage(code) { Content = new StringContent(body, System.Text.Encoding.UTF8, type) };
    foreach (var (name, value) in headers) response.Headers.TryAddWithoutValidation(name, value);
    return response;
}
async Task<Exception?> Attempt(Func<HttpResponseMessage> respond, Preferences settings)
{
    using var http = new HttpClient(new Handler(_ => respond()));
    try { await new Workspace(State.Initial with { Settings = settings }, _ => { }).Sync(new Api(http, settings)); return null; }
    catch (Exception e) { return e; }
}
Func<HttpResponseMessage>[] blocks =
[
    () => new HttpResponseMessage(HttpStatusCode.Found)
        { Headers = { Location = new Uri("https://team.cloudflareaccess.com/cdn-cgi/access/login/todo.example.com") } },
    () => Page(HttpStatusCode.Forbidden, "Forbidden", headers: ("CF-Ray", "8f00000000000000-SEA")),
    () => Page(HttpStatusCode.Unauthorized, "", headers: ("Server", "cloudflare")),
    () => Page(HttpStatusCode.OK, "<a href=\"https://team.cloudflareaccess.com/cdn-cgi/access/login\">Sign in</a>"),
    () => Page(HttpStatusCode.Forbidden, "<title>Sign in · Cloudflare Access</title>"),
];
foreach (var settings in new[] { options, accessOptions })
    foreach (var block in blocks)
    {
        var error = await Attempt(block, settings);
        Check(error is AccessRejected rejected && rejected.Configured == (settings.AccessClientId != "")
            && error.Message.StartsWith("Cloudflare Access rejected the request") && error.Message.Contains("settings"),
            "Cloudflare Access block explains the service token instead of a JSON error");
    }
Func<HttpResponseMessage>[] ordinary =
[
    () => Page(HttpStatusCode.Forbidden, "{\"detail\":\"agent tokens cannot use owner routes\"}", "application/json",
        ("CF-Ray", "8f00000000000000-SEA")),
    () => Page(HttpStatusCode.Unauthorized, "{\"detail\":\"invalid token\"}", "application/json"),
    () => new HttpResponseMessage(HttpStatusCode.Found) { Headers = { Location = new Uri("https://other.example.test/") } },
];
foreach (var response in ordinary)
{
    var error = await Attempt(response, accessOptions);
    Check(error is HttpRequestException and not AccessRejected, "server errors and other redirects are not mistaken for Access");
}

if (args is ["--loopback", var port])
{
    var test = new Preferences
    {
        Endpoint = $"http://127.0.0.1:{int.Parse(port)}",
        Token = Environment.GetEnvironmentVariable("TOODLE_TEST_TOKEN") ?? throw new Exception("Run through loopback.py.")
    };
    using var http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false });
    var api = new Api(http, test);
    var a = new Workspace(State.Initial, _ => { });
    var b = new Workspace(State.Initial, _ => { });
    var list = new TaskList(Wire.Id(), "Shopping", "berry", "cart");
    var field = new Field("code", "Project code", "text");
    var item = original with { Id = Wire.Id(), Version = 0, ListId = list.Id };
    a.Edit(null, list);
    a.Edit(null, field);
    a.Edit(null, item);
    a.Edit(item, item with { Starred = false, DueDate = null });
    // Simulate the first write reaching the server immediately before a crash.
    await api.Send(a.State.Pending[0], CancellationToken.None);
    await a.Sync(api);
    await b.Sync(api);
    Check(b.Data.Lists.Count(l => l.Id == list.Id) == 1, "real API: duplicate POST replay uses original result");
    Check(b.Data.Tasks.Single() is { Version: 2, DueDate: null, Starred: false, TimeZone: "America/Los_Angeles" }
        && b.Data.Tasks[0].Fields["code"] == "007" && b.Data.Tasks[0].Links[0].ObjectId == "0002",
        "real API: list, definition, task, steps, references, explicit null");
    a.Edit(a.Data.Tasks[0], a.Data.Tasks[0] with { Notes = "Device A" });
    b.Edit(b.Data.Tasks[0], b.Data.Tasks[0] with { Done = true });
    await a.Sync(api);
    await b.Sync(api);
    Check(b.Conflict?.Remote is Todo { Notes: "Device A" }, "real API: stale revision detected");
    b.Resolve(true);
    await b.Sync(api);
    Check(b.Data.Tasks.Single() is { Done: true, Notes: "Device A", Version: 4 }, "real API: explicit conflict resolution");
    await a.Sync(api);
    a.Edit(a.Data.Tasks[0], a.Data.Tasks[0] with { Title = "Edited offline" });
    b.Edit(b.Data.Tasks[0], null);
    await b.Sync(api);
    await a.Sync(api);
    Check(a.Conflict is { Remote: null, Local: Todo }, "real API: remote deletion retains offline draft");
    a.Resolve(true);
    await a.Sync(api);
    Check(a.Data.Tasks.Single().Id != item.Id && a.Data.Tasks[0].Title == "Edited offline",
        "real API: explicit restore uses new ID for tombstoned task");
    await b.Sync(api);
    b.Edit(b.Data.Tasks[0], null);
    b.Edit(b.Data.Fields.Single(), null);
    b.Edit(b.Data.Lists.Single(l => l.Id == list.Id), null);
    await b.Sync(api);
    await a.Sync(api);
    Check(a.Data.Tasks.Length == 0 && a.Data.Fields.Length == 0 && a.Data.Lists.Length == 3, "real API: guarded deletes");
}
Console.WriteLine($"{passed} checks passed.");

internal sealed class Handler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
        Task.FromResult(respond(request));
}
