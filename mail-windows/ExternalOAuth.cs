using System.Net.Http;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace NeutboMail;

internal sealed record ExternalOAuthGrant(string AccessToken, string RefreshToken, DateTimeOffset ExpiresAt)
{
    public override string ToString() => nameof(ExternalOAuthGrant);
}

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
        this.openBrowser = openBrowser ?? LoopbackAuthorization.OpenBrowser;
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
        using var listener = new LoopbackAuthorization(settings.RedirectHost);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromMinutes(3));
        var redirect = listener.RedirectUri;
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
        var callback = await listener.ReceiveAsync(state, timeout.Token);
        if (callback.Code == null)
            throw new MailApiException("邮箱授权未完成。请在浏览器中同意访问后重试。", 422);
        return await ExchangeAsync(settings, clientId, clientSecret, new()
        {
            ["grant_type"] = "authorization_code", ["code"] = callback.Code,
            ["code_verifier"] = verifier, ["redirect_uri"] = redirect.AbsoluteUri
        }, null, timeout.Token);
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
                "invalid_grant" => "邮箱授权已失效。请打开「添加外部邮箱」，选择该账号并重新授权。",
                _ => "暂时无法从邮箱平台取得授权，请检查平台设置后重试。"
            };
            throw new MailApiException(message, 422);
        }
        string? refresh = string.IsNullOrEmpty(token.RefreshToken) ? existingRefreshToken : token.RefreshToken;
        if (refresh == null) throw new MailApiException("邮箱平台未提供持续访问权限，请重新授权。", 422);
        return new(access, refresh, DateTimeOffset.UtcNow.AddSeconds(token.ExpiresIn));
    }

    private static string Base64Url(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    private sealed record TokenResponse(
        [property: JsonPropertyName("access_token")] string? AccessToken,
        [property: JsonPropertyName("refresh_token")] string? RefreshToken,
        [property: JsonPropertyName("expires_in")] int ExpiresIn,
        [property: JsonPropertyName("error")] string? Error);
}
