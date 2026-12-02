using System.Windows;
using System.Windows.Controls;

namespace NeutboMail;

public partial class MailWindow
{
    private bool unreadOnly;
    private bool choosingMailRows;
    private bool markingRead;
    private object? SingleSelection => Messages.SelectedItems.Count == 1 ? Messages.SelectedItem : null;
    private bool SupportsUnreadFilter => folder is MailFolder.Inbox or MailFolder.AllInboxes;

    private sealed record ReadGroup(IExternalMailbox? Connection, string? Folder, uint UidValidity, string Address);
    private sealed record ReadResult(MailMessage[] Marked, string? Reason, bool SessionExpired = false);

    private void SyncUnreadFilter()
    {
        InboxFilter.Visibility = SupportsUnreadFilter ? Visibility.Visible : Visibility.Collapsed;
        if (SupportsUnreadFilter || !unreadOnly) return;
        unreadOnly = false;
        AllFilter.IsChecked = true;
    }

    private async void InboxFilter_Changed(object sender, RoutedEventArgs e)
    {
        if (account == null || !SupportsUnreadFilter) return;
        bool onlyUnread = ReferenceEquals(sender, UnreadFilter);
        if (onlyUnread == unreadOnly) return;
        unreadOnly = onlyUnread;
        await LoadMessagesAsync(append: false);
    }

    private void RowSelection_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not CheckBox choice || MessageRowAt(choice) is not { } row) return;
        choosingMailRows = true;
        try { row.IsSelected = choice.IsChecked == true; }
        finally { choosingMailRows = false; }
    }

    private void UpdateTriageCommands()
    {
        bool canMark = !markingRead && Messages.SelectedItems.OfType<MailMessage>().Any(row => row.IsUnread);
        MarkReadButton.IsEnabled = MenuMarkRead.IsEnabled = canMark;
        MenuMarkRead.Visibility = Messages.SelectedItems.OfType<MailMessage>().Any() ? Visibility.Visible : Visibility.Collapsed;
    }

    private async void MarkRead_Click(object sender, RoutedEventArgs e) => await MarkSelectedReadAsync();

    private async Task MarkSelectedReadAsync()
    {
        if (markingRead || account is not { } owner) return;
        var selected = Messages.SelectedItems.OfType<MailMessage>().Where(row => row.IsUnread).ToArray();
        if (selected.Length == 0)
        {
            UpdateTriageCommands();
            return;
        }

        var token = session.Token;
        int request = listRequest;
        var groups = selected.GroupBy(row =>
        {
            var source = CaptureSource(row)!;
            return new ReadGroup(source.Connection, row.ExternalFolder, row.ExternalUidValidity, source.Account.Email);
        }).ToArray();
        markingRead = true;
        UpdateTriageCommands();
        MailboxStatus.Text = "正在标为已读…";
        try
        {
            using var concurrency = new SemaphoreSlim(4);
            var results = await Task.WhenAll(groups.Select(group => MarkReadGroupAsync(group, concurrency, token)));
            if (closed || token.IsCancellationRequested || !ReferenceEquals(account, owner)) return;
            if (results.Any(result => result.SessionExpired))
            {
                ShowLogin("登录已过期，请重新登录。");
                return;
            }
            var marked = results.SelectMany(result => result.Marked).ToArray();
            foreach (var row in marked) row.Unread = 1;
            if (SingleSelection is MailMessage summary && !summary.IsUnread && openedMessage != null)
                openedMessage.Unread = 1;
            if (marked.Length > 0 && unreadOnly && listRequest == request)
            {
                var refresh = LoadMessagesAsync(append: false);
                request = listRequest;
                await refresh;
            }
            if (closed || token.IsCancellationRequested || !ReferenceEquals(account, owner) || listRequest != request) return;

            int failed = selected.Length - marked.Length;
            MailboxStatus.Text = failed == 0 ? $"已将 {marked.Length} 封邮件标为已读" :
                $"已标为已读 {marked.Length} 封，{failed} 封未能更新";
            MailboxStatus.ToolTip = failed == 0 ? null :
                string.Join(Environment.NewLine, results.Select(result => result.Reason).OfType<string>());
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        finally
        {
            markingRead = false;
            if (!closed) UpdateTriageCommands();
        }
    }

    private async Task<ReadResult> MarkReadGroupAsync(IGrouping<ReadGroup, MailMessage> group, SemaphoreSlim concurrency, CancellationToken token)
    {
        await concurrency.WaitAsync(token).ConfigureAwait(false);
        var marked = new List<MailMessage>();
        try
        {
            // The Worker uses one SQL parameter per ID and also binds the current user.
            foreach (var batch in group.Chunk(80))
            {
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
                timeout.CancelAfter(TimeSpan.FromSeconds(45));
                if (group.Key.Connection == null)
                    await api.MarkReadBatchAsync(batch.Select(row => row.EmailId).Distinct().ToArray(), timeout.Token).ConfigureAwait(false);
                else
                    await group.Key.Connection.MarkReadBatchAsync(batch, timeout.Token).ConfigureAwait(false);
                marked.AddRange(batch);
            }
            return new(marked.ToArray(), null);
        }
        catch (Exception error) when (!token.IsCancellationRequested && ExternalMailErrors.IsExpected(error))
        {
            return new(marked.ToArray(), $"{group.Key.Address}  {ExternalMailErrors.Describe(error)}",
                group.Key.Connection == null && error is MailApiException { Code: 401 });
        }
        finally { concurrency.Release(); }
    }
}
