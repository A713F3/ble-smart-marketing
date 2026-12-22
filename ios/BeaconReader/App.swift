import SwiftUI

enum ServerDefaults {
    // Yerelde Mac'in IP'si; canlıda https://ble.aliefekaragul.com. Uygulamadan değiştirilebilir.
    static let address = "172.20.10.3:8000"

    /// "ip:port" yazılırsa http, tam adres yazılırsa olduğu gibi kullanılır.
    static func url(path: String) -> URL? {
        var base = UserDefaults.standard.string(forKey: "server") ?? address
        base = base.trimmingCharacters(in: .whitespaces)
        if !base.contains("://") { base = "http://" + base }
        if !base.hasSuffix("/") { base += "/" }
        return URL(string: base + path)
    }
}

@main
struct BeaconReaderApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @StateObject private var scanner = BeaconScanner()
    @AppStorage("seenCoupons") private var seenCoupons = 0
    @State private var tab = 0

    var body: some View {
        let coupons = scanner.coupons
        TabView(selection: $tab) {
            LocationView(scanner: scanner)
                .tabItem { Label("Konum", systemImage: "dot.radiowaves.left.and.right") }
                .tag(0)
            CouponsView(coupons: coupons, clear: scanner.clearCoupons)
                .tabItem { Label("Kuponlar", systemImage: "ticket") }
                .badge(max(0, coupons.count - seenCoupons))
                .tag(1)
        }
        .onChange(of: tab) { _, new in if new == 1 { seenCoupons = coupons.count } }
        .onChange(of: coupons.count) { _, count in
            if tab == 1 || count < seenCoupons { seenCoupons = count }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }
}

struct LocationView: View {
    @ObservedObject var scanner: BeaconScanner
    @AppStorage("server") private var server = ServerDefaults.address

    var body: some View {
        NavigationStack {
            Form {
                Section("Bulunduğunuz yer") { here }
                Section("Beacon'lar") {
                    row("Sol Pi", "sol")
                    row("Sağ Pi", "sag")
                    row("Mac (test)", "mac")
                }
                Section("Durum") {
                    LabeledContent("Bluetooth", value: scanner.bluetoothStatus)
                    LabeledContent("Sunucu", value: scanner.serverStatus)
                }
                Section("Sunucu adresi") {
                    TextField("ip:port veya https://...", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Konum")
        }
    }

    @ViewBuilder private var here: some View {
        if let state = scanner.state {
            if let position = state.position {
                VStack(spacing: 4) {
                    ProgressView(value: position).tint(.secondary)
                    HStack { Text("Sol"); Spacer(); Text("Sağ") }.font(.caption)
                }
            }
            if let zone = state.zoneName {
                LabeledContent("Mağaza", value: zone)
                switch state.couponStatus {
                case "given":
                    Text("Bu mağazanın kuponu Kuponlar sekmesinde").foregroundStyle(.secondary)
                case "cooldown":
                    Text("Bu mağazadan yeni kupona \(Int((state.retryIn ?? 0).rounded(.up))) sn")
                        .foregroundStyle(.secondary)
                default:
                    let left = max(0, state.dwellNeeded - state.dwell)
                    ProgressView(value: min(state.dwell, state.dwellNeeded), total: state.dwellNeeded) {
                        Text("Kupona \(Int(left.rounded(.up))) sn")
                    }
                }
            } else {
                Text("Bir mağazanın yakınına gidin").foregroundStyle(.secondary)
            }
        } else {
            Text("Sunucu bekleniyor").foregroundStyle(.secondary)
        }
    }

    private func row(_ title: String, _ key: String) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing) {
                Text(scanner.rssi[key].map { "\(Int($0.rounded())) dBm" } ?? "Sinyal yok")
                Text("\(scanner.packets[key] ?? 0) paket / 5 sn").font(.caption)
            }
            .monospacedDigit()
        }
    }
}

struct CouponsView: View {
    let coupons: [Coupon]
    let clear: () -> Void
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            List(coupons) { coupon in
                VStack(alignment: .leading, spacing: 4) {
                    Text(coupon.storeName).font(.headline)
                    Text(coupon.offer)
                    Text(coupon.code).font(.title3.monospaced().bold()).textSelection(.enabled)
                    Text(Date(timeIntervalSince1970: coupon.created), style: .relative)
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if coupons.isEmpty {
                    ContentUnavailableView("Henüz kupon yok", systemImage: "ticket",
                                           description: Text("Bir mağazanın yakınında biraz vakit geçirin."))
                }
            }
            .navigationTitle("Kuponlar")
            .toolbar {
                Button("Temizle", role: .destructive) { confirming = true }
                    .disabled(coupons.isEmpty)
            }
            .confirmationDialog("Tüm kuponlar silinsin mi?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Kuponları sil", role: .destructive, action: clear)
            }
        }
    }
}
