using System.Windows;
using System.Windows.Controls;

namespace NeutboMail;

internal partial class ReadMessageWindow : Window
{
    private readonly MailApi api;
    private readonly MailboxSource source;
    private readonly MailMessage summary;
    private readonly Action<MailMessage, bool> openComposer;
    private readonly CancellationTokenSource lifetime;
    private readonly CancellationToken token;
    private MailMessage? message;
    private bool saving;
    internal event EventHandler? MarkedRead;

    internal ReadMessageWindow(MailApi api, MailboxSource source, MailMessage summary, MailMessage? ready,
        CancellationToken session, Action<MailMessage, bool> openComposer)
    {
        this.api = api;
        this.source = source;
        this.summary = summary;
        this.openComposer = openComposer;
        lifetime = CancellationTokenSource.CreateLinkedTokenSource(session);
        token = lifetime.Token;

        InitializeComponent();
        Title = summary.SubjectLine + " - Neutbo Mail";
        ReadSubject.Text = summary.SubjectLine;
        ReadAccount.Text = "邮箱  " + source.Account.Email;
        ReadSender.Text = summary.Type == 1 ? "收件人  " + summary.ToEmail : "发件人  " + summary.SendEmail;
        ReadDate.Text = summary.DateLabel;
        if (ready != null || (source.Connection == null && !summary.IsSummary)) Display(ready ?? summary);
        Loaded += async (_, _) => await LoadAsync();
        Closed += (_, _) =>
        {
            lifetime.Cancel();
            lifetime.Dispose();
        };
    }

    private async Task LoadAsync()
    {
        try
        {
            if (message == null)
            {
                using var reading = CancellationTokenSource.CreateLinkedTokenSource(token);
                reading.CancelAfter(TimeSpan.FromSeconds(35));
                var detail = source.Connection != null
                    ? await source.Connection.ReadAsync(summary, reading.Token)
                    : await api.ReadSummaryAsync(source.Account, summary, reading.Token);
                if (token.IsCancellationRequested) return;
                Display(detail);
            }
            if (!summary.IsUnread) return;
            if (source.Connection == null) await api.MarkReadAsync(summary.EmailId, token);
            else await source.Connection.MarkReadAsync(summary, token);
            if (token.IsCancellationRequested) return;
            summary.Unread = 1;
            if (message != null) message.Unread = 1;
            MarkedRead?.Invoke(this, EventArgs.Empty);
        }
        catch (Exception error) when (ExternalMailErrors.IsExpected(error))
        {
            if (token.IsCancellationRequested) return;
            var detail = ExternalMailErrors.Describe(error);
            if (message == null) ReadBody.Text = detail;
            else ReadStatus.Text = detail;
        }
    }

    private void Display(MailMessage detail)
    {
        message = detail;
        ReadBody.Text = string.IsNullOrWhiteSpace(detail.Body) ? "这封邮件没有可显示的文本正文。" : detail.Body;
        ReadReply.IsEnabled = DesktopMailActions.CanReply(detail);
        ReadForward.IsEnabled = true;
        ReadCopy.IsEnabled = !string.IsNullOrWhiteSpace(detail.SendEmail);
        var files = detail.AttList?.Where(attachment => attachment.Type == 0).ToArray() ?? [];
        ReadAttachments.ItemsSource = files;
        ReadAttachmentArea.Header = $"附件（{files.Length}）";
        ReadAttachmentArea.Visibility = files.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Reply_Click(object sender, RoutedEventArgs e)
    {
        if (message is { } detail && DesktopMailActions.CanReply(detail) && !token.IsCancellationRequested)
            openComposer(detail, false);
    }

    private void Forward_Click(object sender, RoutedEventArgs e)
    {
        if (message is { } detail && !token.IsCancellationRequested) openComposer(detail, true);
    }

    private void Copy_Click(object sender, RoutedEventArgs e)
    {
        if (message?.SendEmail is { Length: > 0 } address) ReadStatus.Text = DesktopMailActions.CopyAddress(address);
    }

    private void AttachmentSelection_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (ReadSave != null) ReadSave.IsEnabled = !saving && ReadAttachments.SelectedItem != null;
    }

    private async void SaveAttachment_Click(object sender, RoutedEventArgs e)
    {
        if (ReadAttachments.SelectedItem is not MailAttachment attachment || saving) return;
        saving = true;
        ReadSave.IsEnabled = false;
        try
        {
            if (await DesktopMailActions.SaveAttachmentAsync(this, attachment, api, source.Connection, token) && !token.IsCancellationRequested)
                ReadStatus.Text = "附件已保存";
        }
        catch (Exception error) when (ExternalMailErrors.IsExpected(error))
        {
            if (!token.IsCancellationRequested) ReadStatus.Text = ExternalMailErrors.Describe(error);
        }
        finally
        {
            saving = false;
            if (!token.IsCancellationRequested) ReadSave.IsEnabled = ReadAttachments.SelectedItem != null;
        }
    }
}
