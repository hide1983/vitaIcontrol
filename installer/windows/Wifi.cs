// VitaIControl installer for Windows: nearby Wi-Fi networks and saved
// passwords, through Windows' Native Wifi API (wlanapi.dll): the same in every
// language, unlike netsh's output.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using static VitaIControl.Tr;

namespace VitaIControl
{
    class WifiNetwork
    {
        public string Ssid;
        public int Rssi;          /* dBm, best access point */
        public bool Has24GHz;     /* the ESP32 (and the Vita) only use 2.4 GHz */
        public bool Current;      /* this PC is connected to it */
        public string Profile;    /* Windows' saved profile for it, if any */

        /// 0...3 bars
        public int Bars => Rssi >= -55 ? 3 : Rssi >= -67 ? 2 : Rssi >= -80 ? 1 : 0;
    }

    static class Wifi
    {
        const uint ERROR_SUCCESS = 0;
        const uint ERROR_ACCESS_DENIED = 5;
        const uint WLAN_AVAILABLE_NETWORK_CONNECTED = 1;
        const uint WLAN_AVAILABLE_NETWORK_HAS_PROFILE = 2;
        const uint WLAN_PROFILE_GET_PLAINTEXT_KEY = 4;

        [StructLayout(LayoutKind.Sequential)]
        struct DOT11_SSID
        {
            public uint uSSIDLength;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] ucSSID;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct WLAN_INTERFACE_INFO
        {
            public Guid InterfaceGuid;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strInterfaceDescription;
            public int isState;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct WLAN_AVAILABLE_NETWORK
        {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strProfileName;
            public DOT11_SSID dot11Ssid;
            public int dot11BssType;
            public uint uNumberOfBssids;
            public int bNetworkConnectable;
            public uint wlanNotConnectableReason;
            public uint uNumberOfPhyTypes;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)] public int[] dot11PhyTypes;
            public int bMorePhyTypes;
            public uint wlanSignalQuality;
            public int bSecurityEnabled;
            public int dot11DefaultAuthAlgorithm;
            public int dot11DefaultCipherAlgorithm;
            public uint dwFlags;
            public uint dwReserved;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct WLAN_RATE_SET
        {
            public uint uRateSetLength;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 126)] public ushort[] usRateSet;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct WLAN_BSS_ENTRY
        {
            public DOT11_SSID dot11Ssid;
            public uint uPhyId;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 6)] public byte[] dot11Bssid;
            public int dot11BssType;
            public int dot11BssPhyType;
            public int lRssi;
            public uint uLinkQuality;
            public byte bInRegDomain;
            public ushort usBeaconPeriod;
            public ulong ullTimestamp;
            public ulong ullHostTimestamp;
            public ushort usCapabilityInformation;
            public uint ulChCenterFrequency;   /* kHz */
            public WLAN_RATE_SET wlanRateSet;
            public uint ulIeOffset;
            public uint ulIeSize;
        }

        [DllImport("wlanapi.dll")] static extern uint WlanOpenHandle(uint dwClientVersion, IntPtr pReserved, out uint pdwNegotiatedVersion, out IntPtr phClientHandle);
        [DllImport("wlanapi.dll")] static extern uint WlanCloseHandle(IntPtr hClientHandle, IntPtr pReserved);
        [DllImport("wlanapi.dll")] static extern uint WlanEnumInterfaces(IntPtr hClientHandle, IntPtr pReserved, out IntPtr ppInterfaceList);
        [DllImport("wlanapi.dll")] static extern uint WlanScan(IntPtr hClientHandle, ref Guid pInterfaceGuid, IntPtr pDot11Ssid, IntPtr pIeData, IntPtr pReserved);
        [DllImport("wlanapi.dll")] static extern uint WlanGetAvailableNetworkList(IntPtr hClientHandle, ref Guid pInterfaceGuid, uint dwFlags, IntPtr pReserved, out IntPtr ppAvailableNetworkList);
        [DllImport("wlanapi.dll")] static extern uint WlanGetNetworkBssList(IntPtr hClientHandle, ref Guid pInterfaceGuid, IntPtr pDot11Ssid, int dot11BssType, bool bSecurityEnabled, IntPtr pReserved, out IntPtr ppWlanBssList);
        [DllImport("wlanapi.dll", CharSet = CharSet.Unicode)] static extern uint WlanGetProfile(IntPtr hClientHandle, ref Guid pInterfaceGuid, string strProfileName, IntPtr pReserved, out IntPtr pstrProfileXml, ref uint pdwFlags, out uint pdwGrantedAccess);
        [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr pMemory);

        static string SsidText(DOT11_SSID s)
        {
            int n = (int)Math.Min(s.uSSIDLength, 32);
            return n == 0 || s.ucSSID == null ? "" : Encoding.UTF8.GetString(s.ucSSID, 0, n);
        }

        static List<Guid> Interfaces(IntPtr h)
        {
            var list = new List<Guid>();
            if (WlanEnumInterfaces(h, IntPtr.Zero, out IntPtr p) != ERROR_SUCCESS) return list;
            try
            {
                int count = Marshal.ReadInt32(p);
                int size = Marshal.SizeOf(typeof(WLAN_INTERFACE_INFO));
                for (int i = 0; i < count; i++)
                {
                    var info = (WLAN_INTERFACE_INFO)Marshal.PtrToStructure(IntPtr.Add(p, 8 + i * size), typeof(WLAN_INTERFACE_INFO));
                    list.Add(info.InterfaceGuid);
                }
            }
            finally { WlanFreeMemory(p); }
            return list;
        }

        static string LocationMessage => L("Windows cache les Wi-Fi alentour : active la localisation (Paramètres > Confidentialité et sécurité > Localisation, avec « Autoriser les applications de bureau à accéder à votre localisation »), ou tape le nom à la main.",
                                           "Windows hides the nearby Wi-Fi networks: turn location on (Settings > Privacy & security > Location, with \"Let desktop apps access your location\"), or type the name by hand.");

        /// blocking (a few seconds): run it off the UI thread
        public static (List<WifiNetwork> networks, string error) Scan()
        {
            IntPtr h;
            try
            {
                if (WlanOpenHandle(2, IntPtr.Zero, out _, out h) != ERROR_SUCCESS)
                    return (new List<WifiNetwork>(), L("le service Wi-Fi de Windows (WLAN AutoConfig) ne répond pas", "Windows' Wi-Fi service (WLAN AutoConfig) does not answer"));
            }
            catch (DllNotFoundException)
            {
                return (new List<WifiNetwork>(), L("pas de Wi-Fi sur ce PC", "no Wi-Fi on this PC"));
            }
            try
            {
                var ifaces = Interfaces(h);
                if (ifaces.Count == 0) return (new List<WifiNetwork>(), L("pas d'interface Wi-Fi sur ce PC", "no Wi-Fi interface on this PC"));

                for (int i = 0; i < ifaces.Count; i++)
                {
                    Guid g = ifaces[i];
                    WlanScan(h, ref g, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
                }
                Thread.Sleep(4000);   /* the scan takes a few seconds */

                var best = new Dictionary<string, WifiNetwork>();
                var measured = new HashSet<string>();   /* real RSSI from the access point list */
                bool denied = false;
                foreach (Guid iface in ifaces)
                {
                    Guid g = iface;
                    // names, connection and saved profiles
                    uint r = WlanGetAvailableNetworkList(h, ref g, 0, IntPtr.Zero, out IntPtr list);
                    if (r == ERROR_ACCESS_DENIED) { denied = true; continue; }
                    if (r == ERROR_SUCCESS)
                    {
                        try
                        {
                            int count = Marshal.ReadInt32(list);
                            int size = Marshal.SizeOf(typeof(WLAN_AVAILABLE_NETWORK));
                            for (int i = 0; i < count; i++)
                            {
                                var n = (WLAN_AVAILABLE_NETWORK)Marshal.PtrToStructure(IntPtr.Add(list, 8 + i * size), typeof(WLAN_AVAILABLE_NETWORK));
                                string ssid = SsidText(n.dot11Ssid);
                                if (ssid == "") continue;
                                if (!best.TryGetValue(ssid, out WifiNetwork w))
                                {
                                    /* quality 0..100 is roughly -100..-50 dBm until the BSS list gives the real value */
                                    w = new WifiNetwork { Ssid = ssid, Rssi = (int)n.wlanSignalQuality / 2 - 100, Has24GHz = false };
                                    best[ssid] = w;
                                }
                                if ((n.dwFlags & WLAN_AVAILABLE_NETWORK_CONNECTED) != 0) w.Current = true;
                                if ((n.dwFlags & WLAN_AVAILABLE_NETWORK_HAS_PROFILE) != 0 && !string.IsNullOrEmpty(n.strProfileName)) w.Profile = n.strProfileName;
                            }
                        }
                        finally { WlanFreeMemory(list); }
                    }
                    // access points: signal and band
                    r = WlanGetNetworkBssList(h, ref g, IntPtr.Zero, 3 /* any */, false, IntPtr.Zero, out IntPtr bss);
                    if (r == ERROR_ACCESS_DENIED) { denied = true; continue; }
                    if (r != ERROR_SUCCESS) continue;
                    try
                    {
                        int count = Marshal.ReadInt32(IntPtr.Add(bss, 4));
                        int size = Marshal.SizeOf(typeof(WLAN_BSS_ENTRY));
                        for (int i = 0; i < count; i++)
                        {
                            var e = (WLAN_BSS_ENTRY)Marshal.PtrToStructure(IntPtr.Add(bss, 8 + i * size), typeof(WLAN_BSS_ENTRY));
                            string ssid = SsidText(e.dot11Ssid);
                            if (ssid == "") continue;
                            bool is24 = e.ulChCenterFrequency > 0 && e.ulChCenterFrequency < 3000000;
                            if (!best.TryGetValue(ssid, out WifiNetwork w))
                            {
                                w = new WifiNetwork { Ssid = ssid, Rssi = e.lRssi };
                                best[ssid] = w;
                                measured.Add(ssid);
                            }
                            else if (measured.Add(ssid) || e.lRssi > w.Rssi)
                            {
                                w.Rssi = e.lRssi;   /* the first real value replaces the estimate */
                            }
                            w.Has24GHz |= is24;
                        }
                    }
                    finally { WlanFreeMemory(bss); }
                }
                if (best.Count == 0 && denied) return (new List<WifiNetwork>(), LocationMessage);
                /* no access point details: band unknown, not shown as 5 GHz only */
                foreach (var w in best.Values) if (!measured.Contains(w.Ssid)) w.Has24GHz = true;
                var sorted = best.Values
                    .OrderByDescending(w => w.Current)
                    .ThenByDescending(w => w.Has24GHz)
                    .ThenByDescending(w => w.Rssi)
                    .ToList();
                return (sorted, null);
            }
            finally { WlanCloseHandle(h, IntPtr.Zero); }
        }

        /// the password Windows keeps for this Wi-Fi (its saved profile)
        public static string SavedPassword(string ssid, string profile)
        {
            if (WlanOpenHandle(2, IntPtr.Zero, out _, out IntPtr h) != ERROR_SUCCESS) return null;
            try
            {
                foreach (Guid iface in Interfaces(h))
                {
                    foreach (string name in new[] { profile, ssid }.Where(n => !string.IsNullOrEmpty(n)).Distinct())
                    {
                        Guid g = iface;
                        uint flags = WLAN_PROFILE_GET_PLAINTEXT_KEY;
                        if (WlanGetProfile(h, ref g, name, IntPtr.Zero, out IntPtr xmlPtr, ref flags, out _) != ERROR_SUCCESS) continue;
                        string xml;
                        try { xml = Marshal.PtrToStringUni(xmlPtr); }
                        finally { WlanFreeMemory(xmlPtr); }
                        // <protected>false</protected><keyMaterial>secret</keyMaterial>
                        if (Regex.IsMatch(xml ?? "", @"<protected>\s*true\s*</protected>", RegexOptions.IgnoreCase)) continue;
                        var m = Regex.Match(xml ?? "", @"<keyMaterial>([^<]*)</keyMaterial>");
                        if (m.Success && m.Groups[1].Value.Length > 0) return System.Net.WebUtility.HtmlDecode(m.Groups[1].Value);
                    }
                }
                return null;
            }
            catch (DllNotFoundException) { return null; }
            finally { WlanCloseHandle(h, IntPtr.Zero); }
        }
    }
}
