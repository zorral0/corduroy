import CoreBluetooth
import SkiCore
import SwiftUI

/// Heart rate while a day is being recorded, wherever it comes from. Kept in its own file beside the recording, for the same reason: nothing gets lost.
@MainActor @Observable final class Pulse {
    static let shared = Pulse()

    enum Source { case strap, health }

    private(set) var latest: HeartReading?
    private(set) var readings: [HeartReading] = []
    let strap = Strap()
    @ObservationIgnored private var file: FileHandle?
    @ObservationIgnored private var strapSpoke = Date.distantPast
    @ObservationIgnored private var recording = false
    @ObservationIgnored private let place = URL.documentsDirectory.appending(path: "Recording heart.csv")

    private init() { strap.heard = { [weak self] rate in self?.add(HeartReading(time: Date.now.timeIntervalSince1970, rate: rate), from: .strap) } }

    /// Beats per minute, unless the last reading is too old to say anything about now.
    var now: Double? {
        guard let latest else { return nil }
        #if DEBUG
        if CommandLine.arguments.contains("--pulse") { return latest.rate }
        #endif
        return Date.now.timeIntervalSince1970 - latest.time < 20 ? latest.rate : nil
    }

    /// Call when a recording begins or carries on.
    func carryOn(anew: Bool) {
        if anew { readings = []; try? FileManager.default.removeItem(at: place) } else { load() }
        recording = true
        if !FileManager.default.fileExists(atPath: place.path) { try? Data().write(to: place, options: .completeFileProtectionUntilFirstUserAuthentication) }
        file = try? FileHandle(forWritingTo: place)
        _ = try? file?.seekToEnd()
        strap.connect()
        #if DEBUG
        if CommandLine.arguments.contains("--rehearse"), !CommandLine.arguments.contains("--now") { return }
        #endif
        let sport: Sport = [.snowboard, .splitboard].contains(Gear.chosen) ? .snowboard : .ski
        Task {
            await Health.shared.askForNew()
            guard recording else { return }
            await Health.shared.begin(sport, restored: !anew)
        }
    }

    /// What an earlier part of the day left behind.
    func load() { if readings.isEmpty { readings = HeartFile.read(place) } }

    func rest() {
        recording = false
        try? file?.close()
        file = nil
        Health.shared.pause()
    }

    /// Call once the readings are safely with the day, or to throw them away.
    func forget() {
        rest()
        (readings, latest) = ([], nil)
        strap.disconnect()
        try? FileManager.default.removeItem(at: place)
    }

    func add(_ r: HeartReading, from source: Source) {
        if source == .strap { strapSpoke = .now } else if strapSpoke.timeIntervalSinceNow > -10 { return }
        latest = r
        guard recording, r.time - (readings.last?.time ?? 0) >= 0.9 else { return }
        readings.append(r)
        try? file?.write(contentsOf: Data((HeartFile.line(r) + "\n").utf8))
    }

    #if DEBUG
    @ObservationIgnored private var made = 78.0
    /// A believable heart for a rehearsed day: up on the runs, settling on the lifts.
    func pretend(_ p: TrackPoint, going kind: Segment.Kind?) {
        let goal = (p.speed ?? 0) > 5.5 && kind != .lift ? 138 + (p.speed ?? 0) * 2.2 : 88
        made += (goal - made) * (goal > made ? 0.012 : 0.018)
        recording = true
        if file == nil, CommandLine.arguments.contains("--now") { return }
        add(HeartReading(time: p.time, rate: (made + sin(p.time / 7) * 2).rounded()), from: .strap)
    }
    #endif
}

/// Any Bluetooth heart rate strap or armband, or a sports watch that broadcasts its heart rate. They all speak the same language.
@MainActor @Observable final class Strap: NSObject {
    struct Found: Identifiable, Equatable { let id: UUID; var name: String }
    enum State { case idle, off, refused, looking, connecting, connected }

    private(set) var state = State.idle
    private(set) var found: [Found] = []
    /// The one you picked, which it goes back to by itself.
    private(set) var chosen: Found? {
        didSet {
            UserDefaults.standard.set(chosen?.id.uuidString, forKey: "strap")
            UserDefaults.standard.set(chosen?.name, forKey: "strapName")
        }
    }
    @ObservationIgnored var heard: ((Double) -> Void)?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    /// Kept while they're being looked at, or iOS forgets them.
    @ObservationIgnored private var seen: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var looks = false
    @ObservationIgnored private var wanted = false

    nonisolated private static let service = CBUUID(string: "180D")
    nonisolated private static let measurement = CBUUID(string: "2A37")

    override init() {
        super.init()
        if let id = UserDefaults.standard.string(forKey: "strap").flatMap(UUID.init), let name = UserDefaults.standard.string(forKey: "strapName") { chosen = Found(id: id, name: name) }
    }

    /// Making this is what asks for Bluetooth, so it waits until there's a reason.
    private func wake() { if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { act() } }

    func look() {
        (looks, found) = (true, [])
        wake()
    }

    func stopLooking() {
        looks = false
        central?.stopScan()
        if state == .looking { state = .idle }
    }

    func choose(_ f: Found) {
        stopLooking()
        disconnect()
        chosen = f
        connect()
    }

    /// Goes back to the one you picked. It may be switched off for now, and connects once it's on.
    func connect() {
        guard chosen != nil else { return }
        wanted = true
        wake()
    }

    func disconnect() {
        wanted = false
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        if state != .looking { state = .idle }
    }

    func forget() {
        disconnect()
        chosen = nil
    }

    private func act() {
        guard let central else { return }
        switch central.state {
        case .poweredOff: state = .off; return
        case .unauthorized, .unsupported: state = .refused; return
        case .poweredOn: break
        default: return
        }
        if looks {
            state = .looking
            // One that's already connected to the phone doesn't announce itself any more.
            for p in central.retrieveConnectedPeripherals(withServices: [Self.service]) { note(p, p.name) }
            central.scanForPeripherals(withServices: [Self.service])
        }
        if wanted, peripheral?.state != .connected, let id = chosen?.id {
            guard let p = seen[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
            peripheral = p
            p.delegate = self
            state = .connecting
            central.connect(p)
        }
    }

    private func note(_ p: CBPeripheral, _ name: String?) {
        seen[p.identifier] = p
        let f = Found(id: p.identifier, name: name ?? p.name ?? "Heart rate sensor")
        if let i = found.firstIndex(where: { $0.id == f.id }) { if name != nil { found[i] = f } } else { found.append(f) }
    }
}

extension Strap: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) { MainActor.assumeIsolated { act() } }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        MainActor.assumeIsolated { note(p, name) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([Self.service]) }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { MainActor.assumeIsolated { act() } }

    /// Out of reach, or its battery went. It comes back by itself.
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if wanted, p.identifier == chosen?.id { act() } }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] where s.uuid == Self.service { p.discoverCharacteristics([Self.measurement], for: s) }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] where c.uuid == Self.measurement { p.setNotifyValue(true, for: c) }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == Self.measurement, let data = c.value else { return }
        MainActor.assumeIsolated {
            if state != .connected { state = .connected }
            if let rate = HeartSensor.rate(data) { heard?(rate) }
        }
    }
}
