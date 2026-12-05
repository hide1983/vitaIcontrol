// VitaIControl installer for Windows: the Vita, through VitaShell's FTP server.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading.Tasks;
using static VitaIControl.Tr;

namespace VitaIControl
{
    /// Minimal FTP control client. VitaShell's server (ftpvita) knows only a
    /// small set of commands (no NLST, no EPSV): commands are sent directly here,
    /// and Windows' curl.exe is used only for the transfers (STOR / RETR).
    class FtpControl : IDisposable
    {
        readonly TcpClient client;
        readonly NetworkStream stream;
        readonly List<byte> buffer = new List<byte>();

        public FtpControl(string ip, int port, int timeoutMs = 4000)
        {
            if (!IPAddress.TryParse(ip, out IPAddress addr))
                throw new InstallError(L($"Adresse invalide : {ip}", $"Invalid address: {ip}"));
            client = new TcpClient(AddressFamily.InterNetwork);
            try
            {
                var connect = client.ConnectAsync(addr, port);
                if (!connect.Wait(timeoutMs) || !client.Connected)
                    throw new InstallError(L($"Pas de réponse de {ip}:{port}", $"No answer from {ip}:{port}"));
            }
            catch (AggregateException e)
            {
                client.Close();
                throw new InstallError(L($"Connexion à {ip}:{port} impossible : {e.InnerException?.Message}", $"Cannot connect to {ip}:{port}: {e.InnerException?.Message}"));
            }
            catch (InstallError)
            {
                client.Close();
                throw;
            }
            stream = client.GetStream();
        }

        public void Dispose() => client.Close();

        /// One complete reply ("123 text", or a multi-line "123-..." block).
        public (int code, string text) ReadReply(double timeoutSeconds)
        {
            var deadline = DateTime.UtcNow.AddSeconds(timeoutSeconds);
            var lines = new List<string>();
            while (true)
            {
                int nl = buffer.IndexOf(10);
                if (nl >= 0)
                {
                    var lineBytes = buffer.GetRange(0, nl);
                    buffer.RemoveRange(0, nl + 1);
                    if (lineBytes.Count > 0 && lineBytes[lineBytes.Count - 1] == 13) lineBytes.RemoveAt(lineBytes.Count - 1);
                    string line = Encoding.UTF8.GetString(lineBytes.ToArray());
                    lines.Add(line);
                    // final line: three digits followed by a space (or nothing)
                    if (line.Length >= 3 && char.IsDigit(line[0]) && char.IsDigit(line[1]) && char.IsDigit(line[2])
                        && (line.Length == 3 || line[3] == ' '))
                        return (int.Parse(line.Substring(0, 3)), string.Join(" | ", lines));
                    continue;
                }
                double left = (deadline - DateTime.UtcNow).TotalSeconds;
                if (left <= 0) throw new InstallError(L("La Vita ne répond plus (délai dépassé)", "The Vita does not answer any more (timeout)"));
                stream.ReadTimeout = (int)(Math.Min(left, 2) * 1000);
                var chunk = new byte[1024];
                int r;
                try { r = stream.Read(chunk, 0, chunk.Length); }
                catch (IOException e) when (e.InnerException is SocketException se && se.SocketErrorCode == SocketError.TimedOut) { continue; }
                catch (IOException e) { throw new InstallError(L($"Erreur réseau : {e.Message}", $"Network error: {e.Message}")); }
                if (r <= 0) throw new InstallError(L("La Vita a fermé la connexion FTP", "The Vita closed the FTP connection"));
                for (int i = 0; i < r; i++) buffer.Add(chunk[i]);
            }
        }

        public (int code, string text) Send(string command, double timeoutSeconds = 15)
        {
            byte[] bytes = Encoding.UTF8.GetBytes(command + "\r\n");
            try { stream.Write(bytes, 0, bytes.Length); }
            catch (Exception) { throw new InstallError(L($"Envoi de « {command} » impossible", $"Cannot send \"{command}\"")); }
            return ReadReply(timeoutSeconds);
        }

        /// Greeting + anonymous login (ftpvita accepts any user).
        public void Login()
        {
            var hello = ReadReply(5);
            if (hello.code != 220) throw new InstallError(L($"Réponse inattendue du serveur FTP : {hello.text}", $"Unexpected answer from the FTP server: {hello.text}"));
            var user = Send("USER anonymous");
            if (user.code == 331 || user.code == 332)
            {
                var pass = Send("PASS vitaicontrol");
                if (pass.code / 100 != 2) throw new InstallError(L($"Connexion FTP refusée : {pass.text}", $"FTP login refused: {pass.text}"));
            }
            else if (user.code / 100 != 2)
                throw new InstallError(L($"Connexion FTP refusée : {user.text}", $"FTP login refused: {user.text}"));
        }

        /// Runs a sequence of commands on a fresh connection, off the UI thread.
        public static Task<List<(int code, string text)>> Run(string ip, IEnumerable<(string cmd, double timeout)> commands)
        {
            return Task.Run(() =>
            {
                using (var c = new FtpControl(ip, VitaFtp.Port))
                {
                    c.Login();
                    var replies = new List<(int, string)>();
                    foreach (var (cmd, timeout) in commands) replies.Add(c.Send(cmd, timeout));
                    try { c.Send("QUIT", 2); } catch { }
                    return replies;
                }
            });
        }
    }

    /// VitaShell's FTP server (port 1337): transfers through Windows' curl.exe
    class VitaFtp
    {
        public const int Port = 1337;
        public readonly string Ip;

        public VitaFtp(string ip) { Ip = ip; }

        static string Curl => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "curl.exe");

        string Url(string path) => $"ftp://{Ip}:{Port}/{path}";

        /// Transfers: no CWD (paths like "ux0:/data" are sent whole), no EPSV.
        static readonly string[] CurlBase = { "-s", "-S", "--disable-epsv", "--ftp-method", "nocwd" };

        /// The FTP server answers and accepts the login. null = OK, else the reason.
        public async Task<string> Check()
        {
            try
            {
                await FtpControl.Run(Ip, new (string, double)[0]);
                return null;
            }
            catch (Exception e)
            {
                return (e is AggregateException a ? a.InnerException : e).Message;
            }
        }

        /// remoteDir like "ux0:/data" (no trailing slash)
        public async Task Upload(string local, string remoteDir)
        {
            if (!File.Exists(Curl)) throw new InstallError(L("curl.exe manque dans Windows (Windows 10 version 1803 ou plus récent nécessaire)", "curl.exe is missing from Windows (Windows 10 version 1803 or later needed)"));
            var r = await Proc.Run(Curl, CurlBase.Concat(new[] { "--max-time", "900", "-T", local, Url(remoteDir + "/") }));
            if (r.Status != 0)
                throw new InstallError(L($"Envoi de {Path.GetFileName(local)} vers {remoteDir} impossible (curl {r.Status}) {r.Output.Trim()}",
                                         $"Cannot send {Path.GetFileName(local)} to {remoteDir} (curl {r.Status}) {r.Output.Trim()}"));
        }

        /// null if the file does not exist
        public async Task<byte[]> Download(string remotePath)
        {
            if (!File.Exists(Curl)) return null;
            string tmp = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
            try
            {
                var r = await Proc.Run(Curl, CurlBase.Concat(new[] { "--max-time", "20", "-o", tmp, Url(remotePath) }));
                if (r.Status != 0 || !File.Exists(tmp)) return null;
                return File.ReadAllBytes(tmp);
            }
            finally { try { File.Delete(tmp); } catch { } }
        }

        public async Task UploadData(byte[] data, string name, string remoteDir)
        {
            string dir = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            try
            {
                string file = Path.Combine(dir, name);
                File.WriteAllBytes(file, data);
                await Upload(file, remoteDir);
            }
            finally { try { Directory.Delete(dir, true); } catch { } }
        }

        /// One raw FTP command (PROM, DELE, MKD...) on its own connection.
        public async Task<(bool ok, string text)> Command(string cmd, double timeout = 30)
        {
            try
            {
                var r = await FtpControl.Run(Ip, new[] { (cmd, timeout) });
                var reply = r.Count > 0 ? r[0] : (0, "");
                return (reply.Item1 / 100 == 2, reply.Item2);
            }
            catch (Exception e)
            {
                return (false, (e is AggregateException a ? a.InnerException : e).Message);
            }
        }

        /// Creates a directory (ftp path like "/ux0:/data/VitaIControl"); an existing one is fine.
        public Task MakeDirectory(string path) => Command("MKD " + path);
    }

    /// Finds the Vita: hosts answering an FTP greeting on port 1337 (VitaShell)
    static class VitaScanner
    {
        public static List<string> Scan(Action<double> progress)
        {
            var candidates = new List<uint>();
            foreach (var net in Board.LocalNetworks())
            {
                // at most the /24 around this PC; skip link-local 169.254.x.x
                if ((net.ip >> 16) == 0xA9FE) continue;
                uint mask = Math.Max(net.mask, 0xFFFFFF00);
                uint b = net.ip & mask;
                uint count = ~mask;
                if (count < 2) continue;
                for (uint host = 1; host < count; host++)
                    if (b + host != net.ip) candidates.Add(b + host);
            }
            candidates = candidates.Distinct().ToList();
            var found = new List<string>();
            const int batch = 128;
            for (int start = 0; start < candidates.Count; start += batch)
            {
                var slice = candidates.Skip(start).Take(batch).ToList();
                found.AddRange(Probe(slice));
                progress((double)Math.Min(start + batch, candidates.Count) / Math.Max(candidates.Count, 1));
            }
            return found;
        }

        static List<string> Probe(List<uint> hosts)
        {
            var tasks = hosts.Select(h => Task.Run(async () =>
            {
                using (var c = new TcpClient(AddressFamily.InterNetwork))
                {
                    try
                    {
                        var connect = c.ConnectAsync(IPAddress.Parse(Board.IpString(h)), VitaFtp.Port);
                        if (await Task.WhenAny(connect, Task.Delay(1500)) != connect || !c.Connected) return null;
                        var s = c.GetStream();
                        var buf = new byte[128];
                        var read = s.ReadAsync(buf, 0, buf.Length);
                        if (await Task.WhenAny(read, Task.Delay(1000)) != read) return null;
                        int n = read.Result;
                        return n > 0 && Encoding.ASCII.GetString(buf, 0, n).StartsWith("220") ? Board.IpString(h) : null;
                    }
                    catch { return null; }
                }
            })).ToArray();
            try { Task.WaitAll(tasks); } catch { }
            return tasks.Where(t => t.Status == TaskStatus.RanToCompletion && t.Result != null).Select(t => t.Result).ToList();
        }
    }

    /// key=value configuration files on the Vita
    static class VitaConfig
    {
        public const string AppDir = "ux0:/data/VitaIControl";
        public const string AppPath = "ux0:/data/VitaIControl/config.txt";
        public const string AirVitaPath = "ux0:/data/AirVita/config.txt";

        /// value of a key, null if absent
        public static string Value(string key, string text)
        {
            foreach (string line in (text ?? "").Split('\n'))
            {
                int k = line.IndexOf('=');
                if (k < 0) continue;
                if (line.Substring(0, k).Trim() == key) return line.Substring(k + 1).Trim();
            }
            return null;
        }

        /// key=value lines: changes the given keys, adds the missing ones
        public static string Update(string text, IDictionary<string, string> values)
        {
            var lines = string.IsNullOrEmpty(text) ? new List<string>() : text.Split('\n').ToList();
            if (lines.Count > 0 && lines[lines.Count - 1] == "") lines.RemoveAt(lines.Count - 1);
            var left = new Dictionary<string, string>(values);
            for (int i = 0; i < lines.Count; i++)
            {
                int k = lines[i].IndexOf('=');
                string key = (k < 0 ? lines[i] : lines[i].Substring(0, k)).Trim();
                if (left.TryGetValue(key, out string v))
                {
                    lines[i] = key + "=" + v;
                    left.Remove(key);
                }
            }
            foreach (string key in left.Keys.OrderBy(x => x, StringComparer.Ordinal)) lines.Add(key + "=" + left[key]);
            return string.Join("\n", lines) + "\n";
        }
    }
}
