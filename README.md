# Water Quality Monitor v2

| Folder | What it is |
|---|---|
| `WaterQualityMonitor/` | Faithful reconstruction of the firmware that was on the board (Firebase + AWS IoT). Reference only. |
| `WaterQualityMonitorV2/` | New firmware: BLE first-boot setup, dual-core tasks, HTTPS to the FastAPI server. |
| `server/` | FastAPI + SQLite API: boards post readings, the app reads them after login. |
| `mobile_app/` | Flutter app: BLE setup of new boards + dashboard. See `mobile_app/README.md`. |
| `flasher/` | React web page (Chrome/Edge): flashes a board over USB, registers it, gives it its identity. |
| `tools/provision.py` | The same from the command line. |
| `render.yaml` | Render Blueprint for the server. |
| `backup/` | Raw flash dump of the original board. **Contains the old Wi-Fi, AWS and Firebase secrets – never commit or share.** |

## How it fits together

```
Phone app ──BLE (encrypted, no PIN)──► board (first boot: Wi-Fi name+password → NVS, reboot)
board ──HTTPS, X-Device-Id + X-Device-Key──► FastAPI ──► SQLite
Phone app ──HTTPS, Bearer JWT──► FastAPI (devices, readings, schedule)
```

Firmware tasks: sensors + LEDs on core 0, Wi-Fi/HTTP (or BLE setup) on core 1.

## 1. Run the server

Locally:

```powershell
cd server
python -m venv .venv; .venv\Scripts\pip install -r requirements.txt
$env:WQ_JWT_SECRET = python -c "import secrets;print(secrets.token_urlsafe(48))"
.venv\Scripts\python manage.py create-user alice
.venv\Scripts\uvicorn app.main:app --host 0.0.0.0 --port 8000
```

Tests: `.venv\Scripts\python -m pytest`

### Free hosting: Render web service + Neon Postgres

Locally the server uses SQLite; set `WQ_DATABASE_URL` to a Postgres URL and it uses that instead
(tables are created on first start). Render's free plan has no persistent disk, so the data lives in Neon
(project `waterquality`, AWS Singapore, database `waterquality`).

1. **GitHub**: push this folder to a repository. `.gitignore` keeps out `device_secret.h`, `secrets.h` and `backup/` – check
   `git status` before the first push; the flash backup contains the old board's secrets.
2. **Render** → New → **Blueprint** → pick the repo. When it asks for `WQ_DATABASE_URL`, paste the Neon connection
   string (Neon console → project → Connect). `WQ_JWT_SECRET` and `WQ_ADMIN_TOKEN` are generated for you.
   Wait for the deploy, then open `https://waterquality-api-hr8d.onrender.com/health`.
3. **URL**: the live service is `https://waterquality-api-hr8d.onrender.com` (set as `API_BASE_URL` in
   `WaterQualityMonitorV2/config.h`); use the same URL for provisioning and the app login. If the service is ever
   recreated under a different URL, update `API_BASE_URL` before flashing.
   (Optional later: Settings → Custom Domains → `api.yourdomain.com` + a `CNAME api → <service>.onrender.com` record.)

Free-tier behaviour: the API sleeps after 15 min idle and takes ~50 s to wake. The board waits up to 60 s and keeps
unsent readings queued, so data arrives late rather than lost. Free limits change – check Render's and Neon's pricing pages.

Create the first user once it is live (copy `WQ_ADMIN_TOKEN` from the service's Environment tab):

```powershell
$env:WQ_ADMIN_TOKEN = "<paste>"
Invoke-RestMethod -Method Post -Uri https://waterquality-api-hr8d.onrender.com/api/v1/admin/users `
  -Headers @{ "X-Admin-Token" = $env:WQ_ADMIN_TOKEN } -ContentType application/json `
  -Body '{"username":"alice","password":"choose-a-strong-one"}'
```

## 2. Point the firmware at the server

Edit `WaterQualityMonitorV2/config.h`:
- `API_BASE_URL` → `https://waterquality-api-hr8d.onrender.com`
- `API_ROOT_CA` → the root certificate of the server (recommended). Left empty, the board skips certificate checks – fine for a bench test only.

## 3. Flash each board

Every board runs the same firmware image; its identity (device id, 256-bit device key, claim code) is made
when it is flashed, registered on the server (which stores only SHA-256 hashes) and sent to the board over
USB, which keeps it in NVS. Nothing secret is compiled in or written to disk.

**Web flasher** (Chrome or Edge), see `flasher/README.md`:

```powershell
cd flasher; npm install; npm run firmware; npm run dev    # then open http://localhost:5173
```

Paste the admin token, choose the board's port, click **Flash and register**.

**Command line**:

```powershell
$env:WQ_ADMIN_TOKEN = "<paste>"
python tools/provision.py --name "Tank 1" --server-url https://waterquality-api-hr8d.onrender.com --port COM16
```

Partition scheme `Huge APP (3MB No OTA)`; the board then waits in Bluetooth setup mode to be added from the app.

Arduino libraries needed: ArduinoJson 7, Adafruit NeoPixel, OneWire, DallasTemperature (ESP32 core 3.x).

## 4. Set up Wi-Fi from the app

See `mobile_app/README.md`.

## Server API

| Who | Method + path | |
|---|---|---|
| board | `POST /api/v1/device/readings` | one reading (JSON, unix `timestamp`) |
| board | `GET /api/v1/device/schedule` | readings per day |
| user | `POST /api/v1/auth/login` | form `username`, `password` → JWT |
| user | `GET /api/v1/devices` | boards assigned to you |
| user | `GET /api/v1/devices/{id}/readings?limit=&since=` | history, newest first |
| user | `GET /api/v1/devices/{id}/readings/latest` | |
| user | `PUT /api/v1/devices/{id}/schedule` | `{"frequency_count": 1..1440}` |
| admin | `POST /api/v1/admin/users`, `POST /api/v1/admin/devices` | header `X-Admin-Token` |
