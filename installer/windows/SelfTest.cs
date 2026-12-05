// VitaIControl installer for Windows: "VitaIControl.exe --selftest <dir>",
// run by the test build on GitHub Actions. Checks the settings sector against
// the Mac installer's, and saves a picture of every page in both languages.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace VitaIControl
{
    static class SelfTest
    {
        public static void Run(string dir)
        {
            Directory.CreateDirectory(dir);
            var report = new List<string>();
            bool ok = true;

            // 1. settings sector: same bytes as the Mac installer (CRC computed with zlib)
            byte[] sector = Board.ConfigSector(WifiMode.Join, "MaBox", "motdepasse123", "VitaIControl", "abcdefgh23", 6,
                                               true, 0, "VitaIControl", "Xbox Wireless Controller");
            uint crc = BitConverter.ToUInt32(sector, 508);
            bool sectorOk = sector.Length == 4096 && crc == 0x1c6b1064 && sector[512] == 0xFF && sector[4095] == 0xFF;
            report.Add($"settings sector: crc=0x{crc:x8} {(sectorOk ? "OK" : "MISMATCH (expected 0x1c6b1064)")}");
            ok &= sectorOk;

            // 2. helpers
            report.Add("progress '(42 %)' = " + Board.Progress("Writing at 0x00010000... (42 %)"));
            report.Add("chip in 'Chip type: ESP32-S3 (QFN56)' = " + Board.ChipIn("Chip type:          ESP32-S3 (QFN56)"));
            report.Add("status: " + Board.ExplainStatus("AVPAD-STATUS mode=sta ssid=\"MaBox\" wifi=connected ip=192.168.1.40 rssi=-52 chip=esp32s3 usb=1 bt=on btclients=0 vita=1"));
            string cfg = VitaConfig.Update("lang=fr\npad_ip=\n", new Dictionary<string, string> { { "pad_ip", "192.168.4.1" }, { "token", "x" } });
            bool cfgOk = cfg == "lang=fr\npad_ip=192.168.4.1\ntoken=x\n";
            report.Add("config update: " + (cfgOk ? "OK" : "MISMATCH " + cfg.Replace("\n", "\\n")));
            ok &= cfgOk;
            try { report.Add("ports: " + string.Join(", ", Board.Ports())); } catch (Exception e) { report.Add("ports: EXCEPTION " + e.Message); ok = false; }
            try { report.Add("networks: " + string.Join(", ", Board.LocalNetworks().Select(n => Board.IpString(n.ip)))); } catch (Exception e) { report.Add("networks: EXCEPTION " + e.Message); ok = false; }
            try { var w = Wifi.Scan(); report.Add($"wifi scan: {w.networks.Count} network(s), {w.error ?? "no error"}"); } catch (Exception e) { report.Add("wifi scan: EXCEPTION " + e.Message); ok = false; }

            // 3. every page, both languages
            var form = new MainForm { TopMost = true };
            form.Shown += async (s, e) =>
            {
                try
                {
                    var model = form.ModelForTests;
                    foreach (bool en in new[] { false, true })
                    {
                        Lang.Set(en);
                        foreach (Step step in Enum.GetValues(typeof(Step)))
                        {
                            model.Chip = step == Step.Welcome ? Chip.Unknown : Chip.Esp32s3;
                            model.ChipDetails = step == Step.Board ? "Chip type: ESP32-S3 (QFN56)" : "";
                            model.WifiMessage = "(test)";
                            model.GoTo(step);
                            await Task.Delay(700);
                            Save(form, Path.Combine(dir, $"{(en ? "en" : "fr")}-{(int)step}-{step}.png"));
                        }
                        // access point variant of the Wi-Fi page
                        model.WifiMode = WifiMode.AccessPoint;
                        model.GoTo(Step.Wifi);
                        await Task.Delay(700);
                        Save(form, Path.Combine(dir, $"{(en ? "en" : "fr")}-3-Wifi-ap.png"));
                        model.WifiMode = WifiMode.Join;
                    }
                    report.Add("pages: OK");
                }
                catch (Exception ex)
                {
                    report.Add("pages: EXCEPTION " + ex);
                    ok = false;
                }
                form.Close();
            };
            Application.Run(form);

            report.Add(ok ? "SELFTEST OK" : "SELFTEST FAILED");
            File.WriteAllLines(Path.Combine(dir, "selftest.txt"), report);
            Environment.ExitCode = ok ? 0 : 1;
        }

        static void Save(Form form, string path)
        {
            var r = form.Bounds;
            using (var bmp = new Bitmap(r.Width, r.Height))
            {
                try
                {
                    using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(r.Location, Point.Empty, r.Size);
                }
                catch
                {
                    form.DrawToBitmap(bmp, new Rectangle(Point.Empty, r.Size));
                }
                bmp.Save(path, ImageFormat.Png);
            }
        }
    }
}
