param(
    [int]$Port = 8765,
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

try {
    $Host.UI.RawUI.WindowTitle = '犬牙霜月 · HTML5 本地启动器'
} catch { }

$serverCode = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public static class SnowMoonServer
{
    public static string Root;
    public static int Port;
    static TcpListener listener;
    static readonly Dictionary<string, string> Types = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) {
        { ".html", "text/html; charset=utf-8" },
        { ".htm", "text/html; charset=utf-8" },
        { ".js", "application/javascript; charset=utf-8" },
        { ".css", "text/css; charset=utf-8" },
        { ".json", "application/json; charset=utf-8" },
        { ".wasm", "application/wasm" },
        { ".data", "application/octet-stream" },
        { ".gz", "application/octet-stream" },
        { ".png", "image/png" },
        { ".jpg", "image/jpeg" },
        { ".jpeg", "image/jpeg" },
        { ".svg", "image/svg+xml" },
        { ".ico", "image/x-icon" },
        { ".txt", "text/plain; charset=utf-8" },
        { ".mp3", "audio/mpeg" },
        { ".ogg", "audio/ogg" },
        { ".wav", "audio/wav" }
    };

    public static int Start(string root, int firstPort)
    {
        Root = Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        for (int port = firstPort; port < firstPort + 30; ++port) {
            try {
                var l = new TcpListener(IPAddress.Loopback, port);
                l.Start();
                listener = l;
                Port = port;
                var thread = new Thread(AcceptLoop);
                thread.IsBackground = true;
                thread.Name = "SnowMoonHTTP";
                thread.Start();
                return port;
            } catch (SocketException) { }
        }
        throw new InvalidOperationException("没有可用的本地端口（已尝试 " + firstPort + "-" + (firstPort + 29) + "）。");
    }

    public static void Stop()
    {
        try { if (listener != null) listener.Stop(); } catch { }
    }

    static void AcceptLoop()
    {
        while (true) {
            TcpClient client = null;
            try {
                client = listener.AcceptTcpClient();
                ThreadPool.QueueUserWorkItem(HandleClient, client);
            } catch {
                if (client != null) { try { client.Close(); } catch { } }
            }
        }
    }

    static void HandleClient(object state)
    {
        var client = (TcpClient)state;
        try {
            client.ReceiveTimeout = 8000;
            client.SendTimeout = 15000;
            using (client)
            using (var stream = client.GetStream()) {
                string header = ReadHeaders(stream);
                if (header == null) return;
                string[] lines = header.Split(new[] { "\r\n" }, StringSplitOptions.None);
                if (lines.Length == 0) return;
                string[] parts = lines[0].Split(' ');
                if (parts.Length < 2) { WriteText(stream, 400, "Bad Request", "text/plain; charset=utf-8", "Bad request"); return; }
                string method = parts[0].ToUpperInvariant();
                string target = parts[1];
                if (method != "GET" && method != "HEAD") {
                    WriteText(stream, 405, "Method Not Allowed", "text/plain; charset=utf-8", "Method not allowed");
                    return;
                }
                int q = target.IndexOfAny(new[] { '?', '#' });
                if (q >= 0) target = target.Substring(0, q);
                string relative;
                try { relative = Uri.UnescapeDataString(target).TrimStart('/'); }
                catch { WriteText(stream, 400, "Bad Request", "text/plain; charset=utf-8", "Bad path"); return; }
                if (relative.Length == 0) relative = "index.html";
                relative = relative.Replace('/', Path.DirectorySeparatorChar);
                string full;
                try { full = Path.GetFullPath(Path.Combine(Root, relative)); }
                catch { WriteText(stream, 400, "Bad Request", "text/plain; charset=utf-8", "Bad path"); return; }
                if (!full.Equals(Root, StringComparison.OrdinalIgnoreCase) &&
                    !full.StartsWith(Root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) {
                    WriteText(stream, 403, "Forbidden", "text/plain; charset=utf-8", "Forbidden");
                    return;
                }
                if (Directory.Exists(full)) full = Path.Combine(full, "index.html");
                if (!File.Exists(full)) {
                    WriteText(stream, 404, "Not Found", "text/plain; charset=utf-8", "Not found");
                    return;
                }
                string ext = Path.GetExtension(full);
                string mime;
                if (!Types.TryGetValue(ext, out mime)) mime = "application/octet-stream";
                var file = new FileInfo(full);
                string head = "HTTP/1.1 200 OK\r\nContent-Type: " + mime + "\r\nContent-Length: " + file.Length +
                    "\r\nCache-Control: no-store, no-cache, must-revalidate\r\nPragma: no-cache\r\n" +
                    "X-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n";
                byte[] headBytes = Encoding.ASCII.GetBytes(head);
                stream.Write(headBytes, 0, headBytes.Length);
                if (method == "HEAD") return;
                using (var input = new FileStream(full, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
                    byte[] buffer = new byte[65536];
                    int read;
                    while ((read = input.Read(buffer, 0, buffer.Length)) > 0) stream.Write(buffer, 0, read);
                }
            }
        } catch { }
    }

    static string ReadHeaders(NetworkStream stream)
    {
        var data = new MemoryStream();
        var buffer = new byte[4096];
        while (data.Length < 32768) {
            int read = stream.Read(buffer, 0, buffer.Length);
            if (read <= 0) break;
            data.Write(buffer, 0, read);
            byte[] bytes = data.ToArray();
            for (int i = 3; i < bytes.Length; ++i) {
                if (bytes[i - 3] == 13 && bytes[i - 2] == 10 && bytes[i - 1] == 13 && bytes[i] == 10) {
                    return Encoding.ASCII.GetString(bytes, 0, i - 3);
                }
            }
        }
        return null;
    }

    static void WriteText(NetworkStream stream, int status, string reason, string mime, string text)
    {
        byte[] body = Encoding.UTF8.GetBytes(text);
        string head = "HTTP/1.1 " + status + " " + reason + "\r\nContent-Type: " + mime +
            "\r\nContent-Length: " + body.Length + "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
        byte[] h = Encoding.ASCII.GetBytes(head);
        stream.Write(h, 0, h.Length);
        stream.Write(body, 0, body.Length);
    }
}
'@

try {
    if (-not ('SnowMoonServer' -as [type])) {
        Add-Type -TypeDefinition $serverCode -Language CSharp
    }
    $chosen = [SnowMoonServer]::Start($root, $Port)
} catch {
    Write-Host ''
    Write-Host '  启动失败 / Failed to start: ' -ForegroundColor Red
    Write-Host ('  ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host ''
    Read-Host '按回车键退出'
    exit 1
}

$url = 'http://127.0.0.1:' + $chosen + '/'
Write-Host ''
Write-Host '  ============================================================' -ForegroundColor DarkYellow
Write-Host '    犬牙霜月 · 江湖行   |   HTML5 本地启动器' -ForegroundColor Yellow
Write-Host '  ============================================================' -ForegroundColor DarkYellow
Write-Host ''
Write-Host ('  游戏地址：  ' + $url) -ForegroundColor Cyan
Write-Host '  已为你打开默认浏览器；若未自动打开，请手动复制上面的地址。' -ForegroundColor Gray
Write-Host ''
Write-Host '  注意：请保持本窗口开启。关闭窗口或按 Ctrl+C 即停止游戏服务。' -ForegroundColor White
Write-Host '  进度与设置会自动保存在当前浏览器中。' -ForegroundColor Gray
Write-Host ''

if (-not $NoBrowser) {
    try { Start-Process $url | Out-Null } catch { Write-Host '  （未能自动打开浏览器，请手动访问上方地址）' -ForegroundColor Yellow }
}

try {
    while ($true) { Start-Sleep -Seconds 3600 }
} finally {
    [SnowMoonServer]::Stop()
}
