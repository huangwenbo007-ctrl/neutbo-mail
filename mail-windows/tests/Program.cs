using System.Net;
using System.Net.Http;
using System.Text;
using NeutboMail;

await RefreshRecoversFromTransientCredentialStoreErrorAsync();
Console.WriteLine("PASS OAuth refresh retries saving a rotated credential after a transient store error.");
CredentialDescriptionsOmitSecrets();
Console.WriteLine("PASS Credential descriptions omit passwords, client secrets and tokens.");
await UnifiedInboxTests.RetryResumesOnlyTheFailedMailboxAsync();
Console.WriteLine("PASS A unified inbox retry recovers only the failed mailbox at its previous cursor.");
AttachmentNamesFollowWindowsSaveRules();
Console.WriteLine("PASS The suggested attachment name follows Windows save rules.");
await DesktopLoginTests.GoogleSignInReturnsToTheAppAsync();
Console.WriteLine("PASS Google sign-in returns to the app and opens the cloud mailbox.");
await DesktopLoginTests.UnavailableServerDoesNotOpenBrowserAsync();
Console.WriteLine("PASS When the server cannot start Google sign-in, password login remains available.");
await DesktopLoginTests.CancellingGoogleSignInClosesTheListenerAsync();
Console.WriteLine("PASS Cancelling Google sign-in closes its loopback listener.");

static async Task RefreshRecoversFromTransientCredentialStoreErrorAsync()
{
    using var tokenProvider = new TokenProvider();
    using var http = new HttpClient(tokenProvider);
    using var timeLimit = new CancellationTokenSource(TimeSpan.FromSeconds(5));
    var mailbox = new ExternalMailboxConfig("fixture", "outlook", "reader@example.test", "");
    var saved = new ExternalCredential(null, "fixture-client", null, "fixture-previous-refresh");
    var storage = new CredentialStorage(saved);
    var authorization = new ExternalAuthorization(new ExternalOAuth(http), mailbox, saved, storage.Save);

    try
    {
        await authorization.GetAsync(timeLimit.Token);
        throw new InvalidOperationException("Expected the temporary credential store error.");
    }
    catch (IOException) { }

    var access = await authorization.GetAsync(timeLimit.Token);
    if (access != "fixture-access" || storage.Persisted.RefreshToken != "fixture-rotated-refresh" || tokenProvider.Requests != 1)
        throw new InvalidOperationException("The retry should use the valid grant and persist its new refresh token.");
}

static void CredentialDescriptionsOmitSecrets()
{
    const string appPassword = "fixture-app-password";
    const string clientSecret = "fixture-client-secret";
    const string refreshToken = "fixture-refresh-token";
    const string accessToken = "fixture-access-token";
    var stored = new ExternalCredential(appPassword, "fixture-client-id", clientSecret, refreshToken);
    var grant = new ExternalOAuthGrant(accessToken, refreshToken, DateTimeOffset.UtcNow);
    string description = $"{stored} {grant}";
    if (new[] { appPassword, clientSecret, refreshToken, accessToken }.Any(description.Contains))
        throw new InvalidOperationException("Credential descriptions must omit secret values.");
}

static void AttachmentNamesFollowWindowsSaveRules()
{
    var samples = new (string Original, string Expected)[]
    {
        ("AUX.txt", "_AUX.txt"),
        ("LPT².tar.gz", "_LPT².tar.gz"),
        ("年度报表.csv. ", "年度报表.csv"),
        ("计划表.xlsx", "计划表.xlsx"),
        ("只读\u202E说明.pdf", "只读说明.pdf"),
        (" . ", "附件")
    };
    if (samples.Any(sample => AttachmentFileName.Suggest(sample.Original) != sample.Expected))
        throw new InvalidOperationException("The attachment suggestion should keep usable names and normalize names Windows rejects.");
    var longName = AttachmentFileName.Suggest(new string('表', 260) + ".pdf");
    if (longName.Length > 255 || !longName.EndsWith(".pdf", StringComparison.Ordinal))
        throw new InvalidOperationException("A long attachment suggestion should keep the file extension.");
}

sealed class TokenProvider : HttpMessageHandler
{
    public int Requests { get; private set; }

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Requests++;
        return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StringContent(
                """{"access_token":"fixture-access","refresh_token":"fixture-rotated-refresh","expires_in":3600}""",
                Encoding.UTF8, "application/json")
        });
    }
}

sealed class CredentialStorage(ExternalCredential original)
{
    public ExternalCredential Persisted { get; private set; } = original;
    private bool once;

    public void Save(ExternalCredential updated)
    {
        if (!once)
        {
            once = true;
            throw new IOException("Fixture: credential store temporarily unavailable.");
        }
        Persisted = updated;
    }
}
