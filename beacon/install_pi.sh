#!/bin/sh
# Mac'ten çalıştır: ./beacon/install_pi.sh dev@pi-2.local sag
# Pi'de sudo şifresi sorulur.
set -e
[ $# -eq 2 ] || { echo "Kullanım: $0 kullanici@pi sol|sag" >&2; exit 1; }
cd "$(dirname "$0")"
scp -q pi_beacon.sh ble-beacon@.service "$1":/tmp/
ssh -t "$1" "sudo install -m 755 /tmp/pi_beacon.sh /usr/local/bin/ \
  && sudo install -m 644 /tmp/ble-beacon@.service /etc/systemd/system/ \
  && rm /tmp/pi_beacon.sh /tmp/ble-beacon@.service \
  && for s in \$(systemctl list-units --plain --no-legend 'ble-beacon@*' | cut -d' ' -f1); do sudo systemctl disable --now \$s; done \
  && sudo systemctl daemon-reload && sudo systemctl enable --now ble-beacon@$2 \
  && systemctl is-active ble-beacon@$2"
