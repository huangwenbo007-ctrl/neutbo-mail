using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Net.Mail;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace NeutboMail;

public partial class ComposeWindow : Window
{
    internal delegate Task<string?> SendMail(MailAccount account, string[] to, string[] cc, string[] bcc,
        MailDraft draft, CancellationToken cancellationToken);

    private readonly SendMail send;
    private readonly MailAccount account;
    private readonly DraftStore store;
    private MailDraft saved;
    private readonly ObservableCollection<ComposeFile> files;
    private readonly CancellationToken cancellationToken;
    private bool sending;
    private string? sendBlockedReason;

    internal bool WasSent { get; private set; }
    internal bool IsSending => sending;
    internal string SenderAddress => account.Email;
    internal string? DeliveryNotice { get; private set; }
    internal bool DraftSaved { get; private set; }
    internal bool DraftCleanupFailed { get; private set; }

    public ComposeWindow(MailApi api, MailAccount account, DraftStore store, MailDraft draft, CancellationToken cancellationToken)
        : this(async (sender, to, cc, bcc, message, ct) =>
        {
            await api.SendAsync(sender, to, cc, bcc, message, ct);
            return null;
        }, account, store, draft, cancellationToken) { }

    internal ComposeWindow(SendMail send, MailAccount account, DraftStore store, MailDraft draft, CancellationToken cancellationToken)
    {
        this.send = send;
        this.account = account;
        this.store = store;
        saved = draft;
        files = new ObservableCollection<ComposeFile>(draft.Files);
        this.cancellationToken = cancellationToken;
        InitializeComponent();
        FromLabel.Text = "发件人  " + account.Email;
        Title = (draft.SendType switch { "reply" => "回复邮件", "forward" => "转发邮件", _ => "写邮件" }) + " - Neutbo Mail";
        ToInput.Text = draft.To;
        CcInput.Text = draft.Cc;
        BccInput.Text = draft.Bcc;
        SubjectInput.Text = draft.Subject;
        BodyInput.Text = draft.Body;
        ComposeFiles.ItemsSource = files;
        Loaded += (_, _) =>
        {
            if (draft.SendType == "reply" && ToInput.Text.Length > 0)
            {
                BodyInput.Focus();
                BodyInput.CaretIndex = 0;
            }
            else ToInput.Focus();
        };
        Closing += CheckForUnsavedChanges;
    }

    private MailDraft Snapshot() => saved with
    {
        To = ToInput.Text, Cc = CcInput.Text, Bcc = BccInput.Text,
        Subject = SubjectInput.Text, Body = BodyInput.Text, Files = files.ToArray(), UpdatedAt = DateTimeOffset.Now,
    };

    private void AddFiles_Click(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFileDialog { Multiselect = true, Title = "选择要发送的文件", CheckFileExists = true };
        if (picker.ShowDialog(this) != true) return;
        var added = picker.FileNames.Select(ComposeFile.FromPath)
            .Where(file => !files.Any(existing => !existing.FromMailbox &&
                existing.Location.Equals(file.Location, StringComparison.OrdinalIgnoreCase))).ToArray();
        if (added.Length + files.Count > MailApi.AttachmentCountLimit)
        {
            SendStatus.Text = "每封邮件最多添加 10 个附件。";
            return;
        }
        foreach (var file in added) files.Add(file);
        SendStatus.Text = files.Count == 0 ? "" : "附件合计最多 18 MB。";
    }

    private void RemoveFile_Click(object sender, RoutedEventArgs e)
    {
        if (ComposeFiles.SelectedItem is ComposeFile file) files.Remove(file);
    }

    private void ComposeFiles_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (RemoveFileButton != null) RemoveFileButton.IsEnabled = !sending && ComposeFiles.SelectedItem != null;
    }

    private bool SaveDraft(MailDraft draft)
    {
        try
        {
            store.Save(account, draft);
            DraftSaved = true;
            saved = draft;
            return true;
        }
        catch (Exception error) when (DraftStore.IsStorageError(error))
        {
            SendStatus.Text = "无法将草稿保存到此电脑。请检查磁盘空间或权限。";
            return false;
        }
    }

    private void SaveDraft_Click(object sender, RoutedEventArgs e)
    {
        if (!sending && SaveDraft(Snapshot())) Close();
    }

    private void Close_Click(object sender, RoutedEventArgs e) => Close();

    internal void SuspendSending(string reason)
    {
        sendBlockedReason = reason;
        SendButton.IsEnabled = false;
        if (!sending) SendStatus.Text = reason;
    }

    internal bool PreserveDraft()
    {
        if (sending) return false;
        var draft = Snapshot();
        return !HasChanges(draft) || SaveDraft(draft);
    }

    private bool HasChanges(MailDraft draft) =>
        draft.To != saved.To || draft.Cc != saved.Cc || draft.Bcc != saved.Bcc ||
        draft.Subject != saved.Subject || draft.Body != saved.Body || !draft.Files.SequenceEqual(saved.Files);

    private void CheckForUnsavedChanges(object? sender, CancelEventArgs e)
    {
        if (sending) { e.Cancel = true; return; }
        if (WasSent) return;
        var draft = Snapshot();
        if (!HasChanges(draft)) return;
        var choice = MessageBox.Show(this, "要把这封邮件保存到这台电脑的草稿箱吗？", "保存草稿",
            MessageBoxButton.YesNoCancel, MessageBoxImage.Question, MessageBoxResult.Yes);
        e.Cancel = choice == MessageBoxResult.Cancel || (choice == MessageBoxResult.Yes && !SaveDraft(draft));
    }

    private async void Send_Click(object sender, RoutedEventArgs e)
    {
        if (sending) return;
        if (sendBlockedReason != null || cancellationToken.IsCancellationRequested)
        {
            SuspendSending(sendBlockedReason ?? "登录已结束。可以保存这封邮件为本机草稿。");
            return;
        }
        var draft = Snapshot();
        var to = ReadAddresses(draft.To);
        var cc = ReadAddresses(draft.Cc);
        var bcc = ReadAddresses(draft.Bcc);
        if (to.Length == 0 || to.Concat(cc).Concat(bcc).Any(address =>
                !MailAddress.TryCreate(address, out var parsed) || address != parsed.Address))
        {
            SendStatus.Text = "请填写有效的邮箱地址。多个地址可用逗号或分号隔开。";
            return;
        }
        if (string.IsNullOrWhiteSpace(draft.Subject) && string.IsNullOrWhiteSpace(draft.Body) && draft.Files.Length == 0)
        {
            SendStatus.Text = "请填写邮件主题或正文。";
            return;
        }

        sending = true;
        SendButton.IsEnabled = CancelButton.IsEnabled = SaveDraftButton.IsEnabled = AddFileButton.IsEnabled = RemoveFileButton.IsEnabled = false;
        SetInputsReadOnly(true);
        SendStatus.Text = "正在发送…";
        try
        {
            DeliveryNotice = await send(account, to, cc, bcc, draft, cancellationToken);
            WasSent = true;
            try { store.Delete(account, draft.Id); }
            catch (Exception error) when (DraftStore.IsStorageError(error)) { DraftCleanupFailed = true; }
            sending = false;
            Close();
        }
        catch (Exception error) when (ExternalMailErrors.IsExpected(error))
        {
            SendStatus.Text = error is MailApiException
                ? ExternalMailErrors.Describe(error)
                : "未收到发送结果。请先查看已发送，再决定是否重试。";
        }
        finally
        {
            sending = false;
            SendButton.IsEnabled = sendBlockedReason == null && !cancellationToken.IsCancellationRequested;
            CancelButton.IsEnabled = SaveDraftButton.IsEnabled = AddFileButton.IsEnabled = true;
            SetInputsReadOnly(false);
            RemoveFileButton.IsEnabled = ComposeFiles.SelectedItem != null;
        }
    }

    private void SetInputsReadOnly(bool readOnly) =>
        ToInput.IsReadOnly = CcInput.IsReadOnly = BccInput.IsReadOnly = SubjectInput.IsReadOnly = BodyInput.IsReadOnly = readOnly;

    private static string[] ReadAddresses(string value) =>
        value.Split([',', ';', '，', '；'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
             .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
}
