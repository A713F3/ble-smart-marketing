import CoreBluetooth
import Foundation

struct Reading: Encodable {
    let beacon: String
    let rssi: Double
    let packets: Int
}

private struct Report: Encodable {
    let device: String
    let readings: [Reading]
    let visible: [String] // ekranda "Sinyal yok" yazmayan beacon'lar
}

struct Coupon: Decodable, Identifiable, Equatable {
    let code: String
    let storeName: String
    let offer: String
    let created: Double
    var id: String { code }
}

/// Sunucunun her ölçüme verdiği cevap.
struct ServerState: Decodable {
    let zoneName: String?
    let position: Double?
    let dwell: Double
    let dwellNeeded: Double
    let couponStatus: String // waiting, given veya cooldown
    let retryIn: Double?
    let coupons: [Coupon]
}

/// Yalnızca bizim beacon'ları tarar; saniyede bir yumuşatılmış RSSI'ı sunucuya gönderir.
final class BeaconScanner: NSObject, ObservableObject, CBCentralManagerDelegate {
    // beacon/mac_beacon.swift ile aynı olmalı.
    static let beacons: [CBUUID: String] = [
        CBUUID(string: "B1E00000-5A1E-4C0D-9A11-000000000001"): "sol",
        CBUUID(string: "B1E00000-5A1E-4C0D-9A11-000000000002"): "sag",
        CBUUID(string: "B1E00000-5A1E-4C0D-9A11-0000000000FF"): "mac",
    ]

    @Published var rssi: [String: Double] = [:]
    @Published var packets: [String: Int] = [:] // son penceredeki paket sayısı
    @Published var state: ServerState?
    @Published var coupons: [Coupon] = [] // sunucuya ulaşılamasa da son liste kalır
    @Published var bluetoothStatus = "Bluetooth bekleniyor"
    @Published var serverStatus = "Sunucu bekleniyor"

    static let window: TimeInterval = 5       // medyan penceresi
    static let lostAfter: TimeInterval = 10   // bu kadar sessizlikten sonra "Sinyal yok"
    private static let rescanAfter: TimeInterval = 5

    private var samples: [String: [(time: Date, rssi: Double)]] = [:]
    private var lastSeen: [String: Date] = [:]
    private var lastScanStart = Date()
    private var central: CBCentralManager!
    private var timer: Timer?
    /// Uygulamaya özel rastgele kimlik; kişisel bilgi içermez.
    private let deviceID: String = {
        if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "deviceID")
        return id
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        return URLSession(configuration: config)
    }()

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.flush()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            bluetoothStatus = "Taranıyor"
            startScan()
        case .poweredOff: bluetoothStatus = "Bluetooth kapalı"
        case .unauthorized: bluetoothStatus = "Bluetooth izni verilmedi"
        case .unsupported: bluetoothStatus = "Bu cihazda BLE yok"
        default: bluetoothStatus = "Bluetooth bekleniyor"
        }
    }

    private func startScan() {
        lastScanStart = Date()
        central.stopScan()
        central.scanForPeripherals(withServices: Array(Self.beacons.keys),
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let value = RSSI.doubleValue
        guard value != 127, // 127: ölçülemedi
              let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
              let name = uuids.lazy.compactMap({ Self.beacons[$0] }).first else { return }
        let now = Date()
        samples[name, default: []].append((now, value))
        lastSeen[name] = now
    }

    private func flush() {
        let now = Date()
        samples = samples
            .mapValues { $0.filter { now.timeIntervalSince($0.time) <= Self.window } }
            .filter { !$0.value.isEmpty }
        packets = samples.mapValues(\.count)
        let current = samples.mapValues { Self.median($0.map(\.rssi)) }

        // Kısa boşlukta ekrandaki son değer korunur, uzun boşlukta silinir.
        rssi = rssi
            .filter { now.timeIntervalSince(lastSeen[$0.key] ?? .distantPast) <= Self.lostAfter }
            .merging(current) { _, new in new }

        // Hiç paket gelmiyorsa tarama takılmış olabilir; yeniden başlat.
        if central.state == .poweredOn, samples.isEmpty,
           now.timeIntervalSince(lastScanStart) > Self.rescanAfter {
            startScan()
        }

        // Yalnızca taze ölçümler gider. Boş liste de gider; panel telefonun bağlı olduğunu böyle anlar.
        send(current.map { Reading(beacon: $0.key, rssi: $0.value, packets: packets[$0.key] ?? 0) })
    }

    func clearCoupons() {
        guard let url = ServerDefaults.url(path: "api/coupons/clear") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try? JSONEncoder().encode(["device": deviceID])
        session.dataTask(with: request) { [weak self] _, response, error in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async {
                if ok { self?.coupons = [] }
                else { self?.serverStatus = error?.localizedDescription ?? "Kuponlar silinemedi" }
            }
        }.resume()
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    private func send(_ readings: [Reading]) {
        guard let url = ServerDefaults.url(path: "api/rssi") else {
            serverStatus = "Adres geçersiz"
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try? JSONEncoder().encode(Report(device: deviceID, readings: readings, visible: Array(rssi.keys)))
        session.dataTask(with: request) { [weak self] data, response, error in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let state = ok ? data.flatMap { try? self?.decoder.decode(ServerState.self, from: $0) } : nil
            DispatchQueue.main.async {
                self?.serverStatus = ok ? "Bağlı" : (error?.localizedDescription ?? "Sunucu hatası")
                self?.state = state
                if let coupons = state?.coupons { self?.coupons = coupons }
            }
        }.resume()
    }
}
