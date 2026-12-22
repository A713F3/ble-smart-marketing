# BLE Smart Marketing

BLE tabanlı akıllı pazarlama sistemi için bir kavram kanıtı (PoC). İki Raspberry Pi, alışveriş merkezindeki iki mağazayı temsil eden BLE beacon'ları olarak yayın yapar. iPhone uygulaması bu beacon'ların sinyal gücünü (RSSI) ölçer. Sunucu, telefonun hangi mağazaya daha yakın olduğunu hesaplar ve telefon o mağazanın yakınında bir süre kalınca uygulamaya mağazaya özel bir indirim kuponu gönderir. Web paneli konumu, kuponları ve hareketleri canlı gösterir.

```
Sol Pi (pi-1) ──┐                                   ┌──> Web paneli
                ├── BLE yayını ──> iPhone ── HTTPS ──> Sunucu ──┤
Sağ Pi (pi-2) ──┘                  uygulaması                   └──> SQLite (kuponlar)
```

## Klasörler

| Klasör | İçerik |
|---|---|
| `beacon/` | Pi beacon script'i ve servisi, Mac'te test beacon'ı ve tarayıcısı |
| `ios/` | iPhone uygulaması (SwiftUI, CoreBluetooth), harici kütüphane yok |
| `server/` | Python sunucusu ve web paneli, harici paket yok |

## Nasıl çalışır?

- **Beacon'lar:** Her Pi kendine ait bir servis UUID'sini 100-150 ms aralıkla yayınlar. Pi'lerin internete bağlı olması gerekmez.
- **Uygulama:** Yalnızca bu UUID'leri tarar. Her beacon için son 5 saniyenin medyan RSSI'ını saniyede bir sunucuya gönderir. Telefon rastgele bir kimlikle tanınır, kişisel bilgi gönderilmez.
- **Konum:** İki sinyalin farkından telefonun iki Pi arasındaki göreli yeri tahmin edilir: 0 Sol Pi'nin yanı, 1 Sağ Pi'nin yanı.
- **Mağaza:** Bir Pi diğerinden en az 6 dB güçlüyse ve bu 3 saniye sürerse telefon o mağazada sayılır. Fark 6 dB'den azsa telefon bulunduğu mağazada kalır. -85 dBm'den zayıf sinyal sayılmaz.
- **Kupon:** Mağazada 15 saniye kalınca kupon verilir. Aynı mağazadan yeni kupon, ancak başka bir mağazanın kuponu alındıktan sonra gelir; mağazadan çıkıp geri dönmek yetmez. Ayrıca aynı mağazanın iki kuponu arasında en az 30 saniye olmalıdır. Kuponlar uygulamadan temizlenebilir; temizleyince kural sıfırlanır.

Eşikler ve kampanyalar `server/server.py` dosyasının başında tanımlı.

## Kurulum

### Raspberry Pi

Dahili Bluetooth'u olan bir Pi gerekir (Pi 3 Model B ile denendi, Raspberry Pi OS / Debian 13). Mac'ten:

```
./beacon/install_pi.sh kullanici@pi-1.local sol
./beacon/install_pi.sh kullanici@pi-2.local sag
```

Yayın, Pi açılınca kendiliğinden başlar. Bluetooth çipi açılışta başlatılamazsa script onu yeniden başlatır; yayın düşerse servis kendini yeniden başlatır.

### Sunucu

Yalnızca Python 3 gerekir.

```
python3 server/server.py        # http://localhost:8000
```

Canlıda sunucuyu `HOST=127.0.0.1` ile çalıştırıp önüne HTTPS'li bir ters vekil (örneğin nginx) koyun. Ortam değişkenleri: `HOST`, `PORT`, `DB_PATH`, `DWELL_SECONDS`, `COOLDOWN_SECONDS`.

### iPhone uygulaması

1. `ios/BeaconReader.xcodeproj` dosyasını Xcode ile açın.
2. Signing & Capabilities altında kendi takımınızı seçin.
3. iPhone'a yükleyin.
4. Uygulamadaki "Sunucu adresi" alanına `ip:port` veya `https://...` yazın.

Simülatörde Bluetooth olmadığı için gerçek bir iPhone gerekir. Uygulama yalnızca ekranda açıkken tarama yapar.

### Pi olmadan deneme

Mac'i beacon olarak kullanabilirsiniz:

```
./beacon/run_mac.sh sol         # Mac'i "Sol Pi" gibi yayın yaptırır
./beacon/run_scan.sh 20         # Mac'ten beacon'ları 20 sn dinler
```

## Sınırlamalar

- RSSI yansımalar, telefonun tutuluşu ve araya giren insanlar yüzünden oynaktır. Sistem metre cinsinden konum değil, hangi Pi'ye daha yakın olunduğunu verir.
- İki Pi ile yalnızca iki Pi arasındaki çizgi üzerinde konum hesaplanabilir. Düzlemde konum için en az üç Pi gerekir.
- iOS arka planda bu tür taramayı kısıtladığı için uygulama ekranda açık olmalıdır.
- Sunucuda kimlik doğrulama yoktur. Adresi bilen herkes paneli görebilir ve sahte veri gönderebilir. Yalnızca demo amaçlıdır.
