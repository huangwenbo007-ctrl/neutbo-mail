using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace NeutboMail;

internal sealed record ExternalOAuthGrant(string AccessToken, string RefreshToken, DateTimeOffset ExpiresAt);

internal sealed class ExternalOAuth
{
    private sealed record Provider(string Authorize, string Token, string Scope, string RedirectHost, bool Google);
    private static readonly HttpClient DefaultHttp = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
        { Timeout = TimeSpan.FromSeconds(25) };
    private readonly HttpClient http;
    private readonly Action<Uri> openBrowser;

    internal ExternalOAuth(HttpClient? http = null, Action<Uri>? openBrowser = null)
    {
        this.http = http ?? DefaultHttp;
        this.openBrowser = openBrowser ?? (url =>
        {
            try { Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true })?.Dispose(); }
            catch (System.ComponentModel.Win32Exception)
            { throw new MailApiException("无法打开默认浏览器。请检查 Windows 浏览器设置。", 503); }
        });
    }

    private static Provider GetProvider(string provider) => provider switch
    {
        "gmail" => new("https://accounts.google.com/o/oauth2/v2/auth", "https://oauth2.googleapis.com/token",
            "https://mail.google.com/", "127.0.0.1", true),
        "outlook" => new("https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize",
            "https://login.microsoftonline.com/consumers/oauth2/v2.0/token",
            "https://outlook.office.com/IMAP.AccessAsUser.All https://outlook.office.com/SMTP.Send offline_access",
            "localhost", false),
        _ => throw new MailApiException("此邮箱服务不支持浏览器授权。", 400)
    };

    public async Task<ExternalOAuthGrant> AuthorizeAsync(string provider, string email, string clientId,
        string? clientSecret, CancellationToken ct)
    {
        var settings = GetProvider(provider);
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromMinutes(3));
        try
        {
            var redirect = new UriBuilder("http", settings.RedirectHost, ((IPEndPoint)listener.LocalEndpoint).Port, "/").Uri;
            string verifier = Base64Url(RandomNumberGenerator.GetBytes(32));
            string state = Base64Url(RandomNumberGenerator.GetBytes(32));
            var parameters = new Dictionary<string, string>
            {
                ["client_id"] = clientId, ["redirect_uri"] = redirect.AbsoluteUri, ["response_type"] = "code",
                ["scope"] = settings.Scope, ["state"] = state, ["login_hint"] = email,
                ["code_challenge"] = Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier))),
                ["code_challenge_method"] = "S256", ["prompt"] = settings.Google ? "consent" : "select_account"
            };
            if (settings.Google) parameters["access_type"] = "offline";
            using var query = new FormUrlEncodedContent(parameters);
            openBrowser(new Uri(settings.Authorize + "?" + await query.ReadAsStringAsync(timeout.Token)));
            string code = await ReceiveCodeAsync(listener, redirect, state, timeout.Token);
            return await ExchangeAsync(settings, clientId, clientSecret, new()
            {
                ["grant_type"] = "authorization_code", ["code"] = code,
                ["code_verifier"] = verifier, ["redirect_uri"] = redirect.AbsoluteUri
            }, null, timeout.Token);
        }
        finally { listener.Stop(); }
    }

    public Task<ExternalOAuthGrant> RefreshAsync(string provider, string clientId, string? clientSecret,
        string refreshToken, CancellationToken ct) => ExchangeAsync(GetProvider(provider), clientId, clientSecret, new()
        {
            ["grant_type"] = "refresh_token", ["refresh_token"] = refreshToken
        }, refreshToken, ct);

    private async Task<ExternalOAuthGrant> ExchangeAsync(Provider settings, string clientId, string? clientSecret,
        Dictionary<string, string> fields, string? existingRefreshToken, CancellationToken ct)
    {
        fields["client_id"] = clientId;
        if (settings.Google && !string.IsNullOrEmpty(clientSecret)) fields["client_secret"] = clientSecret;
        if (!settings.Google) fields["scope"] = settings.Scope;
        using var form = new FormUrlEncodedContent(fields);
        using var response = await http.PostAsync(settings.Token, form, ct);
        TokenResponse? token;
        try { token = await response.Content.ReadFromJsonAsync<TokenResponse>(ct); }
        catch (JsonException) { token = null; }
        if (!response.IsSuccessStatusCode || token?.AccessToken is not { Length: > 0 } access || token.ExpiresIn <= 0)
        {
            string message = token?.Error switch
            {
                "invalid_client" or "unauthorized_client" => "邮箱平台未接受桌面应用凭证，请检查客户端设置。",
                "invalid_grant" => "邮箱授权已失效，请在管理邮箱中重新授权。",
                _ => "暂时无法从邮箱平台取得授权，请检查平台设置后重试。"
            };
            throw new MailApiException(message, 422);
        }
        string? refresh = string.IsNullOrEmpty(token.RefreshToken) ? existingRefreshToken : token.RefreshToken;
        if (refresh == null) throw new MailApiException("邮箱平台未提供持续访问权限，请重新授权。", 422);
        return new(access, refresh, DateTimeOffset.UtcNow.AddSeconds(token.ExpiresIn));
    }

    private static async Task<string> ReceiveCodeAsync(TcpListener listener, Uri redirect, string state, CancellationToken ct)
    {
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync(ct);
            using var connection = CancellationTokenSource.CreateLinkedTokenSource(ct);
            connection.CancelAfter(TimeSpan.FromSeconds(4));
            try
            {
                using var stream = client.GetStream();
                string? target = await ReadTargetAsync(stream, connection.Token);
                var received = target != null && target.StartsWith("/?", StringComparison.Ordinal) &&
                    Uri.TryCreate(redirect, target, out var callback) ? System.Web.HttpUtility.ParseQueryString(callback.Query) : null;
                if (received?.GetValues("state") is not [var receivedState] ||
                    !CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(receivedState), Encoding.ASCII.GetBytes(state)))
                {
                    await RespondAsync(stream, false, "这个请求不属于正在进行的邮箱授权。", connection.Token);
                    continue;
                }
                string? code = received.GetValues("code") is [var validCode] ? validCode : null;
                bool authorized = !string.IsNullOrEmpty(code) && received["error"] == null;
                await RespondAsync(stream, authorized, authorized ? "已收到授权，请返回 Neutbo Mail 查看连接结果。" : "邮箱授权未完成。", connection.Token);
                if (authorized) return code!;
                throw new MailApiException("邮箱授权未完成。请在浏览器中同意访问后重试。", 422);
            }
            catch (IOException) when (!ct.IsCancellationRequested) { }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested) { }
        }
    }

    private static async Task<string?> ReadTargetAsync(NetworkStream stream, CancellationToken ct)
    {
        var buffer = new byte[8192];
        int count = 0;
        while (count < buffer.Length)
        {
            int read = await stream.ReadAsync(buffer.AsMemory(count), ct);
            if (read == 0) return null;
            count += read;
            string request = Encoding.ASCII.GetString(buffer, 0, count);
            if (!request.Contains("\r\n\r\n", StringComparison.Ordinal)) continue;
            string[] line = request[..request.IndexOf("\r\n", StringComparison.Ordinal)].Split(' ');
            return line is ["GET", var target, "HTTP/1.1" or "HTTP/1.0"] ? target : null;
        }
        return null;
    }

    private static async Task RespondAsync(NetworkStream stream, bool success, string message, CancellationToken ct)
    {
        const string headers = "Content-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n";
        byte[] body = Encoding.UTF8.GetBytes(message);
        string status = success ? "200 OK" : "400 Bad Request";
        await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 {status}\r\n{headers}Content-Length: {body.Length}\r\n\r\n"), ct);
        await stream.WriteAsync(body, ct);
    }

    private static string Base64Url(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    private sealed record TokenResponse(
        [property: JsonPropertyName("access_token")] string? AccessToken,
        [property: JsonPropertyName("refresh_token")] string? RefreshToken,
        [property: JsonPropertyName("expires_in")] int ExpiresIn,
        [property: JsonPropertyName("error")] string? Error);
}
