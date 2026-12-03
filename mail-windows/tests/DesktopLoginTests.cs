using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Web;
using NeutboMail;

internal static class DesktopLoginTests
{
    private static readonly string Code = new('c', 64);
    private const string Token = "fixture-session";

    internal static async Task GoogleSignInReturnsToTheAppAsync()
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        using var handler = new Website();
        using var api = new MailApi(handler);
        using var loopback = new HttpClient(new HttpClientHandler { UseProxy = false });
        Task<HttpResponseMessage>? browser = null;
        var account = await api.SignInWithGoogleAsync(timeout.Token, location =>
        {
            var launch = Open(location);
            handler.Challenge = launch.Challenge;
            var local = new UriBuilder("http", "127.0.0.1", launch.Port, "/")
            {
                Query = $"state={launch.State}&code={Code}"
            }.Uri;
            browser = loopback.GetAsync(local, timeout.Token);
        });
        using var callback = await (browser ?? throw new InvalidOperationException("Did not open the browser."));
        if (!callback.IsSuccessStatusCode || account.Email != "desktop@neutbo.com" || handler.ExchangeCount != 1)
            throw new InvalidOperationException("The Google callback should open the user's mailbox through one session exchange.");
    }

    internal static async Task UnavailableServerDoesNotOpenBrowserAsync()
    {
        using var handler = new Website { Available = false };
        using var api = new MailApi(handler);
        try
        {
            await api.SignInWithGoogleAsync(CancellationToken.None,
                _ => throw new InvalidOperationException("Must check for server support before opening the browser."));
            throw new InvalidOperationException("An unavailable Google bridge should give a readable error.");
        }
        catch (MailApiException error) when (error.Code == 503) { }
        var account = await api.SignInAsync("desktop@neutbo.com", "fixture-password", CancellationToken.None);
        if (account.Email != "desktop@neutbo.com") throw new InvalidOperationException("Password login should still work.");
    }

    internal static async Task CancellingGoogleSignInClosesTheListenerAsync()
    {
        using var cancellation = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        using var handler = new Website();
        using var api = new MailApi(handler);
        int port = 0;
        try
        {
            await api.SignInWithGoogleAsync(cancellation.Token, location =>
            {
                port = Open(location).Port;
                cancellation.Cancel();
            });
            throw new InvalidOperationException("Google sign-in should stop when cancelled.");
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        if (port == 0 || handler.ExchangeCount != 0)
            throw new InvalidOperationException("A cancelled login must never exchange a code.");
        using var probe = new TcpListener(IPAddress.Loopback, port);
        probe.Start();
    }

    private static (int Port, string State, string Challenge) Open(Uri url)
    {
        if (url.Scheme != "https" || url.Host != "mail.neutbo.com" || url.AbsolutePath != "/api/oauth/desktop/google/start")
            throw new InvalidOperationException("The browser should start at Neutbo Mail's HTTPS login endpoint.");
        var query = HttpUtility.ParseQueryString(url.Query);
        if (!int.TryParse(query["port"], out int port) || port is < 1024 or > 65535 ||
            query["state"] is not { Length: 64 } state || query["challenge"] is not { Length: 64 } challenge ||
            query.Count != 3)
            throw new InvalidOperationException("The start URL should contain only the loopback port, state, and challenge.");
        return (port, state, challenge);
    }

    private sealed class Website : HttpMessageHandler
    {
        internal bool Available { get; init; } = true;
        internal string? Challenge { get; set; }
        internal int ExchangeCount { get; private set; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            if (request.RequestUri?.Host != "mail.neutbo.com" || request.RequestUri.Scheme != "https")
                throw new InvalidOperationException("Desktop sessions should only use the configured HTTPS origin.");
            switch (request.RequestUri.AbsolutePath)
            {
                case "/api/oauth/desktop/status" when request.Method == HttpMethod.Get:
                    return Json(new { enabled = Available });
                case "/api/oauth/desktop/exchange" when request.Method == HttpMethod.Post:
                    ExchangeCount++;
                    using (var body = JsonDocument.Parse(await request.Content!.ReadAsStringAsync(ct)))
                    {
                        string? code = body.RootElement.GetProperty("code").GetString();
                        string verifier = body.RootElement.GetProperty("verifier").GetString()!;
                        string hash = Convert.ToHexStringLower(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
                        if (code != Code || hash != Challenge)
                            throw new InvalidOperationException("The exchange should prove ownership of the browser challenge.");
                    }
                    return Json(new { token = Token });
                case "/api/login" when request.Method == HttpMethod.Post:
                    return Json(new { token = Token });
                case "/api/my/loginUserInfo" when request.Method == HttpMethod.Get:
                    if (!request.Headers.TryGetValues("Authorization", out var tokens) || tokens.Single() != Token)
                        throw new InvalidOperationException("The existing mailbox API should receive the issued Neutbo session.");
                    return Json(new { account = new { accountId = 1, email = "desktop@neutbo.com", name = "Desktop", allReceive = 0 } });
                default:
                    throw new InvalidOperationException("Unexpected request to the fixture server.");
            }
        }

        private static HttpResponseMessage Json(object data) => new(HttpStatusCode.OK)
        {
            Content = new StringContent(JsonSerializer.Serialize(new { code = 200, data }), Encoding.UTF8, "application/json")
        };
    }
}
