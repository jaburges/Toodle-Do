using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace ToodleDo.Core;

public sealed class Rejected(int status, string detail) : Exception(detail)
{
    public int Status { get; } = status;
}

public sealed class AccessRejected(bool configured) : HttpRequestException(
    "Cloudflare Access rejected the request. Check the Access service token in General settings." +
    (configured ? "" : " This server requires an Access Client ID and Client Secret."))
{
    public bool Configured { get; } = configured;
}

public sealed class Api(HttpClient client, Preferences settings)
{
    private readonly Uri root = new(Wire.Endpoint(settings.Endpoint), "v1/");

    private async Task<HttpResponseMessage> Request(string method, string path, CancellationToken cancellation,
        Change? change = null)
    {
        using var request = new HttpRequestMessage(new HttpMethod(method), new Uri(root, path));
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", settings.Token);
        if (settings.AccessClientId.Length > 0)
        {
            request.Headers.TryAddWithoutValidation("CF-Access-Client-Id", settings.AccessClientId);
            request.Headers.TryAddWithoutValidation("CF-Access-Client-Secret", settings.AccessClientSecret);
        }
        if (change != null)
        {
            request.Headers.Add("Idempotency-Key", change.Key);
            if (change.Method != "POST")
                request.Headers.TryAddWithoutValidation("If-Match", change.Version.ToString(CultureInfo.InvariantCulture));
            if (change.Body != null) request.Content = JsonContent.Create(change.Body, options: Wire.Json);
        }
        var response = await client.SendAsync(request, cancellation);
        if (await AccessBlocked(response, cancellation))
        {
            response.Dispose();
            throw new AccessRejected(settings.AccessClientId.Length > 0);
        }
        if (response.IsSuccessStatusCode || method == "GET" && response.StatusCode == HttpStatusCode.NotFound)
            return response;

        using (response)
        {
            var code = (int)response.StatusCode;
            if (change != null && code is 400 or 404 or 409 or 412 or 422)
            {
                var detail = $"Server rejected {method} ({code}).";
                try
                {
                    var error = await response.Content.ReadFromJsonAsync<JsonObject>(cancellation);
                    detail = error?["detail"]?.ToString() ?? detail;
                }
                catch (JsonException) { }
                throw new Rejected(code, detail);
            }
            throw new HttpRequestException(code is 401 or 403
                ? "Check the owner token and permissions in General settings."
                : code is >= 300 and < 400 ? "Redirect refused. Enter the final server URL."
                : $"Server returned HTTP {code}.");
        }
    }

    // Toodle-Do always answers in JSON. Cloudflare Access answers a missing or wrong
    // service token with a redirect to its login page or an HTML 401/403.
    public static async Task<bool> AccessBlocked(HttpResponseMessage response, CancellationToken cancellation = default)
    {
        if (response.Headers.Location is { } location)
        {
            var origin = response.RequestMessage?.RequestUri;
            var target = location.IsAbsoluteUri ? location : origin == null ? null : new Uri(origin, location);
            var host = target?.Host.ToLowerInvariant() ?? "";
            if (host == "cloudflareaccess.com" || host.EndsWith(".cloudflareaccess.com", StringComparison.Ordinal))
                return true;
        }
        var type = response.Content.Headers.ContentType?.MediaType ?? "";
        if (type.Contains("json", StringComparison.OrdinalIgnoreCase)) return false;
        var code = (int)response.StatusCode;
        var forbidden = code is 401 or 403;
        if (!forbidden && !type.Contains("html", StringComparison.OrdinalIgnoreCase)) return false;
        var text = (await response.Content.ReadAsStringAsync(cancellation)).ToLowerInvariant();
        if (text.Contains("cloudflareaccess.com", StringComparison.Ordinal)) return true;
        var cloudflare = response.Headers.Contains("CF-Ray")
            || response.Headers.Server.Any(s => s.Product?.Name.Contains("cloudflare", StringComparison.OrdinalIgnoreCase) == true)
            || text.Contains("cloudflare", StringComparison.Ordinal);
        return forbidden && cloudflare;
    }

    private static async Task<Entity> ReadOne(HttpResponseMessage response, Change change, CancellationToken cancellation)
    {
        var result = await response.Content.ReadFromJsonAsync<JsonObject>(Wire.Json, cancellation)
            ?? throw new InvalidDataException("Expected a saved record.");
        var entity = Wire.Read(change.Collection, result);
        if (entity.Id != change.Id || entity.Version < 1)
            throw new InvalidDataException("Server returned the wrong record or version.");
        return entity;
    }

    private static string Path(Change change) => $"{change.Collection}/{Uri.EscapeDataString(change.Id)}";

    public async Task<Entity?> Send(Change change, CancellationToken cancellation)
    {
        using var response = await Request(change.Method, change.Method == "POST" ? change.Collection : Path(change),
            cancellation, change);
        return change.Method == "DELETE" ? null : await ReadOne(response, change, cancellation);
    }

    public async Task<Entity?> Find(Change change, CancellationToken cancellation)
    {
        using var response = await Request("GET", Path(change), cancellation);
        return response.StatusCode == HttpStatusCode.NotFound ? null : await ReadOne(response, change, cancellation);
    }

    private async Task<T[]> Collection<T>(string path, CancellationToken cancellation) where T : Entity
    {
        using var response = await Request("GET", path, cancellation);
        response.EnsureSuccessStatusCode();
        var items = await response.Content.ReadFromJsonAsync<T[]>(Wire.Json, cancellation);
        if (items == null || items.Any(i => string.IsNullOrEmpty(i.Id) || i.Version < 1)
            || items.Select(i => i.Id).Distinct().Count() != items.Length)
            throw new InvalidDataException($"Invalid {path} response.");
        return items;
    }

    public async Task<Snapshot> Pull(CancellationToken cancellation)
    {
        var lists = await Collection<TaskList>("lists", cancellation);
        var fields = await Collection<Field>("fields", cancellation);
        var tasks = await Collection<Todo>("tasks", cancellation);
        if (tasks.Any(t => !lists.Any(l => l.Id == t.ListId)))
            throw new InvalidDataException("Lists changed during sync. Retry to refresh.");
        return new(lists, tasks, fields);
    }
}
