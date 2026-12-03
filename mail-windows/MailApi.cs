using System.Globalization;
using System.ComponentModel;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Json;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace NeutboMail;

public enum MailFolder { Inbox, Sent, Drafts, Starred, AllInboxes }
public enum MailSearchField { Subject, Body, Sender, Recipient }

public sealed record MailAccount(long AccountId, string Email, string Name, int AllReceive);
public sealed record MailPage(MailMessage[] List, int? Total = null, bool? HasMore = null);
public sealed record MailAttachment(string Key, string? Filename, int Type, string? MimeType)
{
    public string DisplayName => string.IsNullOrWhiteSpace(Filename) ? "附件" : Filename;
}

public sealed class MailMessage : INotifyPropertyChanged
{
    private int unread;
    private int isStar;
    private string? body;
    public event PropertyChangedEventHandler? PropertyChanged;
    public long EmailId { get; init; }
    public string? ExternalFolder { get; init; }
    public uint ExternalUidValidity { get; init; }
    public string? ExternalMessageId { get; init; }
    public string? ReplyToEmail { get; init; }
    public string? SendEmail { get; init; }
    public string? ToEmail { get; init; }
    public string? Name { get; init; }
    public string? Subject { get; init; }
    public string? Text { get; init; }
    public string? ListText { get; init; }
    public string? Content { get; init; }
    public string? CreateTime { get; init; }
    public int Type { get; init; }
    public int IsStar
    {
        get => isStar;
        set
        {
            if (isStar == value) return;
            isStar = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsStarred)));
        }
    }
    public bool IsStarred => IsStar != 0;
    public string FolderLabel => Type == 1 ? "已发送" : "收件箱";
    public int Unread
    {
        get => unread;
        set
        {
            if (unread == value) return;
            unread = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsUnread)));
        }
    }
    public MailAttachment[]? AttList { get; init; }
    internal MailboxSource? Source { get; set; }
    internal bool IsSummary { get; set; }
    public string MailboxLabel => Source?.Account.Email ?? "";
    public bool IsDraft => false;

    public string SubjectLine => string.IsNullOrWhiteSpace(Subject) ? "（无主题）" : Subject;
    public string Correspondent => Type == 1 ? ToEmail ?? "收件人" : string.IsNullOrWhiteSpace(Name) ? SendEmail ?? "发件人" : Name;
    public string Initial => string.IsNullOrWhiteSpace(Correspondent) ? "·" : StringInfo.GetNextTextElement(Correspondent, 0).ToUpperInvariant();
    internal DateTime TimestampUtc => DateTime.TryParse(CreateTime, CultureInfo.InvariantCulture,
        DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var utc) ? utc : DateTime.MinValue;
    public string DateLabel => TimestampUtc == DateTime.MinValue ? "" : TimestampUtc.ToLocalTime().ToString("MM/dd  HH:mm", CultureInfo.InvariantCulture);
    public string Body => body ??= !string.IsNullOrWhiteSpace(Text) ? Text : MailText.FromHtml(Content);
    public string Preview
    {
        get
        {
            string preview = ListText ?? Body;
            return preview[..Math.Min(preview.Length, 160)].ReplaceLineEndings(" ");
        }
    }
    public bool IsUnread => Type == 0 && Unread == 0;
}

public static partial class MailText
{
    [GeneratedRegex(@"<(script|style|head)\b[^>]*>[\s\S]*?</\1\s*>", RegexOptions.IgnoreCase, matchTimeoutMilliseconds: 250)]
    private static partial Regex NonContent();
    [GeneratedRegex(@"<br\b[^>]*>|</(?:p|div|li|tr|h[1-6])\s*>", RegexOptions.IgnoreCase, matchTimeoutMilliseconds: 250)]
    private static partial Regex LineBreaks();
    [GeneratedRegex(@"<!--[\s\S]*?-->|<[^>]+>", RegexOptions.None, matchTimeoutMilliseconds: 250)]
    private static partial Regex Tags();

    public static string FromHtml(string? html)
    {
        if (string.IsNullOrWhiteSpace(html)) return "";
        // This produces text for a native control, with no HTML execution or network loads.
        try
        {
            return WebUtility.HtmlDecode(Tags().Replace(LineBreaks().Replace(NonContent().Replace(html, ""), "\n"), "")).Trim();
        }
        catch (RegexMatchTimeoutException) { return ""; }
    }

    public static string ToHtml(string text) =>
        "<div>" + WebUtility.HtmlEncode(text).ReplaceLineEndings("<br>") + "</div>";
}

public sealed class MailApiException(string message, int code) : Exception(message)
{
    public int Code { get; } = code;
}

public sealed class MailApi : IDisposable
{
    private const string ProductionOrigin = "https://mail.neutbo.com";
    private static readonly string Origin = ConfiguredOrigin();
    internal static bool IsPreview => Origin != ProductionOrigin;
    internal static string LocalStorageFolder => IsPreview ? "NeutboMailPreview" : "NeutboMail";
    public const int PageSize = 20;
    internal const int AttachmentCountLimit = 10;
    internal const int AttachmentSizeLimit = 18 * 1024 * 1024;
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    private readonly HttpClient http;
    private string? token;

    private sealed record Envelope(int Code, string? Message, JsonElement Data);
    private sealed record SignInResult(string Token);
    private sealed record DesktopLoginStatus(bool Enabled);
    private sealed record Profile(MailAccount Account);

    public MailApi() : this(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false }) { }
    public MailApi(HttpMessageHandler handler) => http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(25) };

    private static string ConfiguredOrigin()
    {
        string? configured = typeof(MailApi).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .SingleOrDefault(attribute => attribute.Key == "MailServerOrigin")?.Value;
        if (configured == null) return ProductionOrigin;
        if (!Uri.TryCreate(configured, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps ||
            uri.UserInfo.Length != 0 || uri.PathAndQuery != "/" || uri.Fragment.Length != 0)
            throw new InvalidOperationException("The mailbox server must be an HTTPS origin.");
        return uri.GetLeftPart(UriPartial.Authority);
    }

    public async Task<MailAccount> SignInAsync(string email, string password, CancellationToken cancellationToken)
    {
        var result = await RequestAsync<SignInResult>(HttpMethod.Post, "login", new { email, password }, cancellationToken);
        return await LoadSignedInAccountAsync(result, cancellationToken);
    }

    internal async Task<MailAccount> SignInWithGoogleAsync(CancellationToken cancellationToken, Action<Uri>? openBrowser = null)
    {
        const string unavailable = "当前服务器尚未启用 Windows Google 登录。";
        DesktopLoginStatus status;
        try
        {
            status = await RequestAsync<DesktopLoginStatus>(HttpMethod.Get, "oauth/desktop/status", null, cancellationToken);
        }
        catch (MailApiException error) when (error.Code == 404)
        {
            throw new MailApiException(unavailable, 503);
        }
        if (!status.Enabled) throw new MailApiException(unavailable, 503);

        string state = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
        string verifier = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
        string challenge = Convert.ToHexStringLower(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromMinutes(5));
        try
        {
            using var listener = new LoopbackAuthorization("127.0.0.1");
            string query = FormattableString.Invariant($"?port={listener.RedirectUri.Port}&state={state}&challenge={challenge}");
            timeout.Token.ThrowIfCancellationRequested();
            (openBrowser ?? LoopbackAuthorization.OpenBrowser)(new Uri(Origin + "/api/oauth/desktop/google/start" + query));
            var callback = await listener.ReceiveAsync(state, timeout.Token);
            if (callback.Code is not { Length: 64 } code)
            {
                string message = callback.Error switch
                {
                    "bind_required" => "请先在 Neutbo Mail 网页使用 Google 登录，并完成邮箱绑定。",
                    "access_denied" => "已取消 Google 登录。",
                    _ => "未能完成 Google 登录，请返回这里重试。"
                };
                throw new MailApiException(message, 422);
            }
            var result = await RequestAsync<SignInResult>(HttpMethod.Post, "oauth/desktop/exchange", new { code, verifier }, timeout.Token);
            return await LoadSignedInAccountAsync(result, timeout.Token);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested && timeout.IsCancellationRequested)
        {
            throw new MailApiException("等待 Google 登录超时，请重试。", 408);
        }
        catch (SocketException)
        {
            throw new MailApiException("Windows 无法接收浏览器的登录结果，请重试。", 503);
        }
    }

    private async Task<MailAccount> LoadSignedInAccountAsync(SignInResult result, CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(result.Token)) throw new MailApiException("登录响应缺少会话信息。", 502);
        token = result.Token;
        try
        {
            var profile = await RequestAsync<Profile>(HttpMethod.Get, "my/loginUserInfo", null, cancellationToken);
            return profile.Account is { AccountId: > 0 } account
                ? account : throw new MailApiException("此账号暂无可用邮箱。", 502);
        }
        catch
        {
            ClearSession();
            throw;
        }
    }

    public Task<MailPage> ListAsync(MailAccount account, MailFolder folder, long before, CancellationToken cancellationToken,
        string search = "", MailSearchField field = MailSearchField.Subject) =>
        ListPageAsync(account, folder, before, PageSize, full: true, search, field, cancellationToken);

    private Task<MailPage> ListPageAsync(MailAccount account, MailFolder folder, long before, int size, bool full,
        string search, MailSearchField field, CancellationToken cancellationToken)
    {
        if (folder == MailFolder.Starred)
        {
            string starred = FormattableString.Invariant($"star/list?emailId={before}&size={PageSize}&full=1");
            return RequestAsync<MailPage>(HttpMethod.Get, starred, null, cancellationToken);
        }
        int type = folder == MailFolder.Sent ? 1 : 0;
        string path = FormattableString.Invariant(
            $"email/list?accountId={account.AccountId}&allReceive={account.AllReceive}&emailId={before}&size={size}&type={type}&timeSort=0&full={(full ? 1 : 0)}");
        if (!string.IsNullOrWhiteSpace(search))
        {
            var fieldName = field switch
            {
                MailSearchField.Body => "content",
                MailSearchField.Sender => "senderAddress",
                MailSearchField.Recipient => "recipientAddress",
                _ => "subject"
            };
            path += "&searchType=" + fieldName + "&text=" + Uri.EscapeDataString(search);
        }
        return RequestAsync<MailPage>(HttpMethod.Get, path, null, cancellationToken);
    }

    internal async Task<MailPage> ListUnreadAsync(MailAccount account, long before, string search, MailSearchField field, CancellationToken ct)
    {
        // The current Worker exposes read flags in its compact list, with a maximum batch of 50.
        // Keep one result as lookahead so pagination can continue past runs of read messages.
        const int scanSize = 50;
        long cursor = before;
        var matches = new List<MailMessage>(PageSize + 1);
        while (matches.Count <= PageSize)
        {
            ct.ThrowIfCancellationRequested();
            var page = await ListPageAsync(account, MailFolder.Inbox, cursor, scanSize, full: false, search, field, ct)
                .ConfigureAwait(false);
            var rows = page.List.Where(row => row.EmailId > 0 && (cursor == 0 || row.EmailId < cursor))
                .DistinctBy(row => row.EmailId).OrderByDescending(row => row.EmailId).ToArray();
            foreach (var row in rows.Where(row => row.IsUnread).Take(PageSize + 1 - matches.Count))
            {
                row.IsSummary = true;
                matches.Add(row);
            }
            if (rows.Length == 0 || page.List.Length < scanSize) break;
            cursor = rows[^1].EmailId;
        }
        bool more = matches.Count > PageSize;
        return new MailPage(matches.Take(PageSize).ToArray(), before == 0 && !more ? matches.Count : null, more);
    }

    internal async Task<MailMessage> ReadSummaryAsync(MailAccount account, MailMessage summary, CancellationToken ct)
    {
        if (summary.EmailId is <= 0 or long.MaxValue)
            throw new MailApiException("找不到这封邮件，请刷新列表。", 404);
        var page = await ListPageAsync(account, summary.Type == 1 ? MailFolder.Sent : MailFolder.Inbox,
            summary.EmailId + 1, 1, full: true, "", MailSearchField.Subject, ct).ConfigureAwait(false);
        return page.List.FirstOrDefault(row => row.EmailId == summary.EmailId)
            ?? throw new MailApiException("找不到这封邮件，请刷新列表。", 404);
    }

    public async Task<MailPage> SearchAllAsync(MailAccount account, string search, MailSearchField field,
        long before, CancellationToken cancellationToken)
    {
        var pages = await Task.WhenAll(
            ListAsync(account, MailFolder.Inbox, before, cancellationToken, search, field),
            ListAsync(account, MailFolder.Sent, before, cancellationToken, search, field)).ConfigureAwait(false);
        // Both endpoints sort by the same unique email ID. The last merged ID is the cursor for both.
        var rows = pages.SelectMany(page => page.List).OrderByDescending(message => message.EmailId).Take(PageSize).ToArray();
        return new MailPage(rows, pages.All(page => page.Total.HasValue) ? pages.Sum(page => page.Total) : null);
    }

    public Task SetStarAsync(long emailId, bool starred, CancellationToken cancellationToken) =>
        starred
            ? RequestAsync<JsonElement>(HttpMethod.Post, "star/add", new { emailId }, cancellationToken)
            : RequestAsync<JsonElement>(HttpMethod.Delete,
                FormattableString.Invariant($"star/cancel?emailId={emailId}"), null, cancellationToken);

    public Task MarkReadAsync(long emailId, CancellationToken cancellationToken) =>
        MarkReadBatchAsync([emailId], cancellationToken);

    internal Task MarkReadBatchAsync(long[] emailIds, CancellationToken cancellationToken) =>
        RequestAsync<JsonElement>(HttpMethod.Put, "email/read", new { emailIds }, cancellationToken);

    public Task<ExternalMailboxConfig[]> ListExternalMailboxesAsync(CancellationToken cancellationToken) =>
        RequestAsync<ExternalMailboxConfig[]>(HttpMethod.Get, "my/external-mailboxes", null, cancellationToken);

    public Task<ExternalMailboxConfig> SaveExternalMailboxAsync(string provider, string email, string name,
        CancellationToken cancellationToken) =>
        RequestAsync<ExternalMailboxConfig>(HttpMethod.Put, "my/external-mailboxes", new { provider, email, name }, cancellationToken);

    public Task RemoveExternalMailboxAsync(string id, CancellationToken cancellationToken) =>
        RequestAsync<JsonElement>(HttpMethod.Delete, "my/external-mailboxes/" + Uri.EscapeDataString(id), null, cancellationToken);

    public async Task SendAsync(MailAccount account, string[] to, string[] cc, string[] bcc, MailDraft draft, CancellationToken cancellationToken)
    {
        if (draft.Files.Length > AttachmentCountLimit)
            throw new MailApiException("每封邮件最多添加 10 个附件。", 400);
        var attachments = new List<object>(draft.Files.Length);
        long remaining = AttachmentSizeLimit;
        foreach (var file in draft.Files)
        {
            using var data = new MemoryStream();
            try
            {
                if (file.FromMailbox)
                    await DownloadAsync(file.Location, data, cancellationToken, remaining).ConfigureAwait(false);
                else
                {
                    await using var input = new FileStream(file.Location, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, useAsync: true);
                    if (input.Length > remaining) throw AttachmentTooLarge();
                    await CopyBoundedAsync(input, data, remaining, cancellationToken).ConfigureAwait(false);
                }
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or HttpRequestException)
            {
                throw new MailApiException($"无法读取附件「{file.Filename}」。请检查文件是否仍然可用。", 400);
            }
            catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
            {
                throw new MailApiException($"读取附件「{file.Filename}」超时。", 408);
            }
            if (data.Length == 0) throw new MailApiException($"附件「{file.Filename}」是空文件。请移除后再发送。", 400);
            remaining -= data.Length;
            var contentType = AttachmentMediaType(file);
            attachments.Add(new
            {
                filename = file.Filename,
                content = Convert.ToBase64String(data.GetBuffer(), 0, (int)data.Length),
                contentType,
                type = contentType,
                size = data.Length
            });
        }

        await RequestAsync<JsonElement>(HttpMethod.Post, "email/send", new
        {
            accountId = account.AccountId, name = account.Name,
            receiveEmail = to, ccEmail = cc, bccEmail = bcc,
            subject = draft.Subject.Trim(), content = MailText.ToHtml(draft.Body), text = draft.Body,
            sendType = draft.SendType, emailId = draft.EmailId,
            manyType = "together", attachments
        }, cancellationToken).ConfigureAwait(false);
    }

    private static string AttachmentMediaType(ComposeFile file)
    {
        if (MediaTypeHeaderValue.TryParse(file.MimeType, out var mime) && mime.MediaType is { Length: > 0 } type) return type;
        return Path.GetExtension(file.Filename).ToLowerInvariant() switch
        {
            ".pdf" => "application/pdf",
            ".txt" => "text/plain",
            ".csv" => "text/csv",
            ".png" => "image/png",
            ".jpg" or ".jpeg" => "image/jpeg",
            ".gif" => "image/gif",
            ".webp" => "image/webp",
            ".zip" => "application/zip",
            _ => "application/octet-stream"
        };
    }

    public async Task SignOutAsync(CancellationToken cancellationToken)
    {
        try { await RequestAsync<JsonElement>(HttpMethod.Delete, "logout", null, cancellationToken); }
        finally { ClearSession(); }
    }

    public void ClearSession() => token = null;

    public async Task DownloadAsync(string key, Stream destination, CancellationToken cancellationToken, long? maximumLength = null)
    {
        const string prefix = "attachments/";
        string file = key?.StartsWith(prefix, StringComparison.Ordinal) == true ? key[prefix.Length..] : "";
        if (file.Length == 0 || file is "." or ".." || file.IndexOfAny(['/', '\\']) >= 0)
            throw new MailApiException("此附件地址无法打开。", 400);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(http.Timeout);
        using var response = await http.GetAsync(Origin + "/" + prefix + Uri.EscapeDataString(file),
            HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode) throw new MailApiException("附件下载失败。", (int)response.StatusCode);
        if (maximumLength == null)
        {
            await response.Content.CopyToAsync(destination, timeout.Token).ConfigureAwait(false);
            return;
        }
        if (response.Content.Headers.ContentLength > maximumLength) throw AttachmentTooLarge();
        await using var stream = await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
        await CopyBoundedAsync(stream, destination, maximumLength.Value, timeout.Token).ConfigureAwait(false);
    }

    internal static async Task CopyBoundedAsync(Stream source, Stream destination, long maximum, CancellationToken cancellationToken)
    {
        byte[] block = new byte[81920];
        int read;
        while ((read = await source.ReadAsync(block, cancellationToken).ConfigureAwait(false)) != 0)
        {
            maximum -= read;
            if (maximum < 0) throw AttachmentTooLarge();
            await destination.WriteAsync(block.AsMemory(0, read), cancellationToken).ConfigureAwait(false);
        }
    }

    internal static MailApiException AttachmentTooLarge() => new("附件合计最多 18 MB。", 400);

    private async Task<T> RequestAsync<T>(HttpMethod method, string path, object? payload, CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(method, Origin + "/api/" + path);
        request.Headers.TryAddWithoutValidation("Accept-Language", "zh");
        if (token != null) request.Headers.TryAddWithoutValidation("Authorization", token);
        if (payload != null) request.Content = JsonContent.Create(payload, options: JsonOptions);

        using var response = await http.SendAsync(request, cancellationToken);
        if (!response.IsSuccessStatusCode)
            throw new MailApiException($"邮箱服务返回错误（{(int)response.StatusCode}）。", (int)response.StatusCode);
        Envelope? result;
        try { result = await response.Content.ReadFromJsonAsync<Envelope>(JsonOptions, cancellationToken); }
        catch (JsonException) { throw new MailApiException("邮箱服务返回了无法读取的响应。", 502); }
        if (result == null) throw new MailApiException("邮箱服务未返回数据。", 502);
        if (result.Code != 200) throw new MailApiException(result.Message ?? "操作失败，请稍后重试。", result.Code);
        if (typeof(T) == typeof(JsonElement)) return (T)(object)result.Data;
        try
        {
            return result.Data.Deserialize<T>(JsonOptions)
                ?? throw new MailApiException("邮箱服务返回的数据不完整。", 502);
        }
        catch (Exception error) when (error is JsonException or InvalidOperationException)
        {
            throw new MailApiException("邮箱服务返回的数据不完整。", 502);
        }
    }

    public void Dispose() => http.Dispose();
}
