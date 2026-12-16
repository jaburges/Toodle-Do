using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace ToodleDo.Core;

public static class Wire
{
    public static JsonSerializerOptions Json { get; } = new(JsonSerializerDefaults.Web)
    {
        Converters = { new UtcInstant() }
    };

    private sealed class UtcInstant : JsonConverter<DateTimeOffset>
    {
        public override DateTimeOffset Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options)
            => reader.GetDateTimeOffset();

        public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options)
            => writer.WriteStringValue(value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
    }

    public static string Id() => Guid.NewGuid().ToString("N");
    public static JsonObject Object(Entity entity) =>
        JsonSerializer.SerializeToNode(entity, entity.GetType(), Json)!.AsObject();

    public static Entity Read(string collection, JsonObject body) => collection switch
    {
        "lists" => body.Deserialize<TaskList>(Json)!,
        "tasks" => body.Deserialize<Todo>(Json)!,
        "fields" => body.Deserialize<Field>(Json)!,
        _ => throw new InvalidDataException("Unknown collection.")
    };

    public static Uri Endpoint(string input)
    {
        if (!Uri.TryCreate(input.Trim().TrimEnd('/') + "/", UriKind.Absolute, out var uri)
            || (uri.Scheme != "https" && !(uri.Scheme == "http" && uri.IsLoopback))
            || uri.UserInfo.Length > 0 || uri.Query.Length > 0 || uri.Fragment.Length > 0
            || uri.AbsolutePath.EndsWith("/v1/", StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("Enter an HTTPS base URL without /v1, credentials, query or fragment. HTTP is allowed on loopback.");
        return uri;
    }

    /// Validates a Cloudflare Access service token. Both blank means the server is not behind Access.
    public static (string Id, string Secret) Access(string id, string secret)
    {
        id = id.Trim();
        secret = secret.Trim();
        if (id.Length == 0 && secret.Length == 0) return ("", "");
        if (id.Length == 0 || secret.Length == 0)
            throw new ArgumentException("Enter both the Access Client ID and Access Client Secret, or leave both blank.");
        if (new[] { id, secret }.Any(v => v.Length > 512 || v.Any(c => c is < '!' or > '~')))
            throw new ArgumentException("Enter a valid Cloudflare Access service token (visible ASCII characters, no spaces).");
        return (id, secret);
    }
}

public abstract record Entity(string Id, int Version);
public sealed record TaskList(string Id, string Name, string Color, string? Icon = null, int Version = 0)
    : Entity(Id, Version);
public sealed record Step(string Id, string Title, bool Done = false);
public sealed record Reference(string Provider, string Account, string ContainerId, string ObjectType,
    string ObjectId, string? Url);

public sealed record Field(string Id, string Name, string Kind, int Version = 0) : Entity(Id, Version)
{
    public static bool WebUrl(string value) => Uri.TryCreate(value, UriKind.Absolute, out var uri)
        && uri.Scheme is "http" or "https" && uri.UserInfo.Length == 0 && !value.Any(char.IsWhiteSpace) && !value.Contains('\\');

    public bool Valid(string value) => Kind switch
    {
        "number" => Regex.IsMatch(value, @"\A[+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)\z"),
        "date" => DateOnly.TryParseExact(value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out _),
        "checkbox" => value is "true" or "false",
        "url" => WebUrl(value),
        "text" => true,
        _ => false
    };
}

public sealed record Todo(string Id, string ListId, string Title, int Version = 0) : Entity(Id, Version)
{
    public string Notes { get; init; } = "";
    public bool Done { get; init; }
    public bool Starred { get; init; }
    public string Priority { get; init; } = "normal";
    public DateOnly? Day { get; init; }
    public DateTimeOffset? DueAt { get; init; }
    public DateOnly? DueDate { get; init; }
    public DateTimeOffset? RemindAt { get; init; }
    public DateTimeOffset? StartAt { get; init; }
    public string? RepeatRule { get; init; }
    public string? TimeZone { get; init; }
    public string[] Tags { get; init; } = [];
    public string[] Categories { get; init; } = [];
    public Step[] Steps { get; init; } = [];
    public Dictionary<string, string> Fields { get; init; } = [];
    public Reference[] Links { get; init; } = [];

    public bool Overdue(DateTimeOffset now) => !Done && (DueAt < now || DueDate < DateOnly.FromDateTime(now.DateTime));
    public bool Visible(string view, DateTimeOffset now) => view switch
    {
        "today" => Day == DateOnly.FromDateTime(now.DateTime) || Overdue(now),
        "important" => Starred,
        "planned" => DueDate != null || DueAt != null || RemindAt != null || StartAt != null,
        "*" => true,
        _ => ListId == view
    };

    public bool Matches(string term) =>
        new[] { Title, Notes }.Concat(Tags).Concat(Categories).Concat(Fields.Values)
            .Concat(Steps.Select(s => s.Title)).Concat(Links.Select(l => l.ObjectId))
            .Any(text => text.Contains(term, StringComparison.CurrentCultureIgnoreCase));
}

public static class LocalTime
{
    public static DateTimeOffset? Parse(string input, TimeZoneInfo zone)
    {
        if (string.IsNullOrWhiteSpace(input)) return null;
        if (!DateTime.TryParseExact(input.Trim(), ["yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss"],
                CultureInfo.InvariantCulture, DateTimeStyles.None, out var date)
            || zone.IsInvalidTime(date) || zone.IsAmbiguousTime(date))
            throw new ArgumentException("Use yyyy-MM-dd HH:mm, choosing a local time outside skipped or repeated hours.");
        return new DateTimeOffset(date, zone.GetUtcOffset(date));
    }
}
