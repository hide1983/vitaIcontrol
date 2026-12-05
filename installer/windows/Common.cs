// VitaIControl installer for Windows: language, saved settings, processes.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace VitaIControl
{
    /// French / English, can be changed at any time
    static class Lang
    {
        public static bool En;

        public static void Load()
        {
            string saved = Settings.Get("lang", "");
            En = saved != "" ? saved == "en" : !CultureInfo.CurrentUICulture.TwoLetterISOLanguageName.Equals("fr", StringComparison.OrdinalIgnoreCase);
        }

        public static void Set(bool en)
        {
            En = en;
            Settings.Set("lang", en ? "en" : "fr");
        }

        public static string Code => En ? "en" : "fr";
    }

    static class Tr
    {
        /// text in the current language
        public static string L(string fr, string en) => Lang.En ? en : fr;
    }

    /// what the installer remembers between two launches (%APPDATA%\VitaIControl\settings.txt)
    static class Settings
    {
        static readonly Dictionary<string, string> values = new Dictionary<string, string>();
        static readonly string path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VitaIControl", "settings.txt");
        static bool loaded;

        static void Load()
        {
            if (loaded) return;
            loaded = true;
            try
            {
                foreach (string line in File.ReadAllLines(path, Encoding.UTF8))
                {
                    int k = line.IndexOf('=');
                    if (k > 0) values[line.Substring(0, k)] = line.Substring(k + 1);
                }
            }
            catch { /* first launch */ }
        }

        public static string Get(string key, string fallback)
        {
            Load();
            return values.TryGetValue(key, out string v) ? v : fallback;
        }

        public static int GetInt(string key, int fallback) => int.TryParse(Get(key, ""), out int v) ? v : fallback;

        public static bool GetBool(string key, bool fallback)
        {
            string v = Get(key, "");
            return v == "" ? fallback : v == "1";
        }

        public static void Set(string key, string value)
        {
            Load();
            values[key] = (value ?? "").Replace("\r", " ").Replace("\n", " ");
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                var sb = new StringBuilder();
                foreach (var kv in values) sb.Append(kv.Key).Append('=').Append(kv.Value).Append('\n');
                File.WriteAllText(path, sb.ToString(), new UTF8Encoding(false));
            }
            catch { /* not essential */ }
        }

        public static void Set(string key, int value) => Set(key, value.ToString(CultureInfo.InvariantCulture));
        public static void Set(string key, bool value) => Set(key, value ? "1" : "0");
    }

    class InstallError : Exception
    {
        public InstallError(string message) : base(message) { }
    }

    struct ShellResult
    {
        public int Status;
        public string Output;
    }

    static class Proc
    {
        /// runs a program, every line of its output (\n or \r) given as it comes
        public static Task<ShellResult> Run(string path, IEnumerable<string> args, Action<string> onLine = null,
                                            IDictionary<string, string> environment = null)
        {
            return Task.Run(() =>
            {
                var psi = new ProcessStartInfo(path, JoinArgs(args))
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8,
                };
                if (environment != null)
                    foreach (var kv in environment) psi.EnvironmentVariables[kv.Key] = kv.Value;
                var all = new StringBuilder();
                Process p;
                try
                {
                    p = Process.Start(psi);
                }
                catch (Exception e)
                {
                    return new ShellResult { Status = -1, Output = e.Message };
                }
                using (p)
                {
                    object gate = new object();
                    void Pump(StreamReader reader)
                    {
                        var pending = new StringBuilder();
                        var buf = new char[512];
                        int n;
                        while ((n = reader.Read(buf, 0, buf.Length)) > 0)
                        {
                            lock (gate) all.Append(buf, 0, n);
                            for (int i = 0; i < n; i++)
                            {
                                char c = buf[i];
                                if (c == '\n' || c == '\r')
                                {
                                    if (pending.Length > 0) { onLine?.Invoke(pending.ToString()); pending.Clear(); }
                                }
                                else pending.Append(c);
                            }
                        }
                        if (pending.Length > 0) onLine?.Invoke(pending.ToString());
                    }
                    var t1 = new Thread(() => Pump(p.StandardOutput)) { IsBackground = true };
                    var t2 = new Thread(() => Pump(p.StandardError)) { IsBackground = true };
                    t1.Start();
                    t2.Start();
                    p.WaitForExit();
                    t1.Join();
                    t2.Join();
                    return new ShellResult { Status = p.ExitCode, Output = all.ToString() };
                }
            });
        }

        /// Windows command line quoting (CommandLineToArgvW rules)
        public static string JoinArgs(IEnumerable<string> args)
        {
            var sb = new StringBuilder();
            foreach (string a in args)
            {
                if (sb.Length > 0) sb.Append(' ');
                if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) { sb.Append(a); continue; }
                sb.Append('"');
                int backslashes = 0;
                foreach (char c in a)
                {
                    if (c == '\\') { backslashes++; continue; }
                    if (c == '"') { sb.Append('\\', backslashes * 2 + 1); sb.Append('"'); }
                    else { sb.Append('\\', backslashes); sb.Append(c); }
                    backslashes = 0;
                }
                sb.Append('\\', backslashes * 2);
                sb.Append('"');
            }
            return sb.ToString();
        }
    }
}
