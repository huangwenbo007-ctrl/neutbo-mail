using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace NeutboMail;

public sealed record ComposeFile(string Filename, string Location, bool FromMailbox, string? MimeType)
{
    public static ComposeFile FromPath(string path) => new(Path.GetFileName(path), path, false, null);
}

public sealed record MailDraft(Guid Id, string To, string Cc, string Bcc, string Subject, string Body,
    string SendType, long EmailId, ComposeFile[] Files, DateTimeOffset UpdatedAt)
{
    public string? ReplyMessageId { get; init; }
    [JsonIgnore] public string SubjectLine => string.IsNullOrWhiteSpace(Subject) ? "（无主题）" : Subject;
    [JsonIgnore] public string Correspondent => string.IsNullOrWhiteSpace(To) ? "草稿" : To;
    [JsonIgnore] public string DateLabel => UpdatedAt.LocalDateTime.ToString("MM/dd  HH:mm", CultureInfo.InvariantCulture);
    [JsonIgnore] public string Initial => "草";
    [JsonIgnore] public string Preview => Body[..Math.Min(Body.Length, 160)].ReplaceLineEndings(" ");
    [JsonIgnore] public bool IsUnread => false;
    [JsonIgnore] public bool IsStarred => false;
    [JsonIgnore] public string MailboxLabel => "";
    [JsonIgnore] public bool IsDraft => true;

    public static MailDraft Blank() => new(Guid.NewGuid(), "", "", "", "", "", "", 0, [], DateTimeOffset.Now);

    public static MailDraft FromMessage(MailMessage message, bool forward)
    {
        var draft = Blank();
        var prefix = forward ? "Fwd: " : "Re: ";
        var subject = message.Subject?.Trim() ?? "";
        var quote = $"\n\n──── 原邮件 ────\n发件人  {message.SendEmail}\n主题  {message.SubjectLine}\n日期  {message.DateLabel}\n\n{message.Body}";
        var files = forward
            ? message.AttList?.Where(file => file.Type == 0)
                .Select(file => new ComposeFile(file.DisplayName, file.Key, true, file.MimeType)).ToArray() ?? []
            : [];
        return draft with
        {
            To = forward ? "" : message.ReplyToEmail ?? message.SendEmail ?? "",
            Subject = subject.StartsWith(prefix.TrimEnd(), StringComparison.OrdinalIgnoreCase) ? subject : prefix + subject,
            Body = quote,
            SendType = forward ? "forward" : "reply",
            EmailId = forward ? 0 : message.EmailId,
            ReplyMessageId = forward ? null : message.ExternalMessageId,
            Files = files
        };
    }
}

public sealed class DraftStore
{
    private static readonly byte[] Purpose = "Neutbo Mail Windows drafts v1"u8.ToArray();
    private readonly string root;

    public DraftStore(string? root = null) => this.root = root ??
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), MailApi.LocalStorageFolder, "Drafts");

    public IReadOnlyList<MailDraft> List(MailAccount account, Action? unreadable = null)
    {
        var directory = AccountDirectory(account);
        if (!Directory.Exists(directory)) return [];
        var list = new List<MailDraft>();
        foreach (var filename in Directory.EnumerateFiles(directory, "*.draft"))
        {
            try
            {
                var plain = ProtectedData.Unprotect(File.ReadAllBytes(filename), Purpose, DataProtectionScope.CurrentUser);
                try
                {
                    var draft = JsonSerializer.Deserialize<MailDraft>(plain);
                    if (draft != null && Path.GetFileNameWithoutExtension(filename) == draft.Id.ToString("N"))
                        list.Add(draft);
                    else unreadable?.Invoke();
                }
                finally { CryptographicOperations.ZeroMemory(plain); }
            }
            catch (Exception error) when (IsStorageError(error) || error is JsonException) { unreadable?.Invoke(); }
        }
        return list.OrderByDescending(draft => draft.UpdatedAt).ToArray();
    }

    public void Save(MailAccount account, MailDraft draft)
    {
        var directory = AccountDirectory(account);
        Directory.CreateDirectory(directory);
        var path = Path.Combine(directory, draft.Id.ToString("N") + ".draft");
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        var plain = JsonSerializer.SerializeToUtf8Bytes(draft);
        try
        {
            File.WriteAllBytes(temporary, ProtectedData.Protect(plain, Purpose, DataProtectionScope.CurrentUser));
            File.Move(temporary, path, overwrite: true);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain);
            try { File.Delete(temporary); } catch (Exception error) when (IsStorageError(error)) { }
        }
    }

    public void Delete(MailAccount account, Guid id)
    {
        var directory = AccountDirectory(account);
        if (Directory.Exists(directory)) File.Delete(Path.Combine(directory, id.ToString("N") + ".draft"));
    }

    private string AccountDirectory(MailAccount account)
    {
        var identity = FormattableString.Invariant($"{account.AccountId}:{account.Email.ToLowerInvariant()}");
        return Path.Combine(root, Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity))));
    }

    internal static bool IsStorageError(Exception error) =>
        error is IOException or UnauthorizedAccessException or CryptographicException;
}
