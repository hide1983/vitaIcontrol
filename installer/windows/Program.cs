// VitaIControl Installer for Windows - programs an ESP32 board so that the PS
// Vita becomes a controller (wired or wireless) for a PC, Mac, iPad, iPhone or
// Android device. Same steps as the Mac installer.
//
// Everything it needs is next to VitaIControl.exe:
//   firmware\vitaicontrol_s3.bin     ESP32-S3: wired PS4 controller (USB) + wireless Xbox (Bluetooth LE)
//   firmware\vitaicontrol_esp32.bin  classic ESP32: wireless PS4 controller (classic Bluetooth)
//   esptool\esptool.exe              the tool that writes into the board
//   VitaIControl.vpk                 the PS Vita app, installed through VitaShell's FTP server
// build.ps1 gathers these files.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Windows.Forms;

namespace VitaIControl
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            Lang.Load();
            if (args.Length == 2 && args[0] == "--selftest")
            {
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                SelfTest.Run(args[1]);
                return;
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.ThreadException += (s, e) =>
                MessageBox.Show(e.Exception.Message, "VitaIControl", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            Application.Run(new MainForm());
        }
    }
}
