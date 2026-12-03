using System.Globalization;
using System.Net.Http;
using NeutboMail;

internal static class UnifiedInboxTests
{
    public static async Task RetryResumesOnlyTheFailedMailboxAsync()
    {
        using var api = new MailApi();
        using var timeLimit = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var recent = new FixtureMailbox(22, 1000, failOnceAfter: 3);
        var older = new FixtureMailbox(21, 0);
        var inbox = new UnifiedInbox(api,
            [new(new MailAccount(1, "older@example.test", "", 0), older),
             new(new MailAccount(1, "recent@example.test", "", 0), recent)],
            "", MailSearchField.Subject);
        var first = await inbox.ReadPageAsync(timeLimit.Token);
        var second = await inbox.ReadPageAsync(timeLimit.Token);
        if (first.Mail.List.Length != 20 || second.Mail.List.Length != 20 || second.Errors is not [{ Address: "recent@example.test" }])
            throw new InvalidOperationException("Fixture should load two complete pages with one mailbox temporarily unavailable.");

        var recovered = await inbox.RetryFailedAsync(timeLimit.Token);
        if (recovered.Errors.Length != 0 || !recovered.Mail.List.Select(row => row.EmailId).SequenceEqual([2L, 1L]) ||
            recovered.Mail.List.Any(row => row.MailboxLabel != "recent@example.test") || older.Requests != 1)
            throw new InvalidOperationException("Retry should return only the missing rows and leave the healthy mailbox untouched.");

        var tail = await inbox.ReadPageAsync(timeLimit.Token);
        if (tail.Mail.List is not [{ EmailId: 1, MailboxLabel: "older@example.test" }] || tail.Mail.HasMore != false)
            throw new InvalidOperationException("The next page should keep the healthy mailbox cursor.");
    }

    private sealed class FixtureMailbox(int count, int offset, long? failOnceAfter = null) : IExternalMailbox
    {
        private bool failed;
        public int Requests { get; private set; }

        public Task<MailPage> ListAsync(MailFolder current, MailMessage? before, string search, MailSearchField field,
            CancellationToken ct, bool unreadOnly = false)
        {
            Requests++;
            if (failOnceAfter != null && before?.EmailId == failOnceAfter && !failed)
            {
                failed = true;
                return Task.FromException<MailPage>(new HttpRequestException("Fixture: mailbox temporarily unavailable."));
            }

            var available = Enumerable.Range(1, count).Reverse().Where(id => before == null || id < before.EmailId).ToArray();
            var rows = available.Take(MailApi.PageSize).Select(id => new MailMessage
            {
                EmailId = id,
                CreateTime = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero).AddMinutes(offset + id)
                    .ToString("O", CultureInfo.InvariantCulture),
            }).ToArray();
            return Task.FromResult(new MailPage(rows, HasMore: available.Length > rows.Length));
        }

        public Task<MailMessage> ReadAsync(MailMessage summary, CancellationToken ct) => throw new NotSupportedException();
        public Task MarkReadAsync(MailMessage summary, CancellationToken ct) => throw new NotSupportedException();
        public Task MarkReadBatchAsync(IReadOnlyList<MailMessage> messages, CancellationToken ct) => throw new NotSupportedException();
        public Task SetStarAsync(MailMessage summary, bool starred, CancellationToken ct) => throw new NotSupportedException();
        public Task DownloadAsync(string key, Stream destination, CancellationToken ct, long? remaining = null) => throw new NotSupportedException();
        public Task<string?> SendAsync(MailAccount sender, string[] to, string[] cc, string[] bcc, MailDraft draft,
            CancellationToken ct) => throw new NotSupportedException();
    }
}
