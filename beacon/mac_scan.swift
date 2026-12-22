// Test aracı: bizim beacon'ları tarar, her saniye paket sayısını ve medyan RSSI'ı yazar.
// Çalıştır: ./beacon/run_scan.sh [saniye]
import CoreBluetooth
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let beacons: [CBUUID: String] = [
    CBUUID(string: "B1E00000-5A1E-4C0D-9A11-000000000001"): "sol",
    CBUUID(string: "B1E00000-5A1E-4C0D-9A11-000000000002"): "sag",
    CBUUID(string: "B1E00000-5A1E-4C0D-9A11-0000000000FF"): "mac",
]
let duration = Double(CommandLine.arguments.dropFirst().first ?? "") ?? 20

final class Scanner: NSObject, CBCentralManagerDelegate {
    var samples: [String: [Int]] = [:]

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn {
            c.scanForPeripherals(withServices: Array(beacons.keys),
                                 options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else if c.state == .unauthorized {
            print("Bluetooth izni yok"); exit(1)
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard rssi.intValue != 127,
              let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
              let name = uuids.lazy.compactMap({ beacons[$0] }).first else { return }
        samples[name, default: []].append(rssi.intValue)
    }

    func report() {
        let line = beacons.values.sorted().map { name -> String in
            let v = (samples[name] ?? []).sorted()
            return v.isEmpty ? "\(name): -" : "\(name): \(v.count) paket, medyan \(v[v.count / 2])"
        }
        print(line.joined(separator: " | "))
        samples = [:]
    }
}

let scanner = Scanner()
let central = CBCentralManager(delegate: scanner, queue: nil)
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in scanner.report() }
DispatchQueue.main.asyncAfter(deadline: .now() + duration) { exit(0) }
RunLoop.main.run()
