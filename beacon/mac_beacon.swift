// Mac'i BLE beacon yapar. Çalıştır: ./beacon/run_mac.sh [mac|sol|sag]
import CoreBluetooth
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

// ios/BeaconReader/BeaconScanner.swift ile aynı olmalı.
let beacons = [
    "sol": "B1E00000-5A1E-4C0D-9A11-000000000001",
    "sag": "B1E00000-5A1E-4C0D-9A11-000000000002",
    "mac": "B1E00000-5A1E-4C0D-9A11-0000000000FF",
]
let name = CommandLine.arguments.dropFirst().first ?? "mac"
guard let uuid = beacons[name] else {
    print("Bilinmeyen beacon: \(name). Seçenekler: sol, sag, mac")
    exit(1)
}

final class Beacon: NSObject, CBPeripheralManagerDelegate {
    let name: String
    let uuid: String
    init(name: String, uuid: String) {
        self.name = name
        self.uuid = uuid
    }

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        switch p.state {
        case .poweredOn:
            p.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: uuid)]])
        case .unauthorized:
            print("Bluetooth izni yok: Sistem Ayarları > Gizlilik ve Güvenlik > Bluetooth")
            exit(1)
        case .poweredOff: print("Bluetooth kapalı, açılması bekleniyor")
        case .unsupported: print("Bu Mac BLE yayını desteklemiyor"); exit(1)
        default: break
        }
    }
    func peripheralManagerDidStartAdvertising(_ p: CBPeripheralManager, error: Error?) {
        if let error { print("Yayın başlamadı: \(error.localizedDescription)"); exit(1) }
        print("Yayında: \(name) \(uuid) (durdurmak için Ctrl+C)")
    }
}

// Süreç arka plandayken App Nap ve boşta uyku yayını etkilemesin.
let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "BLE yayını")
let beacon = Beacon(name: name, uuid: uuid)
let manager = CBPeripheralManager(delegate: beacon, queue: nil)
RunLoop.main.run()
