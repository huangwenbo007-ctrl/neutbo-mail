using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace NeutboMail;

public sealed record ExternalMailboxConfig(string Id, string Provider, string Email, string Name)
{
    public string ProviderName => Provider switch
    {
        "qq" => "QQ 邮箱", "netease" => "163 邮箱", "gmail" => "Gmail", "outlook" => "Outlook.com", _ => Provider
    };

    public bool UsesOAuth => Provider is "gmail" or "outlook";
    public string Label => string.IsNullOrWhiteSpace(Name) ? Email : Name + " · " + Email;
}

internal sealed record ExternalCredential(string? AuthorizationCode, string? ClientId, string? ClientSecret, string? RefreshToken);

internal sealed class ExternalCredentialStore
{
    private static readonly byte[] Purpose = "Neutbo Mail Windows external mailbox credential v1"u8.ToArray();
    private readonly string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "NeutboMail", "MailboxCredentials");

    public ExternalCredential? Read(MailAccount owner, ExternalMailboxConfig config)
    {
        string path = CredentialPath(owner, config);
        if (!File.Exists(path)) return null;
        var clear = ProtectedData.Unprotect(File.ReadAllBytes(path), Purpose, DataProtectionScope.CurrentUser);
        try { return JsonSerializer.Deserialize<ExternalCredential>(clear); }
        finally { CryptographicOperations.ZeroMemory(clear); }
    }

    public void Save(MailAccount owner, ExternalMailboxConfig config, ExternalCredential credential)
    {
        string path = CredentialPath(owner, config);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        string temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        var clear = JsonSerializer.SerializeToUtf8Bytes(credential);
        try
        {
            File.WriteAllBytes(temporary, ProtectedData.Protect(clear, Purpose, DataProtectionScope.CurrentUser));
            File.Move(temporary, path, overwrite: true);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(clear);
            try { File.Delete(temporary); } catch (Exception error) when (DraftStore.IsStorageError(error)) { }
        }
    }

    public void Delete(MailAccount owner, ExternalMailboxConfig config)
    {
        string path = CredentialPath(owner, config);
        if (File.Exists(path)) File.Delete(path);
    }

    private string CredentialPath(MailAccount owner, ExternalMailboxConfig config)
    {
        var identity = FormattableString.Invariant(
            $"{owner.AccountId}:{owner.Email.ToLowerInvariant()}|{config.Provider}:{config.Email.ToLowerInvariant()}:{config.Id}");
        var hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)));
        return Path.Combine(root, hash + ".credential");
    }
}

internal sealed class ExternalAuthorization(ExternalOAuth oauth, ExternalMailboxConfig mailbox,
    ExternalCredential saved, Action<ExternalCredential>? persistRotation = null, ExternalOAuthGrant? initialGrant = null)
{
    private readonly SemaphoreSlim gate = new(1, 1);
    private ExternalOAuthGrant? grant = initialGrant;
    private ExternalCredential credential = saved;

    public async Task<string> GetAsync(CancellationToken cancellationToken)
    {
        if (!mailbox.UsesOAuth)
            return credential.AuthorizationCode ?? throw new MailApiException("此电脑尚未保存邮箱授权码。", 428);

        await gate.WaitAsync(cancellationToken);
        try
        {
            if (grant != null && grant.ExpiresAt > DateTimeOffset.UtcNow.AddMinutes(1)) return grant.AccessToken;
            if (string.IsNullOrEmpty(credential.ClientId) || string.IsNullOrEmpty(credential.RefreshToken))
                throw new MailApiException("此电脑尚未完成邮箱授权。", 428);
            grant = await oauth.RefreshAsync(mailbox.Provider, credential.ClientId, credential.ClientSecret,
                credential.RefreshToken, cancellationToken);
            if (grant.RefreshToken != credential.RefreshToken)
            {
                credential = credential with { RefreshToken = grant.RefreshToken };
                persistRotation?.Invoke(credential);
            }
            return grant.AccessToken;
        }
        finally { gate.Release(); }
    }
}
