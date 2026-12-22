#!/bin/sh
# Raspberry Pi'yi BLE beacon yapar (100-150 ms aralıkla). Kullanım: pi_beacon.sh sol|sag
# ios/BeaconReader/BeaconScanner.swift ile aynı UUID'ler.
case "$1" in
    sol) UUID=B1E00000-5A1E-4C0D-9A11-000000000001 ;;
    sag) UUID=B1E00000-5A1E-4C0D-9A11-000000000002 ;;
    *) echo "Kullanım: $0 sol|sag" >&2; exit 1 ;;
esac

# Bluetooth yazılımla engellenmişse kaldır ve aç (root gerekir).
for r in /sys/class/rfkill/rfkill*; do
    [ "$(cat "$r/type")" = bluetooth ] && echo 0 > "$r/soft"
done

# Açılışta Bluetooth çipi geç hazır olabilir; açılana kadar dene.
tries=0
until bluetoothctl power on >/dev/null 2>&1; do
    tries=$((tries + 1))
    [ $tries -ge 30 ] && { echo "Bluetooth açılamadı" >&2; exit 1; }
    # Pi 3'te çip açılışta bazen başlatılamıyor (özellikle düşük voltajda); sürücüyü yeniden bağla.
    uart=/sys/bus/serial/drivers/hci_uart_bcm
    if [ $tries -eq 10 ] && [ -e /sys/bus/serial/devices/serial0-0 ]; then
        echo "Bluetooth çipi yeniden başlatılıyor" >&2
        [ -e $uart/serial0-0 ] && echo serial0-0 > $uart/unbind && sleep 2
        echo serial0-0 > $uart/bind
        sleep 5
    fi
    sleep 1
done

# bluetoothctl açık kaldığı sürece yayın sürer.
{
    sleep 1
    printf 'menu advertise\nuuids %s\ninterval 100 150\nback\n' "$UUID"
    sleep 1
    printf 'advertise broadcast\n'
    exec sleep infinity
} | bluetoothctl >/dev/null &

# Yayın gerçekten açık mı? Değilse çık; systemd servisi yeniden başlatır.
sleep 5
while bluetoothctl show | grep -Eq 'ActiveInstances: 0x0*[1-9a-f]'; do
    sleep 5
done
echo "Yayın açık değil, yeniden başlatılıyor" >&2
exit 1
