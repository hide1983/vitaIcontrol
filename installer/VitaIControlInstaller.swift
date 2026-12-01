// VitaIControl Installer - programme une carte ESP32 pour que la PS Vita
// devienne une manette (filaire ou sans fil) pour Mac, iPad et iPhone.
//
// Tout ce qu'il faut est dans l'application (Contents/Resources) :
//   firmware/vitaicontrol_s3.bin     ESP32-S3 : manette PS4 filaire (USB) + Xbox sans fil (Bluetooth LE)
//   firmware/vitaicontrol_esp32.bin  ESP32 classique : manette PS4 sans fil (Bluetooth classique)
//   esptool/                         l'outil qui écrit dans la carte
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

// MARK: - The Vita (VitaShell's FTP server), only to set AirVita to the Wi-Fi controller

enum VitaConfig {
    static let path = "ux0:/data/AirVita/config.txt"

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
    case welcome, board, bluetooth, wifi, program, vita
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .welcome: return L("Bienvenue", "Welcome")
        case .board: return L("Carte", "Board")
        case .bluetooth: return "Bluetooth"
        case .wifi: return "Wi-Fi"
        case .program: return L("Programmer", "Program")
        case .vita: return "PS Vita"
        }
    }
    var icon: String {
        switch self {
        case .welcome: return "hand.wave"
        case .board: return "cpu"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .wifi: return "wifi"
        case .program: return "square.and.arrow.down.on.square"
        case .vita: return "gamecontroller"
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

    let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")
    var esptool: URL { resources.appendingPathComponent("esptool/esptool") }
    func firmware(for chip: Chip) -> URL { resources.appendingPathComponent("firmware/" + chip.firmwareName) }
    var esptoolAvailable: Bool { FileManager.default.isExecutableFile(atPath: esptool.path) }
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

    /// AirVita: Wi-Fi controller, with the board's address (pad_ip)
    func configureVita(boardIP: String) {
        perform(L("Réglage d'AirVita sur la Vita", "Setting AirVita on the Vita")) {
            let ip = self.vitaIP.trimmingCharacters(in: .whitespaces)
            guard !ip.isEmpty else { throw InstallError(L("Indique l'adresse de la Vita (affichée par VitaShell après SELECT).", "Enter the Vita's address (shown by VitaShell after SELECT).")) }
            UserDefaults.standard.set(ip, forKey: "vitaIP")
            let url = "ftp://\(ip):1337/\(VitaConfig.path)"
            let get = await runProcess("/usr/bin/curl", ["-s", "--connect-timeout", "5", "-m", "20", url])
            let current = get.status == 0 ? get.output : ""
            var values = ["pad": "wifi"]
            if !boardIP.isEmpty { values["pad_ip"] = boardIP }
            let text = VitaConfig.update(current, with: values)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("config-\(UUID().uuidString).txt")
            try Data(text.utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let put = await runProcess("/usr/bin/curl", ["-s", "--connect-timeout", "5", "-m", "30", "--ftp-create-dirs", "-T", file.path, url])
            guard put.status == 0 else {
                throw InstallError(L("La Vita ne répond pas à \(ip) : ouvre VitaShell et appuie sur SELECT (serveur FTP), sur le même Wi-Fi que ce Mac.", "The Vita does not answer at \(ip): open VitaShell and press SELECT (FTP server), on the same Wi-Fi as this Mac."))
            }
            self.say(L("✔︎ AirVita réglé : manette Wi-Fi\(boardIP.isEmpty ? "" : ", carte à \(boardIP)"). Relance AirVita.", "✔︎ AirVita set: Wi-Fi controller\(boardIP.isEmpty ? "" : ", board at \(boardIP)"). Restart AirVita."))
        }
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
            ForEach(Step.allCases) { s in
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
            if model.chip != .unknown {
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
        case .program: return model.programmed
        default: return false
        }
    }

    @ViewBuilder var page: some View {
        switch model.step {
        case .welcome: WelcomePage()
        case .board: BoardPage()
        case .bluetooth: BluetoothPage()
        case .wifi: WifiPage()
        case .program: ProgramPage()
        case .vita: VitaPage()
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
    var body: some View {
        LT("Bienvenue !", "Welcome!").font(.largeTitle.bold())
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
            LT("• Sur la Vita : **AirVita** réglé sur la manette Wi-Fi (`pad=wifi`), comme pour l'adaptateur AirVita Pad.", "• On the Vita: **AirVita** set to the Wi-Fi controller (`pad=wifi`), as for the AirVita Pad adapter.")
        }
        NextButton(to: .board)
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
    @State private var boardIP = ""

    var body: some View {
        LT("La PS Vita", "The PS Vita").font(.largeTitle.bold())
        Box(title: L("1. Le Wi-Fi de la Vita", "1. The Vita's Wi-Fi")) {
            if model.wifiMode == .accessPoint {
                LT("Sur la Vita : **Paramètres > Réseau > Paramètres Wi-Fi**, choisis « \(model.apSSID) » et tape le mot de passe du point d'accès.", "On the Vita: **Settings > Network > Wi-Fi Settings**, choose \"\(model.apSSID)\" and type the access point password.")
                LT("La carte a l'adresse **192.168.4.1** sur ce réseau.", "The board has the address **192.168.4.1** on this network.")
                    .foregroundColor(.secondary)
            } else {
                LT("La Vita doit être sur le même Wi-Fi que la carte (« \(model.staSSID) »).", "The Vita must be on the same Wi-Fi as the board (\"\(model.staSSID)\").")
            }
        }
        Box(title: L("2. AirVita en manette Wi-Fi", "2. AirVita as a Wi-Fi controller")) {
            LT("La carte parle le même langage que l'adaptateur **AirVita Pad** : dans AirVita, la manette doit être en **Wi-Fi** (`pad=wifi` dans `ux0:data/AirVita/config.txt`). AirVita trouve la carte tout seul ; sinon, donne son adresse (`pad_ip=`).", "The board speaks the same language as the **AirVita Pad** adapter: in AirVita, the controller must be set to **Wi-Fi** (`pad=wifi` in `ux0:data/AirVita/config.txt`). AirVita finds the board by itself; otherwise, give it its address (`pad_ip=`).")
            LT("L'assistant peut le régler pour toi : ouvre **VitaShell** sur la Vita et appuie sur **SELECT** (serveur FTP), sur le même Wi-Fi que ce Mac.", "The installer can set it for you: open **VitaShell** on the Vita and press **SELECT** (FTP server), on the same Wi-Fi as this Mac.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                LT("Adresse de la Vita :", "Vita's address:")
                TextField("192.168.1.20", text: $model.vitaIP).textFieldStyle(.roundedBorder).frame(width: 150)
                LT("Adresse de la carte :", "Board's address:")
                TextField(L("automatique", "automatic"), text: $boardIP).textFieldStyle(.roundedBorder).frame(width: 130)
            }
            Button(L("Régler AirVita sur la Vita", "Set AirVita on the Vita")) { model.configureVita(boardIP: boardIP.trimmingCharacters(in: .whitespaces)) }
                .disabled(model.busy)
            if model.wifiMode == .accessPoint {
                LT("En mode point d'accès, le Mac n'est pas sur le Wi-Fi de la carte : règle la Vita **avant** de la connecter au point d'accès (adresse de la carte : 192.168.4.1).", "In access point mode, the Mac is not on the board's Wi-Fi: set the Vita **before** connecting it to the access point (board address: 192.168.4.1).")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        Box(title: L("3. Jouer", "3. Play")) {
            LT("Lance AirVita : la tuile de la manette Wi-Fi passe au vert quand la carte est trouvée. Les touches de la Vita arrivent au Mac, à l'iPad ou à l'iPhone.", "Start AirVita: the Wi-Fi controller tile turns green once the board is found. The Vita's buttons reach the Mac, iPad or iPhone.")
            LT("La carte retient la **première Vita** qui lui parle. Pour en changer : maintiens **BOOT 3 secondes**.", "The board remembers the **first Vita** that talks to it. To change: hold **BOOT for 3 seconds**.")
                .font(.caption).foregroundColor(.secondary)
        }
        Button(L("Quitter l'assistant", "Quit the installer")) { NSApp.terminate(nil) }
            .onAppear { if boardIP.isEmpty && model.wifiMode == .accessPoint { boardIP = "192.168.4.1" } }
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
