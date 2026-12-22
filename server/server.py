"""BLE pazarlama sunucusu.

Telefon her saniye beacon RSSI'larını gönderir. Sunucu iki Pi arasındaki göreli
konumu ve bulunulan mağazayı hesaplar; mağazada yeterince kalınca kupon verir.

Çalıştır: python3 server/server.py  ->  http://localhost:8000
Ayarlar (ortam değişkeni): HOST, PORT, DB_PATH, DWELL_SECONDS, COOLDOWN_SECONDS
"""
import json
import os
import re
import secrets
import sqlite3
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).parent
PAGE = HERE / "index.html"
DB_PATH = os.environ.get("DB_PATH", str(HERE / "ble.db"))

# Mağazalar ve kampanyaları. Anahtar beacon adıdır (BeaconScanner.swift ile aynı).
STORES = {
    "sol": {"name": "Sol Mağaza", "offer": "Tüm ürünlerde %20 indirim"},
    "sag": {"name": "Sağ Mağaza", "offer": "İkinci ürüne %50 indirim"},
}
BEACONS = set(STORES) | {"mac"}  # "mac": Mac ile test beacon'ı, mağaza sayılmaz

# Mağaza kararı (değerler ölçümle ayarlanacak)
MIN_RSSI = -85        # bundan zayıf sinyal yok sayılır
MARGIN_DB = 6         # bir Pi'nin diğerinden en az bu kadar güçlü olması gerekir
SWITCH_SECONDS = 3    # yeni mağaza bu kadar süre kazanırsa geçiş yapılır
LOST_SECONDS = 10     # bu kadar süre veri gelmezse mağazadan çıkılmış sayılır
POSITION_SPAN_DB = 20 # bu kadar fark, telefonu tamamen bir Pi'nin yanına koyar
DWELL_SECONDS = float(os.environ.get("DWELL_SECONDS", 15))        # kupon için kalış süresi
COOLDOWN_SECONDS = float(os.environ.get("COOLDOWN_SECONDS", 30))  # aynı mağazadan yeni kupon için bekleme

MAX_DEVICES = 200
DEVICE_ID = re.compile(r"^[A-Za-z0-9-]{1,64}$")

lock = threading.Lock()
devices = {}                # cihaz kimliği -> anlık durum
history = {}                # beacon adı -> son 60 ölçüm (tüm cihazlar)
events = deque(maxlen=50)   # mağaza giriş/çıkışları ve kuponlar
log = deque(maxlen=1800)    # teşhis için son istekler (yaklaşık 30 dk): /api/log


def db():
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    return conn


with db() as conn:
    conn.execute("""CREATE TABLE IF NOT EXISTS coupons (
        code TEXT PRIMARY KEY, device TEXT NOT NULL, store TEXT NOT NULL,
        offer TEXT NOT NULL, created REAL NOT NULL)""")


def coupons_for(device):
    with db() as conn:
        rows = conn.execute("SELECT * FROM coupons WHERE device = ? ORDER BY created DESC",
                            (device,)).fetchall()
    return [coupon_json(r) for r in rows]


def coupon_json(row):
    return {"code": row["code"], "store": row["store"],
            "store_name": STORES.get(row["store"], {}).get("name", row["store"]),
            "offer": row["offer"], "created": row["created"]}


def last_coupon_store(device):
    with db() as conn:
        row = conn.execute("SELECT store FROM coupons WHERE device = ? ORDER BY created DESC LIMIT 1",
                           (device,)).fetchone()
    return row["store"] if row else None


def issue_coupon(device, store, now):
    """Yeni kupon verir ve 0 döner. Bekleme süresi dolmadıysa kalan saniyeyi döner."""
    with db() as conn:
        last = conn.execute("SELECT MAX(created) FROM coupons WHERE device = ? AND store = ?",
                            (device, store)).fetchone()[0]
        if last is not None and now - last < COOLDOWN_SECONDS:
            return COOLDOWN_SECONDS - (now - last)
        code = f"{store.upper()}-{secrets.token_hex(3).upper()}"
        conn.execute("INSERT INTO coupons VALUES (?, ?, ?, ?, ?)",
                     (code, device, store, STORES[store]["offer"], now))
    events.appendleft({"time": now, "device": device[:6], "text": f"Kupon: {STORES[store]['name']} ({code})"})
    return 0


def clear_coupons(device, now):
    with db() as conn:
        conn.execute("DELETE FROM coupons WHERE device = ?", (device,))
    dev = devices.get(device)
    if dev:  # bulunduğu mağazada geri sayım baştan başlasın
        dev.update(zone_since=now, coupon_status="waiting", retry_in=None)
    events.appendleft({"time": now, "device": device[:6], "text": "Kuponlar temizlendi"})


def position(rssi):
    """0 = Sol Pi'nin yanı, 1 = Sağ Pi'nin yanı. İki sinyalin farkından tahmin edilir."""
    left, right = rssi.get("sol"), rssi.get("sag")
    if left is None and right is None:
        return None
    if right is None:
        return 0.0
    if left is None:
        return 1.0
    return min(1.0, max(0.0, 0.5 - (left - right) / (2 * POSITION_SPAN_DB)))


def target_store(rssi, current):
    strong = {n: v for n, v in rssi.items() if n in STORES and v >= MIN_RSSI}
    if not strong:
        return None
    if len(strong) == 1:
        return next(iter(strong))
    diff = strong["sol"] - strong["sag"]
    if diff >= MARGIN_DB:
        return "sol"
    if diff <= -MARGIN_DB:
        return "sag"
    return current  # aradaki belirsiz bölgede mevcut mağazada kal


def set_zone(dev, device, zone, now):
    if dev["zone"]:
        events.appendleft({"time": now, "device": device[:6], "text": f"Çıkış: {STORES[dev['zone']]['name']}"})
    if zone:
        events.appendleft({"time": now, "device": device[:6], "text": f"Giriş: {STORES[zone]['name']}"})
    # Son kupon bu mağazadansa, başka bir mağazanın kuponu alınana kadar yeni kupon yok.
    status = "given" if zone and last_coupon_store(device) == zone else "waiting"
    dev.update(zone=zone, zone_since=now, coupon_status=status, retry_in=None)


def update(device, readings, now):
    dev = devices.get(device)
    if dev is None:
        if len(devices) >= MAX_DEVICES:
            del devices[min(devices, key=lambda d: devices[d]["last_post"])]
        dev = devices[device] = {"zone": None, "zone_since": now, "candidate": None,
                                 "candidate_since": now, "coupon_status": "waiting", "retry_in": None}
    dev["last_post"] = now
    dev["rssi"] = {r["beacon"]: r["rssi"] for r in readings}
    dev["position"] = position(dev["rssi"])

    target = target_store(dev["rssi"], dev["zone"])
    if target == dev["zone"]:
        dev["candidate"] = None
    elif target != dev["candidate"]:
        dev["candidate"], dev["candidate_since"] = target, now
    elif now - dev["candidate_since"] >= SWITCH_SECONDS:
        set_zone(dev, device, target, now)
        dev["candidate"] = None

    # Kalış dolunca kupon ver. Bekleme süresindeyse her ölçümde tekrar dene; bitince kupon düşer.
    new_coupon = False
    if dev["zone"] and dev["coupon_status"] != "given" and now - dev["zone_since"] >= DWELL_SECONDS:
        retry_in = issue_coupon(device, dev["zone"], now)
        new_coupon = retry_in == 0
        dev["coupon_status"] = "given" if new_coupon else "cooldown"
        dev["retry_in"] = None if new_coupon else retry_in
    return dev, new_coupon


def device_json(device, dev, now):
    zone = dev["zone"]
    return {
        "device": device[:6],
        "age": now - dev["last_post"],
        "rssi": dev["rssi"],
        "position": dev["position"],
        "zone": zone,
        "zone_name": STORES[zone]["name"] if zone else None,
        "dwell": now - dev["zone_since"] if zone else 0,
        "dwell_needed": DWELL_SECONDS,
        "coupon_status": dev["coupon_status"],  # waiting, given veya cooldown
        "coupon_given": dev["coupon_status"] == "given",
        "retry_in": dev["retry_in"],
    }


def expire(now):
    """Uzun süre veri göndermeyen cihazları mağazadan çıkarır."""
    for device, dev in devices.items():
        if dev["zone"] and now - dev["last_post"] > LOST_SECONDS:
            set_zone(dev, device, None, now)


def valid(r):
    return (isinstance(r, dict) and r.get("beacon") in BEACONS
            and type(r.get("rssi")) in (int, float) and -127 <= r["rssi"] <= 20)


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, body, ctype="application/json"):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        now = time.time()
        if url.path == "/":
            return self.reply(200, PAGE.read_bytes(), "text/html")
        if url.path == "/api/state":
            with lock:
                expire(now)
                state = {
                    "stores": STORES,
                    "devices": sorted((device_json(d, v, now) for d, v in devices.items()),
                                      key=lambda x: x["age"])[:20],
                    "beacons": {n: {"age": now - h[-1][0], "rssi": [v for _, v in h]}
                                for n, h in history.items()},
                    "events": list(events),
                }
            with db() as conn:
                rows = conn.execute("SELECT * FROM coupons ORDER BY created DESC LIMIT 20").fetchall()
            state["coupons"] = [dict(coupon_json(r), device=r["device"][:6]) for r in rows]
            return self.reply(200, state)
        if url.path == "/api/coupons":
            device = parse_qs(url.query).get("device", [""])[0]
            if not DEVICE_ID.match(device):
                return self.reply(400, {"error": "gecersiz cihaz"})
            return self.reply(200, coupons_for(device))
        if url.path == "/api/log":
            with lock:
                return self.reply(200, list(log))
        self.reply(404, {})

    def do_POST(self):
        if self.path == "/api/coupons/clear":
            return self.clear()
        if self.path != "/api/rssi":
            return self.reply(404, {})
        try:
            size = int(self.headers.get("Content-Length", 0))
            if not 0 < size <= 10_000:
                raise ValueError
            report = json.loads(self.rfile.read(size))
            readings = report["readings"]
            device = report.get("device", "anon")  # eski uygulama sürümü kimlik göndermez
            if (not isinstance(readings, list) or not all(map(valid, readings))
                    or not isinstance(device, str) or not DEVICE_ID.match(device)):
                raise ValueError
        except (ValueError, KeyError, TypeError, AttributeError):
            return self.reply(400, {"error": "gecersiz veri"})
        now = time.time()
        with lock:
            log.append({"time": now, "device": device[:6], "readings": readings,
                        "visible": report.get("visible")})
            for r in readings:
                history.setdefault(r["beacon"], deque(maxlen=60)).append((now, r["rssi"]))
            dev, new_coupon = update(device, readings, now)
            state = device_json(device, dev, now)
        state["new_coupon"] = new_coupon
        state["coupons"] = coupons_for(device)
        self.reply(200, state)

    def clear(self):
        try:
            size = int(self.headers.get("Content-Length", 0))
            if not 0 < size <= 1000:
                raise ValueError
            device = json.loads(self.rfile.read(size))["device"]
            if not isinstance(device, str) or not DEVICE_ID.match(device):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            return self.reply(400, {"error": "gecersiz veri"})
        with lock:
            clear_coupons(device, time.time())
        self.reply(200, [])

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    host, port = os.environ.get("HOST", "0.0.0.0"), int(os.environ.get("PORT", 8000))
    print(f"Panel: http://localhost:{port}", flush=True)
    ThreadingHTTPServer((host, port), Handler).serve_forever()
