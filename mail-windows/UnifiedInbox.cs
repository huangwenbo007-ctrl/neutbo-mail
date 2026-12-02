namespace NeutboMail;

internal sealed record MailboxSource(MailAccount Account, IExternalMailbox? Connection = null);
internal sealed record MailboxLoadError(string Address, string Reason);
internal sealed record UnifiedInboxPage(MailPage Mail, MailboxLoadError[] Errors);

internal sealed class UnifiedInbox(MailApi api, IEnumerable<MailboxSource> mailboxes, string search, MailSearchField searchField,
    bool unreadOnly = false)
{
    private sealed class SourceState(MailboxSource source)
    {
        public MailboxSource Source { get; } = source;
        public Queue<MailMessage> Buffer { get; } = new();
        public MailMessage? Cursor { get; set; }
        public int Fetched { get; set; }
        public bool HasMore { get; set; } = true;
        public MailboxLoadError? Error { get; set; }
    }

    private readonly SourceState[] sources = mailboxes.Select(source => new SourceState(source)).ToArray();

    public async Task<UnifiedInboxPage> ReadPageAsync(CancellationToken ct)
    {
        var messages = new List<MailMessage>(MailApi.PageSize);
        while (messages.Count < MailApi.PageSize)
        {
            ct.ThrowIfCancellationRequested();
            var empty = sources.Where(state => state.HasMore && state.Buffer.Count == 0).ToArray();
            if (empty.Length != 0)
            {
                await Parallel.ForEachAsync(empty, new ParallelOptions { MaxDegreeOfParallelism = 4, CancellationToken = ct },
                    async (source, token) => await FillAsync(source, token)).ConfigureAwait(false);
            }

            var next = sources.Where(state => state.Buffer.Count != 0)
                .MaxBy(state => state.Buffer.Peek().TimestampUtc);
            if (next == null) break;
            messages.Add(next.Buffer.Dequeue());
        }
        bool hasMore = sources.Any(state => state.HasMore || state.Buffer.Count != 0);
        return new(new MailPage(messages.ToArray(), HasMore: hasMore),
            sources.Select(state => state.Error).OfType<MailboxLoadError>().ToArray());
    }

    private async Task FillAsync(SourceState state, CancellationToken ct)
    {
        try
        {
            var source = state.Source;
            var cursor = state.Cursor;
            var page = source.Connection != null
                ? await source.Connection.ListAsync(MailFolder.Inbox, cursor, search, searchField, ct, unreadOnly).ConfigureAwait(false)
                : unreadOnly
                ? await api.ListUnreadAsync(source.Account, cursor?.EmailId ?? 0, search, searchField, ct).ConfigureAwait(false)
                : await api.ListAsync(source.Account, MailFolder.Inbox, cursor?.EmailId ?? 0, ct, search, searchField).ConfigureAwait(false);
            var rows = page.List.Where(row => cursor == null || row.EmailId < cursor.EmailId)
                .DistinctBy(row => row.EmailId).ToArray();
            state.Cursor = rows.MinBy(row => row.EmailId);
            state.Fetched += rows.Length;
            state.HasMore = rows.Length != 0 && (page.HasMore ??
                (page.Total is int total ? state.Fetched < total : page.List.Length == MailApi.PageSize));

            foreach (var row in rows.OrderByDescending(row => row.TimestampUtc).ThenByDescending(row => row.EmailId))
            {
                row.Source = source;
                state.Buffer.Enqueue(row);
            }
        }
        catch (Exception error) when (!ct.IsCancellationRequested && ExternalMailErrors.IsExpected(error) &&
            (state.Source.Connection != null || error is not MailApiException { Code: 401 }))
        {
            state.HasMore = false;
            state.Error = new(state.Source.Account.Email, ExternalMailErrors.Describe(error));
        }
    }
}
