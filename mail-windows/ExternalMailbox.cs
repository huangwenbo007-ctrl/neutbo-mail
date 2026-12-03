using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text.Json;
using MailKit;
using MailKit.Net.Imap;
using MailKit.Net.Proxy;
using MailKit.Net.Smtp;
using MailKit.Search;
using MailKit.Security;
using MimeKit;
using MimeKit.IO;

namespace NeutboMail;

internal interface IExternalMailbox
{
    Task<MailPage> ListAsync(MailFolder current, MailMessage? before, string search, MailSearchField field, CancellationToken ct,
        bool unreadOnly = false);
    Task<MailMessage> ReadAsync(MailMessage summary, CancellationToken ct);
    Task MarkReadAsync(MailMessage summary, CancellationToken ct);
    Task MarkReadBatchAsync(IReadOnlyList<MailMessage> messages, CancellationToken ct);
    Task SetStarAsync(MailMessage summary, bool starred, CancellationToken ct);
    Task DownloadAsync(string key, Stream destination, CancellationToken ct, long? remaining = null);
    Task<string?> SendAsync(MailAccount sender, string[] to, string[] cc, string[] bcc, MailDraft draft, CancellationToken ct);
}

internal sealed record ExternalConnectionCheck(string? IncomingError, string? OutgoingError)
{
    public bool Connected => IncomingError == null && OutgoingError == null;
    public string Details => $"收信：{IncomingError ?? "已连接"}\n发信：{OutgoingError ?? "已连接"}";
}

internal sealed class ExternalMailbox(ExternalMailboxConfig config, ExternalAuthorization authorization) : IExternalMailbox
{
    private const uint MaximumMessageSize = 64 * 1024 * 1024;
    private const MessageSummaryItems ListFields = MessageSummaryItems.UniqueId | MessageSummaryItems.Envelope |
        MessageSummaryItems.InternalDate | MessageSummaryItems.Flags;
    private sealed record Servers(string ImapHost, string SmtpHost, int SmtpPort, SecureSocketOptions SmtpSecurity);
    private sealed record AttachmentLocation(string Folder, uint Validity, uint Uid, int Index);
    private Servers Server => config.Provider switch
    {
        "qq" => new("imap.qq.com", "smtp.qq.com", 465, SecureSocketOptions.SslOnConnect),
        "netease" => new("imap.163.com", "smtp.163.com", 465, SecureSocketOptions.SslOnConnect),
        "gmail" => new("imap.gmail.com", "smtp.gmail.com", 465, SecureSocketOptions.SslOnConnect),
        "outlook" => new("outlook.office365.com", "smtp-mail.outlook.com", 587, SecureSocketOptions.StartTls),
        _ => throw new MailApiException("此邮箱服务暂不支持。", 400)
    };


    private async Task AuthenticateAsync(IMailService client, CancellationToken ct)
    {
        string credential = await authorization.GetAsync(ct);
        if (authorization.UsesOAuth)
            await client.AuthenticateAsync(new SaslMechanismOAuth2(config.Email, credential), ct);
        else
            await client.AuthenticateAsync(config.Email, credential, ct);
    }

    private async Task OpenImapAsync(ImapClient client, CancellationToken ct)
    {
        string host = Server.ImapHost;
        client.ProxyClient = CreateProxyClient(host, 993);
        await client.ConnectAsync(host, 993, SecureSocketOptions.SslOnConnect, ct);
        if (config.Provider == "netease" && client.Capabilities.Contains("ID"))
            await client.IdentifyAsync(new ImapImplementation
            {
                Name = "Neutbo Mail", Version = typeof(ExternalMailbox).Assembly.GetName().Version?.ToString(3)
            }, ct);
        await AuthenticateAsync(client, ct);
    }

    private async Task OpenSmtpAsync(SmtpClient client, CancellationToken ct)
    {
        var server = Server;
        client.ProxyClient = CreateProxyClient(server.SmtpHost, server.SmtpPort);
        await client.ConnectAsync(server.SmtpHost, server.SmtpPort, server.SmtpSecurity, ct);
        await AuthenticateAsync(client, ct);
    }

    internal static IProxyClient? CreateProxyClient(string host, int port, IWebProxy? systemProxy = null)
    {
        var endpoint = new UriBuilder(Uri.UriSchemeHttps, host, port).Uri;
        var proxy = systemProxy ?? HttpClient.DefaultProxy;
        if (proxy.IsBypassed(endpoint) || proxy.GetProxy(endpoint) is not { } address || address == endpoint)
            return null;
        return address.Scheme switch
        {
            "http" => new HttpProxyClient(address.IdnHost, address.Port),
            "https" => new HttpsProxyClient(address.IdnHost, address.Port),
            "socks5" => new Socks5Client(address.IdnHost, address.Port < 0 ? 1080 : address.Port),
            _ => throw new MailApiException("当前系统代理不支持邮件连接。请使用 HTTP、HTTPS 或 SOCKS5 代理。", 503)
        };
    }

    public async Task<ExternalConnectionCheck> VerifyAsync(CancellationToken ct)
    {
        var results = await Task.WhenAll(CheckAsync(incoming: true, ct), CheckAsync(incoming: false, ct));
        return new ExternalConnectionCheck(results[0], results[1]);
    }

    private async Task<string?> CheckAsync(bool incoming, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(18));
        try
        {
            if (incoming)
            {
                using var imap = new ImapClient { Timeout = 15000 };
                await OpenImapAsync(imap, timeout.Token);
                await imap.Inbox.OpenAsync(FolderAccess.ReadOnly, timeout.Token);
            }
            else
            {
                using var smtp = new SmtpClient { Timeout = 15000 };
                await OpenSmtpAsync(smtp, timeout.Token);
            }
            return null;
        }
        catch (Exception error) when (!ct.IsCancellationRequested && ExternalMailErrors.IsExpected(error))
        {
            if (config.Provider == "outlook" && incoming &&
                error is (MailKit.Security.AuthenticationException or ServiceNotAuthenticatedException or CommandException))
                return "请在 Outlook 网页设置中启用 IMAP，再检查当前账号的授权。";
            return error is OperationCanceledException or TimeoutException or SocketException
                ? "无法连接邮件服务器，请检查网络和 Windows 系统代理。"
                : ExternalMailErrors.Describe(error);
        }
    }

    private static async Task<IMailFolder?> FindSentAsync(ImapClient client, CancellationToken ct)
    {
        if ((client.Capabilities.Contains(ImapCapability.SpecialUse) || client.Capabilities.Contains(ImapCapability.XList)) &&
            client.GetFolder(SpecialFolder.Sent) is { } sent) return sent;
        foreach (var ns in client.PersonalNamespaces)
        {
            var folders = await client.GetFoldersAsync(ns, cancellationToken: ct);
            var match = folders.FirstOrDefault(folder => folder.Attributes.HasFlag(FolderAttributes.Sent) ||
                folder.Name is "Sent" or "Sent Items" or "Sent Messages" or "已发送" or "已发送邮件");
            if (match != null) return match;
        }
        return null;
    }

    public async Task<MailPage> ListAsync(MailFolder current, MailMessage? before, string search, MailSearchField field, CancellationToken ct,
        bool unreadOnly = false)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(35));
        ct = timeout.Token;
        using var client = new ImapClient { Timeout = 15000 };
        await OpenImapAsync(client, ct);
        bool sent = current == MailFolder.Sent;
        bool starredOnly = current == MailFolder.Starred;
        var folder = sent ? await FindSentAsync(client, ct) : client.Inbox;
        if (folder == null) return new MailPage([], 0);
        await folder.OpenAsync(FolderAccess.ReadOnly, ct);
        return await ListFolderPageAsync(folder, before, search, field, sent,
            client.Capabilities.Contains(ImapCapability.Partial), ct, unreadOnly, starredOnly);
    }

    private static async Task<MailPage> ListFolderPageAsync(IMailFolder folder, MailMessage? before, string search,
        MailSearchField field, bool sent, bool supportsPartial, CancellationToken ct, bool unreadOnly, bool starredOnly)
    {
        uint validity = folder.UidValidity;
        string path = folder.FullName;
        if (before != null && (before.ExternalUidValidity != validity || before.ExternalFolder != path))
            throw new MailApiException("文件夹的邮件索引已变化，请刷新列表。", 409);
        int count = folder.Count;
        const int limit = MailApi.PageSize + 1;
        if (count == 0 || before?.EmailId == 1) return new MailPage([], before == null ? 0 : null, false);

        if (!unreadOnly && !starredOnly && before == null && search.Length == 0)
        {
            int start = Math.Max(0, count - limit);
            var recent = await folder.FetchAsync(start, count - 1, ListFields, ct);
            return MaterializePage(recent.Where(row => row.Index >= start && row.Index < count), count,
                count > MailApi.PageSize);
        }

        var query = search.Length == 0 ? SearchQuery.All : field switch
        {
            MailSearchField.Body => SearchQuery.BodyContains(search),
            MailSearchField.Sender => SearchQuery.FromContains(search),
            MailSearchField.Recipient => SearchQuery.ToContains(search),
            _ => SearchQuery.SubjectContains(search)
        };
        if (unreadOnly) query = query.And(SearchQuery.NotSeen);
        if (starredOnly) query = query.And(SearchQuery.Flagged);
        if (before != null)
            query = query.And(SearchQuery.Uids(new UniqueIdRange(validity, 1, (uint)before.EmailId - 1)));
        IList<UniqueId>? ids = null;
        int matched = 0;
        if (supportsPartial)
        {
            try
            {
                var results = await folder.SearchAsync(SearchOptions.Count, query, new PartialRange(-1, -limit), ct);
                ids = results.UniqueIds;
                matched = results.Count;
            }
            catch (NotSupportedException) { }
        }
        if (ids == null)
        {
            ids = await folder.SearchAsync(query, ct);
            matched = ids.Count;
        }
        var page = ids.Where(id => before == null || id.Id < before.EmailId)
            .OrderByDescending(id => id.Id).Take(limit).ToArray();
        int? total = before == null ? matched : !unreadOnly && !starredOnly && search.Length == 0 ? count : null;
        if (page.Length == 0) return MaterializePage([], total, false);
        var summaries = await folder.FetchAsync(page, ListFields, ct);
        return MaterializePage(summaries.Where(row => page.Contains(row.UniqueId)), total,
            matched > MailApi.PageSize);

        MailPage MaterializePage(IEnumerable<IMessageSummary> summaries, int? fullCount, bool moreAvailable)
        {
            if (folder.UidValidity != validity)
                throw new MailApiException("文件夹的邮件索引已变化，请刷新列表。", 409);
            var rows = summaries.Where(row => row.UniqueId.IsValid).DistinctBy(row => row.UniqueId)
                .OrderByDescending(row => row.UniqueId.Id).Take(MailApi.PageSize).Select(row =>
            {
                var envelope = row.Envelope;
                var sender = envelope?.From?.Mailboxes.FirstOrDefault();
                return new MailMessage
                {
                    EmailId = row.UniqueId.Id, ExternalFolder = path, ExternalUidValidity = validity,
                    ExternalMessageId = envelope?.MessageId, Subject = envelope?.Subject, Name = sender?.Name,
                    SendEmail = sender?.Address, ToEmail = envelope?.To?.ToString(),
                    CreateTime = (sent ? envelope?.Date ?? row.InternalDate : row.InternalDate ?? envelope?.Date)?.UtcDateTime.ToString("O"),
                    Unread = row.Flags?.HasFlag(MessageFlags.Seen) == true ? 1 : 0, Type = sent ? 1 : 0,
                    IsStar = row.Flags?.HasFlag(MessageFlags.Flagged) == true ? 1 : 0
                };
            }).ToArray();
            return new MailPage(rows, fullCount, moreAvailable && rows.Length > 0);
        }
    }

    public async Task<MailMessage> ReadAsync(MailMessage summary, CancellationToken ct)
    {
        using var client = new ImapClient { Timeout = 15000 };
        using var message = await GetMessageAsync(client, summary.ExternalFolder, summary.ExternalUidValidity, (uint)summary.EmailId, ct);
        return new MailMessage
        {
            EmailId = summary.EmailId, ExternalFolder = summary.ExternalFolder, ExternalUidValidity = summary.ExternalUidValidity,
            ExternalMessageId = message.MessageId ?? summary.ExternalMessageId, Subject = summary.Subject,
            Name = summary.Name, SendEmail = summary.SendEmail, ReplyToEmail = message.ReplyTo.Mailboxes.FirstOrDefault()?.Address,
            ToEmail = summary.ToEmail, CreateTime = summary.CreateTime, Unread = summary.Unread, Type = summary.Type,
            IsStar = summary.IsStar,
            Text = message.TextBody, Content = message.HtmlBody, AttList = DescribeAttachments(message, summary)
        };
    }

    private static IEnumerable<MimeEntity> AttachmentParts(MimeMessage message) =>
        // Keep regular-file indexes from 0.4 so existing forwarded drafts still point to the same file.
        message.Attachments.OfType<MimePart>().Cast<MimeEntity>()
            .Concat(message.Attachments.OfType<MessagePart>().Where(part => part.Message != null));

    private static MailAttachment[] DescribeAttachments(MimeMessage message, MailMessage summary) =>
        AttachmentParts(message).Select((part, index) =>
        {
            var location = new AttachmentLocation(summary.ExternalFolder!, summary.ExternalUidValidity, (uint)summary.EmailId, index);
            var name = part is MimePart file ? file.FileName : part.ContentDisposition?.FileName ?? part.ContentType.Name;
            if (part is MessagePart && string.IsNullOrWhiteSpace(name)) name = "邮件.eml";
            return new MailAttachment(Convert.ToBase64String(JsonSerializer.SerializeToUtf8Bytes(location)),
                name, 0, part.ContentType.MimeType);
        }).ToArray();

    private async Task<IMailFolder> OpenFolderAsync(ImapClient client, string? path, uint validity, FolderAccess access, CancellationToken ct)
    {
        if (path == null || validity == 0) throw new MailApiException("邮件位置已变化，请刷新文件夹。", 409);
        await OpenImapAsync(client, ct);
        var folder = await client.GetFolderAsync(path, ct);
        await folder.OpenAsync(access, ct);
        if (folder.UidValidity != validity) throw new MailApiException("邮件位置已变化，请刷新文件夹。", 409);
        return folder;
    }

    private async Task<MimeMessage> GetMessageAsync(ImapClient client, string? path, uint validity, uint id, CancellationToken ct)
    {
        var folder = await OpenFolderAsync(client, path, validity, FolderAccess.ReadOnly, ct);
        var uid = new UniqueId(validity, id);
        var size = (await folder.FetchAsync([uid], MessageSummaryItems.Size | MessageSummaryItems.UniqueId, ct))
            .FirstOrDefault(row => row.UniqueId == uid)?.Size;
        if (size == null) throw new MailApiException("找不到这封邮件，请刷新文件夹。", 404);
        if (size > MaximumMessageSize) throw new MailApiException("邮件超过 64 MB，请在邮箱服务商网站打开。", 413);
        return await folder.GetMessageAsync(uid, ct);
    }

    public Task MarkReadAsync(MailMessage summary, CancellationToken ct) => MarkReadBatchAsync([summary], ct);

    public Task MarkReadBatchAsync(IReadOnlyList<MailMessage> messages, CancellationToken ct) =>
        SetFlagAsync(messages, MessageFlags.Seen, enabled: true, ct);

    public Task SetStarAsync(MailMessage summary, bool starred, CancellationToken ct) =>
        SetFlagAsync([summary], MessageFlags.Flagged, starred, ct);

    private async Task SetFlagAsync(IReadOnlyList<MailMessage> messages, MessageFlags flag, bool enabled, CancellationToken ct)
    {
        if (messages.Count == 0) return;
        var first = messages[0];
        if (messages.Any(message => message.ExternalFolder != first.ExternalFolder ||
            message.ExternalUidValidity != first.ExternalUidValidity || message.EmailId is <= 0 or > uint.MaxValue))
            throw new MailApiException("文件夹的邮件索引已变化，请刷新列表。", 409);
        using var client = new ImapClient { Timeout = 15000 };
        var folder = await OpenFolderAsync(client, first.ExternalFolder, first.ExternalUidValidity, FolderAccess.ReadWrite, ct);
        var ids = messages.Select(message => new UniqueId(first.ExternalUidValidity, (uint)message.EmailId)).Distinct().ToArray();
        if (enabled) await folder.AddFlagsAsync(ids, flag, true, ct);
        else await folder.RemoveFlagsAsync(ids, flag, true, ct);
    }

    public async Task DownloadAsync(string key, Stream destination, CancellationToken ct, long? remaining = null)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(60));
        ct = timeout.Token;
        AttachmentLocation? location;
        try { location = JsonSerializer.Deserialize<AttachmentLocation>(Convert.FromBase64String(key)); }
        catch (Exception error) when (error is FormatException or JsonException) { location = null; }
        if (location == null || location.Uid == 0 || location.Index < 0)
            throw new MailApiException("找不到这份附件。", 404);
        using var client = new ImapClient { Timeout = 15000 };
        using var message = await GetMessageAsync(client, location.Folder, location.Validity, location.Uid, ct);
        var part = AttachmentParts(message).ElementAtOrDefault(location.Index);
        await WriteAttachmentAsync(part, destination, remaining, ct);
    }

    private static async Task WriteAttachmentAsync(MimeEntity? part, Stream destination, long? remaining, CancellationToken ct)
    {
        if (part is MessagePart { Message: { } attached })
        {
            if (remaining is long maximum)
            {
                using var size = new MeasuringStream();
                await attached.WriteToAsync(size, ct);
                if (size.Length > maximum) throw MailApi.AttachmentTooLarge();
            }
            await attached.WriteToAsync(destination, ct);
            return;
        }
        if (part is MimePart { Content: { } file })
        {
            using var content = file.Open();
            if (remaining is long limit) await MailApi.CopyBoundedAsync(content, destination, limit, ct);
            else await content.CopyToAsync(destination, ct);
            return;
        }
        throw new MailApiException("找不到这份附件。", 404);
    }

    public async Task<string?> SendAsync(MailAccount _, string[] to, string[] cc, string[] bcc, MailDraft draft, CancellationToken ct)
    {
        if (draft.Files.Length > MailApi.AttachmentCountLimit) throw new MailApiException("每封邮件最多添加 10 个附件。", 400);
        using var message = new MimeMessage();
        message.From.Add(new MailboxAddress(config.Name, config.Email));
        message.To.AddRange(to.Select(MailboxAddress.Parse));
        message.Cc.AddRange(cc.Select(MailboxAddress.Parse));
        message.Bcc.AddRange(bcc.Select(MailboxAddress.Parse));
        message.Subject = draft.Subject.Trim();
        if (draft.ReplyMessageId is { Length: > 0 } reply && !reply.Any(char.IsWhiteSpace))
        {
            message.InReplyTo = reply;
            message.References.Add(reply);
        }
        var body = new BodyBuilder { TextBody = draft.Body };
        long remaining = MailApi.AttachmentSizeLimit;
        foreach (var file in draft.Files)
        {
            using var data = new MemoryStream();
            try
            {
                if (file.FromMailbox) await DownloadAsync(file.Location, data, ct, remaining);
                else
                {
                    await using var input = File.OpenRead(file.Location);
                    await MailApi.CopyBoundedAsync(input, data, remaining, ct);
                }
            }
            catch (Exception error) when (ExternalMailErrors.IsExpected(error) && error is not MailApiException)
            {
                throw new MailApiException($"无法读取附件「{file.Filename}」。请重试或移除附件。", 400);
            }
            remaining -= data.Length;
            if (file.MimeType != null && ContentType.TryParse(file.MimeType, out var type))
                body.Attachments.Add(file.Filename, data.ToArray(), type);
            else body.Attachments.Add(file.Filename, data.ToArray());
        }
        message.Body = body.ToMessageBody();
        using var smtp = new SmtpClient { Timeout = 20000 };
        try { await OpenSmtpAsync(smtp, ct); }
        catch (Exception error) when (ExternalMailErrors.IsExpected(error))
        {
            throw new MailApiException(ExternalMailErrors.Describe(error), 502);
        }
        var result = await SendMessageAsync(smtp, message, ct);
        if (result.AcceptedRecipients.Count == 0)
            throw new MailApiException("邮箱服务商拒绝了所有收件人。请核对地址。", 422);
        return result.RejectedRecipients.Count == 0 ? null :
            $"邮件已发送给 {result.AcceptedRecipients.Count} 位收件人，另有 {result.RejectedRecipients.Count} 个地址被拒绝。";
    }

    private static async Task<SendResult> SendMessageAsync(SmtpClient smtp, MimeMessage message, CancellationToken ct)
    {
        try { return await smtp.SendAsync(message, ct); }
        catch (SmtpCommandException error) when (error.ErrorCode is SmtpErrorCode.RecipientNotAccepted or
            SmtpErrorCode.SenderNotAccepted or SmtpErrorCode.MessageNotAccepted)
        {
            throw new MailApiException(error.ErrorCode switch
            {
                SmtpErrorCode.RecipientNotAccepted => "邮箱服务商拒绝了一个或多个收件人。请核对地址后再发送。",
                SmtpErrorCode.SenderNotAccepted => "邮箱服务商拒绝了发件地址。请重新授权当前邮箱。",
                _ => "邮箱服务商拒绝接收这封邮件。请检查大小、附件和发信限制。"
            }, 422);
        }
        catch (Exception error) when (error is IOException or SocketException or ProtocolException or OperationCanceledException)
        {
            throw new MailApiException("发送结果未能确认。请先到邮箱服务商的已发送邮件中核对。", 503);
        }
    }
}

internal static class ExternalMailErrors
{
    public static bool IsExpected(Exception error) => MailWindow.IsRequestError(error) ||
        error is SocketException or TimeoutException or MailKit.Security.AuthenticationException or CommandException or ProtocolException or
        ServiceNotAuthenticatedException or ServiceNotConnectedException or SslHandshakeException or FolderNotFoundException or
        FolderNotOpenException or MessageNotFoundException or UnauthorizedAccessException or
        System.Security.Cryptography.CryptographicException or FormatException;

    public static string Describe(Exception error) => error switch
    {
        MailApiException apiError => apiError.Message,
        MailKit.Security.AuthenticationException or ServiceNotAuthenticatedException => "邮箱服务商未接受授权。请检查邮箱设置，并从「添加外部邮箱」重新连接。",
        SslHandshakeException => "无法验证邮箱服务器的加密连接。请检查电脑时间和网络。",
        CommandException => "邮箱服务商拒绝了这次操作。请检查 IMAP 或 SMTP 是否已启用。",
        FolderNotFoundException or FolderNotOpenException or MessageNotFoundException => "邮件或文件夹已移动，请刷新列表。",
        UnauthorizedAccessException => "无法访问此电脑上的所选位置。",
        _ => MailWindow.Describe(error)
    };
}
