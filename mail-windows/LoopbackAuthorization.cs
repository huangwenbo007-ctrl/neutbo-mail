using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Web;

namespace NeutboMail;

internal sealed class LoopbackAuthorization : IDisposable
{
    internal sealed record Callback(string? Code, string? Error)
    {
        public override string ToString() => nameof(Callback);
    }

    private readonly TcpListener listener = new(IPAddress.Loopback, 0);
    internal Uri RedirectUri { get; }

    internal LoopbackAuthorization(string host)
    {
        listener.Start();
        RedirectUri = new UriBuilder("http", host, ((IPEndPoint)listener.LocalEndpoint).Port, "/").Uri;
    }

    internal static void OpenBrowser(Uri url)
    {
        try { Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true })?.Dispose(); }
        catch (System.ComponentModel.Win32Exception)
        { throw new MailApiException("无法打开默认浏览器。请检查 Windows 浏览器设置。", 503); }
    }

    internal async Task<Callback> ReceiveAsync(string state, CancellationToken ct)
    {
        byte[] expectedState = Encoding.ASCII.GetBytes(state);
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync(ct);
            using var connection = CancellationTokenSource.CreateLinkedTokenSource(ct);
            connection.CancelAfter(TimeSpan.FromSeconds(4));
            try
            {
                using var stream = client.GetStream();
                string? target = await ReadTargetAsync(stream, connection.Token);
                var received = target != null && target.StartsWith("/?", StringComparison.Ordinal) &&
                    Uri.TryCreate(RedirectUri, target, out var callback) ? HttpUtility.ParseQueryString(callback.Query) : null;
                if (received?.GetValues("state") is not [var receivedState] ||
                    !CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(receivedState), expectedState))
                {
                    await RespondAsync(stream, false, "这个请求不属于正在进行的授权。", connection.Token);
                    continue;
                }
                string? code = received.GetValues("code") is [var validCode] ? validCode : null;
                bool authorized = !string.IsNullOrEmpty(code) && received["error"] == null;
                string message = authorized ? "已收到授权，请返回 Neutbo Mail 查看结果。" : "授权未完成，请返回 Neutbo Mail。";
                await RespondAsync(stream, authorized, message, connection.Token);
                return authorized ? new(code, null) : new(null, received["error"]);
            }
            catch (IOException) when (!ct.IsCancellationRequested) { }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested) { }
        }
    }

    private static async Task<string?> ReadTargetAsync(NetworkStream stream, CancellationToken ct)
    {
        var buffer = new byte[8192];
        int count = 0;
        while (count < buffer.Length)
        {
            int read = await stream.ReadAsync(buffer.AsMemory(count), ct);
            if (read == 0) return null;
            count += read;
            string request = Encoding.ASCII.GetString(buffer, 0, count);
            if (!request.Contains("\r\n\r\n", StringComparison.Ordinal)) continue;
            string[] line = request[..request.IndexOf("\r\n", StringComparison.Ordinal)].Split(' ');
            return line is ["GET", var target, "HTTP/1.1" or "HTTP/1.0"] ? target : null;
        }
        return null;
    }

    private static async Task RespondAsync(NetworkStream stream, bool success, string message, CancellationToken ct)
    {
        const string headers = "Content-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n";
        byte[] body = Encoding.UTF8.GetBytes(message);
        string status = success ? "200 OK" : "400 Bad Request";
        await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 {status}\r\n{headers}Content-Length: {body.Length}\r\n\r\n"), ct);
        await stream.WriteAsync(body, ct);
    }

    public void Dispose() => listener.Stop();
}
