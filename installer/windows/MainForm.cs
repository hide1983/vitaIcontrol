// VitaIControl installer for Windows: the window (steps on the left, the page,
// the status and details at the bottom). Same pages as the Mac installer.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using static VitaIControl.Tr;

namespace VitaIControl
{
    class MainForm : Form
    {
        readonly Model model = new Model();
        internal Model ModelForTests => model;

        readonly Panel sidebar = new Panel();
        readonly Panel pageHost = new Panel();
        readonly Stack page = new Stack();
        readonly Panel footer = new Panel();

        // footer
        readonly ProgressBar spinner = new ProgressBar();
        readonly Label busyLabel = new Label();
        readonly ProgressBar progressBar = new ProgressBar();
        readonly Label errorLabel = new Label();
        readonly CheckBox detailsToggle = new CheckBox();
        readonly TextBox logBox = new TextBox();

        public MainForm()
        {
            Text = "VitaIControl";
            Font = Theme.Body;
            AutoScaleMode = AutoScaleMode.Dpi;
            AutoScaleDimensions = new SizeF(96f, 96f);
            BackColor = Theme.Page;
            ClientSize = new Size(940, 700);
            MinimumSize = new Size(820, 620);
            StartPosition = FormStartPosition.CenterScreen;
            try
            {
                using (var s = typeof(MainForm).Assembly.GetManifestResourceStream("VitaIControl.ico"))
                    if (s != null) Icon = new Icon(s);
            }
            catch { }

            // page area (scrolls)
            pageHost.Dock = DockStyle.Fill;
            pageHost.AutoScroll = true;
            pageHost.BackColor = Theme.Page;
            page.Padding = new Padding(28, 24, 28, 24);
            page.Spacing = 14;
            page.BackColor = Theme.Page;
            page.Location = new Point(0, 0);
            pageHost.Controls.Add(page);
            pageHost.Resize += (s, e) => FitPage();

            // footer
            footer.Dock = DockStyle.Bottom;
            footer.BackColor = Theme.Page;
            footer.Padding = new Padding(28, 8, 28, 10);
            spinner.Style = ProgressBarStyle.Marquee;
            spinner.MarqueeAnimationSpeed = 30;
            spinner.Size = new Size(60, 10);
            busyLabel.AutoSize = true;
            busyLabel.ForeColor = Theme.Secondary;
            progressBar.Size = new Size(170, 12);
            progressBar.Maximum = 1000;
            errorLabel.AutoSize = true;
            errorLabel.ForeColor = Theme.Warning;
            detailsToggle.AutoSize = true;
            detailsToggle.CheckedChanged += (s, e) => LayoutFooter();
            logBox.Multiline = true;
            logBox.ReadOnly = true;
            logBox.ScrollBars = ScrollBars.Vertical;
            logBox.Font = Theme.Mono;
            logBox.BackColor = Color.FromArgb(250, 250, 250);
            logBox.Height = 130;
            footer.Controls.AddRange(new Control[] { spinner, busyLabel, progressBar, errorLabel, detailsToggle, logBox });
            footer.Resize += (s, e) => LayoutFooter();
            var line = new Panel { Dock = DockStyle.Bottom, Height = 1, BackColor = Theme.BoxBorder };

            // sidebar
            sidebar.Dock = DockStyle.Left;
            sidebar.Width = 210;
            sidebar.BackColor = Theme.Sidebar;
            sidebar.Padding = new Padding(14, 16, 14, 14);

            Controls.Add(pageHost);
            Controls.Add(line);
            Controls.Add(footer);
            Controls.Add(sidebar);

            model.PageChanged += () => { BuildSidebar(); BuildPage(); };
            model.StatusChanged += UpdateFooter;
            model.LogAdded += l => logBox.AppendText((logBox.TextLength > 0 ? Environment.NewLine : "") + l);

            Shown += (s, e) =>
            {
                model.RefreshPorts();
                RebuildAll();
            };
        }

        void RebuildAll()
        {
            BuildSidebar();
            BuildPage();
            UpdateFooter();
        }

        // ------------------------------------------------------------ sidebar

        void BuildSidebar()
        {
            sidebar.SuspendLayout();
            foreach (Control c in sidebar.Controls.Cast<Control>().ToList()) c.Dispose();
            int y = 16;
            var title = new Label { Text = "VitaIControl", Font = new Font("Segoe UI Semibold", 14f), AutoSize = true, Location = new Point(14, y) };
            sidebar.Controls.Add(title);
            y += 44;
            foreach (Step s in Enum.GetValues(typeof(Step)))
            {
                bool done = StepDone(s);
                var b = new Button
                {
                    Text = (done ? "✓  " : "     ") + StepTitle(s),
                    TextAlign = ContentAlignment.MiddleLeft,
                    FlatStyle = FlatStyle.Flat,
                    Location = new Point(10, y),
                    Size = new Size(sidebar.Width - 20, 32),
                    ForeColor = done ? Theme.Ok : Color.FromArgb(30, 30, 30),
                    BackColor = model.Step == s ? Color.FromArgb(220, 232, 245) : Theme.Sidebar,
                    Font = model.Step == s ? Theme.Bold : Theme.Body,
                    Cursor = Cursors.Hand,
                    TabStop = false,
                };
                b.FlatAppearance.BorderSize = 0;
                b.FlatAppearance.MouseOverBackColor = Color.FromArgb(230, 236, 243);
                Step target = s;
                b.Click += (o, e) => model.GoTo(target);
                sidebar.Controls.Add(b);
                y += 34;
            }

            int bottom = sidebar.ClientSize.Height - 14;
            var lang = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = sidebar.Width - 28, Location = new Point(14, bottom - 28), Anchor = AnchorStyles.Bottom | AnchorStyles.Left };
            lang.Items.AddRange(new object[] { "Français", "English" });
            lang.SelectedIndex = Lang.En ? 1 : 0;
            lang.SelectedIndexChanged += (o, e) =>
            {
                Lang.Set(lang.SelectedIndex == 1);
                BeginInvoke((Action)RebuildAll);
            };
            sidebar.Controls.Add(lang);
            if (model.Chip != Chip.Unknown)
            {
                var chip = new Label { Text = "▣ " + model.Chip.Title(), AutoSize = true, ForeColor = Theme.Secondary, Font = Theme.Small, Location = new Point(14, bottom - 54), Anchor = AnchorStyles.Bottom | AnchorStyles.Left };
                sidebar.Controls.Add(chip);
            }
            sidebar.ResumeLayout();
        }

        string StepTitle(Step s)
        {
            switch (s)
            {
                case Step.Welcome: return L("Bienvenue", "Welcome");
                case Step.Board: return L("Carte", "Board");
                case Step.Bluetooth: return "Bluetooth";
                case Step.Wifi: return "Wi-Fi";
                case Step.Program: return L("Programmer", "Program");
                case Step.Vita: return "PS Vita";
                default: return L("Jouer", "Play");
            }
        }

        bool StepDone(Step s)
        {
            switch (s)
            {
                case Step.Board: return model.Chip == Chip.Esp32s3 || model.Chip == Chip.Esp32;
                case Step.Program: return model.Programmed;
                case Step.Vita: return model.VitaDone;
                default: return false;
            }
        }

        // ------------------------------------------------------------- footer

        void UpdateFooter()
        {
            spinner.Visible = model.Busy;
            busyLabel.Visible = model.Busy;
            busyLabel.Text = model.BusyText;
            progressBar.Visible = model.Busy && model.Progress != null;
            if (model.Progress != null) progressBar.Value = (int)Math.Max(0, Math.Min(1000, model.Progress.Value * 1000));
            errorLabel.Visible = !string.IsNullOrEmpty(model.ErrorText);
            errorLabel.Text = "⚠ " + model.ErrorText;
            detailsToggle.Text = L("Détails", "Details");
            UseWaitCursor = false;
            LayoutFooter();
        }

        void LayoutFooter()
        {
            int x = footer.Padding.Left, y = footer.Padding.Top;
            int width = footer.ClientSize.Width - footer.Padding.Horizontal;
            if (spinner.Visible)
            {
                spinner.Location = new Point(x, y + 5);
                busyLabel.Location = new Point(x + 70, y + 1);
                progressBar.Location = new Point(busyLabel.Right + 12, y + 4);
                y += 26;
            }
            if (errorLabel.Visible)
            {
                errorLabel.MaximumSize = new Size(width, 0);
                errorLabel.Location = new Point(x, y);
                y += errorLabel.PreferredHeight + 6;
            }
            detailsToggle.Location = new Point(x, y);
            y += detailsToggle.Height + 4;
            logBox.Visible = detailsToggle.Checked;
            if (logBox.Visible)
            {
                logBox.Location = new Point(x, y);
                logBox.Width = width;
                y += logBox.Height + 4;
                logBox.SelectionStart = logBox.TextLength;
                logBox.ScrollToCaret();
            }
            int h = y + footer.Padding.Bottom;
            if (footer.Height != h) footer.Height = h;
        }

        // --------------------------------------------------------------- page

        void FitPage()
        {
            int w = pageHost.ClientSize.Width;
            if (page.Width != w) page.Width = w;
            page.PerformLayout();
        }

        void BuildPage()
        {
            var scroll = pageHost.AutoScrollPosition;
            bool sameStep = page.Tag is Step s0 && s0 == model.Step;
            pageHost.SuspendLayout();
            page.SuspendLayout();
            foreach (Control c in page.Controls.Cast<Control>().ToList()) c.Dispose();
            switch (model.Step)
            {
                case Step.Welcome: WelcomePage(); break;
                case Step.Board: BoardPage(); break;
                case Step.Bluetooth: BluetoothPage(); break;
                case Step.Wifi: WifiPage(); break;
                case Step.Program: ProgramPage(); break;
                case Step.Vita: VitaPage(); break;
                default: DonePage(); break;
            }
            page.Tag = model.Step;
            page.ResumeLayout();
            pageHost.ResumeLayout();
            FitPage();
            if (sameStep) pageHost.AutoScrollPosition = new Point(-scroll.X, -scroll.Y);
            else pageHost.AutoScrollPosition = new Point(0, 0);
        }

        // building blocks

        Control Add(Control parent, Control c)
        {
            parent.Controls.Add(c);
            return c;
        }

        void Title(string fr, string en) => page.Controls.Add(new RichLabel(L(fr, en), null, Theme.Title));

        RichLabel Para(Control parent, string fr, string en, Color? color = null, bool small = false)
        {
            var r = new RichLabel(L(fr, en), color, small ? Theme.Small : Theme.Body);
            parent.Controls.Add(r);
            return r;
        }

        RichLabel Caption(Control parent, string fr, string en, Color? color = null) => Para(parent, fr, en, color ?? Theme.Secondary, true);

        Box NewBox(string fr, string en)
        {
            var b = new Box(L(fr, en));
            page.Controls.Add(b);
            return b;
        }

        FlowLayoutPanel Row(Control parent, params Control[] items)
        {
            var f = new FlowLayoutPanel { FlowDirection = FlowDirection.LeftToRight, WrapContents = true, AutoSize = false, Margin = new Padding(0), BackColor = Color.Transparent };
            foreach (var c in items.Where(c => c != null)) { c.Margin = new Padding(0, 0, 10, 4); f.Controls.Add(c); }
            parent.Controls.Add(f);
            return f;
        }

        Button Btn(string fr, string en, Action click, bool enabled = true, bool primary = false)
        {
            var b = new Button { Text = L(fr, en), AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Enabled = enabled && !model.Busy, Padding = new Padding(8, 2, 8, 2), UseVisualStyleBackColor = true };
            if (primary) { b.Font = Theme.Bold; AcceptButton = b; }
            /* after the click: the page may be rebuilt, this button with it */
            b.Click += (s, e) => BeginInvoke(click);
            return b;
        }

        Label Lbl(string text, Color? color = null, Font font = null, int width = 0)
        {
            var l = new Label { Text = text, AutoSize = width == 0, ForeColor = color ?? Color.FromArgb(30, 30, 30), Font = font ?? Theme.Body, Padding = new Padding(0, 5, 0, 0) };
            if (width > 0) l.Size = new Size(width, 26);
            return l;
        }

        TextBox Field(string value, Action<string> changed, int width, bool password = false, bool enabled = true, string placeholder = null)
        {
            var t = new TextBox { Text = value ?? "", Width = width, UseSystemPasswordChar = password, Enabled = enabled };
            t.TextChanged += (s, e) => changed(t.Text);
            if (placeholder != null) Cue(t, placeholder);
            return t;
        }

        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);

        /// grey hint text inside an empty text box
        static void Cue(TextBox t, string text)
        {
            t.HandleCreated += (s, e) => SendMessage(t.Handle, 0x1501 /* EM_SETCUEBANNER */, (IntPtr)1, text);
        }

        static void Cue(ComboBox c, string text)
        {
            c.HandleCreated += (s, e) => SendMessage(c.Handle, 0x1703 /* CB_SETCUEBANNER */, IntPtr.Zero, text);
        }

        CheckBox Check(string fr, string en, bool value, Action<bool> changed, bool enabled = true, bool small = false)
        {
            var c = new CheckBox { Text = L(fr, en), Checked = value, AutoSize = true, Enabled = enabled, Font = small ? Theme.Small : Theme.Body };
            c.CheckedChanged += (s, e) => changed(c.Checked);
            return c;
        }

        /// one choice among a few, side by side (like the Mac's segmented control)
        FlowLayoutPanel Segmented(Control parent, string[] labels, int selected, Action<int> changed, bool enabled = true)
        {
            var radios = new List<Control>();
            for (int i = 0; i < labels.Length; i++)
            {
                int index = i;
                var r = new RadioButton { Text = labels[i], Appearance = Appearance.Button, AutoSize = true, Checked = i == selected, Enabled = enabled, TextAlign = ContentAlignment.MiddleCenter, Padding = new Padding(10, 2, 10, 2), FlatStyle = FlatStyle.System };
                r.CheckedChanged += (s, e) => { if (r.Checked) changed(index); };
                radios.Add(r);
            }
            var row = Row(parent, radios.ToArray());
            foreach (Control c in row.Controls) c.Margin = new Padding(0, 0, 2, 2);
            return row;
        }

        // ------------------------------------------------------------- pages

        void WelcomePage()
        {
            Title("Bienvenue !", "Welcome!");
            Para(page, "Cet assistant programme une petite carte **ESP32** pour que ta **PS Vita** devienne une manette pour ton PC, ton Mac, ton iPad, ton iPhone ou ton téléphone Android. La Vita envoie ses touches à la carte par le Wi-Fi ; la carte se fait passer pour une manette :",
                       "This installer programs a small **ESP32** board so that your **PS Vita** becomes a controller for your PC, Mac, iPad, iPhone or Android phone. The Vita sends its buttons to the board over Wi-Fi; the board pretends to be a controller:");
            var b = NewBox("Deux cartes possibles", "Two possible boards");
            Para(b, "• **ESP32-S3** : manette **PS4 filaire** (branchée en USB à l'appareil) et manette **Xbox sans fil** (Bluetooth LE).", "• **ESP32-S3**: **wired PS4** controller (plugged by USB into the device) and **wireless Xbox** controller (Bluetooth LE).");
            Para(b, "• **ESP32 classique** : manette **PS4 sans fil** (Bluetooth classique). Pas de mode filaire.", "• **Classic ESP32**: **wireless PS4** controller (classic Bluetooth). No wired mode.");
            Caption(b, "L'assistant reconnaît la carte branchée et y écrit le bon programme.", "The installer recognizes the plugged-in board and writes the right firmware into it.");
            b = NewBox("Ce qu'il te faut", "What you need");
            Para(b, "• La carte et un câble USB **de données** (pas seulement de charge).", "• The board and a USB **data** cable (not a charge-only one).");
            Para(b, "• Une PS Vita modifiée avec **VitaShell** : l'assistant y installe l'application **VitaIControl** par le Wi-Fi.", "• A modded PS Vita with **VitaShell**: the installer puts the **VitaIControl** app on it over Wi-Fi.");
            Row(page, Btn("Continuer", "Continue", () => model.GoTo(Step.Board), true, true));
        }

        void BoardPage()
        {
            Title("La carte", "The board");
            var b = NewBox("1. Brancher la carte au PC", "1. Plug the board into the PC");
            Para(b, "**ESP32 classique** : sa prise USB, c'est tout. **ESP32-S3 à deux prises** (DevKitC) : la prise **UART** (ou COM). **ESP32-S3 à une seule prise** (S3-Zero, Mini, XIAO…) : maintiens **BOOT** en la branchant, puis relâche.",
                    "**Classic ESP32**: its USB port, that's all. **Two-port ESP32-S3** (DevKitC): the **UART** (or COM) port. **Single-port ESP32-S3** (S3-Zero, Mini, XIAO…): hold **BOOT** while plugging it in, then release.");
            /* a list of the ports found, and a port can also be typed (COM7): Windows
             * does not always list a board, Wine never lists the Mac's /dev/cu.* */
            var ports = new ComboBox { DropDownStyle = ComboBoxStyle.DropDown, Width = 380 };
            foreach (var p in model.Ports) ports.Items.Add(p);
            int sel = model.Ports.FindIndex(p => p.Name == model.Port);
            if (sel >= 0) ports.SelectedIndex = sel;
            else ports.Text = model.Port;
            if (model.Ports.Count == 0) Cue(ports, L("aucune carte trouvée : tape le port (COM3...)", "no board found: type the port (COM3...)"));
            ports.TextChanged += (s, e) =>
            {
                string t = ports.Text.Trim();
                int sp = t.IndexOf(' ');
                model.Port = (sp > 0 ? t.Substring(0, sp) : t).ToUpperInvariant();
            };
            Row(b, Lbl(L("Port :", "Port:")), ports, Btn("Actualiser", "Refresh", () => { model.RefreshPorts(); BuildPage(); }));
            Caption(b, "Aucun port ? Les cartes à puce CH340 ou CP2102 demandent parfois un pilote (Windows Update le propose souvent, sinon le site du fabricant de la puce). Essaie aussi un autre câble.",
                       "No port? Boards with a CH340 or CP2102 chip sometimes need a driver (Windows Update often offers it, otherwise the chip maker's website). Also try another cable.");

            b = NewBox("2. Reconnaître la carte", "2. Recognize the board");
            bool known = model.Chip == Chip.Esp32s3 || model.Chip == Chip.Esp32;
            Row(b, Btn("Détecter la carte", "Detect the board", model.DetectChip, true, true),
                   Lbl((known ? "✔ " : "? ") + model.Chip.Title(), known ? Theme.Ok : Theme.Secondary, Theme.Bold));
            if (model.ChipDetails != "") Caption(b, model.ChipDetails, model.ChipDetails);
            Para(b, model.Chip.Summary(), model.Chip.Summary());
            if (model.Chip != Chip.Unknown && model.Chip != Chip.Other && !model.FirmwareAvailable(model.Chip))
                Para(b, "⚠ Cette version de l'assistant ne contient pas le programme pour cette carte.", "⚠ This version of the installer does not contain the firmware for this board.", Theme.Warning);
            Row(page, Btn("Continuer", "Continue", () => model.GoTo(Step.Bluetooth)));
        }

        void BluetoothPage()
        {
            Title("Manette sans fil (Bluetooth)", "Wireless controller (Bluetooth)");
            var b = NewBox("Bluetooth", "Bluetooth");
            Row(b, Check("Activer la manette Bluetooth", "Enable the Bluetooth controller", model.Bluetooth, v => { model.Bluetooth = v; BeginInvoke((Action)BuildPage); }));
            switch (model.Chip)
            {
                case Chip.Esp32:
                    Para(b, "La carte sera vue comme une **manette PS4 sans fil** (DualShock 4).", "The board will be seen as a **wireless PS4 controller** (DualShock 4).");
                    break;
                case Chip.Esp32s3:
                    Para(b, "Manette sans fil :", "Wireless controller:");
                    Segmented(b, new[] { L("Xbox (conseillé)", "Xbox (advised)"), L("PS4 (expérimental)", "PS4 (experimental)"), L("PS5 (expérimental)", "PS5 (experimental)") },
                              model.S3Profile, i => { model.S3Profile = i; BeginInvoke((Action)BuildPage); }, model.Bluetooth);
                    if (model.S3Profile == 1)
                        Caption(b, "La carte se présente en Bluetooth LE avec l'identité d'une **manette PS4** (DualShock 4). Une vraie manette PS4 n'utilise que le Bluetooth classique : il est possible que l'appareil ne la reconnaisse pas comme manette. Si c'est le cas, repasse en Xbox ou prends un ESP32 classique.",
                                   "The board shows up over Bluetooth LE with the identity of a **PS4 controller** (DualShock 4). A real PS4 controller only uses classic Bluetooth: the device may not recognize it as a controller. If so, go back to Xbox or use a classic ESP32.", Theme.Warning);
                    else if (model.S3Profile == 2)
                        Caption(b, "La carte se présente en Bluetooth LE avec l'identité d'une **manette PS5** (DualSense). Une vraie DualSense n'utilise que le Bluetooth classique : il est possible que l'appareil ne la reconnaisse pas comme manette. Si c'est le cas, repasse en Xbox ou prends un ESP32 classique.",
                                   "The board shows up over Bluetooth LE with the identity of a **PS5 controller** (DualSense). A real DualSense only uses classic Bluetooth: the device may not recognize it as a controller. If so, go back to Xbox or use a classic ESP32.", Theme.Warning);
                    else
                        Caption(b, "La carte sera vue comme une **manette Xbox sans fil** (Bluetooth LE). Après une mise à jour de la carte, oublie l'ancienne manette dans les réglages Bluetooth de l'appareil avant de la rappairer.",
                                   "The board will be seen as a **wireless Xbox controller** (Bluetooth LE). After updating the board, forget the old controller in the device's Bluetooth settings before pairing it again.");
                    Caption(b, "La prise USB reste une manette PS4 filaire ; le Bluetooth ne démarre que si la carte n'est pas branchée à un appareil en USB.",
                               "The USB port stays a wired PS4 controller; Bluetooth only starts when the board is not plugged into a device by USB.");
                    break;
                default:
                    Para(b, "Détecte d'abord la carte (étape Carte) : le type de manette sans fil en dépend.", "Detect the board first (Board step): the kind of wireless controller depends on it.", Theme.Secondary);
                    break;
            }
            Row(b, Lbl(L("Nom Bluetooth :", "Bluetooth name:")), Field(model.BluetoothName, v => model.BluetoothName = v, 280, false, model.Bluetooth, model.DefaultBluetoothName));
            Caption(b, "Laisse le nom vide pour garder celui d'une vraie manette (conseillé : certains jeux s'y fient).", "Leave the name empty to keep the one of a real controller (advised: some games rely on it).");
            Row(b, Check("Oublier les appareils déjà appairés (et la Vita) à la prochaine programmation", "Forget the already paired devices (and the Vita) at the next programming", model.ForgetPairings, v => model.ForgetPairings = v, true, true));

            b = NewBox("Appairer", "Pairing");
            Para(b, "Après la programmation, la carte est visible dans les **réglages Bluetooth** de l'appareil (PC, Mac, iPad, iPhone, Android) : choisis son nom pour l'appairer. Elle se reconnecte ensuite toute seule.",
                    "After programming, the board shows up in the device's **Bluetooth settings** (PC, Mac, iPad, iPhone, Android): choose its name to pair it. It reconnects by itself afterwards.");
            Caption(b, "Pour l'appairer à un autre appareil : maintiens **BOOT 10 secondes** sur la carte (elle oublie tout et redémarre).", "To pair it with another device: hold **BOOT for 10 seconds** on the board (it forgets everything and restarts).");
            Caption(b, "Avec le Bluetooth activé, le Wi-Fi de la carte doit économiser l'énergie (la radio est partagée) : les touches peuvent arriver un peu plus tard qu'en USB, mais aucune n'est perdue.",
                       "With Bluetooth on, the board's Wi-Fi has to save power (the radio is shared): buttons can arrive a little later than over USB, but none is lost.");
            Row(page, Btn("Continuer", "Continue", () => model.GoTo(Step.Wifi)));
        }

        TextBox ssidBox, staPasswordBox;

        void WifiPage()
        {
            Title("Wi-Fi (liaison avec la Vita)", "Wi-Fi (link with the Vita)");
            Segmented(page, new[] { L("Rejoindre un Wi-Fi existant", "Join an existing Wi-Fi"), L("Créer un point d'accès", "Create an access point") },
                      (int)model.WifiMode, i =>
                      {
                          model.WifiMode = (WifiMode)i;
                          BeginInvoke((Action)(() =>
                          {
                              BuildPage();
                              if (model.WifiMode == WifiMode.Join && model.WifiNetworks.Count == 0) model.ScanWifi();
                          }));
                      });

            if (model.WifiMode == WifiMode.Join)
            {
                Para(page, "La carte se connecte à ta box, comme la Vita : la Vita garde Internet. Réseau **2,4 GHz** seulement.", "The board connects to your router, like the Vita: the Vita keeps the Internet. **2.4 GHz** network only.");
                var b = NewBox("Wi-Fi à rejoindre", "Wi-Fi to join");
                Row(b, Lbl(L("Réseaux autour du PC", "Networks around the PC"), null, Theme.Bold),
                       model.WifiScanning ? Lbl(L("recherche...", "searching..."), Theme.Secondary) : null,
                       Btn("Rechercher", "Search", model.ScanWifi, !model.WifiScanning));
                if (model.WifiNetworks.Count > 0)
                {
                    var list = new ListView { View = View.Details, FullRowSelect = true, HideSelection = false, MultiSelect = false, HeaderStyle = ColumnHeaderStyle.Nonclickable, Height = 180, GridLines = false };
                    list.Columns.Add(L("Réseau", "Network"), 260);
                    list.Columns.Add(L("Signal", "Signal"), 70);
                    list.Columns.Add(L("Bande", "Band"), 130);
                    list.Columns.Add("", 90);
                    foreach (var n in model.WifiNetworks.Take(14))
                    {
                        var item = new ListViewItem(n.Ssid) { Tag = n.Ssid };
                        item.SubItems.Add(new string('▮', n.Bars + 1) + new string('▯', 3 - n.Bars));
                        item.SubItems.Add(n.Has24GHz ? L("2,4 GHz", "2.4 GHz") : L("5 GHz seulement", "5 GHz only"));
                        item.SubItems.Add(n.Current ? L("ce PC", "this PC") : "");
                        if (!n.Has24GHz) item.ForeColor = Theme.Warning;
                        if (n.Ssid == model.StaSSID) item.Selected = true;
                        list.Items.Add(item);
                    }
                    list.SelectedIndexChanged += (s, e) =>
                    {
                        if (list.SelectedItems.Count == 0) return;
                        string ssid = (string)list.SelectedItems[0].Tag;
                        if (ssid == model.StaSSID) return;
                        model.StaPassword = "";
                        model.StaSSID = ssid;
                        if (staPasswordBox != null) staPasswordBox.Text = "";
                        if (ssidBox != null) ssidBox.Text = ssid;
                        BeginInvoke((Action)BuildPage);
                    };
                    b.Controls.Add(list);
                }
                if (model.WifiMessage != null) Caption(b, model.WifiMessage, model.WifiMessage, Theme.Warning);
                ssidBox = Field(model.StaSSID, v => model.StaSSID = v, 200, false, true, L("nom du Wi-Fi", "Wi-Fi name"));
                staPasswordBox = Field(model.StaPassword, v => model.StaPassword = v, 190, true, !model.StaOpen, L("mot de passe", "password"));
                var show = new CheckBox { Text = L("afficher", "show"), AutoSize = true, Padding = new Padding(0, 4, 0, 0) };
                var pwBox = staPasswordBox;
                show.CheckedChanged += (s, e) => pwBox.UseSystemPasswordChar = !show.Checked;
                Row(b, ssidBox, staPasswordBox, show,
                       Btn("Mot de passe enregistré", "Saved password", model.FillWifiPassword, (model.StaSSID ?? "") != ""));
                var net = model.WifiNetworks.FirstOrDefault(n => n.Ssid == model.StaSSID);
                if (net != null && !net.Has24GHz)
                    Caption(b, $"⚠ « {net.Ssid} » n'est visible qu'en 5 GHz : la carte (comme la Vita) ne s'y connectera pas.", $"⚠ \"{net.Ssid}\" is only visible on 5 GHz: the board (like the Vita) will not connect to it.", Theme.Warning);
                Row(b, Check("Réseau sans mot de passe", "Network without a password", model.StaOpen, v => { model.StaOpen = v; pwBox.Enabled = !v; }, true, true));
                Caption(b, "« Mot de passe enregistré » reprend celui que Windows garde pour ce Wi-Fi, s'il a déjà été utilisé sur ce PC.", "\"Saved password\" takes the one Windows keeps for this Wi-Fi, if it was already used on this PC.");
                Caption(b, "Box Wi-Fi 7 (Freebox Ultra…) : si la carte refuse le mot de passe, désactive le Wi-Fi 7 (802.11be) dans la box.", "Wi-Fi 7 router (Freebox Ultra…): if the board refuses the password, turn Wi-Fi 7 (802.11be) off in the router.");
            }
            else
            {
                Para(page, "La carte crée son propre Wi-Fi et la Vita s'y connecte directement : pas besoin de box, latence la plus faible. La Vita n'a alors plus Internet.",
                           "The board creates its own Wi-Fi and the Vita connects to it directly: no router needed, lowest latency. The Vita then has no Internet.");
                var b = NewBox("Point d'accès de la carte", "The board's access point");
                Row(b, Lbl(L("Nom :", "Name:"), null, null, 120), Field(model.ApSSID, v => model.ApSSID = v, 240, false, true, "VitaIControl"));
                var ap = Field(model.ApPassword, v => model.ApPassword = v, 240, true, true, L("mot de passe", "password"));
                var show = new CheckBox { Text = L("afficher", "show"), AutoSize = true, Padding = new Padding(0, 4, 0, 0) };
                show.CheckedChanged += (s, e) => ap.UseSystemPasswordChar = !show.Checked;
                Row(b, Lbl(L("Mot de passe :", "Password:"), null, null, 120), ap, show, Btn("Nouveau", "New", () => { ap.Text = Model.RandomPassword(); }));
                var channel = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 70 };
                for (int c = 1; c <= 13; c++) channel.Items.Add(c);
                channel.SelectedIndex = Math.Min(Math.Max(model.ApChannel, 1), 13) - 1;
                channel.SelectedIndexChanged += (s, e) => model.ApChannel = channel.SelectedIndex + 1;
                Row(b, Lbl(L("Canal :", "Channel:"), null, null, 120), channel, Lbl(L("1, 6 ou 11 conseillés", "1, 6 or 11 advised"), Theme.Secondary, Theme.Small));
                Caption(b, "Mot de passe vide = réseau ouvert (déconseillé). Sinon 8 caractères au moins.", "Empty password = open network (not advised). Otherwise 8 characters at least.");
            }
            var nb = NewBox("Nom de la carte", "Board name");
            Row(nb, Lbl(L("Nom affiché sur la Vita :", "Name shown on the Vita:")), Field(model.PadName, v => model.PadName = v, 220, false, true, "VitaIControl"));
            Caption(nb, "Les mots de passe sont écrits dans la carte ; celui du Wi-Fi à rejoindre n'est pas gardé sur le PC.", "The passwords are written into the board; the one of the Wi-Fi to join is not kept on the PC.");
            Row(page, Btn("Continuer", "Continue", () => model.GoTo(Step.Program)));

            if (model.WifiMode == WifiMode.Join && model.WifiNetworks.Count == 0 && !model.WifiScanning && model.WifiMessage == null)
                BeginInvoke((Action)model.ScanWifi);
        }

        void ProgramPage()
        {
            Title("Programmer la carte", "Program the board");
            var b = NewBox("Ce qui sera écrit", "What will be written");
            var summary = new List<string> { L($"Carte : {model.Chip.Title()}", $"Board: {model.Chip.Title()}") };
            if (model.Chip == Chip.Esp32s3) summary.Add(L("Filaire : manette PS4 (prise USB native)", "Wired: PS4 controller (native USB port)"));
            summary.Add(model.Bluetooth ? L($"Bluetooth : {model.BluetoothKind}, « {model.EffectiveBluetoothName} »", $"Bluetooth: {model.BluetoothKind}, \"{model.EffectiveBluetoothName}\"") : L("Bluetooth : éteint", "Bluetooth: off"));
            summary.Add(model.WifiMode == WifiMode.Join ? L($"Wi-Fi : rejoint « {model.StaSSID} »", $"Wi-Fi: joins \"{model.StaSSID}\"")
                                                         : L($"Wi-Fi : point d'accès « {model.ApSSID} », canal {model.ApChannel}", $"Wi-Fi: access point \"{model.ApSSID}\", channel {model.ApChannel}"));
            foreach (string s in summary) Para(b, "• " + s, "• " + s);
            if (model.ForgetPairings) Para(b, "⚠ Les appairages (Vita, Bluetooth) seront oubliés", "⚠ The pairings (Vita, Bluetooth) will be forgotten", Theme.Warning);

            bool known = model.Chip == Chip.Esp32s3 || model.Chip == Chip.Esp32;
            Row(page, Btn("Programmer la carte", "Program the board", () => model.Program(true), known, true),
                      Btn("Changer seulement les réglages", "Change the settings only", () => model.Program(false), known));
            Caption(page, "« Changer seulement les réglages » garde le programme et les appairages : pratique pour changer de Wi-Fi ou de nom.", "\"Change the settings only\" keeps the firmware and the pairings: handy to change the Wi-Fi or the name.");

            b = NewBox("Ensuite", "Then");
            if (model.Chip == Chip.Esp32s3)
            {
                Para(b, "**Filaire** : débranche la carte et branche sa prise **USB native** (DevKitC : la prise « USB » ; carte à une prise : la même, sans BOOT) à l'appareil (PC, Mac, iPad, iPhone, Android). Il voit une « Wireless Controller » (manette PS4).",
                        "**Wired**: unplug the board and plug its **native USB** port (DevKitC: the \"USB\" port; single-port board: the same one, without BOOT) into the device (PC, Mac, iPad, iPhone, Android). It sees a \"Wireless Controller\" (PS4 controller).");
                Caption(b, "Voyant : rouge = pas de Wi-Fi · orange = point d'accès sans la Vita · violet = aucun appareil ne voit la manette · bleu = prête · vert = la Vita joue.", "LED: red = no Wi-Fi · orange = access point without the Vita · purple = no device sees the controller · blue = ready · green = the Vita is playing.");
            }
            else if (model.Chip == Chip.Esp32)
            {
                Para(b, $"**Sans fil** : la carte peut rester branchée sur n'importe quel chargeur USB. Appaire « {model.EffectiveBluetoothName} » dans les réglages Bluetooth de l'appareil.",
                        $"**Wireless**: the board can stay plugged into any USB charger. Pair \"{model.EffectiveBluetoothName}\" in the device's Bluetooth settings.");
                Caption(b, "Voyant bleu : clignote vite = pas de Wi-Fi · lentement = pas d'appareil Bluetooth · éclair bref = connectée, en attente de la Vita · fixe = la Vita joue.", "Blue LED: fast blink = no Wi-Fi · slow = no Bluetooth device · short flash = connected, waiting for the Vita · steady = the Vita is playing.");
            }
            Row(b, Btn("Journal de la carte", "Board log", model.ReadBoardLog, model.Port != ""),
                   Btn("Chercher la carte sur le Wi-Fi", "Look for the board on the Wi-Fi", model.FindBoardOnNetwork),
                   model.BoardFound != null ? Lbl("✔ " + model.BoardFound, Theme.Ok) : null);
            if (model.BoardStatus != null) Para(b, model.BoardStatus, model.BoardStatus);
            Row(page, Btn("Continuer", "Continue", () => model.GoTo(Step.Vita)));
        }

        void VitaPage()
        {
            Title("Installer sur la PS Vita", "Install on the PS Vita");
            Para(page, "L'assistant envoie l'application **VitaIControl** à la Vita et la règle pour ta carte. Il passe par le serveur FTP de **VitaShell**, sur le même Wi-Fi que ce PC.",
                       "The installer sends the **VitaIControl** app to the Vita and sets it up for your board. It goes through **VitaShell**'s FTP server, on the same Wi-Fi as this PC.");
            if (model.WifiMode == WifiMode.AccessPoint)
                Para(page, "ℹ Ta carte est en point d'accès : fais cette étape **avant** de connecter la Vita au Wi-Fi de la carte (la Vita et ce PC doivent être sur ta box pour le FTP).",
                           "ℹ Your board is in access point mode: do this step **before** connecting the Vita to the board's Wi-Fi (the Vita and this PC must be on your router for FTP).", Theme.Secondary);
            if (!model.VitaAppAvailable)
                Para(page, "⚠ Cette version de l'assistant ne contient pas l'application Vita (VitaIControl.vpk). Les réglages peuvent quand même être envoyés.",
                           "⚠ This version of the installer does not contain the Vita app (VitaIControl.vpk). The settings can still be sent.", Theme.Warning);
            var b = NewBox("1. Sur la Vita", "1. On the Vita");
            Para(b, "• Ouvre **VitaShell** et appuie sur **SELECT** : une fenêtre « FTP » affiche une adresse (par exemple 192.168.1.23:1337).", "• Open **VitaShell** and press **SELECT**: an \"FTP\" window shows an address (for example 192.168.1.23:1337).");
            Para(b, "• Laisse cette fenêtre ouverte et la Vita allumée pendant l'installation.", "• Leave this window open and the Vita on during the installation.");

            b = NewBox("2. Trouver la Vita", "2. Find the Vita");
            Row(b, Btn("Rechercher automatiquement", "Search automatically", model.ScanVita));
            var ip = Field(model.VitaIP, v => { model.VitaIP = v; model.VitaReachable = null; }, 160, false, true, "192.168.1.23");
            ip.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; model.CheckVita(); } };
            Row(b, Lbl(L("ou adresse affichée par VitaShell :", "or address shown by VitaShell:")), ip,
                   Btn("Tester", "Test", model.CheckVita, (model.VitaIP ?? "") != ""),
                   model.VitaReachable == null ? null : Lbl(model.VitaReachable.Value ? "✔" : "✖", model.VitaReachable.Value ? Theme.Ok : Theme.Bad, Theme.Bold));
            if (model.FoundVitas.Count > 1)
            {
                var vitas = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 200 };
                foreach (string v in model.FoundVitas) vitas.Items.Add(v);
                vitas.SelectedIndex = Math.Max(0, model.FoundVitas.IndexOf(model.VitaIP));
                vitas.SelectedIndexChanged += (s, e) => { model.VitaIP = (string)vitas.SelectedItem; BeginInvoke((Action)BuildPage); };
                Row(b, Lbl(L("Plusieurs Vita trouvées :", "Several Vitas found:")), vitas);
            }

            b = NewBox("3. Installer", "3. Install");
            Row(b, Check("Installer (ou mettre à jour) l'application VitaIControl", "Install (or update) the VitaIControl app", model.InstallVitaApp && model.VitaAppAvailable, v => model.InstallVitaApp = v, model.VitaAppAvailable));
            Row(b, Check("Régler aussi AirVita en manette Wi-Fi", "Also set AirVita to the Wi-Fi controller", model.AlsoAirVita, v => model.AlsoAirVita = v, model.AirVitaPresent));
            string address = model.BoardAddressForVita;
            if (address != null) Caption(b, $"Adresse de la carte donnée à la Vita : **{address}**", $"Board address given to the Vita: **{address}**");
            else Caption(b, "La Vita cherchera la carte toute seule sur le Wi-Fi (« Chercher la carte sur le Wi-Fi » à l'étape Programmer donne son adresse fixe).", "The Vita will look for the board by itself on the Wi-Fi (\"Look for the board on the Wi-Fi\" at the Program step gives its fixed address).");
            Row(b, Btn(model.VitaDone ? "Réinstaller sur la Vita" : "Installer sur la Vita", model.VitaDone ? "Reinstall on the Vita" : "Install on the Vita", model.InstallOnVita, (model.VitaIP ?? "") != "", true));
            if (model.VitaDone) Para(page, "✔ C'est installé : ferme la fenêtre FTP de VitaShell.", "✔ It is installed: close VitaShell's FTP window.", Theme.Ok);
            Row(page, Btn("Continuer", "Continue", () => model.GoTo(Step.Done)));
        }

        void DonePage()
        {
            Title("Jouer !", "Play!");
            var b = NewBox("1. Le Wi-Fi de la Vita", "1. The Vita's Wi-Fi");
            if (model.WifiMode == WifiMode.AccessPoint)
            {
                string pw = (model.ApPassword ?? "") == "" ? L("(aucun)", "(none)") : model.ApPassword;
                Para(b, $"Sur la Vita : **Paramètres > Réseau > Paramètres Wi-Fi**, choisis « {model.ApSSID} » et tape le mot de passe **{pw}**.",
                        $"On the Vita: **Settings > Network > Wi-Fi Settings**, choose \"{model.ApSSID}\" and type the password **{pw}**.");
            }
            else Para(b, $"La Vita doit être sur le même Wi-Fi que la carte : « {model.StaSSID} ».", $"The Vita must be on the same Wi-Fi as the board: \"{model.StaSSID}\".");

            b = NewBox("2. La carte", "2. The board");
            switch (model.Chip)
            {
                case Chip.Esp32:
                    Para(b, $"Alimente la carte (n'importe quel chargeur USB), puis appaire « {model.EffectiveBluetoothName} » dans les **réglages Bluetooth** de l'appareil.",
                            $"Power the board (any USB charger), then pair \"{model.EffectiveBluetoothName}\" in the device's **Bluetooth settings**.");
                    break;
                case Chip.Esp32s3:
                    Para(b, "**Filaire** : branche la prise USB native de la carte à l'appareil (manette PS4).", "**Wired**: plug the board's native USB port into the device (PS4 controller).");
                    if (model.Bluetooth)
                        Para(b, $"**Sans fil** : alimente la carte avec un chargeur, puis appaire « {model.EffectiveBluetoothName} » dans les réglages Bluetooth ({model.BluetoothKind}).",
                                $"**Wireless**: power the board from a charger, then pair \"{model.EffectiveBluetoothName}\" in the Bluetooth settings ({model.BluetoothKind}).");
                    break;
                default:
                    Para(b, "Programme d'abord la carte (étapes Carte à Programmer).", "Program the board first (Board to Program steps).");
                    break;
            }

            b = NewBox("3. Sur la Vita", "3. On the Vita");
            Para(b, "Lance **VitaIControl** : le voyant passe au vert quand la carte est trouvée et qu'un appareil voit la manette. Les touches de la Vita arrivent alors à l'appareil.",
                    "Start **VitaIControl**: the light turns green once the board is found and a device sees the controller. The Vita's buttons then reach the device.");
            Caption(b, "Pavé arrière : haut = L2 / R2, bas = L3 / R3 · boutons PS et pavé tactile à l'écran · SELECT + START 2 s pour quitter.", "Rear touchpad: top = L2 / R2, bottom = L3 / R3 · PS and touchpad buttons on screen · SELECT + START 2 s to quit.");
            Caption(b, "La carte retient la **première Vita** qui lui parle. Pour en changer : maintiens **BOOT 3 secondes** sur la carte.", "The board remembers the **first Vita** that talks to it. To change: hold **BOOT for 3 seconds** on the board.");

            b = NewBox("Soutenir le projet", "Support the project");
            Para(b, "VitaIControl est gratuit. Si tu l'apprécies, tu peux soutenir son développement en offrant un café.", "VitaIControl is free. If you like it, you can support its development with a coffee.");
            var link = new LinkLabel { Text = L("☕ Offrir un café (buymeacoffee.com/hide1983)", "☕ Buy me a coffee (buymeacoffee.com/hide1983)"), AutoSize = true, LinkColor = Theme.Accent };
            link.LinkClicked += (s, e) => { try { Process.Start(new ProcessStartInfo("https://buymeacoffee.com/hide1983") { UseShellExecute = true }); } catch { } };
            Row(b, link);
            Row(page, Btn("Quitter l'assistant", "Quit the installer", Close));
        }
    }
}
