// VitaIControl installer for Windows: the ESP32 boards (same rules as the Mac installer).
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Collections.Generic;
using System.IO.Ports;
using System.Linq;
using System.Management;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using static VitaIControl.Tr;

namespace VitaIControl
{
    enum Chip { Unknown, Esp32s3, Esp32, Other }

    static class ChipInfo
    {
        public static string Title(this Chip c)
        {
            switch (c)
            {
                case Chip.Esp32s3: return "ESP32-S3";
                case Chip.Esp32: return L("ESP32 (classique)", "ESP32 (classic)");
                case Chip.Other: return L("non prise en charge", "not supported");
                default: return L("pas encore détectée", "not detected yet");
            }
        }

        /// esptool's --chip
        public static string EsptoolName(this Chip c) => c == Chip.Esp32s3 ? "esp32s3" : "esp32";

        public static string FirmwareName(this Chip c) => c == Chip.Esp32s3 ? "vitaicontrol_s3.bin" : "vitaicontrol_esp32.bin";

        public static string DefaultBluetoothName(this Chip c) => c == Chip.Esp32s3 ? "Xbox Wireless Controller" : "Wireless Controller";

        /// what the board becomes, in plain words (**bold**)
        public static string Summary(this Chip c)
        {
            switch (c)
            {
                case Chip.Esp32s3:
                    return L("Filaire (prise USB native) : **manette PS4**. Sans fil (Bluetooth LE) : **manette Xbox**, ou PS4 / PS5 en essai. L'ESP32-S3 ne connaît pas le Bluetooth « classique » des manettes PS4.",
                             "Wired (native USB port): **PS4 controller**. Wireless (Bluetooth LE): **Xbox controller**, or PS4 / PS5 on trial. The ESP32-S3 has no \"classic\" Bluetooth, which PS4 controllers use.");
                case Chip.Esp32:
                    return L("Sans fil (Bluetooth classique) : **manette PS4**. Pas de mode filaire : l'ESP32 classique n'a pas d'USB natif (prends un ESP32-S3 pour le filaire).",
                             "Wireless (classic Bluetooth): **PS4 controller**. No wired mode: the classic ESP32 has no native USB (use an ESP32-S3 for wired).");
                case Chip.Other:
                    return L("Il faut un ESP32-S3 (filaire + Xbox sans fil) ou un ESP32 classique (PS4 sans fil). Les ESP32-C3, C6, S2, H2… ne sont pas pris en charge.",
                             "An ESP32-S3 (wired + wireless Xbox) or a classic ESP32 (wireless PS4) is needed. ESP32-C3, C6, S2, H2… are not supported.");
                default:
                    return L("Branche la carte puis « Détecter la carte ».", "Plug the board in, then \"Detect the board\".");
            }
        }
    }

    enum WifiMode { Join = 0, AccessPoint = 1 }

    class SerialPortInfo
    {
        public string Name;          /* COM5 */
        public string Description;   /* USB-SERIAL CH340 */
        public override string ToString() => string.IsNullOrEmpty(Description) ? Name : Name + " — " + Description;
    }

    class FoundBoard
    {
        public string Ip, Name, State;
    }

    static class Board
    {
        /// "vicfg" sector of the partition tables (both firmwares)
        public const int ConfigOffset = 0x290000;
        /// NVS: paired Vita and Bluetooth hosts
        public const int NvsOffset = 0x9000;
        public const int NvsSize = 0x5000;

        /// serial ports where a board can be: USB-serial bridges first
        public static List<SerialPortInfo> Ports()
        {
            var descriptions = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                using (var searcher = new ManagementObjectSearcher("SELECT Name FROM Win32_PnPEntity WHERE Name LIKE '%(COM%'"))
                {
                    foreach (ManagementObject o in searcher.Get())
                    {
                        string name = o["Name"] as string ?? "";
                        var m = Regex.Match(name, @"\((COM[0-9]+)\)");
                        if (m.Success) descriptions[m.Groups[1].Value] = name.Substring(0, m.Index).Trim();
                    }
                }
            }
            catch { /* WMI unavailable: names only */ }

            int Score(SerialPortInfo p)
            {
                string d = (p.Description ?? "").ToLowerInvariant();
                if (d.Contains("ch340") || d.Contains("ch341") || d.Contains("ch343") || d.Contains("ch910") || d.Contains("cp210") || d.Contains("silicon labs") || d.Contains("ftdi") || d.Contains("usb-serial") || d.Contains("usb serial")) return 3;
                if (d.Contains("jtag") || d.Contains("usb") || d.Contains("espressif")) return 2;
                if (d.Contains("bluetooth")) return -1;
                return 0;
            }

            var list = SerialPort.GetPortNames().Distinct(StringComparer.OrdinalIgnoreCase)
                .Select(n => new SerialPortInfo { Name = n, Description = descriptions.TryGetValue(n, out string d) ? d : "" })
                .Where(p => Score(p) >= 0)
                .ToList();
            int Number(string n) => int.TryParse(n.Substring(3), out int v) ? v : 0;
            return list.OrderByDescending(Score).ThenBy(p => Number(p.Name)).ToList();
        }

        /// which chip esptool found ("Chip type: ESP32-S3 (QFN56)", "Chip is ESP32-D0WD-V3", "Connected to ESP32 on")
        public static Chip? ChipIn(string output)
        {
            string o = output.ToLowerInvariant();
            if (o.Contains("esp32-s3")) return Chip.Esp32s3;
            foreach (string name in new[] { "esp32-s2", "esp32-c2", "esp32-c3", "esp32-c5", "esp32-c6", "esp32-c61", "esp32-h2", "esp32-p4" })
                if (o.Contains(name)) return Chip.Other;
            if (o.Contains("chip type: esp32") || o.Contains("chip is esp32") || o.Contains("connected to esp32 on")
                || o.Contains("esp32-d0") || o.Contains("esp32-pico") || o.Contains("esp32-u4") || o.Contains("esp32-solo"))
                return Chip.Esp32;
            return null;
        }

        public static uint Crc32(byte[] bytes, int count)
        {
            uint crc = 0xFFFFFFFF;
            for (int i = 0; i < count; i++)
            {
                crc ^= bytes[i];
                for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320u & (uint)-(int)(crc & 1));
            }
            return ~crc;
        }

        /// 4 KB sector read by the firmware at boot (512 bytes used, the rest 0xFF):
        ///   0 "VICFG01\0"  8 wifi mode  9 AP channel  10 Bluetooth  11 Bluetooth profile (ESP32-S3:
        ///   0 Xbox, 1 PS4, 2 PS5 experimental)  12 SSID[33]  45 password[65]
        ///   110 AP SSID[33]  143 AP password[65]  208 name[32]  240 Bluetooth name[32]
        ///   508 CRC-32 of bytes 0..507
        public static byte[] ConfigSector(WifiMode mode, string staSSID, string staPassword, string apSSID,
                                          string apPassword, int apChannel, bool bluetooth, int bluetoothProfile,
                                          string name, string bluetoothName)
        {
            var b = new byte[4096];
            for (int i = 512; i < b.Length; i++) b[i] = 0xFF;
            void Put(string text, int offset, int max)
            {
                byte[] bytes = Encoding.UTF8.GetBytes(text ?? "");
                Array.Copy(bytes, 0, b, offset, Math.Min(bytes.Length, max));
            }
            Put("VICFG01", 0, 7);
            b[8] = (byte)mode;
            b[9] = (byte)Math.Min(Math.Max(apChannel, 1), 13);
            b[10] = (byte)(bluetooth ? 1 : 0);
            b[11] = (byte)Math.Min(Math.Max(bluetoothProfile, 0), 2);
            Put(staSSID, 12, 32);
            Put(staPassword, 45, 64);
            Put(apSSID, 110, 32);
            Put(apPassword, 143, 64);
            Put(name, 208, 31);
            Put(bluetoothName, 240, 31);
            uint crc = Crc32(b, 508);
            b[508] = (byte)(crc & 0xFF);
            b[509] = (byte)((crc >> 8) & 0xFF);
            b[510] = (byte)((crc >> 16) & 0xFF);
            b[511] = (byte)((crc >> 24) & 0xFF);
            return b;
        }

        /// merged images may be padded with 0xFF up to the whole 4 MB, over the
        /// settings sector: keep only what holds data (rounded to 4 KB sectors)
        public static byte[] TrimmedFirmware(byte[] data)
        {
            int last = data.Length - 1;
            while (last >= 0 && data[last] == 0xFF) last--;
            if (last < 0) throw new InstallError(L("Programme vide", "Empty firmware"));
            int size = (last + 1 + 0xFFF) & ~0xFFF;
            if (size > ConfigOffset)
                throw new InstallError(L("Programme trop gros (il déborde sur les réglages à 0x290000)", "Firmware too big (it overlaps the settings at 0x290000)"));
            size = Math.Min(size, data.Length);
            var r = new byte[size];
            Array.Copy(data, r, size);
            return r;
        }

        /// what the board prints on its serial port (115200 bauds) for a few seconds
        public static (List<string> lines, string error) ReadLog(string port, double seconds)
        {
            var lines = new List<string>();
            SerialPort sp;
            try
            {
                // leave EN (reset) and IO0 (boot mode) alone: DTR and RTS off
                sp = new SerialPort(port, 115200, Parity.None, 8, StopBits.One)
                {
                    DtrEnable = false,
                    RtsEnable = false,
                    Handshake = Handshake.None,
                    ReadTimeout = 100,
                };
                sp.Open();
            }
            catch (Exception e)
            {
                return (lines, L($"port {port} impossible à ouvrir ({e.Message})", $"cannot open port {port} ({e.Message})"));
            }
            using (sp)
            {
                var pending = new List<byte>();
                var buf = new byte[512];
                var end = DateTime.UtcNow.AddSeconds(seconds);
                while (DateTime.UtcNow < end)
                {
                    int n = 0;
                    try { n = sp.Read(buf, 0, buf.Length); }
                    catch (TimeoutException) { }
                    catch (Exception e) { return (lines, e.Message); }
                    for (int i = 0; i < n; i++)
                    {
                        if (buf[i] == 10)
                        {
                            string line = Encoding.UTF8.GetString(pending.ToArray()).Trim();
                            pending.Clear();
                            if (line.Length > 0) lines.Add(line);
                        }
                        else pending.Add(buf[i]);
                    }
                }
            }
            return (lines, null);
        }

        /// the board's last status line, in plain words
        public static string ExplainStatus(string line)
        {
            string Value(string key)
            {
                int k = line.IndexOf(" " + key + "=", StringComparison.Ordinal);
                if (k < 0) return "";
                string rest = line.Substring(k + key.Length + 2);
                if (rest.StartsWith("\""))
                {
                    int e = rest.IndexOf('"', 1);
                    return e < 0 ? rest.Substring(1) : rest.Substring(1, e - 1);
                }
                int sp = rest.IndexOf(' ');
                return sp < 0 ? rest : rest.Substring(0, sp);
            }
            var parts = new List<string>();
            string ssid = Value("ssid"), ip = Value("ip");
            if (Value("mode") == "ap")
                parts.Add(L($"Point d'accès « {ssid} » ({ip}), {Value("clients")} appareil(s) connecté(s)", $"Access point \"{ssid}\" ({ip}), {Value("clients")} device(s) connected"));
            else
            {
                string text = L($"Wi-Fi « {ssid} » : {Value("wifi")}", $"Wi-Fi \"{ssid}\": {Value("wifi")}");
                if (ip != "-" && ip != "") text += L($", adresse {ip}, signal {Value("rssi")} dBm", $", address {ip}, signal {Value("rssi")} dBm");
                parts.Add(text);
            }
            if (Value("chip") == "esp32s3")
                parts.Add(Value("usb") == "1" ? L("filaire : reconnue", "wired: seen by the host") : L("filaire : pas branchée (prise USB native)", "wired: not plugged in (native USB port)"));
            switch (Value("bt"))
            {
                case "off": parts.Add(L("Bluetooth éteint", "Bluetooth off")); break;
                case "": break;
                default: parts.Add(Value("btclients") != "0" ? L("Bluetooth : connectée", "Bluetooth: connected") : L("Bluetooth : en attente d'appairage", "Bluetooth: waiting for pairing")); break;
            }
            parts.Add(Value("vita") == "1" ? L("la Vita envoie ses touches", "the Vita sends its buttons") : L("rien reçu de la Vita", "nothing received from the Vita"));
            if (line.Contains("(default)")) parts.Add(L("réglages par défaut (pas ceux de l'assistant)", "default settings (not the installer's)"));
            return string.Join(" · ", parts);
        }

        /// esptool's progress, any version: "... 42 %", "(42 %)", "42.1%"
        public static double? Progress(string line)
        {
            var m = Regex.Match(line, @"([0-9]{1,3}(\.[0-9]+)?) ?%");
            if (!m.Success) return null;
            if (!double.TryParse(m.Groups[1].Value, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double v) || v > 100) return null;
            return v / 100;
        }

        /// what to tell a person when esptool fails
        public static string Explain(string output)
        {
            string o = output.ToLowerInvariant();
            if (o.Contains("failed to connect") || o.Contains("no serial data received") || o.Contains("timed out waiting for packet"))
                return L("La carte ne répond pas. Maintiens le bouton BOOT, appuie sur RESET (ou débranche/rebranche la carte en gardant BOOT appuyé), relâche BOOT, puis recommence.",
                         "The board does not answer. Hold the BOOT button, press RESET (or unplug/replug the board while holding BOOT), release BOOT, then try again.");
            if (o.Contains("access is denied") || o.Contains("accès refusé") || o.Contains("could not open port") || o.Contains("permissionerror") || o.Contains("resource busy"))
                return L("Le port est occupé : ferme Arduino IDE ou tout moniteur série, puis recommence.", "The port is busy: close Arduino IDE or any serial monitor, then try again.");
            if (o.Contains("wrong chip") || o.Contains("unexpected chip") || o.Contains("this chip is"))
                return L("Ce n'est pas la puce attendue : refais « Détecter la carte ».", "This is not the expected chip: run \"Detect the board\" again.");
            if (o.Contains("does not exist") || o.Contains("filenotfounderror") || o.Contains("the system cannot find the file"))
                return L("La carte n'est plus sur ce port : rebranche-la, puis « Actualiser ».", "The board is not on this port any more: plug it in again, then \"Refresh\".");
            var lines = output.Split(new[] { '\n', '\r' }, StringSplitOptions.RemoveEmptyEntries)
                .Select(l => l.Trim())
                .Where(l => l.Length > 0 && !l.ToLowerInvariant().StartsWith("esptool v") && !l.ToLowerInvariant().StartsWith("esptool.py v"))
                .ToList();
            string reason = lines.LastOrDefault(l =>
            {
                string x = l.ToLowerInvariant();
                return x.Contains("error") || x.Contains("fatal") || x.Contains("failed") || x.Contains("errno")
                    || x.Contains("invalid") || x.Contains("unrecognized") || x.Contains("usage:");
            }) ?? lines.LastOrDefault() ?? L("esptool s'est arrêté sans message", "esptool stopped without a message");
            return L($"Opération impossible : {reason}", $"Operation failed: {reason}");
        }

        // network (the board answers "AVPAD? 1" like the AirVita Pad)

        public static List<(uint ip, uint mask)> LocalNetworks()
        {
            var result = new List<(uint, uint)>();
            try
            {
                foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    foreach (var u in ni.GetIPProperties().UnicastAddresses)
                    {
                        if (u.Address.AddressFamily != AddressFamily.InterNetwork || u.IPv4Mask == null) continue;
                        result.Add((ToUInt(u.Address), ToUInt(u.IPv4Mask)));
                    }
                }
            }
            catch { }
            return result;
        }

        public static uint ToUInt(IPAddress a)
        {
            byte[] b = a.GetAddressBytes();
            return ((uint)b[0] << 24) | ((uint)b[1] << 16) | ((uint)b[2] << 8) | b[3];
        }

        public static string IpString(uint ip) => $"{(ip >> 24) & 0xFF}.{(ip >> 16) & 0xFF}.{(ip >> 8) & 0xFF}.{ip & 0xFF}";

        public static List<FoundBoard> FindOnNetwork(double seconds = 3.0)
        {
            var found = new Dictionary<string, FoundBoard>();
            using (var s = new UdpClient(new IPEndPoint(IPAddress.Any, 0)))
            {
                s.EnableBroadcast = true;
                s.Client.ReceiveTimeout = 250;
                var targets = new List<uint> { 0xFFFFFFFF };
                foreach (var net in LocalNetworks())
                    if (net.mask != 0xFFFFFFFF && (net.ip >> 16) != 0xA9FE) targets.Add(net.ip | ~net.mask);
                byte[] probe = Encoding.ASCII.GetBytes("AVPAD? 1\n");
                var end = DateTime.UtcNow.AddSeconds(seconds);
                var nextProbe = DateTime.UtcNow;
                while (DateTime.UtcNow < end)
                {
                    if (DateTime.UtcNow >= nextProbe)
                    {
                        foreach (uint t in targets.Distinct())
                        {
                            try { s.Send(probe, probe.Length, new IPEndPoint(IPAddress.Parse(IpString(t)), 47821)); }
                            catch { }
                        }
                        nextProbe = DateTime.UtcNow.AddSeconds(0.7);
                    }
                    byte[] data;
                    var from = new IPEndPoint(IPAddress.Any, 0);
                    try { data = s.Receive(ref from); }
                    catch (SocketException) { continue; }
                    string text = Encoding.UTF8.GetString(data).Trim();
                    string ip = from.Address.ToString();
                    found.TryGetValue(ip, out FoundBoard old);
                    if (text.StartsWith("AVPAD! 1 "))
                    {
                        string[] parts = text.Split(new[] { ' ' }, 4);
                        found[ip] = new FoundBoard { Ip = ip, Name = parts.Length > 3 ? parts[3] : "VitaIControl", State = old?.State ?? "" };
                    }
                    else if (text.StartsWith("AVPAD"))
                    {
                        found[ip] = new FoundBoard { Ip = ip, Name = old?.Name ?? "VitaIControl", State = text };
                    }
                }
            }
            return found.Values.OrderBy(b => b.Ip).ToList();
        }
    }
}
