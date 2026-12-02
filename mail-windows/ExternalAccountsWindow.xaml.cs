using System.Net.Mail;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;

namespace NeutboMail;

public partial class ExternalAccountsWindow : Window
{
    private readonly MailApi api;
    private readonly MailAccount owner;
    private readonly ExternalCredentialStore vault;
    private readonly ExternalOAuth oauth;
    private readonly CancellationToken session;
    private CancellationTokenSource? operation;
    private bool closed;
    private ExternalMailboxConfig? selectedConfig;
    private readonly HashSet<string> reconnected = new(StringComparer.Ordinal);
    internal IReadOnlySet<string> Reconnected => reconnected;

    private sealed record Entry(ExternalMailboxConfig Config, bool Authorized)
    {
        public string Details => Config.ProviderName + (Authorized ? " · 已在此电脑授权" : " · 待授权");
    }

    internal ExternalAccountsWindow(MailApi api, MailAccount owner, ExternalCredentialStore vault,
        ExternalOAuth oauth, CancellationToken session)
    {
        this.api = api;
        this.owner = owner;
        this.vault = vault;
        this.oauth = oauth;
        this.session = session;
        InitializeComponent();
        Loaded += async (_, _) => await RunAsync(ct => ReloadAsync(null, ct));
        Closed += (_, _) => { closed = true; operation?.Cancel(); };
    }

    private async Task ReloadAsync(string? selectId, CancellationToken ct)
    {
        var configs = await api.ListExternalMailboxesAsync(ct);
        if (closed) return;
        var entries = configs.Select(config => new Entry(config, ReadCredential(config) != null)).ToArray();
        Accounts.ItemsSource = entries;
        Accounts.SelectedItem = entries.FirstOrDefault(entry => entry.Config.Id == selectId);
        if (Accounts.SelectedItem == null) SetEditor(null);
    }

    private ExternalCredential? ReadCredential(ExternalMailboxConfig config)
    {
        try { return vault.Read(owner, config); }
        catch (Exception error) when (DraftStore.IsStorageError(error) || error is JsonException) { return null; }
    }

    private void SetEditor(Entry? entry)
    {
        selectedConfig = entry?.Config;
        var saved = selectedConfig != null ? ReadCredential(selectedConfig) : null;
        CodeInput.Clear();
        SecretInput.Clear();
        ClientInput.Text = saved?.ClientId ?? "";
        AddressInput.Text = selectedConfig?.Email ?? "";
        NameInput.Text = selectedConfig?.Name ?? "";
        ProviderBox.SelectedValue = selectedConfig?.Provider ?? "qq";
        ProviderBox.IsEnabled = selectedConfig == null;
        AddressInput.IsReadOnly = selectedConfig != null;
        RemoveButton.Visibility = selectedConfig == null ? Visibility.Collapsed : Visibility.Visible;
        AuthorizationStatus.Text = entry == null ? "" : entry.Authorized ? "已在此电脑授权。可在这里重新连接。" : "已保存云端配置。连接后可在此电脑收发邮件。";
        UpdateProvider();
    }

    private void Accounts_SelectionChanged(object sender, SelectionChangedEventArgs e) => SetEditor(Accounts.SelectedItem as Entry);

    private void New_Click(object sender, RoutedEventArgs e)
    {
        Accounts.SelectedItem = null;
        SetEditor(null);
        AddressInput.Focus();
    }

    private void Provider_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (CodePanel != null && OAuthHint != null) UpdateProvider();
    }

    private void UpdateProvider()
    {
        if (OAuthHint == null) return;
        string provider = ProviderBox.SelectedValue as string ?? "qq";
        bool google = provider == "gmail";
        bool delegated = google || provider == "outlook";
        CodePanel.Visibility = delegated ? Visibility.Collapsed : Visibility.Visible;
        OAuthPanel.Visibility = delegated ? Visibility.Visible : Visibility.Collapsed;
        GmailSecretPanel.Visibility = google ? Visibility.Visible : Visibility.Collapsed;
        ClientLabel.Content = google ? "Google 桌面客户端 ID" : "Microsoft Entra 应用客户端 ID";
        OAuthHint.Text = google ? "使用 Google Cloud 的桌面应用凭证。授权会在默认浏览器中打开。"
            : "使用支持个人 Microsoft 账号的公用客户端。授权会在默认浏览器中打开。";
        ConnectButton.Content = delegated ? "在浏览器中授权" : "验证并连接";
    }

    private ExternalMailboxConfig ReadForm()
    {
        var provider = ProviderBox.SelectedValue as string ?? "";
        var address = AddressInput.Text.Trim().ToLowerInvariant();
        var suffix = address.Split('@').Last();
        if (!MailAddress.TryCreate(address, out var parsed) || parsed.Address != address || (provider switch
        {
            "qq" => suffix is not ("qq.com" or "foxmail.com"),
            "netease" => suffix != "163.com",
            "gmail" => suffix is not ("gmail.com" or "googlemail.com"),
            "outlook" => suffix is not ("outlook.com" or "hotmail.com" or "live.com" or "msn.com"),
            _ => true
        })) throw new MailApiException("请输入与所选邮箱服务相符的完整地址。", 400);
        return new ExternalMailboxConfig(selectedConfig?.Id ?? "", provider, address, NameInput.Text.Trim());
    }

    private async void Save_Click(object sender, RoutedEventArgs e) => await RunAsync(async ct =>
    {
        var row = ReadForm();
        var saved = await api.SaveExternalMailboxAsync(row.Provider, row.Email, row.Name, ct);
        await ReloadAsync(saved.Id, ct);
        Notice.Text = "配置已同步到云端。";
    });

    private async void Connect_Click(object sender, RoutedEventArgs e) => await RunAsync(async ct =>
    {
        var row = ReadForm();
        ExternalCredential credential;
        ExternalOAuthGrant? grant = null;
        if (row.UsesOAuth)
        {
            var id = ClientInput.Text.Trim();
            var secret = SecretInput.Password.Trim();
            if (row.Provider == "gmail" && secret.Length == 0 && selectedConfig != null)
                secret = ReadCredential(selectedConfig)?.ClientSecret ?? "";
            if (id.Length == 0 || (row.Provider == "gmail" && secret.Length == 0))
                throw new MailApiException("请填写此邮箱服务的桌面应用凭证。", 400);
            Notice.Text = "请在浏览器中完成授权。";
            grant = await oauth.AuthorizeAsync(row.Provider, row.Email, id, secret, ct);
            credential = new ExternalCredential(null, id, string.IsNullOrEmpty(secret) ? null : secret, grant.RefreshToken);
        }
        else
        {
            var code = CodeInput.Password.Trim();
            if (code.Length == 0) throw new MailApiException("请输入邮箱平台生成的客户端授权码。", 400);
            credential = new ExternalCredential(code, null, null, null);
        }

        Notice.Text = "正在检查收信和发信连接。";
        var authorizer = new ExternalAuthorization(oauth, row, credential, initialGrant: grant);
        var mailbox = new ExternalMailbox(row, authorizer.GetAsync);
        using (var verifyTime = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            verifyTime.CancelAfter(TimeSpan.FromSeconds(30));
            await mailbox.VerifyAsync(verifyTime.Token);
        }
        var saved = await api.SaveExternalMailboxAsync(row.Provider, row.Email, row.Name, ct);
        try { vault.Save(owner, saved, credential); }
        catch (Exception error) when (DraftStore.IsStorageError(error))
        { throw new MailApiException("云端配置已保存。此电脑保存授权失败，请检查磁盘权限后重试。", 500); }
        reconnected.Add(saved.Id);
        await ReloadAsync(saved.Id, ct);
        Notice.Text = "已连接，可在主窗口切换到这个邮箱。";
    });

    private async void Remove_Click(object sender, RoutedEventArgs e)
    {
        var row = selectedConfig;
        if (row == null || MessageBox.Show(this, $"从 Neutbo Mail 移除 {row.Email} 的账号配置？", "移除账号",
            MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        await RunAsync(async ct =>
        {
            await api.RemoveExternalMailboxAsync(row.Id, ct);
            bool cleared = true;
            try { vault.Delete(owner, row); }
            catch (Exception error) when (DraftStore.IsStorageError(error)) { cleared = false; }
            await ReloadAsync(null, ct);
            Notice.Text = cleared ? "账号配置已移除。" : "云端配置已移除。本机凭证暂未清除。";
        });
    }

    private void CancelOperation_Click(object sender, RoutedEventArgs e) => operation?.Cancel();

    private async Task RunAsync(Func<CancellationToken,Task> action)
    {
        if (operation != null) return;
        using var running = CancellationTokenSource.CreateLinkedTokenSource(session);
        operation = running;
        Editor.IsEnabled = Accounts.IsEnabled = NewButton.IsEnabled = false;
        CancelOperation.Visibility = Visibility.Visible;
        Notice.Text = "正在处理…";
        try { await action(running.Token); }
        catch (Exception error) when (ExternalMailErrors.IsExpected(error))
        {
            if (!closed) Notice.Text = running.IsCancellationRequested ? "已取消。" : ExternalMailErrors.Describe(error);
        }
        finally
        {
            operation = null;
            if (!closed)
            {
                Editor.IsEnabled = Accounts.IsEnabled = NewButton.IsEnabled = true;
                CancelOperation.Visibility = Visibility.Collapsed;
            }
        }
    }
}
