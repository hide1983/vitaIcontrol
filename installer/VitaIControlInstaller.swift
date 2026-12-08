// VitaIControl Installer - programme une carte ESP32 pour que la PS Vita
// devienne une manette (filaire ou sans fil) pour Mac, iPad et iPhone.
//
// Tout ce qu'il faut est dans l'application (Contents/Resources) :
//   firmware/vitaicontrol_s3.bin     ESP32-S3 : manette PS4 filaire (USB) + Xbox sans fil (Bluetooth LE)
//   firmware/vitaicontrol_esp32.bin  ESP32 classique : manette PS4 sans fil (Bluetooth classique)
//   esptool/                         l'outil qui écrit dans la carte
//   VitaIControl.vpk                 l'application PS Vita, installée par le FTP de VitaShell
// make_release.sh compile ces fichiers et fabrique l'application.
//
// Les réglages (Wi-Fi, Bluetooth, noms) sont écrits dans un secteur à part
// de la carte (« vicfg », 0x290000, 512 octets) : on peut les changer sans
// reprogrammer la carte.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

import SwiftUI
import AppKit
import Darwin
import CoreWLAN
import CoreLocation

// MARK: - Language (French / English, can be changed at any time)

final class Lang: ObservableObject, @unchecked Sendable {
    static let shared = Lang()

    @Published var en: Bool {
        didSet { UserDefaults.standard.set(en ? "en" : "fr", forKey: "lang") }
    }

    init() {
        if let saved = UserDefaults.standard.string(forKey: "lang") {
            en = saved == "en"
        } else {
            en = !(Locale.preferredLanguages.first ?? "fr").hasPrefix("fr")
        }
    }

    var code: String { en ? "en" : "fr" }
}

/// text in the current language
func L(_ fr: String, _ en: String) -> String { Lang.shared.en ? en : fr }

/// same, as a Text (keeps the **bold** markdown)
func LT(_ fr: String, _ en: String) -> Text { Text(LocalizedStringKey(L(fr, en))) }

// MARK: - Shell

struct ShellResult {
    let status: Int32
    let output: String
}

func runProcess(_ path: String, _ args: [String]) async -> ShellResult {
    await withCheckedContinuation { (cont: CheckedContinuation<ShellResult, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do {
                try p.run()
            } catch {
                cont.resume(returning: ShellResult(status: -1, output: "\(error.localizedDescription)"))
                return
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            cont.resume(returning: ShellResult(status: p.terminationStatus,
                                               output: String(decoding: data, as: UTF8.self)))
        }
    }
}

/// Like runProcess, with every line of output (\n or \r) given as it comes
func runProcessLines(_ path: String, _ args: [String], environment: [String: String] = [:],
                     onLine: @escaping @Sendable (String) -> Void) async -> ShellResult {
    await withCheckedContinuation { (cont: CheckedContinuation<ShellResult, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            if !environment.isEmpty {
                p.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            }
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do {
                try p.run()
            } catch {
                cont.resume(returning: ShellResult(status: -1, output: "\(error.localizedDescription)"))
                return
            }
            var all = Data()
            var pending = Data()
            let handle = pipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                all.append(chunk)
                pending.append(chunk)
                while let k = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    let line = String(decoding: pending[pending.startIndex..<k], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...k)
                    if !line.isEmpty { onLine(line) }
                }
            }
            p.waitUntilExit()
            cont.resume(returning: ShellResult(status: p.terminationStatus, output: String(decoding: all, as: UTF8.self)))
        }
    }
}

struct InstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Boards

enum Chip: String {
    case unknown, esp32s3, esp32, other

    var title: String {
        switch self {
        case .unknown: return L("pas encore détectée", "not detected yet")
        case .esp32s3: return "ESP32-S3"
        case .esp32: return L("ESP32 (classique)", "ESP32 (classic)")
        case .other: return L("non prise en charge", "not supported")
        }
    }

    /// esptool's --chip
    var esptoolName: String { self == .esp32s3 ? "esp32s3" : "esp32" }

    var firmwareName: String { self == .esp32s3 ? "vitaicontrol_s3.bin" : "vitaicontrol_esp32.bin" }

    var defaultBluetoothName: String { self == .esp32s3 ? "Xbox Wireless Controller" : "Wireless Controller" }

    /// what the board becomes, in plain words
    var summary: String {
        switch self {
        case .esp32s3:
            return L("Filaire (prise USB native) : **manette PS4**. Sans fil (Bluetooth LE) : **manette Xbox**, ou PS4 en essai. L'ESP32-S3 ne connaît pas le Bluetooth « classique » des manettes PS4.",
                     "Wired (native USB port): **PS4 controller**. Wireless (Bluetooth LE): **Xbox controller**, or PS4 on trial. The ESP32-S3 has no \"classic\" Bluetooth, which PS4 controllers use.")
        case .esp32:
            return L("Sans fil (Bluetooth classique) : **manette PS4**. Pas de mode filaire : l'ESP32 classique n'a pas d'USB natif (prends un ESP32-S3 pour le filaire).",
                     "Wireless (classic Bluetooth): **PS4 controller**. No wired mode: the classic ESP32 has no native USB (use an ESP32-S3 for wired).")
        case .other:
            return L("Il faut un ESP32-S3 (filaire + Xbox sans fil) ou un ESP32 classique (PS4 sans fil). Les ESP32-C3, C6, S2, H2… ne sont pas pris en charge.",
                     "An ESP32-S3 (wired + wireless Xbox) or a classic ESP32 (wireless PS4) is needed. ESP32-C3, C6, S2, H2… are not supported.")
        case .unknown:
            return L("Branche la carte puis « Détecter la carte ».", "Plug the board in, then \"Detect the board\".")
        }
    }
}

enum WifiMode: Int {
    case join = 0       /* the board joins an existing network */
    case accessPoint = 1 /* the board creates its own network */
}

enum Board {
    /// "vicfg" sector of the partition tables (both firmwares)
    static let configOffset = 0x290000
    /// NVS: paired Vita and Bluetooth hosts
    static let nvsOffset = 0x9000
    static let nvsSize = 0x5000

    /// serial ports where a board can be: USB-serial bridges first
    static func ports() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        func score(_ n: String) -> Int {
            let l = n.lowercased()
            if l.contains("usbserial") || l.contains("wchusbserial") || l.contains("slab") { return 3 }
            if l.contains("usbmodem") { return 2 }
            return 0
        }
        return names.filter { $0.hasPrefix("cu.") }
            .filter { !$0.contains("Bluetooth") && !$0.contains("debug-console") && !$0.lowercased().contains("wlan") }
            .sorted { score($0) != score($1) ? score($0) > score($1) : $0 < $1 }
            .map { "/dev/" + $0 }
    }

    /// which chip esptool found ("Chip type: ESP32-S3 (QFN56)", "Chip is ESP32-D0WD-V3", "Connected to ESP32 on")
    static func chip(in output: String) -> Chip? {
        let o = output.lowercased()
        if o.contains("esp32-s3") { return .esp32s3 }
        for name in ["esp32-s2", "esp32-c2", "esp32-c3", "esp32-c5", "esp32-c6", "esp32-c61", "esp32-h2", "esp32-p4"] where o.contains(name) {
            return .other
        }
        if o.contains("chip type: esp32") || o.contains("chip is esp32") || o.contains("connected to esp32 on")
            || o.contains("esp32-d0") || o.contains("esp32-pico") || o.contains("esp32-u4") || o.contains("esp32-solo") {
            return .esp32
        }
        return nil
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }

    /// 4 KB sector read by the firmware at boot (512 bytes used, the rest 0xFF):
    ///   0 "VICFG01\0"  8 wifi mode  9 AP channel  10 Bluetooth  11 Bluetooth profile (ESP32-S3:
    ///   0 Xbox, 1 PS4, 2 PS5 experimental)  12 SSID[33]  45 password[65]
    ///   110 AP SSID[33]  143 AP password[65]  208 name[32]  240 Bluetooth name[32]
    ///   508 CRC-32 of bytes 0..507
    static func configSector(mode: WifiMode, staSSID: String, staPassword: String, apSSID: String,
                             apPassword: String, apChannel: Int, bluetooth: Bool, bluetoothProfile: Int,
                             name: String, bluetoothName: String) -> Data {
        var b = [UInt8](repeating: 0, count: 512)
        func put(_ text: String, at offset: Int, max: Int) {
            let bytes = Array(text.utf8.prefix(max))
            for (i, c) in bytes.enumerated() { b[offset + i] = c }
        }
        put("VICFG01", at: 0, max: 7)
        b[8] = UInt8(mode.rawValue)
        b[9] = UInt8(min(max(apChannel, 1), 13))
        b[10] = bluetooth ? 1 : 0
        b[11] = UInt8(min(max(bluetoothProfile, 0), 2))
        put(staSSID, at: 12, max: 32)
        put(staPassword, at: 45, max: 64)
        put(apSSID, at: 110, max: 32)
        put(apPassword, at: 143, max: 64)
        put(name, at: 208, max: 31)
        put(bluetoothName, at: 240, max: 31)
        let crc = crc32(Array(b[0..<508]))
        b[508] = UInt8(crc & 0xFF)
        b[509] = UInt8((crc >> 8) & 0xFF)
        b[510] = UInt8((crc >> 16) & 0xFF)
        b[511] = UInt8((crc >> 24) & 0xFF)
        return Data(b + [UInt8](repeating: 0xFF, count: 4096 - b.count))
    }

    /// merged images may be padded with 0xFF up to the whole 4 MB, over the
    /// settings sector: keep only what holds data (rounded to 4 KB sectors)
    static func trimmedFirmware(_ data: Data) throws -> Data {
        guard let last = data.lastIndex(where: { $0 != 0xFF }) else {
            throw InstallError(L("Programme vide", "Empty firmware"))
        }
        let used = data.distance(from: data.startIndex, to: last) + 1
        let size = (used + 0xFFF) & ~0xFFF
        guard size <= configOffset else {
            throw InstallError(L("Programme trop gros (il déborde sur les réglages à 0x290000)", "Firmware too big (it overlaps the settings at 0x290000)"))
        }
        return data.prefix(min(size, data.count))
    }

    /// what the board prints on its serial port (115200 bauds) for a few seconds
    static func readLog(port: String, seconds: Double) -> (lines: [String], error: String?) {
        let fd = open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return ([], L("port \(port) impossible à ouvrir (\(String(cString: strerror(errno))))", "cannot open port \(port) (\(String(cString: strerror(errno))))")) }
        defer { close(fd) }
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        cfsetispeed(&t, speed_t(B115200))
        cfsetospeed(&t, speed_t(B115200))
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        tcsetattr(fd, TCSANOW, &t)
        // leave EN (reset) and IO0 (boot mode) alone: DTR and RTS off
        var bits: Int32 = TIOCM_DTR | TIOCM_RTS
        let TIOCMBIC_: UInt = 0x8004_746B   /* _IOW('t', 107, int), not imported into Swift */
        _ = withUnsafeMutablePointer(to: &bits) { ioctl(fd, TIOCMBIC_, $0) }

        var lines: [String] = []
        var pending = Data()
        let end = Date().addingTimeInterval(seconds)
        var buf = [UInt8](repeating: 0, count: 512)
        while Date() < end {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                pending.append(contentsOf: buf[0..<n])
                while let k = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[pending.startIndex..<k], as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    pending.removeSubrange(pending.startIndex...k)
                    if !line.isEmpty { lines.append(line) }
                }
            } else {
                usleep(50_000)
            }
        }
        return (lines, nil)
    }

    /// the board's last status line, in plain words
    static func explainStatus(_ line: String) -> String {
        func value(_ key: String) -> String {
            guard let r = line.range(of: " " + key + "=") else { return "" }
            let rest = line[r.upperBound...]
            if rest.first == "\"" {
                return String(rest.dropFirst().prefix { $0 != "\"" })
            }
            return String(rest.prefix { $0 != " " })
        }
        var parts: [String] = []
        let ssid = value("ssid"), ip = value("ip")
        if value("mode") == "ap" {
            parts.append(L("Point d'accès « \(ssid) » (\(ip)), \(value("clients")) appareil(s) connecté(s)", "Access point \"\(ssid)\" (\(ip)), \(value("clients")) device(s) connected"))
        } else {
            var text = L("Wi-Fi « \(ssid) » : \(value("wifi"))", "Wi-Fi \"\(ssid)\": \(value("wifi"))")
            if ip != "-" && !ip.isEmpty { text += L(", adresse \(ip), signal \(value("rssi")) dBm", ", address \(ip), signal \(value("rssi")) dBm") }
            parts.append(text)
        }
        if value("chip") == "esp32s3" {
            parts.append(value("usb") == "1" ? L("filaire : reconnue", "wired: seen by the host") : L("filaire : pas branchée (prise USB native)", "wired: not plugged in (native USB port)"))
        }
        switch value("bt") {
        case "off": parts.append(L("Bluetooth éteint", "Bluetooth off"))
        case "": break
        default: parts.append(value("btclients") != "0" ? L("Bluetooth : connectée", "Bluetooth: connected") : L("Bluetooth : en attente d'appairage", "Bluetooth: waiting for pairing"))
        }
        parts.append(value("vita") == "1" ? L("la Vita envoie ses touches", "the Vita sends its buttons") : L("rien reçu de la Vita", "nothing received from the Vita"))
        if line.contains("(default)") { parts.append(L("réglages par défaut (pas ceux de l'assistant)", "default settings (not the installer's)")) }
        return parts.joined(separator: " · ")
    }

    /// esptool's progress, any version: "... 42 %", "(42 %)", "42.1%"
    static func progress(in line: String) -> Double? {
        guard let r = line.range(of: #"([0-9]{1,3}(\.[0-9]+)?) ?%"#, options: .regularExpression) else { return nil }
        let number = line[r].filter { "0123456789.".contains($0) }
        guard let v = Double(number), v <= 100 else { return nil }
        return v / 100
    }

    /// what to tell a person when esptool fails
    static func explain(_ output: String) -> String {
        let o = output.lowercased()
        if o.contains("failed to connect") || o.contains("no serial data received") || o.contains("timed out waiting for packet") {
            return L("La carte ne répond pas. Maintiens le bouton BOOT, appuie sur RESET (ou débranche/rebranche la carte en gardant BOOT appuyé), relâche BOOT, puis recommence.", "The board does not answer. Hold the BOOT button, press RESET (or unplug/replug the board while holding BOOT), release BOOT, then try again.")
        }
        if o.contains("resource busy") || o.contains("could not open port") || o.contains("permission denied") {
            return L("Le port est occupé : ferme Arduino IDE ou tout moniteur série, puis recommence.", "The port is busy: close Arduino IDE or any serial monitor, then try again.")
        }
        if o.contains("wrong chip") || o.contains("unexpected chip") || o.contains("this chip is") {
            return L("Ce n'est pas la puce attendue : refais « Détecter la carte ».", "This is not the expected chip: run \"Detect the board\" again.")
        }
        if o.contains("does not exist") || o.contains("no such file or directory") {
            return L("La carte n'est plus sur ce port : rebranche-la, puis « Actualiser ».", "The board is not on this port any more: plug it in again, then \"Refresh\".")
        }
        let lines = output.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("esptool v") && !$0.lowercased().hasPrefix("esptool.py v") }
        let reason = lines.last(where: { l in
            let x = l.lowercased()
            return x.contains("error") || x.contains("fatal") || x.contains("failed") || x.contains("errno")
                || x.contains("invalid") || x.contains("unrecognized") || x.contains("usage:")
        }) ?? lines.last ?? L("esptool s'est arrêté sans message", "esptool stopped without a message")
        return L("Opération impossible : \(reason)", "Operation failed: \(reason)")
    }

    // MARK: network (the board answers "AVPAD? 1" like the AirVita Pad)

    static func localNetworks() -> [(ip: UInt32, mask: UInt32)] {
        var result: [(UInt32, UInt32)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let flags = Int32(cur.pointee.ifa_flags)
            if let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               let mask = cur.pointee.ifa_netmask, (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 {
                let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                result.append((ip, m))
            }
            p = cur.pointee.ifa_next
        }
        return result
    }

    static func ipString(_ ip: UInt32) -> String {
        "\((ip >> 24) & 0xFF).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)"
    }

    static func findOnNetwork(seconds: Double = 3.0) -> [(ip: String, name: String, state: String)] {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { return [] }
        defer { close(s) }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var targets: [UInt32] = [0xFFFF_FFFF]
        for net in localNetworks() where net.mask != 0xFFFF_FFFF {
            targets.append(net.ip | ~net.mask)
        }
        let probe = Array("AVPAD? 1\n".utf8)
        func send(to ip: UInt32) {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = UInt16(47821).bigEndian
            a.sin_addr.s_addr = ip.bigEndian
            _ = withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(s, probe, probe.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var found: [String: (name: String, state: String)] = [:]
        let end = Date().addingTimeInterval(seconds)
        var nextProbe = Date()
        while Date() < end {
            if Date() >= nextProbe {
                targets.forEach(send)
                nextProbe = Date().addingTimeInterval(0.7)
            }
            var buf = [UInt8](repeating: 0, count: 256)
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            let text = String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let ip = ipString(UInt32(bigEndian: from.sin_addr.s_addr))
            if text.hasPrefix("AVPAD! 1 ") {
                let parts = text.split(separator: " ", maxSplits: 3).map(String.init)
                found[ip] = (parts.count > 3 ? parts[3] : "VitaIControl", found[ip]?.state ?? "")
            } else if text.hasPrefix("AVPAD") {
                found[ip] = (found[ip]?.name ?? "VitaIControl", text)
            }
        }
        return found.map { (ip: $0.key, name: $0.value.name, state: $0.value.state) }.sorted { $0.ip < $1.ip }
    }
}

// MARK: - Nearby Wi-Fi networks

struct WifiNetwork: Identifiable, Hashable {
    let ssid: String
    let rssi: Int          /* dBm, best access point */
    let has24GHz: Bool     /* the ESP32 (and the Vita) only use 2.4 GHz */
    let current: Bool      /* the Mac is connected to it */
    var id: String { ssid }

    /// 0...3 bars
    var bars: Int { rssi >= -55 ? 3 : rssi >= -67 ? 2 : rssi >= -80 ? 1 : 0 }
}

/// macOS only gives Wi-Fi names to apps allowed to use the location
final class WifiScanner: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: [(Bool) -> Void] = []

    override init() {
        super.init()
        manager.delegate = self
    }

    private static func allowed(_ s: CLAuthorizationStatus) -> Bool {
        s == .authorizedAlways   // on macOS "when in use" is reported as always
    }

    func authorize(_ done: @escaping (Bool) -> Void) {
        let status = manager.authorizationStatus
        if Self.allowed(status) { done(true); return }
        if status == .denied || status == .restricted { done(false); return }
        waiting.append(done)
        manager.requestWhenInUseAuthorization()
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let status = m.authorizationStatus
        guard status != .notDetermined else { return }
        let callbacks = waiting
        waiting.removeAll()
        callbacks.forEach { $0(Self.allowed(status)) }
    }

    /// blocking (a few seconds): run it off the main thread
    static func scan() -> (networks: [WifiNetwork], error: String?) {
        guard let iface = CWWiFiClient.shared().interface() else { return ([], L("pas d'interface Wi-Fi sur ce Mac", "no Wi-Fi interface on this Mac")) }
        guard iface.powerOn() else { return ([], L("le Wi-Fi du Mac est éteint", "the Mac's Wi-Fi is off")) }
        let current = iface.ssid()
        let found: Set<CWNetwork>
        do {
            found = try iface.scanForNetworks(withName: nil)
        } catch {
            return ([], L("recherche impossible : \(error.localizedDescription)", "scan failed: \(error.localizedDescription)"))
        }
        var best: [String: (rssi: Int, has24: Bool)] = [:]
        for n in found {
            guard let ssid = n.ssid, !ssid.isEmpty else { continue }
            let is24 = n.wlanChannel?.channelBand == .band2GHz
            let old = best[ssid]
            best[ssid] = (max(old?.rssi ?? -200, n.rssiValue), (old?.has24 ?? false) || is24)
        }
        if let c = current, best[c] == nil {
            best[c] = (iface.rssiValue(), iface.wlanChannel()?.channelBand != .band5GHz)
        }
        if best.isEmpty && !found.isEmpty {
            return ([], L("macOS cache les noms des Wi-Fi : autorise « VitaIControl » dans Réglages Système > Confidentialité et sécurité > Service de localisation", "macOS hides the Wi-Fi names: allow \"VitaIControl\" in System Settings > Privacy & Security > Location Services"))
        }
        let list = best.map { WifiNetwork(ssid: $0.key, rssi: $0.value.rssi, has24GHz: $0.value.has24, current: $0.key == current) }
            .sorted { a, b in
                if a.current != b.current { return a.current }
                if a.has24GHz != b.has24GHz { return a.has24GHz }
                return a.rssi > b.rssi
            }
        return (list, nil)
    }
}

// MARK: - The Vita: VitaShell's FTP server (from the AirVita installer)

/// Minimal FTP control client. VitaShell's server (ftpvita) knows only a
/// small set of commands (no NLST, no EPSV): commands are sent directly here,
/// and curl is used only for the transfers (STOR / RETR).
final class FTPControl {
    private var fd: Int32 = -1
    private var buffer = [UInt8]()

    init(ip: String, port: Int, timeout: Int32 = 4000) throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { throw InstallError(L("socket : \(String(cString: strerror(errno)))", "socket: \(String(cString: strerror(errno)))")) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else {
            closeSocket()
            throw InstallError(L("Adresse invalide : \(ip)", "Invalid address: \(ip)"))
        }
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if r != 0 && errno != EINPROGRESS {
            let e = String(cString: strerror(errno))
            closeSocket()
            throw InstallError(L("Connexion à \(ip):\(port) impossible : \(e)", "Cannot connect to \(ip):\(port): \(e)"))
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if poll(&pfd, 1, timeout) <= 0 || getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0 || err != 0 {
            closeSocket()
            throw InstallError(L("Pas de réponse de \(ip):\(port)", "No answer from \(ip):\(port)") + (err != 0 ? " (\(String(cString: strerror(err))))" : ""))
        }
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    }

    private func closeSocket() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    deinit {
        closeSocket()
    }

    /// One complete reply ("123 text", or a multi-line "123-..." block).
    func readReply(timeout: TimeInterval) throws -> (code: Int, text: String) {
        let deadline = Date().addingTimeInterval(timeout)
        var lines: [String] = []
        while true {
            if let nl = buffer.firstIndex(of: 10) {
                var lineBytes = Array(buffer[..<nl])
                buffer.removeSubrange(...nl)
                if lineBytes.last == 13 { lineBytes.removeLast() }
                let line = String(decoding: lineBytes, as: UTF8.self)
                lines.append(line)
                // final line: three digits followed by a space (or nothing)
                let chars = Array(line)
                if chars.count >= 3, chars[0...2].allSatisfy({ $0.isNumber }),
                   chars.count == 3 || chars[3] == " " {
                    return (Int(String(chars[0...2])) ?? 0, lines.joined(separator: " | "))
                }
                continue
            }
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { throw InstallError(L("La Vita ne répond plus (délai dépassé)", "The Vita does not answer any more (timeout)")) }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let n = poll(&pfd, 1, Int32(min(left, 2) * 1000))
            if n < 0 { throw InstallError(L("Erreur réseau : \(String(cString: strerror(errno)))", "Network error: \(String(cString: strerror(errno)))")) }
            if n == 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 1024)
            let r = recv(fd, &chunk, chunk.count, 0)
            if r <= 0 { throw InstallError(L("La Vita a fermé la connexion FTP", "The Vita closed the FTP connection")) }
            buffer += chunk[0..<r]
        }
    }

    func send(_ command: String, timeout: TimeInterval = 15) throws -> (code: Int, text: String) {
        let bytes = Array((command + "\r\n").utf8)
        let sent = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, bytes.count, 0) }
        if sent != bytes.count { throw InstallError(L("Envoi de « \(command) » impossible", "Cannot send \"\(command)\"")) }
        return try readReply(timeout: timeout)
    }

    /// Greeting + anonymous login (ftpvita accepts any user).
    func login() throws {
        let hello = try readReply(timeout: 5)
        guard hello.code == 220 else { throw InstallError(L("Réponse inattendue du serveur FTP : \(hello.text)", "Unexpected answer from the FTP server: \(hello.text)")) }
        let user = try send("USER anonymous")
        if user.code == 331 || user.code == 332 {
            let pass = try send("PASS vitaicontrol")
            guard pass.code / 100 == 2 else { throw InstallError(L("Connexion FTP refusée : \(pass.text)", "FTP login refused: \(pass.text)")) }
        } else if user.code / 100 != 2 {
            throw InstallError(L("Connexion FTP refusée : \(user.text)", "FTP login refused: \(user.text)"))
        }
    }

    /// Runs a sequence of commands on a fresh connection, off the main thread.
    static func run(ip: String, _ commands: [(String, TimeInterval)]) async throws -> [(code: Int, text: String)] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[(code: Int, text: String)], Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let c = try FTPControl(ip: ip, port: VitaFTP.port)
                    try c.login()
                    var replies: [(code: Int, text: String)] = []
                    for (cmd, timeout) in commands {
                        replies.append(try c.send(cmd, timeout: timeout))
                    }
                    _ = try? c.send("QUIT", timeout: 2)
                    cont.resume(returning: replies)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}

/// VitaShell's FTP server (port 1337): transfers through /usr/bin/curl
struct VitaFTP {
    let ip: String
    static let port = 1337

    private func url(_ path: String) -> String { "ftp://\(ip):\(VitaFTP.port)/\(path)" }

    /// Transfers: no CWD (paths like "ux0:/data" are sent whole), no EPSV.
    private var curlBase: [String] { ["-s", "-S", "--disable-epsv", "--ftp-method", "nocwd"] }

    /// The FTP server answers and accepts the login. nil = OK, else the reason.
    func check() async -> String? {
        do {
            _ = try await FTPControl.run(ip: ip, [])
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// remoteDir like "ux0:/data" (no trailing slash)
    func upload(_ local: URL, to remoteDir: String) async throws {
        let r = await runProcess("/usr/bin/curl", curlBase + ["--max-time", "900", "-T", local.path, url(remoteDir + "/")])
        if r.status != 0 {
            throw InstallError(L("Envoi de \(local.lastPathComponent) vers \(remoteDir) impossible (curl \(r.status)) \(r.output.trimmingCharacters(in: .whitespacesAndNewlines))", "Cannot send \(local.lastPathComponent) to \(remoteDir) (curl \(r.status)) \(r.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
    }

    /// nil if the file does not exist
    func download(_ remotePath: String) async -> Data? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r = await runProcess("/usr/bin/curl", curlBase + ["--max-time", "20", "-o", tmp.path, url(remotePath)])
        if r.status != 0 { return nil }
        return try? Data(contentsOf: tmp)
    }

    func uploadData(_ data: Data, name: String, to remoteDir: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(name)
        try data.write(to: file)
        try await upload(file, to: remoteDir)
    }

    /// One raw FTP command (PROM, DELE, MKD...) on its own connection.
    func command(_ cmd: String, timeout: TimeInterval = 30) async -> (ok: Bool, text: String) {
        do {
            let r = try await FTPControl.run(ip: ip, [(cmd, timeout)])
            let reply = r.first ?? (code: 0, text: "")
            return (reply.code / 100 == 2, reply.text)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// Creates a directory (ftp path like "/ux0:/data/VitaIControl"); an existing one is fine.
    func makeDirectory(_ path: String) async {
        _ = await command("MKD \(path)")
    }
}

/// Finds the Vita: hosts answering an FTP greeting on port 1337 (VitaShell)
enum VitaScanner {
    static func scan(progress: @escaping (Double) -> Void) -> [String] {
        var candidates: [UInt32] = []
        for net in Board.localNetworks() {
            // at most the /24 around this Mac; skip link-local 169.254.x.x
            if net.ip >> 16 == 0xA9FE { continue }
            let mask = max(net.mask, 0xFFFF_FF00)
            let base = net.ip & mask
            let count = ~mask
            if count < 2 { continue }
            for host in 1..<count where base + host != net.ip {
                candidates.append(base + host)
            }
        }
        var found: [String] = []
        let batch = 100   // stays far below the 256 open files of an app
        var done = 0
        var start = 0
        while start < candidates.count {
            let slice = Array(candidates[start..<min(start + batch, candidates.count)])
            found += probe(slice)
            start += batch
            done += slice.count
            progress(Double(done) / Double(max(candidates.count, 1)))
        }
        return found
    }

    private static func probe(_ hosts: [UInt32]) -> [String] {
        var fds: [Int32] = []
        var addrs: [UInt32] = []
        for host in hosts {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            if fd < 0 { continue }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(VitaFTP.port).bigEndian)
            addr.sin_addr.s_addr = host.bigEndian
            _ = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            fds.append(fd)
            addrs.append(host)
        }
        defer { for fd in fds { close(fd) } }

        // wait for the connections, then for the "220" greeting
        var connected = Set<Int>()
        var greeted: [String] = []
        let deadline = Date().addingTimeInterval(2.5)
        var pending = Set(0..<fds.count)
        while !pending.isEmpty && Date() < deadline {
            let indexes = Array(pending)
            var pfds = indexes.map { pollfd(fd: fds[$0], events: Int16(connected.contains($0) ? POLLIN : POLLOUT), revents: 0) }
            let n = poll(&pfds, nfds_t(pfds.count), 200)
            if n <= 0 { continue }
            for (k, pfd) in pfds.enumerated() where pfd.revents != 0 {
                let i = indexes[k]
                if !connected.contains(i) {
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(fds[i], SOL_SOCKET, SO_ERROR, &err, &len)
                    if err == 0 && (pfd.revents & Int16(POLLOUT)) != 0 { connected.insert(i) } else { pending.remove(i) }
                } else {
                    var buf = [UInt8](repeating: 0, count: 128)
                    let r = recv(fds[i], &buf, buf.count, 0)
                    if r > 0, String(decoding: buf[0..<r], as: UTF8.self).hasPrefix("220") {
                        greeted.append(Board.ipString(addrs[i]))
                    }
                    pending.remove(i)
                }
            }
        }
        return greeted
    }
}

/// key=value configuration files on the Vita
enum VitaConfig {
    static let appDir = "ux0:/data/VitaIControl"
    static let appPath = "ux0:/data/VitaIControl/config.txt"
    static let airVitaPath = "ux0:/data/AirVita/config.txt"

    /// value of a key, nil if absent
    static func value(_ key: String, in text: String) -> String? {
        for line in text.components(separatedBy: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == 2 && parts[0] == key { return parts[1] }
        }
        return nil
    }

    /// key=value lines: changes the given keys, adds the missing ones
    static func update(_ text: String, with values: [String: String]) -> String {
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        var left = values
        for i in lines.indices {
            let key = lines[i].split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if let v = left[key] {
                lines[i] = "\(key)=\(v)"
                left[key] = nil
            }
        }
        for key in left.keys.sorted() { lines.append("\(key)=\(left[key]!)") }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Steps

enum Step: Int, CaseIterable, Identifiable {
    case welcome, mac, board, bluetooth, wifi, program, vita, done
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .welcome: return L("Bienvenue", "Welcome")
        case .mac: return L("Manette virtuelle", "Virtual controller")
        case .board: return L("Carte", "Board")
        case .bluetooth: return "Bluetooth"
        case .wifi: return "Wi-Fi"
        case .program: return L("Programmer", "Program")
        case .vita: return "PS Vita"
        case .done: return L("Jouer", "Play")
        }
    }
    var icon: String {
        switch self {
        case .welcome: return "hand.wave"
        case .mac: return "desktopcomputer"
        case .board: return "cpu"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .wifi: return "wifi"
        case .program: return "square.and.arrow.down.on.square"
        case .vita: return "gamecontroller"
        case .done: return "checkmark.seal"
        }
    }
}

// MARK: - Model

@MainActor
final class InstallerModel: ObservableObject {
    @Published var step: Step = .welcome
    @Published var log: [String] = []
    @Published var busy = false
    @Published var busyText = ""
    @Published var errorText: String?

    // board
    @Published var ports: [String] = []
    @Published var port = ""
    @Published var chip: Chip = .unknown
    @Published var chipDetails = ""
    @Published var programmed = false
    @Published var progress: Double?
    @Published var boardStatus: String?
    @Published var boardFound: String?

    // Bluetooth
    @Published var bluetooth = UserDefaults.standard.object(forKey: "bluetooth") as? Bool ?? true
    @Published var bluetoothName: String = UserDefaults.standard.string(forKey: "bluetoothName") ?? ""
    @Published var forgetPairings = false
    /// ESP32-S3 only: PS4 controller over Bluetooth LE instead of Xbox (experimental)
    /// 0 Xbox, 1 PS4, 2 PS5 (the last two experimental)
    @Published var s3Profile = UserDefaults.standard.integer(forKey: "s3Profile")

    // Wi-Fi
    @Published var wifiMode: WifiMode = WifiMode(rawValue: UserDefaults.standard.integer(forKey: "wifiMode")) ?? .join
    @Published var staSSID: String = UserDefaults.standard.string(forKey: "staSSID") ?? ""
    @Published var staPassword = ""
    @Published var staOpen = false
    @Published var apSSID: String = UserDefaults.standard.string(forKey: "apSSID") ?? "VitaIControl"
    @Published var apPassword: String = UserDefaults.standard.string(forKey: "apPassword") ?? InstallerModel.randomPassword()
    @Published var apChannel: Int = UserDefaults.standard.object(forKey: "apChannel") as? Int ?? 6
    @Published var padName: String = UserDefaults.standard.string(forKey: "padName") ?? "VitaIControl"
    @Published var wifiNetworks: [WifiNetwork] = []
    @Published var wifiScanning = false
    @Published var wifiMessage: String?
    private let wifiScanner = WifiScanner()

    // Vita
    @Published var vitaIP: String = UserDefaults.standard.string(forKey: "vitaIP") ?? ""
    @Published var foundVitas: [String] = []
    @Published var scanProgress: Double?
    @Published var vitaReachable: Bool?
    @Published var vitaDone = false
    @Published var installVitaApp = true
    @Published var alsoAirVita = false
    @Published var airVitaPresent = false
    /// address of the board found on the Wi-Fi (join mode)
    @Published var boardIP: String?

    // no board: the Mac itself is the controller (AirVita Pad.app, Apple's Virtual HID authorization)
    @Published var virtualMode: Bool = UserDefaults.standard.bool(forKey: "virtualMode") {
        didSet { UserDefaults.standard.set(virtualMode, forKey: "virtualMode") }
    }
    @Published var vpadStatus: VirtualPadStatus = .unknown

    /// the steps of the chosen path
    var visibleSteps: [Step] {
        virtualMode ? [.welcome, .mac, .vita, .done] : [.welcome, .board, .bluetooth, .wifi, .program, .vita, .done]
    }

    let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")
    var esptool: URL { resources.appendingPathComponent("esptool/esptool") }
    func firmware(for chip: Chip) -> URL { resources.appendingPathComponent("firmware/" + chip.firmwareName) }
    var esptoolAvailable: Bool { FileManager.default.isExecutableFile(atPath: esptool.path) }
    var vitaApp: URL { resources.appendingPathComponent("VitaIControl.vpk") }
    var vitaAppAvailable: Bool { FileManager.default.fileExists(atPath: vitaApp.path) }
    var ftp: VitaFTP { VitaFTP(ip: vitaIP.trimmingCharacters(in: .whitespaces)) }

    /// what the Vita app (and AirVita) should use as the board's address
    var boardAddressForVita: String? {
        if virtualMode { return nil }   /* the Vita finds the Mac by itself */
        return wifiMode == .accessPoint ? "192.168.4.1" : boardIP
    }
    func firmwareAvailable(for chip: Chip) -> Bool { FileManager.default.fileExists(atPath: firmware(for: chip).path) }

    /// AP password: 10 easy-to-type characters
    nonisolated static func randomPassword() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<10).map { _ in letters.randomElement()! })
    }

    var effectiveBluetoothName: String {
        let n = bluetoothName.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? defaultBluetoothName : n
    }

    var defaultBluetoothName: String {
        if chip == .esp32 { return Chip.esp32.defaultBluetoothName }
        switch s3Profile {
        case 1: return "Wireless Controller"
        case 2: return "DualSense Wireless Controller"
        default: return Chip.esp32s3.defaultBluetoothName
        }
    }

    /// what the wireless controller is, in plain words
    var bluetoothKind: String {
        if chip == .esp32 { return L("manette PS4", "PS4 controller") }
        switch s3Profile {
        case 1: return L("manette PS4 (expérimental)", "PS4 controller (experimental)")
        case 2: return L("manette PS5 (expérimental)", "PS5 controller (experimental)")
        default: return L("manette Xbox", "Xbox controller")
        }
    }

    func say(_ line: String) { log.append(line) }

    func perform(_ text: String, _ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        busyText = text
        errorText = nil
        say("▶︎ \(text)")
        Task {
            do {
                try await work()
            } catch {
                errorText = error.localizedDescription
                say("✖︎ \(error.localizedDescription)")
            }
            busy = false
            busyText = ""
            progress = nil
        }
    }

    // MARK: board

    func refreshPorts() {
        ports = Board.ports()
        if port.isEmpty || !ports.contains(port) { port = ports.first ?? "" }
    }

    /// esptool with its output in the log and its progress in the bar
    private func esptoolRun(_ args: [String], showProgress: Bool) async -> ShellResult {
        say("esptool \(args.joined(separator: " "))")
        return await runProcessLines(esptool.path, args, environment: ["PYTHONUNBUFFERED": "1"]) { line in
            Task { @MainActor in
                if showProgress, let p = Board.progress(in: line) {
                    self.progress = p
                    self.busyText = L("Écriture dans la carte... \(Int(p * 100)) %", "Writing to the board... \(Int(p * 100)) %")
                } else {
                    let l = line.trimmingCharacters(in: .whitespaces)
                    if !l.isEmpty { self.say("  " + l) }
                }
            }
        }
    }

    func detectChip() {
        perform(L("Détection de la carte", "Detecting the board")) {
            guard self.esptoolAvailable else {
                throw InstallError(L("esptool manque dans l'application : recompile-la avec make_release.sh.", "esptool is missing from the application: rebuild it with make_release.sh."))
            }
            guard !self.port.isEmpty else {
                throw InstallError(L("Aucune carte trouvée : branche-la, puis « Actualiser ».", "No board found: plug it in, then \"Refresh\"."))
            }
            let r = await self.esptoolRun(["--port", self.port, "chip_id"], showProgress: false)
            guard let chip = Board.chip(in: r.output) else {
                throw InstallError(Board.explain(r.output))
            }
            self.chip = chip
            if let line = r.output.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                .first(where: { $0.lowercased().contains("chip type") || $0.lowercased().contains("chip is") }) {
                self.chipDetails = line.trimmingCharacters(in: .whitespaces)
            }
            self.say(L("✔︎ Carte : \(chip.title)", "✔︎ Board: \(chip.title)"))
            if chip == .other { throw InstallError(chip.summary) }
        }
    }

    // MARK: settings

    /// checks the settings; returns the sector to write
    private func settingsSector() throws -> Data {
        let name = padName.trimmingCharacters(in: .whitespaces)
        guard name.utf8.count <= 31 else { throw InstallError(L("Nom affiché sur la Vita : 31 caractères au plus.", "Name shown on the Vita: 31 characters at most.")) }
        let btName = effectiveBluetoothName
        guard btName.utf8.count <= 31 else { throw InstallError(L("Nom Bluetooth : 31 caractères au plus.", "Bluetooth name: 31 characters at most.")) }

        var staSSID = "", staPass = ""
        var apSSID = self.apSSID.trimmingCharacters(in: .whitespaces)
        var apPass = self.apPassword
        switch wifiMode {
        case .join:
            staSSID = self.staSSID.trimmingCharacters(in: .whitespaces)
            guard !staSSID.isEmpty else { throw InstallError(L("Indique le nom du Wi-Fi à rejoindre (le même que celui de la Vita).", "Enter the name of the Wi-Fi to join (the same as the Vita's).")) }
            guard staSSID.utf8.count <= 32 else { throw InstallError(L("Nom du Wi-Fi trop long (32 caractères au plus).", "Wi-Fi name too long (32 characters at most).")) }
            if staOpen {
                staPassword = ""
            } else {
                guard (8...64).contains(staPassword.utf8.count) else {
                    throw InstallError(L("Mot de passe Wi-Fi : entre 8 et 64 caractères (réseau sans mot de passe : coche la case).", "Wi-Fi password: 8 to 64 characters (network without a password: tick the box)."))
                }
            }
            staPass = staPassword
            /* the access point fields stay as they are, unused */
        case .accessPoint:
            guard !apSSID.isEmpty, apSSID.utf8.count <= 32 else { throw InstallError(L("Nom du point d'accès : 1 à 32 caractères.", "Access point name: 1 to 32 characters.")) }
            guard apPass.isEmpty || (8...63).contains(apPass.utf8.count) else {
                throw InstallError(L("Mot de passe du point d'accès : 8 à 63 caractères (ou vide pour un réseau ouvert).", "Access point password: 8 to 63 characters (or empty for an open network)."))
            }
        }
        if apSSID.isEmpty { apSSID = "VitaIControl" }
        if !apPass.isEmpty && apPass.utf8.count < 8 { apPass = "" }

        UserDefaults.standard.set(wifiMode.rawValue, forKey: "wifiMode")
        UserDefaults.standard.set(staSSID, forKey: "staSSID")
        UserDefaults.standard.set(apSSID, forKey: "apSSID")
        UserDefaults.standard.set(apPassword, forKey: "apPassword")
        UserDefaults.standard.set(apChannel, forKey: "apChannel")
        UserDefaults.standard.set(name, forKey: "padName")
        UserDefaults.standard.set(bluetooth, forKey: "bluetooth")
        UserDefaults.standard.set(bluetoothName, forKey: "bluetoothName")
        UserDefaults.standard.set(s3Profile, forKey: "s3Profile")

        return Board.configSector(mode: wifiMode, staSSID: staSSID, staPassword: staPass, apSSID: apSSID,
                                  apPassword: apPass, apChannel: apChannel, bluetooth: bluetooth,
                                  bluetoothProfile: chip == .esp32s3 ? s3Profile : 0, name: name.isEmpty ? "VitaIControl" : name, bluetoothName: btName)
    }

    // MARK: programming

    /// full: firmware + settings; otherwise only the settings sector (keeps the pairings)
    func program(full: Bool) {
        perform(full ? L("Programmation de la carte", "Programming the board") : L("Envoi des réglages à la carte", "Sending the settings to the board")) {
            guard self.esptoolAvailable else {
                throw InstallError(L("esptool manque dans l'application : recompile-la avec make_release.sh.", "esptool is missing from the application: rebuild it with make_release.sh."))
            }
            guard !self.port.isEmpty else {
                throw InstallError(L("Aucune carte trouvée : branche-la, puis « Actualiser » (étape Carte).", "No board found: plug it in, then \"Refresh\" (Board step)."))
            }
            guard self.chip == .esp32s3 || self.chip == .esp32 else {
                throw InstallError(L("Détecte d'abord la carte (étape Carte).", "Detect the board first (Board step)."))
            }
            if full && !self.firmwareAvailable(for: self.chip) {
                throw InstallError(L("Cette version de l'assistant ne contient pas le programme pour \(self.chip.title) (make_release.sh n'a pas pu le compiler).", "This version of the installer does not contain the firmware for \(self.chip.title) (make_release.sh could not build it)."))
            }
            let sectorData = try self.settingsSector()

            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vitaicontrol-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let sector = tmp.appendingPathComponent("vicfg.bin")
            try sectorData.write(to: sector)

            let base = ["--chip", self.chip.esptoolName, "--port", self.port, "--baud", "460800"]

            var args = base + ["write_flash"]
            if full {
                /* the image covers 0x0 to the end of the program, NVS included (0xFF):
                 * written in two parts around NVS, so that the pairings stay */
                let image = Data(try Board.trimmedFirmware(try Data(contentsOf: self.firmware(for: self.chip))))
                let nvsEnd = Board.nvsOffset + Board.nvsSize
                let head = tmp.appendingPathComponent("part_boot.bin")
                try image.subdata(in: 0..<min(Board.nvsOffset, image.count)).write(to: head)
                args += ["0x0", head.path]
                if image.count > nvsEnd {
                    let tail = tmp.appendingPathComponent("part_app.bin")
                    try image.subdata(in: nvsEnd..<image.count).write(to: tail)
                    args += ["0x" + String(nvsEnd, radix: 16), tail.path]
                }
            }
            if self.forgetPairings {
                /* blank NVS (all 0xFF): the paired Vita and the Bluetooth hosts are forgotten;
                 * in the same write, so that a single-port board stays in BOOT mode */
                let blank = tmp.appendingPathComponent("nvs_blank.bin")
                try Data(repeating: 0xFF, count: Board.nvsSize).write(to: blank)
                args += ["0x" + String(Board.nvsOffset, radix: 16), blank.path]
            }
            args += ["0x" + String(Board.configOffset, radix: 16), sector.path]

            self.progress = 0
            self.busyText = L("Connexion à la carte...", "Connecting to the board...")
            let result = await self.esptoolRun(args, showProgress: true)
            if result.status != 0 { throw InstallError(Board.explain(result.output)) }
            self.programmed = true
            if self.forgetPairings { self.say(L("Appairages oubliés (Vita et Bluetooth)", "Pairings forgotten (Vita and Bluetooth)")) }
            self.forgetPairings = false
            let wifi = self.wifiMode == .join ? L("rejoint « \(self.staSSID) »", "joins \"\(self.staSSID)\"")
                                              : L("point d'accès « \(self.apSSID) »", "access point \"\(self.apSSID)\"")
            let bt = self.bluetooth ? L("Bluetooth « \(self.effectiveBluetoothName) »", "Bluetooth \"\(self.effectiveBluetoothName)\"") : L("Bluetooth éteint", "Bluetooth off")
            self.say(full ? L("✔︎ Carte programmée : Wi-Fi \(wifi), \(bt)", "✔︎ Board programmed: Wi-Fi \(wifi), \(bt)")
                          : L("✔︎ Réglages envoyés : Wi-Fi \(wifi), \(bt)", "✔︎ Settings sent: Wi-Fi \(wifi), \(bt)"))
        }
    }

    func readBoardLog() {
        perform(L("Lecture du journal de la carte", "Reading the board's log")) {
            guard !self.port.isEmpty else {
                throw InstallError(L("Branche la carte par sa prise série (UART/COM), puis « Actualiser ».", "Plug the board in by its serial port (UART/COM), then \"Refresh\"."))
            }
            self.boardStatus = nil
            let port = self.port
            let r = await withCheckedContinuation { (cont: CheckedContinuation<([String], String?), Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let x = Board.readLog(port: port, seconds: 7)
                    cont.resume(returning: (x.lines, x.error))
                }
            }
            if let e = r.1 { throw InstallError(e) }
            guard !r.0.isEmpty else {
                throw InstallError(L("La carte n'a rien écrit sur \(port) : est-ce bien sa prise série (UART) ?", "The board wrote nothing on \(port): is it really its serial (UART) port?"))
            }
            for line in r.0.suffix(12) { self.say(L("  carte : ", "  board: ") + line) }
            if let status = r.0.last(where: { $0.hasPrefix("AVPAD-STATUS") }) {
                self.boardStatus = Board.explainStatus(status)
                self.say(self.boardStatus!)
            } else {
                self.say(L("Pas encore de ligne d'état : attends quelques secondes et recommence.", "No status line yet: wait a few seconds and try again."))
            }
        }
    }

    func findBoardOnNetwork() {
        perform(L("Recherche de la carte sur le Wi-Fi", "Looking for the board on the Wi-Fi")) {
            self.boardFound = nil
            let list = await withCheckedContinuation { (cont: CheckedContinuation<[(ip: String, name: String, state: String)], Never>) in
                DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: Board.findOnNetwork()) }
            }
            guard let b = list.first else {
                throw InstallError(self.wifiMode == .accessPoint
                    ? L("Aucune carte ne répond. En mode point d'accès, connecte d'abord ce Mac au Wi-Fi « \(self.apSSID) ».", "No board answers. In access point mode, first connect this Mac to the Wi-Fi \"\(self.apSSID)\".")
                    : L("Aucune carte ne répond sur le Wi-Fi de ce Mac (même réseau que la carte ?). Regarde son voyant, ou lis son journal.", "No board answers on this Mac's Wi-Fi (same network as the board?). Look at its LED, or read its log."))
            }
            for p in list { self.say(L("Carte « \(p.name) » à \(p.ip)\(p.state.isEmpty ? "" : " (\(p.state))")", "Board \"\(p.name)\" at \(p.ip)\(p.state.isEmpty ? "" : " (\(p.state))")")) }
            self.boardFound = L("« \(b.name) » à \(b.ip)", "\"\(b.name)\" at \(b.ip)")
            self.boardIP = b.ip
        }
    }

    // MARK: Wi-Fi helpers

    func scanWifi() {
        guard !wifiScanning else { return }
        wifiScanning = true
        wifiMessage = nil
        wifiScanner.authorize { allowed in
            Task { @MainActor in
                if !allowed {
                    self.wifiMessage = L("Pour voir les noms des Wi-Fi, macOS demande l'accès à la localisation : Réglages Système > Confidentialité et sécurité > Service de localisation > VitaIControl. Sinon, tape le nom à la main.", "To see the Wi-Fi names, macOS asks for location access: System Settings > Privacy & Security > Location Services > VitaIControl. Otherwise, type the name by hand.")
                }
                let result = await withCheckedContinuation { (cont: CheckedContinuation<([WifiNetwork], String?), Never>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let r = WifiScanner.scan()
                        cont.resume(returning: (r.networks, r.error))
                    }
                }
                self.wifiNetworks = result.0
                if let e = result.1 { self.wifiMessage = e }
                else if result.0.isEmpty { self.wifiMessage = L("Aucun Wi-Fi trouvé.", "No Wi-Fi found.") }
                if self.staSSID.isEmpty, let pick = result.0.first(where: { $0.current && $0.has24GHz }) ?? result.0.first(where: { $0.has24GHz }) {
                    self.staSSID = pick.ssid
                }
                self.wifiScanning = false
            }
        }
    }

    /// the password macOS keeps for this Wi-Fi (macOS asks the Mac's password first)
    func fillWifiPassword() {
        let ssid = staSSID.trimmingCharacters(in: .whitespaces)
        guard !ssid.isEmpty else { return }
        perform(L("Lecture du mot de passe enregistré de « \(ssid) »", "Reading the saved password of \"\(ssid)\"")) {
            let r = await runProcess("/usr/bin/security",
                                     ["find-generic-password", "-D", "AirPort network password", "-a", ssid, "-w"])
            let pw = r.output.trimmingCharacters(in: .newlines)
            if r.status == 0, !pw.isEmpty, !pw.contains("\n") {
                self.staPassword = pw
                self.say(L("Mot de passe de « \(ssid) » repris du trousseau du Mac", "Password of \"\(ssid)\" taken from the Mac's keychain"))
            } else {
                throw InstallError(L("Mot de passe introuvable dans le trousseau (ou accès refusé) : tape-le à la main.", "Password not found in the keychain (or access refused): type it by hand."))
            }
        }
    }

    // MARK: the Vita

    func scanVita() {
        perform(L("Recherche de la PS Vita sur le réseau", "Looking for the PS Vita on the network")) {
            self.scanProgress = 0
            let found = await withCheckedContinuation { (cont: CheckedContinuation<[String], Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = VitaScanner.scan { p in
                        Task { @MainActor in self.scanProgress = p }
                    }
                    cont.resume(returning: r)
                }
            }
            self.scanProgress = nil
            self.foundVitas = found
            if let first = found.first {
                self.vitaIP = first
                self.say(L("PS Vita trouvée : \(first)", "PS Vita found: \(first)"))
                await self.checkVita()
            } else {
                throw InstallError(L("Aucune PS Vita trouvée. Vérifie que VitaShell affiche bien sa fenêtre FTP (bouton SELECT) et que la Vita est sur le même Wi-Fi que le Mac, ou tape l'adresse affichée par VitaShell.", "No PS Vita found. Check that VitaShell shows its FTP window (SELECT button) and that the Vita is on the same Wi-Fi as the Mac, or type the address shown by VitaShell."))
            }
        }
    }

    func checkVita() async {
        UserDefaults.standard.set(vitaIP, forKey: "vitaIP")
        let problem = await ftp.check()
        vitaReachable = problem == nil
        say(problem == nil ? L("Connexion FTP à \(vitaIP) : OK", "FTP connection to \(vitaIP): OK") : L("Connexion FTP à \(vitaIP) impossible : \(problem!)", "FTP connection to \(vitaIP) failed: \(problem!)"))
        if problem == nil {
            airVitaPresent = await ftp.download(VitaConfig.airVitaPath) != nil
        }
    }

    /// installs the Vita app (VitaShell's "PROM" command) and writes its settings
    func installOnVita() {
        perform(L("Installation sur la PS Vita", "Installing on the PS Vita")) {
            let ftp = self.ftp
            guard !ftp.ip.isEmpty else {
                throw InstallError(L("Indique l'adresse de la Vita (affichée par VitaShell après SELECT), ou « Rechercher ».", "Enter the Vita's address (shown by VitaShell after SELECT), or \"Search\"."))
            }
            if let problem = await ftp.check() {
                throw InstallError(L("La PS Vita ne répond pas (\(problem)). Ouvre VitaShell, appuie sur SELECT, et vérifie l'adresse \(ftp.ip).", "The PS Vita does not answer (\(problem)). Open VitaShell, press SELECT, and check the address \(ftp.ip)."))
            }
            UserDefaults.standard.set(ftp.ip, forKey: "vitaIP")
            let airVitaText = await ftp.download(VitaConfig.airVitaPath).map { String(decoding: $0, as: UTF8.self) }
            self.airVitaPresent = airVitaText != nil

            // 1. the application
            if self.installVitaApp {
                guard self.vitaAppAvailable else {
                    throw InstallError(L("Cette version de l'assistant ne contient pas l'application Vita (make_release.sh n'a pas pu la compiler : VitaSDK manquant ?).", "This version of the installer does not contain the Vita app (make_release.sh could not build it: VitaSDK missing?)."))
                }
                self.busyText = L("Envoi de VitaIControl à la Vita...", "Sending VitaIControl to the Vita...")
                try await ftp.upload(self.vitaApp, to: "ux0:/data")
                self.say(L("VitaIControl.vpk envoyé", "VitaIControl.vpk sent"))
                self.busyText = L("Installation sur la Vita (jusqu'à une minute)...", "Installing on the Vita (up to a minute)...")
                let prom = await ftp.command("PROM ux0:/data/VitaIControl.vpk", timeout: 300)
                if !prom.ok {
                    throw InstallError(L("VitaShell n'a pas pu installer l'application (\(prom.text)). Vérifie que VitaShell est à jour et toujours sur sa fenêtre FTP, puis réessaie.", "VitaShell could not install the app (\(prom.text)). Check that VitaShell is up to date and still on its FTP window, then try again."))
                }
                self.say(L("Application installée (\(prom.text))", "App installed (\(prom.text))"))
                _ = await ftp.command("DELE /ux0:/data/VitaIControl.vpk")
            }

            // 2. its settings: the board's address, the language, and the Vita's
            //    identity taken from AirVita (a board paired with AirVita accepts it)
            self.busyText = L("Réglages de l'application...", "App settings...")
            let current = await ftp.download(VitaConfig.appPath).map { String(decoding: $0, as: UTF8.self) } ?? ""
            var values = ["lang": Lang.shared.code]
            // the board's address, or empty: the app then looks for the board by
            // itself (an address kept from before, e.g. 192.168.4.1 of the access
            // point mode, would make it look in the wrong place)
            values["pad_ip"] = self.boardAddressForVita ?? ""
            var token = VitaConfig.value("token", in: current)
            if token == nil {
                // AirVita's identity (a board or Mac that knows AirVita accepts it), or a new one
                if let t = airVitaText.flatMap({ VitaConfig.value("agent_token", in: $0) }), t.count == 32 {
                    token = t
                } else if self.virtualMode {
                    token = InstallerModel.randomKey()
                }
                if let t = token { values["token"] = t }
            }
            // the Mac's virtual controller accepts only the Vitas it knows
            if self.virtualMode, let t = token, t.count == 32 {
                try self.approveVitaOnMac(t)
                self.say(L("Vita autorisée sur ce Mac (manette virtuelle)", "Vita approved on this Mac (virtual controller)"))
            }
            await ftp.makeDirectory("/" + VitaConfig.appDir)
            try await ftp.uploadData(Data(VitaConfig.update(current, with: values).utf8), name: "config.txt", to: VitaConfig.appDir)
            self.say(L("Réglages écrits : \(VitaConfig.appPath)", "Settings written: \(VitaConfig.appPath)")
                     + (values["pad_ip"].map { $0.isEmpty ? "" : " (pad_ip=\($0))" } ?? ""))

            // 3. optionally AirVita: Wi-Fi controller
            if self.alsoAirVita, let text = airVitaText {
                var av = ["pad": "wifi"]
                av["pad_ip"] = self.boardAddressForVita ?? ""
                try await ftp.uploadData(Data(VitaConfig.update(text, with: av).utf8), name: "config.txt", to: "ux0:/data/AirVita")
                self.say(L("AirVita réglé : manette Wi-Fi", "AirVita set: Wi-Fi controller"))
            }

            self.vitaDone = true
            self.say(L("✔︎ PS Vita prête", "✔︎ PS Vita ready"))
        }
    }
}

// MARK: - The Mac's virtual controller

/// "AirVita Pad.app" (from AirVita, signed with Apple's Virtual HID authorization):
/// the Mac creates a virtual PS4 controller fed by the Vita over Wi-Fi, with the
/// same protocol as the boards. It accepts the Vitas listed in AirVita's
/// tokens.txt (also used by AirVita's agent).
enum VirtualPadStatus: Equatable {
    case unknown, missing, notInstalled, running, airVita, refused
    case stopped(String)
}

extension InstallerModel {
    static let vpadLabel = "com.vitaicontrol.vpad"

    nonisolated static func randomKey() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    var virtualPad: URL { resources.deletingLastPathComponent().appendingPathComponent("Helpers/AirVita Pad.app") }
    var virtualPadAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: virtualPad.appendingPathComponent("Contents/MacOS/airvita-vpad").path)
    }
    var homeDir: URL { FileManager.default.homeDirectoryForCurrentUser }
    var vpadDir: URL { homeDir.appendingPathComponent("Library/Application Support/VitaIControl") }
    var vpadInstalled: URL { vpadDir.appendingPathComponent("AirVita Pad.app") }
    var vpadPlist: URL { homeDir.appendingPathComponent("Library/LaunchAgents/\(InstallerModel.vpadLabel).plist") }
    var vpadLog: URL { homeDir.appendingPathComponent("Library/Logs/VitaIControl/virtual-controller.log") }
    var airVitaDir: URL { homeDir.appendingPathComponent("Library/Application Support/AirVita") }
    var tokensURL: URL { airVitaDir.appendingPathComponent("tokens.txt") }
    var guiDomain: String { "gui/\(getuid())" }

    /// AirVita's agent already runs the same virtual controller (same approved Vitas)
    func airVitaAgentRunsPad() async -> Bool {
        let r = await runProcess("/bin/launchctl", ["print", "\(guiDomain)/com.airvita.agent"])
        return r.status == 0 && FileManager.default.fileExists(atPath: airVitaDir.appendingPathComponent("AirVita Pad.app").path)
    }

    func refreshVirtualPad() async {
        if await airVitaAgentRunsPad() {
            vpadStatus = .airVita
            return
        }
        guard FileManager.default.fileExists(atPath: vpadPlist.path) else {
            vpadStatus = virtualPadAvailable ? .notInstalled : .missing
            return
        }
        let r = await runProcess("/bin/launchctl", ["print", "\(guiDomain)/\(InstallerModel.vpadLabel)"])
        if r.status != 0 {
            vpadStatus = .stopped(L("pas chargée", "not loaded"))
        } else if r.output.contains("state = running") {
            vpadStatus = .running
        } else if let m = r.output.range(of: "last exit code = ") {
            let code = String(r.output[m.upperBound...].prefix(while: { $0.isNumber }))
            vpadStatus = code == "3" ? .refused : .stopped(L("arrêtée (code \(code))", "stopped (code \(code))"))
        } else {
            vpadStatus = .stopped(L("arrêtée", "stopped"))
        }
    }

    func installVirtualPad() {
        perform(L("Installation de la manette virtuelle", "Installing the virtual controller")) {
            if await self.airVitaAgentRunsPad() {
                self.say(L("L'agent AirVita fait déjà tourner la manette virtuelle : VitaIControl s'en sert, rien à installer.", "AirVita's agent already runs the virtual controller: VitaIControl uses it, nothing to install."))
                await self.refreshVirtualPad()
                return
            }
            guard self.virtualPadAvailable else {
                throw InstallError(L("Cette version de l'assistant ne contient pas AirVita Pad.app (make_release.sh n'a pas pu le récupérer depuis AirVita).", "This version of the installer does not contain AirVita Pad.app (make_release.sh could not get it from AirVita)."))
            }
            let fm = FileManager.default
            _ = await runProcess("/bin/launchctl", ["bootout", "\(self.guiDomain)/\(InstallerModel.vpadLabel)"])
            for dir in [self.vpadDir, self.vpadLog.deletingLastPathComponent(), self.vpadPlist.deletingLastPathComponent()] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try? fm.removeItem(at: self.vpadInstalled)
            try fm.copyItem(at: self.virtualPad, to: self.vpadInstalled)
            // a downloaded app marks its files as "from the Internet": launchd would refuse them
            _ = await runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", self.vpadInstalled.path])

            let name = Host.current().localizedName ?? "Mac"
            let plist: [String: Any] = [
                "Label": InstallerModel.vpadLabel,
                "ProgramArguments": [self.vpadInstalled.appendingPathComponent("Contents/MacOS/airvita-vpad").path, name],
                "RunAtLoad": true,
                "KeepAlive": ["SuccessfulExit": false],
                "ThrottleInterval": 10,
                "ProcessType": "Interactive",
                "StandardErrorPath": self.vpadLog.path,
                "StandardOutPath": self.vpadLog.path,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: self.vpadPlist)
            let boot = await runProcess("/bin/launchctl", ["bootstrap", self.guiDomain, self.vpadPlist.path])
            if boot.status != 0 {
                throw InstallError(L("launchctl n'a pas pu lancer la manette virtuelle : \(boot.output.trimmingCharacters(in: .whitespacesAndNewlines))", "launchctl could not start the virtual controller: \(boot.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
            await self.refreshVirtualPad()
            switch self.vpadStatus {
            case .running:
                self.say(L("✔︎ Manette virtuelle prête : la Vita la trouvera sous le nom « \(name) (Mac) »", "✔︎ Virtual controller ready: the Vita will find it as \"\(name) (Mac)\""))
            case .refused:
                throw InstallError(L("macOS refuse la manette virtuelle (autorisation Virtual HID d'Apple absente ou abîmée). Journal : \(self.vpadLog.path)", "macOS refuses the virtual controller (Apple's Virtual HID authorization missing or damaged). Log: \(self.vpadLog.path)"))
            default:
                throw InstallError(L("La manette virtuelle ne tourne pas. Journal : \(self.vpadLog.path)", "The virtual controller is not running. Log: \(self.vpadLog.path)"))
            }
        }
    }

    func removeVirtualPad() {
        perform(L("Retrait de la manette virtuelle", "Removing the virtual controller")) {
            _ = await runProcess("/bin/launchctl", ["bootout", "\(self.guiDomain)/\(InstallerModel.vpadLabel)"])
            try? FileManager.default.removeItem(at: self.vpadPlist)
            try? FileManager.default.removeItem(at: self.vpadInstalled)
            await self.refreshVirtualPad()
            self.say(L("Manette virtuelle retirée (les Vita autorisées restent dans tokens.txt)", "Virtual controller removed (the approved Vitas stay in tokens.txt)"))
        }
    }

    /// lets the virtual controller accept this Vita: its key in AirVita's tokens.txt
    func approveVitaOnMac(_ key: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: airVitaDir, withIntermediateDirectories: true)
        let current = (try? String(contentsOf: tokensURL, encoding: .utf8)) ?? ""
        let k = key.lowercased()
        if current.split(separator: "\n").contains(where: { $0.lowercased().hasPrefix(k) }) { return }
        var text = current
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += "\(k) VitaIControl (installer)\n"
        try text.write(to: tokensURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokensURL.path)
    }
}

// MARK: - Views

struct ContentView: View {
    @EnvironmentObject var model: InstallerModel
    @ObservedObject private var lang = Lang.shared
    @State private var showLog = false

    var body: some View {
        content.id(lang.code)   /* rebuild every text when the language changes */
    }

    var content: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        page
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                footer
            }
        }
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("VitaIControl").font(.title2.bold()).padding(.bottom, 12)
            ForEach(model.visibleSteps) { s in
                Button {
                    model.step = s
                } label: {
                    HStack {
                        Image(systemName: done(s) ? "checkmark.circle.fill" : s.icon)
                            .foregroundColor(done(s) ? .green : .accentColor)
                            .frame(width: 22)
                        Text(s.title)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .background(model.step == s ? Color.accentColor.opacity(0.15) : Color.clear)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if model.virtualMode {
                Label(L("Sans carte (Mac)", "No board (Mac)"), systemImage: "desktopcomputer").font(.caption).foregroundColor(.secondary)
                    .padding(.bottom, 6)
            } else if model.chip != .unknown {
                Label(model.chip.title, systemImage: "cpu").font(.caption).foregroundColor(.secondary)
                    .padding(.bottom, 6)
            }
            Picker("", selection: $lang.en) {
                Text("Français").tag(false)
                Text("English").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(16)
        .frame(width: 190)
    }

    func done(_ s: Step) -> Bool {
        switch s {
        case .board: return model.chip == .esp32s3 || model.chip == .esp32
        case .mac: return model.vpadStatus == .running || model.vpadStatus == .airVita
        case .program: return model.programmed
        case .vita: return model.vitaDone
        default: return false
        }
    }

    @ViewBuilder var page: some View {
        switch model.step {
        case .welcome: WelcomePage()
        case .mac: VirtualPadPage()
        case .board: BoardPage()
        case .bluetooth: BluetoothPage()
        case .wifi: WifiPage()
        case .program: ProgramPage()
        case .vita: VitaPage()
        case .done: DonePage()
        }
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.busyText).foregroundColor(.secondary)
                    if let p = model.progress {
                        ProgressView(value: p).frame(width: 160)
                    }
                }
            }
            if let e = model.errorText {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup(L("Détails", "Details"), isExpanded: $showLog) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(model.log.enumerated()), id: \.offset) { i, line in
                                Text(line).font(.system(.caption, design: .monospaced)).id(i)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }
                    .frame(height: 110)
                    .onChange(of: model.log.count) { n in proxy.scrollTo(n - 1) }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
    }
}

struct NextButton: View {
    @EnvironmentObject var model: InstallerModel
    let to: Step
    var body: some View {
        Button(L("Continuer", "Continue")) { model.step = to }
            .keyboardShortcut(.defaultAction)
            .disabled(model.busy)
    }
}

/// a GroupBox with the usual padding
struct Box<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 8) { content }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
        }
    }
}

struct WelcomePage: View {
    @EnvironmentObject var model: InstallerModel

    var body: some View {
        LT("Bienvenue !", "Welcome!").font(.largeTitle.bold())
        Box(title: L("Comment la Vita devient une manette", "How the Vita becomes a controller")) {
            Picker("", selection: $model.virtualMode) {
                Text(L("Avec une carte ESP32 : manette filaire ou Bluetooth pour Mac, iPad, iPhone, Android", "With an ESP32 board: wired or Bluetooth controller for Mac, iPad, iPhone, Android")).tag(false)
                Text(L("Sans carte : ce Mac sert lui-même de manette (manette virtuelle)", "Without a board: this Mac itself is the controller (virtual controller)")).tag(true)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            LT("Sans carte, la manette ne sert qu'aux jeux **de ce Mac** (autorisation *Virtual HID* d'Apple, comme dans AirVita). Pour un iPad, un iPhone ou Android, il faut une carte.", "Without a board, the controller only works for the games **of this Mac** (Apple's *Virtual HID* authorization, as in AirVita). For an iPad, iPhone or Android, a board is needed.")
                .font(.caption).foregroundColor(.secondary)
        }
        if model.virtualMode {
            Box(title: L("Ce qu'il te faut", "What you need")) {
                LT("• Une PS Vita modifiée avec **VitaShell** : l'assistant y installe l'application **VitaIControl** par le Wi-Fi.", "• A modded PS Vita with **VitaShell**: the installer puts the **VitaIControl** app on it over Wi-Fi.")
                LT("• La Vita et ce Mac sur le **même Wi-Fi**.", "• The Vita and this Mac on the **same Wi-Fi**.")
            }
            NextButton(to: .mac)
        } else {
            boardWelcome
        }
    }

    @ViewBuilder var boardWelcome: some View {
        LT("Cet assistant programme une petite carte **ESP32** pour que ta **PS Vita** devienne une manette pour ton Mac, ton iPad ou ton iPhone. La Vita envoie ses touches à la carte par le Wi-Fi ; la carte se fait passer pour une manette :",
           "This installer programs a small **ESP32** board so that your **PS Vita** becomes a controller for your Mac, iPad or iPhone. The Vita sends its buttons to the board over Wi-Fi; the board pretends to be a controller:")
            .fixedSize(horizontal: false, vertical: true)
        Box(title: L("Deux cartes possibles", "Two possible boards")) {
            LT("• **ESP32-S3** : manette **PS4 filaire** (branchée en USB au Mac, à l'iPad ou à l'iPhone) et manette **Xbox sans fil** (Bluetooth LE).", "• **ESP32-S3**: **wired PS4** controller (plugged by USB into the Mac, iPad or iPhone) and **wireless Xbox** controller (Bluetooth LE).")
            LT("• **ESP32 classique** : manette **PS4 sans fil** (Bluetooth classique). Pas de mode filaire.", "• **Classic ESP32**: **wireless PS4** controller (classic Bluetooth). No wired mode.")
            LT("L'assistant reconnaît la carte branchée et y écrit le bon programme.", "The installer recognizes the plugged-in board and writes the right firmware into it.")
                .foregroundColor(.secondary)
        }
        Box(title: L("Ce qu'il te faut", "What you need")) {
            LT("• La carte et un câble USB **de données** (pas seulement de charge).", "• The board and a USB **data** cable (not a charge-only one).")
            LT("• Une PS Vita modifiée avec **VitaShell** : l'assistant y installe l'application **VitaIControl** par le Wi-Fi.", "• A modded PS Vita with **VitaShell**: the installer puts the **VitaIControl** app on it over Wi-Fi.")
        }
        NextButton(to: .board)
    }
}

struct VirtualPadPage: View {
    @EnvironmentObject var model: InstallerModel

    var body: some View {
        LT("Manette virtuelle du Mac", "The Mac's virtual controller").font(.largeTitle.bold())
        LT("Sans carte : la Vita envoie ses touches au Mac par le Wi-Fi, et le Mac crée une **manette PS4 virtuelle** que ses jeux voient comme une vraie. C'est le programme **AirVita Pad** d'AirVita, autorisé par Apple (*Virtual HID*) : il marche avec la sécurité du Mac activée.", "Without a board: the Vita sends its buttons to the Mac over Wi-Fi, and the Mac creates a **virtual PS4 controller** that its games see as a real one. It is AirVita's **AirVita Pad** program, authorized by Apple (*Virtual HID*): it works with the Mac's security on.")
            .fixedSize(horizontal: false, vertical: true)
        Box(title: L("Bon à savoir", "Good to know")) {
            LT("• Seulement pour les jeux **de ce Mac**. Pour un iPad, un iPhone ou Android : une carte ESP32 (retour à Bienvenue).", "• Only for the games **of this Mac**. For an iPad, iPhone or Android: an ESP32 board (back to Welcome).")
            LT("• La Vita trouve le Mac toute seule sur le Wi-Fi, sous le nom « \(Host.current().localizedName ?? "Mac") (Mac) ». Si une carte répond aussi, la Vita choisit la carte.", "• The Vita finds the Mac by itself on the Wi-Fi, as \"\(Host.current().localizedName ?? "Mac") (Mac)\". If a board answers too, the Vita picks the board.")
            LT("• Le Mac n'accepte que les Vita autorisées : l'étape **PS Vita** autorise la tienne (liste partagée avec AirVita).", "• The Mac only accepts approved Vitas: the **PS Vita** step approves yours (list shared with AirVita).")
        }
        .fixedSize(horizontal: false, vertical: true)
        Box(title: L("Installation", "Installation")) {
            statusLabel
            HStack {
                Button(model.vpadStatus == .running ? L("Réinstaller", "Reinstall") : L("Installer la manette virtuelle", "Install the virtual controller")) { model.installVirtualPad() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || model.vpadStatus == .airVita || model.vpadStatus == .missing)
                Button(L("Retirer", "Remove")) { model.removeVirtualPad() }
                    .disabled(model.busy || !FileManager.default.fileExists(atPath: model.vpadPlist.path))
                Button(L("Actualiser", "Refresh")) { Task { await model.refreshVirtualPad() } }
                    .disabled(model.busy)
            }
            LT("Elle démarre avec la session du Mac et reste discrète (aucune icône). Journal : ~/Library/Logs/VitaIControl/virtual-controller.log", "It starts with the Mac session and stays out of the way (no icon). Log: ~/Library/Logs/VitaIControl/virtual-controller.log")
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        NextButton(to: .vita)
            .task { await model.refreshVirtualPad() }
    }

    @ViewBuilder var statusLabel: some View {
        switch model.vpadStatus {
        case .unknown:
            LT("…", "…").foregroundColor(.secondary)
        case .missing:
            Label(L("Cette version de l'assistant ne contient pas AirVita Pad.app : recompile-la avec make_release.sh (connexion Internet nécessaire).", "This version of the installer does not contain AirVita Pad.app: rebuild it with make_release.sh (Internet connection needed)."), systemImage: "exclamationmark.triangle")
                .foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
        case .notInstalled:
            Label(L("Pas encore installée", "Not installed yet"), systemImage: "circle").foregroundColor(.secondary)
        case .running:
            Label(L("Installée et prête", "Installed and ready"), systemImage: "checkmark.circle.fill").foregroundColor(.green)
        case .airVita:
            Label(L("L'agent AirVita fait déjà tourner la manette virtuelle : rien à installer, VitaIControl s'en sert.", "AirVita's agent already runs the virtual controller: nothing to install, VitaIControl uses it."), systemImage: "checkmark.circle.fill")
                .foregroundColor(.green).fixedSize(horizontal: false, vertical: true)
        case .refused:
            Label(L("macOS refuse la manette virtuelle (autorisation d'Apple absente ou abîmée)", "macOS refuses the virtual controller (Apple's authorization missing or damaged)"), systemImage: "xmark.octagon.fill")
                .foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
        case .stopped(let why):
            Label(L("Installée mais \(why)", "Installed but \(why)"), systemImage: "exclamationmark.triangle").foregroundColor(.orange)
        }
    }
}

struct BoardPage: View {
    @EnvironmentObject var model: InstallerModel

    var body: some View {
        LT("La carte", "The board").font(.largeTitle.bold())
        Box(title: L("1. Brancher la carte au Mac", "1. Plug the board into the Mac")) {
            LT("**ESP32 classique** : sa prise USB, c'est tout. **ESP32-S3 à deux prises** (DevKitC) : la prise **UART** (ou COM). **ESP32-S3 à une seule prise** (S3-Zero, Mini, XIAO…) : maintiens **BOOT** en la branchant, puis relâche.", "**Classic ESP32**: its USB port, that's all. **Two-port ESP32-S3** (DevKitC): the **UART** (or COM) port. **Single-port ESP32-S3** (S3-Zero, Mini, XIAO…): hold **BOOT** while plugging it in, then release.")
            HStack {
                Picker(L("Port :", "Port:"), selection: $model.port) {
                    if model.ports.isEmpty { LT("aucune carte trouvée", "no board found").tag("") }
                    ForEach(model.ports, id: \.self) { Text($0.replacingOccurrences(of: "/dev/cu.", with: "")).tag($0) }
                }
                .frame(maxWidth: 360)
                Button(L("Actualiser", "Refresh")) { model.refreshPorts() }
            }
            LT("Aucun port ? Certaines cartes (puce CH340, CP2102) demandent un pilote sur les anciens macOS ; essaie aussi un autre câble.", "No port? Some boards (CH340, CP2102 chip) need a driver on older macOS; also try another cable.")
                .font(.caption).foregroundColor(.secondary)
        }
        Box(title: L("2. Reconnaître la carte", "2. Recognize the board")) {
            HStack {
                Button(L("Détecter la carte", "Detect the board")) { model.detectChip() }
                    .controlSize(.large)
                    .disabled(model.busy || model.port.isEmpty)
                Label(model.chip.title, systemImage: model.chip == .esp32s3 || model.chip == .esp32 ? "checkmark.circle.fill" : "questionmark.circle")
                    .foregroundColor(model.chip == .esp32s3 || model.chip == .esp32 ? .green : .secondary)
            }
            if !model.chipDetails.isEmpty {
                Text(model.chipDetails).font(.caption).foregroundColor(.secondary)
            }
            LT(model.chip.summary, model.chip.summary)
                .fixedSize(horizontal: false, vertical: true)
            if model.chip != .unknown && model.chip != .other && !model.firmwareAvailable(for: model.chip) {
                Label(L("Cette version de l'assistant ne contient pas le programme pour cette carte.", "This version of the installer does not contain the firmware for this board."),
                      systemImage: "exclamationmark.triangle").foregroundColor(.orange)
            }
        }
        NextButton(to: .bluetooth)
            .onAppear { model.refreshPorts() }
    }
}

struct BluetoothPage: View {
    @EnvironmentObject var model: InstallerModel

    var body: some View {
        LT("Manette sans fil (Bluetooth)", "Wireless controller (Bluetooth)").font(.largeTitle.bold())
        Box(title: L("Bluetooth", "Bluetooth")) {
            Toggle(L("Activer la manette Bluetooth", "Enable the Bluetooth controller"), isOn: $model.bluetooth)
            switch model.chip {
            case .esp32:
                LT("La carte sera vue comme une **manette PS4 sans fil** (DualShock 4).", "The board will be seen as a **wireless PS4 controller** (DualShock 4).")
            case .esp32s3:
                Picker(L("Manette sans fil :", "Wireless controller:"), selection: $model.s3Profile) {
                    Text(L("Xbox (conseillé)", "Xbox (advised)")).tag(0)
                    Text(L("PS4 (expérimental)", "PS4 (experimental)")).tag(1)
                    Text(L("PS5 (expérimental)", "PS5 (experimental)")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 480)
                .disabled(!model.bluetooth)
                if model.s3Profile == 1 {
                    LT("La carte se présente en Bluetooth LE avec l'identité d'une **manette PS4** (DualShock 4). Une vraie manette PS4 n'utilise que le Bluetooth classique : il est possible que le Mac, l'iPad ou l'iPhone ne la reconnaisse pas comme manette. Si c'est le cas, repasse en Xbox ou prends un ESP32 classique.", "The board shows up over Bluetooth LE with the identity of a **PS4 controller** (DualShock 4). A real PS4 controller only uses classic Bluetooth: the Mac, iPad or iPhone may not recognize it as a controller. If so, go back to Xbox or use a classic ESP32.")
                        .font(.caption).foregroundColor(.orange)
                } else if model.s3Profile == 2 {
                    LT("La carte se présente en Bluetooth LE avec l'identité d'une **manette PS5** (DualSense). Une vraie DualSense n'utilise que le Bluetooth classique : il est possible que le Mac, l'iPad ou l'iPhone ne la reconnaisse pas comme manette. Si c'est le cas, repasse en Xbox ou prends un ESP32 classique.", "The board shows up over Bluetooth LE with the identity of a **PS5 controller** (DualSense). A real DualSense only uses classic Bluetooth: the Mac, iPad or iPhone may not recognize it as a controller. If so, go back to Xbox or use a classic ESP32.")
                        .font(.caption).foregroundColor(.orange)
                } else {
                    LT("La carte sera vue comme une **manette Xbox sans fil** (Bluetooth LE). Expérimental aussi sur Mac, iPad et iPhone : Apple filtre les manettes Bluetooth LE qu'il ne connaît pas.", "The board will be seen as a **wireless Xbox controller** (Bluetooth LE). Experimental too on Mac, iPad and iPhone: Apple filters the Bluetooth LE controllers it does not know.")
                        .font(.caption).foregroundColor(.orange)
                }
                LT("La prise USB reste une manette PS4 filaire ; le Bluetooth ne démarre que si la carte n'est pas branchée à un appareil en USB.", "The USB port stays a wired PS4 controller; Bluetooth only starts when the board is not plugged into a device by USB.")
                    .font(.caption).foregroundColor(.secondary)
            default:
                LT("Détecte d'abord la carte (étape Carte) : le type de manette sans fil en dépend.", "Detect the board first (Board step): the kind of wireless controller depends on it.")
                    .foregroundColor(.secondary)
            }
            HStack {
                LT("Nom Bluetooth :", "Bluetooth name:")
                TextField(model.defaultBluetoothName, text: $model.bluetoothName)
                    .textFieldStyle(.roundedBorder).frame(width: 260)
                    .disabled(!model.bluetooth)
            }
            LT("Laisse le nom vide pour garder celui d'une vraie manette (conseillé : certains jeux s'y fient).", "Leave the name empty to keep the one of a real controller (advised: some games rely on it).")
                .font(.caption).foregroundColor(.secondary)
            Toggle(L("Oublier les appareils déjà appairés (et la Vita) à la prochaine programmation", "Forget the already paired devices (and the Vita) at the next programming"), isOn: $model.forgetPairings)
                .font(.caption)
        }
        Box(title: L("Appairer", "Pairing")) {
            LT("Après la programmation, la carte est visible dans **Réglages > Bluetooth** du Mac, de l'iPad ou de l'iPhone : touche son nom pour l'appairer. Elle se reconnecte ensuite toute seule.", "After programming, the board shows up in **Settings > Bluetooth** on the Mac, iPad or iPhone: tap its name to pair it. It reconnects by itself afterwards.")
            LT("Pour l'appairer à un autre appareil : maintiens **BOOT 10 secondes** sur la carte (elle oublie tout et redémarre).", "To pair it with another device: hold **BOOT for 10 seconds** on the board (it forgets everything and restarts).")
                .font(.caption).foregroundColor(.secondary)
            LT("Avec le Bluetooth activé, le Wi-Fi de la carte doit économiser l'énergie, ce qui peut ajouter un peu de latence en mode « rejoindre un Wi-Fi ». Le mode **point d'accès** n'a pas ce défaut.", "With Bluetooth on, the board's Wi-Fi has to save power, which can add a little latency in \"join a Wi-Fi\" mode. The **access point** mode does not have this drawback.")
                .font(.caption).foregroundColor(.secondary)
        }
        NextButton(to: .wifi)
    }
}

struct WifiPage: View {
    @EnvironmentObject var model: InstallerModel
    @State private var showPassword = false

    var body: some View {
        LT("Wi-Fi (liaison avec la Vita)", "Wi-Fi (link with the Vita)").font(.largeTitle.bold())
        Picker("", selection: $model.wifiMode) {
            Text(L("Rejoindre un Wi-Fi existant", "Join an existing Wi-Fi")).tag(WifiMode.join)
            Text(L("Créer un point d'accès", "Create an access point")).tag(WifiMode.accessPoint)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 460)

        if model.wifiMode == .join {
            LT("La carte se connecte à ta box, comme la Vita : la Vita garde Internet et la recopie AirPlay. Réseau **2,4 GHz** seulement.", "The board connects to your router, like the Vita: the Vita keeps the Internet and AirPlay mirroring. **2.4 GHz** network only.")
                .fixedSize(horizontal: false, vertical: true)
            Box(title: L("Wi-Fi à rejoindre", "Wi-Fi to join")) {
                HStack {
                    LT("Réseaux autour du Mac", "Networks around the Mac").bold()
                    Spacer()
                    if model.wifiScanning { ProgressView().controlSize(.small) }
                    Button(L("Rechercher", "Search")) { model.scanWifi() }
                        .disabled(model.wifiScanning)
                }
                if !model.wifiNetworks.isEmpty {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(model.wifiNetworks.prefix(12)) { net in
                                WifiRow(net: net, selected: net.ssid == model.staSSID) {
                                    if model.staSSID != net.ssid { model.staPassword = "" }
                                    model.staSSID = net.ssid
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 170)
                }
                if let msg = model.wifiMessage {
                    Text(msg).font(.caption).foregroundColor(.orange)
                }
                HStack {
                    TextField(L("nom du Wi-Fi", "Wi-Fi name"), text: $model.staSSID)
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                    PasswordField(text: $model.staPassword, show: $showPassword)
                        .frame(width: 250)
                        .disabled(model.staOpen)
                    Button(L("Mot de passe du Mac", "Mac's password")) { model.fillWifiPassword() }
                        .disabled(model.busy || model.staSSID.isEmpty)
                }
                if let net = model.wifiNetworks.first(where: { $0.ssid == model.staSSID }), !net.has24GHz {
                    Label(L("« \(net.ssid) » n'est visible qu'en 5 GHz : la carte (comme la Vita) ne s'y connectera pas.", "\"\(net.ssid)\" is only visible on 5 GHz: the board (like the Vita) will not connect to it."),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundColor(.orange)
                }
                Toggle(L("Réseau sans mot de passe", "Network without a password"), isOn: $model.staOpen).font(.caption)
                LT("Box Wi-Fi 7 (Freebox Ultra…) : si la carte refuse le mot de passe, désactive le Wi-Fi 7 (802.11be) dans la box.", "Wi-Fi 7 router (Freebox Ultra…): if the board refuses the password, turn Wi-Fi 7 (802.11be) off in the router.")
                    .font(.caption).foregroundColor(.secondary)
            }
        } else {
            LT("La carte crée son propre Wi-Fi et la Vita s'y connecte directement : pas besoin de box, latence la plus faible. La Vita n'a alors plus Internet ni la recopie AirPlay.", "The board creates its own Wi-Fi and the Vita connects to it directly: no router needed, lowest latency. The Vita then has no Internet and no AirPlay mirroring.")
                .fixedSize(horizontal: false, vertical: true)
            Box(title: L("Point d'accès de la carte", "The board's access point")) {
                HStack {
                    LT("Nom :", "Name:").frame(width: 110, alignment: .leading)
                    TextField("VitaIControl", text: $model.apSSID)
                        .textFieldStyle(.roundedBorder).frame(width: 240)
                }
                HStack {
                    LT("Mot de passe :", "Password:").frame(width: 110, alignment: .leading)
                    PasswordField(text: $model.apPassword, show: $showPassword).frame(width: 240)
                    Button(L("Nouveau", "New")) { model.apPassword = InstallerModel.randomPassword() }
                }
                HStack {
                    LT("Canal :", "Channel:").frame(width: 110, alignment: .leading)
                    Picker("", selection: $model.apChannel) {
                        ForEach(1...13, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .labelsHidden().frame(width: 80)
                    LT("1, 6 ou 11 conseillés", "1, 6 or 11 advised").font(.caption).foregroundColor(.secondary)
                }
                LT("Mot de passe vide = réseau ouvert (déconseillé). Sinon 8 caractères au moins.", "Empty password = open network (not advised). Otherwise 8 characters at least.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        Box(title: L("Nom de la carte", "Board name")) {
            HStack {
                LT("Nom affiché sur la Vita :", "Name shown on the Vita:")
                TextField("VitaIControl", text: $model.padName)
                    .textFieldStyle(.roundedBorder).frame(width: 220)
            }
            LT("Les mots de passe sont écrits dans la carte ; celui du Wi-Fi à rejoindre n'est pas gardé sur le Mac.", "The passwords are written into the board; the one of the Wi-Fi to join is not kept on the Mac.")
                .font(.caption).foregroundColor(.secondary)
        }
        NextButton(to: .program)
            .onAppear { if model.wifiMode == .join && model.wifiNetworks.isEmpty { model.scanWifi() } }
    }
}

struct PasswordField: View {
    @Binding var text: String
    @Binding var show: Bool
    var body: some View {
        HStack(spacing: 4) {
            if show {
                TextField(L("mot de passe", "password"), text: $text).textFieldStyle(.roundedBorder)
            } else {
                SecureField(L("mot de passe", "password"), text: $text).textFieldStyle(.roundedBorder)
            }
            Button { show.toggle() } label: { Image(systemName: show ? "eye.slash" : "eye") }
                .buttonStyle(.borderless)
        }
    }
}

struct WifiRow: View {
    let net: WifiNetwork
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(selected ? .accentColor : .secondary)
                Image(systemName: "wifi", variableValue: Double(net.bars) / 3.0)
                    .foregroundColor(net.has24GHz ? .primary : .secondary)
                Text(net.ssid)
                    .foregroundColor(net.has24GHz ? .primary : .secondary)
                if net.current {
                    LT("ce Mac", "this Mac").font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                }
                Spacer()
                Text(net.has24GHz ? L("2,4 GHz", "2.4 GHz") : L("5 GHz seulement", "5 GHz only"))
                    .font(.caption).foregroundColor(net.has24GHz ? .secondary : .orange)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.12) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ProgramPage: View {
    @EnvironmentObject var model: InstallerModel

    var summary: [String] {
        var s: [String] = []
        s.append(L("Carte : \(model.chip.title)", "Board: \(model.chip.title)"))
        if model.chip == .esp32s3 { s.append(L("Filaire : manette PS4 (prise USB native)", "Wired: PS4 controller (native USB port)")) }
        if model.bluetooth {
            let kind = model.bluetoothKind
            s.append(L("Bluetooth : \(kind), « \(model.effectiveBluetoothName) »", "Bluetooth: \(kind), \"\(model.effectiveBluetoothName)\""))
        } else {
            s.append(L("Bluetooth : éteint", "Bluetooth: off"))
        }
        s.append(model.wifiMode == .join ? L("Wi-Fi : rejoint « \(model.staSSID) »", "Wi-Fi: joins \"\(model.staSSID)\"")
                                         : L("Wi-Fi : point d'accès « \(model.apSSID) », canal \(model.apChannel)", "Wi-Fi: access point \"\(model.apSSID)\", channel \(model.apChannel)"))
        return s
    }

    var body: some View {
        LT("Programmer la carte", "Program the board").font(.largeTitle.bold())
        Box(title: L("Ce qui sera écrit", "What will be written")) {
            ForEach(summary, id: \.self) { Text("• " + $0) }
            if model.forgetPairings {
                Label(L("Les appairages (Vita, Bluetooth) seront oubliés", "The pairings (Vita, Bluetooth) will be forgotten"), systemImage: "exclamationmark.triangle")
                    .foregroundColor(.orange)
            }
        }
        HStack(spacing: 12) {
            Button(L("Programmer la carte", "Program the board")) { model.program(full: true) }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || !(model.chip == .esp32s3 || model.chip == .esp32))
            Button(L("Changer seulement les réglages", "Change the settings only")) { model.program(full: false) }
                .disabled(model.busy || !(model.chip == .esp32s3 || model.chip == .esp32))
        }
        LT("« Changer seulement les réglages » garde le programme et les appairages : pratique pour changer de Wi-Fi ou de nom.", "\"Change the settings only\" keeps the firmware and the pairings: handy to change the Wi-Fi or the name.")
            .font(.caption).foregroundColor(.secondary)

        Box(title: L("Ensuite", "Then")) {
            if model.chip == .esp32s3 {
                LT("**Filaire** : débranche la carte et branche sa prise **USB native** (DevKitC : la prise « USB » ; carte à une prise : la même, sans BOOT) au Mac, à l'iPad ou à l'iPhone. Il voit une « Wireless Controller » (manette PS4).", "**Wired**: unplug the board and plug its **native USB** port (DevKitC: the \"USB\" port; single-port board: the same one, without BOOT) into the Mac, iPad or iPhone. It sees a \"Wireless Controller\" (PS4 controller).")
                LT("Voyant : rouge = pas de Wi-Fi · orange = point d'accès sans la Vita · violet = aucun appareil ne voit la manette · bleu = prête · vert = la Vita joue.", "LED: red = no Wi-Fi · orange = access point without the Vita · purple = no device sees the controller · blue = ready · green = the Vita is playing.")
                    .font(.caption).foregroundColor(.secondary)
            } else if model.chip == .esp32 {
                LT("**Sans fil** : la carte peut rester branchée sur n'importe quel chargeur USB. Appaire « \(model.effectiveBluetoothName) » dans les réglages Bluetooth du Mac, de l'iPad ou de l'iPhone.", "**Wireless**: the board can stay plugged into any USB charger. Pair \"\(model.effectiveBluetoothName)\" in the Bluetooth settings of the Mac, iPad or iPhone.")
                LT("Voyant bleu : clignote vite = pas de Wi-Fi · lentement = pas d'appareil Bluetooth · éclair bref = connectée, en attente de la Vita · fixe = la Vita joue.", "Blue LED: fast blink = no Wi-Fi · slow = no Bluetooth device · short flash = connected, waiting for the Vita · steady = the Vita is playing.")
                    .font(.caption).foregroundColor(.secondary)
            }
            HStack {
                Button(L("Journal de la carte", "Board log")) { model.readBoardLog() }
                    .disabled(model.busy || model.port.isEmpty)
                Button(L("Chercher la carte sur le Wi-Fi", "Look for the board on the Wi-Fi")) { model.findBoardOnNetwork() }
                    .disabled(model.busy)
                if let found = model.boardFound {
                    Label(found, systemImage: "checkmark.circle.fill").foregroundColor(.green)
                }
            }
            if let status = model.boardStatus {
                Text(status).font(.callout)
            }
        }
        NextButton(to: .vita)
    }
}

struct VitaPage: View {
    @EnvironmentObject var model: InstallerModel

    var body: some View {
        LT("Installer sur la PS Vita", "Install on the PS Vita").font(.largeTitle.bold())
        (model.virtualMode
            ? LT("L'assistant envoie l'application **VitaIControl** à la Vita et autorise la Vita sur la manette virtuelle de ce Mac. Il passe par le serveur FTP de **VitaShell**, sur le même Wi-Fi que ce Mac.", "The installer sends the **VitaIControl** app to the Vita and approves the Vita on this Mac's virtual controller. It goes through **VitaShell**'s FTP server, on the same Wi-Fi as this Mac.")
            : LT("L'assistant envoie l'application **VitaIControl** à la Vita et la règle pour ta carte. Il passe par le serveur FTP de **VitaShell**, sur le même Wi-Fi que ce Mac.", "The installer sends the **VitaIControl** app to the Vita and sets it up for your board. It goes through **VitaShell**'s FTP server, on the same Wi-Fi as this Mac."))
            .fixedSize(horizontal: false, vertical: true)
        if !model.virtualMode && model.wifiMode == .accessPoint {
            Label(L("Ta carte est en point d'accès : fais cette étape **avant** de connecter la Vita au Wi-Fi de la carte (la Vita et ce Mac doivent être sur ta box pour le FTP).", "Your board is in access point mode: do this step **before** connecting the Vita to the board's Wi-Fi (the Vita and this Mac must be on your router for FTP)."),
                  systemImage: "info.circle")
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !model.vitaAppAvailable {
            Label(L("Cette version de l'assistant ne contient pas l'application Vita : recompile-la avec make_release.sh (VitaSDK nécessaire). Les réglages peuvent quand même être envoyés.", "This version of the installer does not contain the Vita app: rebuild it with make_release.sh (VitaSDK needed). The settings can still be sent."),
                  systemImage: "exclamationmark.triangle")
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        Box(title: L("1. Sur la Vita", "1. On the Vita")) {
            LT("• Ouvre **VitaShell** et appuie sur **SELECT** : une fenêtre « FTP » affiche une adresse (par exemple 192.168.1.23:1337).", "• Open **VitaShell** and press **SELECT**: an \"FTP\" window shows an address (for example 192.168.1.23:1337).")
            LT("• Laisse cette fenêtre ouverte et la Vita allumée pendant l'installation.", "• Leave this window open and the Vita on during the installation.")
        }
        Box(title: L("2. Trouver la Vita", "2. Find the Vita")) {
            HStack {
                Button(L("Rechercher automatiquement", "Search automatically")) { model.scanVita() }
                    .disabled(model.busy)
                if let p = model.scanProgress {
                    ProgressView(value: p).frame(width: 140)
                }
            }
            HStack {
                LT("ou adresse affichée par VitaShell :", "or address shown by VitaShell:")
                TextField("192.168.1.23", text: $model.vitaIP)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .onSubmit { Task { await model.checkVita() } }
                Button(L("Tester", "Test")) { Task { await model.checkVita() } }
                    .disabled(model.busy || model.vitaIP.isEmpty)
                if let ok = model.vitaReachable {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(ok ? .green : .red)
                }
            }
            if model.foundVitas.count > 1 {
                Picker(L("Plusieurs Vita trouvées :", "Several Vitas found:"), selection: $model.vitaIP) {
                    ForEach(model.foundVitas, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 320)
            }
        }
        Box(title: L("3. Installer", "3. Install")) {
            Toggle(L("Installer (ou mettre à jour) l'application VitaIControl", "Install (or update) the VitaIControl app"), isOn: $model.installVitaApp)
                .disabled(!model.vitaAppAvailable)
            Toggle(L("Régler aussi AirVita en manette Wi-Fi", "Also set AirVita to the Wi-Fi controller"), isOn: $model.alsoAirVita)
                .disabled(!model.airVitaPresent)
            if model.virtualMode {
                LT("La Vita trouvera ce Mac toute seule sur le Wi-Fi.", "The Vita will find this Mac by itself on the Wi-Fi.")
                    .font(.caption).foregroundColor(.secondary)
            } else if let ip = model.boardAddressForVita {
                LT("Adresse de la carte donnée à la Vita : **\(ip)**", "Board address given to the Vita: **\(ip)**")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                LT("La Vita cherchera la carte toute seule sur le Wi-Fi (« Chercher la carte sur le Wi-Fi » à l'étape Programmer donne son adresse fixe).", "The Vita will look for the board by itself on the Wi-Fi (\"Look for the board on the Wi-Fi\" at the Program step gives its fixed address).")
                    .font(.caption).foregroundColor(.secondary)
            }
            Button(model.vitaDone ? L("Réinstaller sur la Vita", "Reinstall on the Vita") : L("Installer sur la Vita", "Install on the Vita")) { model.installOnVita() }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || model.vitaIP.isEmpty)
        }
        if model.vitaDone {
            Label(L("C'est installé : ferme la fenêtre FTP de VitaShell.", "It is installed: close VitaShell's FTP window."), systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
        }
        NextButton(to: .done)
    }
}

struct DonePage: View {
    @EnvironmentObject var model: InstallerModel

    var body: some View {
        LT("Jouer !", "Play!").font(.largeTitle.bold())
        if model.virtualMode {
            Box(title: L("1. Le Wi-Fi de la Vita", "1. The Vita's Wi-Fi")) {
                LT("La Vita doit être sur le même Wi-Fi que ce Mac.", "The Vita must be on the same Wi-Fi as this Mac.")
            }
            Box(title: L("2. Le Mac", "2. The Mac")) {
                LT("La manette virtuelle tourne en arrière-plan (étape Manette virtuelle). Les jeux du Mac voient une manette PS4 dès que la Vita envoie ses touches.", "The virtual controller runs in the background (Virtual controller step). The Mac's games see a PS4 controller as soon as the Vita sends its buttons.")
            }
        } else {
            boardBoxes
        }
        Box(title: L("3. Sur la Vita", "3. On the Vita")) {
            LT("Lance **VitaIControl** : le voyant passe au vert quand la manette est trouvée et qu'un appareil la voit. Les touches de la Vita arrivent alors à l'appareil.", "Start **VitaIControl**: the light turns green once the controller is found and a device sees it. The Vita's buttons then reach the device.")
            LT("Pavé arrière : haut = L2 / R2, bas = L3 / R3 · boutons PS et pavé tactile à l'écran · SELECT + START 2 s pour quitter.", "Rear touchpad: top = L2 / R2, bottom = L3 / R3 · PS and touchpad buttons on screen · SELECT + START 2 s to quit.")
                .font(.caption).foregroundColor(.secondary)
            if !model.virtualMode {
                LT("La carte retient la **première Vita** qui lui parle. Pour en changer : maintiens **BOOT 3 secondes** sur la carte.", "The board remembers the **first Vita** that talks to it. To change: hold **BOOT for 3 seconds** on the board.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        Box(title: L("Soutenir le projet", "Support the project")) {
            LT("VitaIControl est gratuit. Si tu l'apprécies, tu peux soutenir son développement en offrant un café.", "VitaIControl is free. If you like it, you can support its development with a coffee.")
            Link(L("☕ Offrir un café (buymeacoffee.com/hide1983)", "☕ Buy me a coffee (buymeacoffee.com/hide1983)"),
                 destination: URL(string: "https://buymeacoffee.com/hide1983")!)
        }
        Button(L("Quitter l'assistant", "Quit the installer")) { NSApp.terminate(nil) }
    }

    @ViewBuilder var boardBoxes: some View {
        Box(title: L("1. Le Wi-Fi de la Vita", "1. The Vita's Wi-Fi")) {
            if model.wifiMode == .accessPoint {
                LT("Sur la Vita : **Paramètres > Réseau > Paramètres Wi-Fi**, choisis « \(model.apSSID) » et tape le mot de passe **\(model.apPassword.isEmpty ? L("(aucun)", "(none)") : model.apPassword)**.", "On the Vita: **Settings > Network > Wi-Fi Settings**, choose \"\(model.apSSID)\" and type the password **\(model.apPassword.isEmpty ? L("(aucun)", "(none)") : model.apPassword)**.")
                    .textSelection(.enabled)
            } else {
                LT("La Vita doit être sur le même Wi-Fi que la carte : « \(model.staSSID) ».", "The Vita must be on the same Wi-Fi as the board: \"\(model.staSSID)\".")
            }
        }
        Box(title: L("2. La carte", "2. The board")) {
            switch model.chip {
            case .esp32:
                LT("Alimente la carte (n'importe quel chargeur USB), puis appaire « \(model.effectiveBluetoothName) » dans les **Réglages > Bluetooth** du Mac, de l'iPad ou de l'iPhone.", "Power the board (any USB charger), then pair \"\(model.effectiveBluetoothName)\" in the **Settings > Bluetooth** of the Mac, iPad or iPhone.")
            case .esp32s3:
                LT("**Filaire** : branche la prise USB native de la carte au Mac, à l'iPad ou à l'iPhone (manette PS4).", "**Wired**: plug the board's native USB port into the Mac, iPad or iPhone (PS4 controller).")
                if model.bluetooth {
                    LT("**Sans fil** : alimente la carte avec un chargeur, puis appaire « \(model.effectiveBluetoothName) » dans les réglages Bluetooth (\(model.bluetoothKind)).", "**Wireless**: power the board from a charger, then pair \"\(model.effectiveBluetoothName)\" in the Bluetooth settings (\(model.bluetoothKind)).")
                }
            default:
                LT("Programme d'abord la carte (étapes Carte à Programmer).", "Program the board first (Board to Program steps).")
            }
        }
    }
}

@main
struct VitaIControlInstallerApp: App {
    @StateObject private var model = InstallerModel()

    var body: some Scene {
        WindowGroup("VitaIControl") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 620)
        }
    }
}
