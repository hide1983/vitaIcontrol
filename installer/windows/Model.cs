// VitaIControl installer for Windows: what the installer knows and does
// (same steps as the Mac installer).
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using static VitaIControl.Tr;

namespace VitaIControl
{
    enum Step { Welcome, Board, Bluetooth, Wifi, Program, Vita, Done }

    class Model
    {
        readonly SynchronizationContext ui;

        /// something shown by the current page changed: rebuild it
        public event Action PageChanged;
        /// busy state, progress, error or log changed
        public event Action StatusChanged;
        public event Action<string> LogAdded;

        public Model()
        {
            ui = SynchronizationContext.Current ?? new SynchronizationContext();
        }

        public Step Step = Step.Welcome;
        public readonly List<string> Log = new List<string>();
        public bool Busy;
        public string BusyText = "";
        public string ErrorText;
        public double? Progress;

        // board
        public List<SerialPortInfo> Ports = new List<SerialPortInfo>();
        public string Port = "";
        public Chip Chip = Chip.Unknown;
        public string ChipDetails = "";
        public bool Programmed;
        public string BoardStatus;
        public string BoardFound;

        // Bluetooth
        public bool Bluetooth = Settings.GetBool("bluetooth", true);
        public string BluetoothName = Settings.Get("bluetoothName", "");
        public bool ForgetPairings;
        /// ESP32-S3 only: 0 Xbox, 1 PS4, 2 PS5 (the last two experimental)
        public int S3Profile = Settings.GetInt("s3Profile", 0);

        // Wi-Fi
        public WifiMode WifiMode = (WifiMode)Math.Min(Math.Max(Settings.GetInt("wifiMode", 0), 0), 1);
        public string StaSSID = Settings.Get("staSSID", "");
        public string StaPassword = "";
        public bool StaOpen;
        public string ApSSID = Settings.Get("apSSID", "VitaIControl");
        public string ApPassword = Settings.Get("apPassword", RandomPassword());
        public int ApChannel = Settings.GetInt("apChannel", 6);
        public string PadName = Settings.Get("padName", "VitaIControl");
        public List<WifiNetwork> WifiNetworks = new List<WifiNetwork>();
        public bool WifiScanning;
        public string WifiMessage;

        // Vita
        public string VitaIP = Settings.Get("vitaIP", "");
        public List<string> FoundVitas = new List<string>();
        public double? ScanProgress;
        public bool? VitaReachable;
        public bool VitaDone;
        public bool InstallVitaApp = true;
        public bool AlsoAirVita;
        public bool AirVitaPresent;
        /// address of the board found on the Wi-Fi (join mode)
        public string BoardIP;

        public static string Resources => AppDomain.CurrentDomain.BaseDirectory;
        public string Esptool => Path.Combine(Resources, "esptool", "esptool.exe");
        public bool EsptoolAvailable => File.Exists(Esptool);
        public string Firmware(Chip c) => Path.Combine(Resources, "firmware", c.FirmwareName());
        public bool FirmwareAvailable(Chip c) => File.Exists(Firmware(c));
        public string VitaApp => Path.Combine(Resources, "VitaIControl.vpk");
        public bool VitaAppAvailable => File.Exists(VitaApp);
        public VitaFtp Ftp => new VitaFtp((VitaIP ?? "").Trim());

        /// what the Vita app (and AirVita) should use as the board's address
        public string BoardAddressForVita => WifiMode == WifiMode.AccessPoint ? "192.168.4.1" : BoardIP;

        /// AP password: 10 easy-to-type characters
        public static string RandomPassword()
        {
            const string letters = "abcdefghjkmnpqrstuvwxyz23456789";
            var bytes = new byte[10];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(bytes);
            return new string(bytes.Select(b => letters[b % letters.Length]).ToArray());
        }

        public string EffectiveBluetoothName
        {
            get
            {
                string n = (BluetoothName ?? "").Trim();
                return n == "" ? DefaultBluetoothName : n;
            }
        }

        public string DefaultBluetoothName
        {
            get
            {
                if (Chip == Chip.Esp32) return Chip.Esp32.DefaultBluetoothName();
                switch (S3Profile)
                {
                    case 1: return "Wireless Controller";
                    case 2: return "DualSense Wireless Controller";
                    default: return Chip.Esp32s3.DefaultBluetoothName();
                }
            }
        }

        /// what the wireless controller is, in plain words
        public string BluetoothKind
        {
            get
            {
                if (Chip == Chip.Esp32) return L("manette PS4", "PS4 controller");
                switch (S3Profile)
                {
                    case 1: return L("manette PS4 (expérimental)", "PS4 controller (experimental)");
                    case 2: return L("manette PS5 (expérimental)", "PS5 controller (experimental)");
                    default: return L("manette Xbox", "Xbox controller");
                }
            }
        }

        void OnUi(Action a) => ui.Post(_ => a(), null);

        public void Say(string line)
        {
            Log.Add(line);
            LogAdded?.Invoke(line);
        }

        void Status() => StatusChanged?.Invoke();
        void Page() => PageChanged?.Invoke();

        public void GoTo(Step s)
        {
            Step = s;
            Page();
        }

        /// one operation at a time, its error shown under the page
        async void Perform(string text, Func<Task> work)
        {
            if (Busy) return;
            Busy = true;
            BusyText = text;
            ErrorText = null;
            Say("▶ " + text);
            Status();
            Page();
            try
            {
                await work();
            }
            catch (Exception e)
            {
                string msg = (e is AggregateException a && a.InnerException != null ? a.InnerException : e).Message;
                ErrorText = msg;
                Say("✖ " + msg);
            }
            Busy = false;
            BusyText = "";
            Progress = null;
            Status();
            Page();
        }

        // board

        public void RefreshPorts()
        {
            Ports = Board.Ports();
            if (Port == "" || !Ports.Any(p => p.Name == Port)) Port = Ports.FirstOrDefault()?.Name ?? "";
        }

        /// esptool with its output in the log and its progress in the bar
        Task<ShellResult> EsptoolRun(List<string> args, bool showProgress)
        {
            Say("esptool " + string.Join(" ", args));
            return Proc.Run(Esptool, args, line => OnUi(() =>
            {
                double? p = showProgress ? Board.Progress(line) : null;
                if (p != null)
                {
                    Progress = p;
                    BusyText = L($"Écriture dans la carte... {(int)(p.Value * 100)} %", $"Writing to the board... {(int)(p.Value * 100)} %");
                    Status();
                }
                else
                {
                    string l = line.Trim();
                    if (l != "") Say("  " + l);
                }
            }), new Dictionary<string, string> { { "PYTHONUNBUFFERED", "1" }, { "PYTHONIOENCODING", "utf-8" } });
        }

        public void DetectChip()
        {
            Perform(L("Détection de la carte", "Detecting the board"), async () =>
            {
                if (!EsptoolAvailable)
                    throw new InstallError(L("esptool manque à côté de l'assistant (dossier esptool) : décompresse tout le zip, pas seulement VitaIControl.exe.", "esptool is missing next to the installer (esptool folder): extract the whole zip, not only VitaIControl.exe."));
                if (Port == "")
                    throw new InstallError(L("Aucune carte trouvée : branche-la, puis « Actualiser ».", "No board found: plug it in, then \"Refresh\"."));
                var r = await EsptoolRun(new List<string> { "--port", Port, "chip_id" }, false);
                Chip? chip = Board.ChipIn(r.Output);
                if (chip == null) throw new InstallError(Board.Explain(r.Output));
                Chip = chip.Value;
                string line = r.Output.Split(new[] { '\n', '\r' }, StringSplitOptions.RemoveEmptyEntries)
                    .FirstOrDefault(l => l.ToLowerInvariant().Contains("chip type") || l.ToLowerInvariant().Contains("chip is"));
                if (line != null) ChipDetails = line.Trim();
                Say(L($"✔ Carte : {Chip.Title()}", $"✔ Board: {Chip.Title()}"));
                if (Chip == Chip.Other) throw new InstallError(Chip.Summary().Replace("**", ""));
            });
        }

        // settings

        /// checks the settings; returns the sector to write
        byte[] SettingsSector()
        {
            string name = (PadName ?? "").Trim();
            if (Encoding.UTF8.GetByteCount(name) > 31) throw new InstallError(L("Nom affiché sur la Vita : 31 caractères au plus.", "Name shown on the Vita: 31 characters at most."));
            string btName = EffectiveBluetoothName;
            if (Encoding.UTF8.GetByteCount(btName) > 31) throw new InstallError(L("Nom Bluetooth : 31 caractères au plus.", "Bluetooth name: 31 characters at most."));

            string staSSID = "", staPass = "";
            string apSSID = (ApSSID ?? "").Trim();
            string apPass = ApPassword ?? "";
            if (WifiMode == WifiMode.Join)
            {
                staSSID = (StaSSID ?? "").Trim();
                if (staSSID == "") throw new InstallError(L("Indique le nom du Wi-Fi à rejoindre (le même que celui de la Vita).", "Enter the name of the Wi-Fi to join (the same as the Vita's)."));
                if (Encoding.UTF8.GetByteCount(staSSID) > 32) throw new InstallError(L("Nom du Wi-Fi trop long (32 caractères au plus).", "Wi-Fi name too long (32 characters at most)."));
                if (StaOpen) StaPassword = "";
                else
                {
                    int n = Encoding.UTF8.GetByteCount(StaPassword ?? "");
                    if (n < 8 || n > 64)
                        throw new InstallError(L("Mot de passe Wi-Fi : entre 8 et 64 caractères (réseau sans mot de passe : coche la case).", "Wi-Fi password: 8 to 64 characters (network without a password: tick the box)."));
                }
                staPass = StaPassword ?? "";
                /* the access point fields stay as they are, unused */
            }
            else
            {
                if (apSSID == "" || Encoding.UTF8.GetByteCount(apSSID) > 32) throw new InstallError(L("Nom du point d'accès : 1 à 32 caractères.", "Access point name: 1 to 32 characters."));
                int n = Encoding.UTF8.GetByteCount(apPass);
                if (!(apPass == "" || (n >= 8 && n <= 63)))
                    throw new InstallError(L("Mot de passe du point d'accès : 8 à 63 caractères (ou vide pour un réseau ouvert).", "Access point password: 8 to 63 characters (or empty for an open network)."));
            }
            if (apSSID == "") apSSID = "VitaIControl";
            if (apPass != "" && Encoding.UTF8.GetByteCount(apPass) < 8) apPass = "";

            Settings.Set("wifiMode", (int)WifiMode);
            Settings.Set("staSSID", staSSID);
            Settings.Set("apSSID", apSSID);
            Settings.Set("apPassword", ApPassword ?? "");
            Settings.Set("apChannel", ApChannel);
            Settings.Set("padName", name);
            Settings.Set("bluetooth", Bluetooth);
            Settings.Set("bluetoothName", BluetoothName ?? "");
            Settings.Set("s3Profile", S3Profile);

            return Board.ConfigSector(WifiMode, staSSID, staPass, apSSID, apPass, ApChannel, Bluetooth,
                                      Chip == Chip.Esp32s3 ? S3Profile : 0, name == "" ? "VitaIControl" : name, btName);
        }

        // programming

        /// full: firmware + settings; otherwise only the settings sector (keeps the pairings)
        public void Program(bool full)
        {
            Perform(full ? L("Programmation de la carte", "Programming the board") : L("Envoi des réglages à la carte", "Sending the settings to the board"), async () =>
            {
                if (!EsptoolAvailable)
                    throw new InstallError(L("esptool manque à côté de l'assistant (dossier esptool) : décompresse tout le zip.", "esptool is missing next to the installer (esptool folder): extract the whole zip."));
                if (Port == "")
                    throw new InstallError(L("Aucune carte trouvée : branche-la, puis « Actualiser » (étape Carte).", "No board found: plug it in, then \"Refresh\" (Board step)."));
                if (Chip != Chip.Esp32s3 && Chip != Chip.Esp32)
                    throw new InstallError(L("Détecte d'abord la carte (étape Carte).", "Detect the board first (Board step)."));
                if (full && !FirmwareAvailable(Chip))
                    throw new InstallError(L($"Cette version de l'assistant ne contient pas le programme pour {Chip.Title()}.", $"This version of the installer does not contain the firmware for {Chip.Title()}."));
                byte[] sectorData = SettingsSector();

                string tmp = Path.Combine(Path.GetTempPath(), "vitaicontrol-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(tmp);
                try
                {
                    string sector = Path.Combine(tmp, "vicfg.bin");
                    File.WriteAllBytes(sector, sectorData);

                    var args = new List<string> { "--chip", Chip.EsptoolName(), "--port", Port, "--baud", "460800", "write_flash" };
                    if (full)
                    {
                        /* the image covers 0x0 to the end of the program, NVS included (0xFF):
                         * written in two parts around NVS, so that the pairings stay */
                        byte[] image = Board.TrimmedFirmware(File.ReadAllBytes(Firmware(Chip)));
                        int nvsEnd = Board.NvsOffset + Board.NvsSize;
                        string head = Path.Combine(tmp, "part_boot.bin");
                        File.WriteAllBytes(head, image.Take(Math.Min(Board.NvsOffset, image.Length)).ToArray());
                        args.Add("0x0");
                        args.Add(head);
                        if (image.Length > nvsEnd)
                        {
                            string tail = Path.Combine(tmp, "part_app.bin");
                            File.WriteAllBytes(tail, image.Skip(nvsEnd).ToArray());
                            args.Add("0x" + nvsEnd.ToString("x"));
                            args.Add(tail);
                        }
                    }
                    if (ForgetPairings)
                    {
                        /* blank NVS (all 0xFF): the paired Vita and the Bluetooth hosts are forgotten;
                         * in the same write, so that a single-port board stays in BOOT mode */
                        string blank = Path.Combine(tmp, "nvs_blank.bin");
                        File.WriteAllBytes(blank, Enumerable.Repeat((byte)0xFF, Board.NvsSize).ToArray());
                        args.Add("0x" + Board.NvsOffset.ToString("x"));
                        args.Add(blank);
                    }
                    args.Add("0x" + Board.ConfigOffset.ToString("x"));
                    args.Add(sector);

                    Progress = 0;
                    BusyText = L("Connexion à la carte...", "Connecting to the board...");
                    Status();
                    var result = await EsptoolRun(args, true);
                    if (result.Status != 0) throw new InstallError(Board.Explain(result.Output));
                }
                finally { try { Directory.Delete(tmp, true); } catch { } }

                Programmed = true;
                if (ForgetPairings) Say(L("Appairages oubliés (Vita et Bluetooth)", "Pairings forgotten (Vita and Bluetooth)"));
                ForgetPairings = false;
                string wifi = WifiMode == WifiMode.Join ? L($"rejoint « {StaSSID} »", $"joins \"{StaSSID}\"") : L($"point d'accès « {ApSSID} »", $"access point \"{ApSSID}\"");
                string bt = Bluetooth ? L($"Bluetooth « {EffectiveBluetoothName} »", $"Bluetooth \"{EffectiveBluetoothName}\"") : L("Bluetooth éteint", "Bluetooth off");
                Say(full ? L($"✔ Carte programmée : Wi-Fi {wifi}, {bt}", $"✔ Board programmed: Wi-Fi {wifi}, {bt}")
                         : L($"✔ Réglages envoyés : Wi-Fi {wifi}, {bt}", $"✔ Settings sent: Wi-Fi {wifi}, {bt}"));
            });
        }

        public void ReadBoardLog()
        {
            Perform(L("Lecture du journal de la carte", "Reading the board's log"), async () =>
            {
                if (Port == "")
                    throw new InstallError(L("Branche la carte par sa prise série (UART/COM), puis « Actualiser ».", "Plug the board in by its serial port (UART/COM), then \"Refresh\"."));
                BoardStatus = null;
                string port = Port;
                var r = await Task.Run(() => Board.ReadLog(port, 7));
                if (r.error != null) throw new InstallError(r.error);
                if (r.lines.Count == 0)
                    throw new InstallError(L($"La carte n'a rien écrit sur {port} : est-ce bien sa prise série (UART) ?", $"The board wrote nothing on {port}: is it really its serial (UART) port?"));
                foreach (string line in r.lines.Skip(Math.Max(0, r.lines.Count - 12))) Say(L("  carte : ", "  board: ") + line);
                string status = r.lines.LastOrDefault(l => l.StartsWith("AVPAD-STATUS"));
                if (status != null)
                {
                    BoardStatus = Board.ExplainStatus(status);
                    Say(BoardStatus);
                }
                else Say(L("Pas encore de ligne d'état : attends quelques secondes et recommence.", "No status line yet: wait a few seconds and try again."));
            });
        }

        public void FindBoardOnNetwork()
        {
            Perform(L("Recherche de la carte sur le Wi-Fi", "Looking for the board on the Wi-Fi"), async () =>
            {
                BoardFound = null;
                var list = await Task.Run(() => Board.FindOnNetwork());
                if (list.Count == 0)
                    throw new InstallError(WifiMode == WifiMode.AccessPoint
                        ? L($"Aucune carte ne répond. En mode point d'accès, connecte d'abord ce PC au Wi-Fi « {ApSSID} ». Si Windows a demandé l'accès au réseau pour VitaIControl, accepte-le.", $"No board answers. In access point mode, first connect this PC to the Wi-Fi \"{ApSSID}\". If Windows asked for network access for VitaIControl, allow it.")
                        : L("Aucune carte ne répond sur le Wi-Fi de ce PC (même réseau que la carte ?). Si Windows a demandé l'accès au réseau pour VitaIControl, accepte-le (réseau privé). Regarde aussi le voyant de la carte, ou lis son journal.", "No board answers on this PC's Wi-Fi (same network as the board?). If Windows asked for network access for VitaIControl, allow it (private network). Also look at the board's LED, or read its log."));
                foreach (var p in list)
                    Say(L($"Carte « {p.Name} » à {p.Ip}" + (p.State == "" ? "" : $" ({p.State})"), $"Board \"{p.Name}\" at {p.Ip}" + (p.State == "" ? "" : $" ({p.State})")));
                var b = list[0];
                BoardFound = L($"« {b.Name} » à {b.Ip}", $"\"{b.Name}\" at {b.Ip}");
                BoardIP = b.Ip;
            });
        }

        // Wi-Fi helpers

        public async void ScanWifi()
        {
            if (WifiScanning) return;
            WifiScanning = true;
            WifiMessage = null;
            Page();
            var result = await Task.Run(() => Wifi.Scan());
            WifiNetworks = result.networks;
            if (result.error != null) WifiMessage = result.error;
            else if (result.networks.Count == 0) WifiMessage = L("Aucun Wi-Fi trouvé.", "No Wi-Fi found.");
            if ((StaSSID ?? "") == "")
            {
                var pick = result.networks.FirstOrDefault(n => n.Current && n.Has24GHz) ?? result.networks.FirstOrDefault(n => n.Has24GHz);
                if (pick != null) StaSSID = pick.Ssid;
            }
            WifiScanning = false;
            Page();
        }

        /// the password Windows keeps for this Wi-Fi
        public void FillWifiPassword()
        {
            string ssid = (StaSSID ?? "").Trim();
            if (ssid == "") return;
            Perform(L($"Lecture du mot de passe enregistré de « {ssid} »", $"Reading the saved password of \"{ssid}\""), async () =>
            {
                string profile = WifiNetworks.FirstOrDefault(n => n.Ssid == ssid)?.Profile;
                string pw = await Task.Run(() => Wifi.SavedPassword(ssid, profile));
                if (string.IsNullOrEmpty(pw))
                    throw new InstallError(L("Mot de passe introuvable dans Windows (Wi-Fi jamais utilisé sur ce PC, ou accès refusé) : tape-le à la main.", "Password not found in Windows (Wi-Fi never used on this PC, or access refused): type it by hand."));
                StaPassword = pw;
                Say(L($"Mot de passe de « {ssid} » repris de Windows", $"Password of \"{ssid}\" taken from Windows"));
            });
        }

        // the Vita

        public void ScanVita()
        {
            Perform(L("Recherche de la PS Vita sur le réseau", "Looking for the PS Vita on the network"), async () =>
            {
                ScanProgress = 0;
                Page();
                var found = await Task.Run(() => VitaScanner.Scan(p => OnUi(() => { ScanProgress = p; Progress = p; Status(); })));
                ScanProgress = null;
                FoundVitas = found;
                if (found.Count == 0)
                    throw new InstallError(L("Aucune PS Vita trouvée. Vérifie que VitaShell affiche bien sa fenêtre FTP (bouton SELECT) et que la Vita est sur le même Wi-Fi que le PC, ou tape l'adresse affichée par VitaShell.", "No PS Vita found. Check that VitaShell shows its FTP window (SELECT button) and that the Vita is on the same Wi-Fi as the PC, or type the address shown by VitaShell."));
                VitaIP = found[0];
                Say(L($"PS Vita trouvée : {VitaIP}", $"PS Vita found: {VitaIP}"));
                await CheckVitaNow();
            });
        }

        public void CheckVita()
        {
            Perform(L("Test de la connexion à la Vita", "Testing the connection to the Vita"), CheckVitaNow);
        }

        async Task CheckVitaNow()
        {
            Settings.Set("vitaIP", VitaIP ?? "");
            string problem = await Ftp.Check();
            VitaReachable = problem == null;
            Say(problem == null ? L($"Connexion FTP à {VitaIP} : OK", $"FTP connection to {VitaIP}: OK") : L($"Connexion FTP à {VitaIP} impossible : {problem}", $"FTP connection to {VitaIP} failed: {problem}"));
            if (problem == null) AirVitaPresent = await Ftp.Download(VitaConfig.AirVitaPath) != null;
        }

        /// installs the Vita app (VitaShell's "PROM" command) and writes its settings
        public void InstallOnVita()
        {
            Perform(L("Installation sur la PS Vita", "Installing on the PS Vita"), async () =>
            {
                var ftp = Ftp;
                if (ftp.Ip == "")
                    throw new InstallError(L("Indique l'adresse de la Vita (affichée par VitaShell après SELECT), ou « Rechercher ».", "Enter the Vita's address (shown by VitaShell after SELECT), or \"Search\"."));
                string problem = await ftp.Check();
                if (problem != null)
                    throw new InstallError(L($"La PS Vita ne répond pas ({problem}). Ouvre VitaShell, appuie sur SELECT, et vérifie l'adresse {ftp.Ip}.", $"The PS Vita does not answer ({problem}). Open VitaShell, press SELECT, and check the address {ftp.Ip}."));
                Settings.Set("vitaIP", ftp.Ip);
                byte[] airVitaBytes = await ftp.Download(VitaConfig.AirVitaPath);
                string airVitaText = airVitaBytes == null ? null : Encoding.UTF8.GetString(airVitaBytes);
                AirVitaPresent = airVitaText != null;

                // 1. the application
                if (InstallVitaApp)
                {
                    if (!VitaAppAvailable)
                        throw new InstallError(L("Cette version de l'assistant ne contient pas l'application Vita (VitaIControl.vpk).", "This version of the installer does not contain the Vita app (VitaIControl.vpk)."));
                    BusyText = L("Envoi de VitaIControl à la Vita...", "Sending VitaIControl to the Vita...");
                    Status();
                    await ftp.Upload(VitaApp, "ux0:/data");
                    Say(L("VitaIControl.vpk envoyé", "VitaIControl.vpk sent"));
                    BusyText = L("Installation sur la Vita (jusqu'à une minute)...", "Installing on the Vita (up to a minute)...");
                    Status();
                    var prom = await ftp.Command("PROM ux0:/data/VitaIControl.vpk", 300);
                    if (!prom.ok)
                        throw new InstallError(L($"VitaShell n'a pas pu installer l'application ({prom.text}). Vérifie que VitaShell est à jour et toujours sur sa fenêtre FTP, puis réessaie.", $"VitaShell could not install the app ({prom.text}). Check that VitaShell is up to date and still on its FTP window, then try again."));
                    Say(L($"Application installée ({prom.text})", $"App installed ({prom.text})"));
                    await ftp.Command("DELE /ux0:/data/VitaIControl.vpk");
                }

                // 2. its settings: the board's address, the language, and the Vita's
                //    identity taken from AirVita (a board paired with AirVita accepts it)
                BusyText = L("Réglages de l'application...", "App settings...");
                Status();
                byte[] currentBytes = await ftp.Download(VitaConfig.AppPath);
                string current = currentBytes == null ? "" : Encoding.UTF8.GetString(currentBytes);
                var values = new Dictionary<string, string> { { "lang", Lang.Code } };
                /* the board's address, or empty: the app then looks for the board by itself (an old
                 * address, e.g. 192.168.4.1 of the access point mode, would hide it) */
                values["pad_ip"] = BoardAddressForVita ?? "";
                if (VitaConfig.Value("token", current) == null)
                {
                    string token = airVitaText == null ? null : VitaConfig.Value("agent_token", airVitaText);
                    if (token != null && token.Length == 32) values["token"] = token;
                }
                await ftp.MakeDirectory("/" + VitaConfig.AppDir);
                await ftp.UploadData(Encoding.UTF8.GetBytes(VitaConfig.Update(current, values)), "config.txt", VitaConfig.AppDir);
                Say(L($"Réglages écrits : {VitaConfig.AppPath}", $"Settings written: {VitaConfig.AppPath}") + (values["pad_ip"] == "" ? "" : $" (pad_ip={values["pad_ip"]})"));

                // 3. optionally AirVita: Wi-Fi controller
                if (AlsoAirVita && airVitaText != null)
                {
                    var av = new Dictionary<string, string> { { "pad", "wifi" } };
                    av["pad_ip"] = BoardAddressForVita ?? "";
                    await ftp.UploadData(Encoding.UTF8.GetBytes(VitaConfig.Update(airVitaText, av)), "config.txt", "ux0:/data/AirVita");
                    Say(L("AirVita réglé : manette Wi-Fi", "AirVita set: Wi-Fi controller"));
                }

                VitaDone = true;
                Say(L("✔ PS Vita prête", "✔ PS Vita ready"));
            });
        }
    }
}
