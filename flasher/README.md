# Board flasher (React)

A web page that sets up a new water-quality board over USB, from Chrome or Edge (Web Serial):

1. **Erase and flash** the shared firmware (esptool-js, at 921600 baud). The whole flash is erased,
   so any old identity and Wi-Fi settings are wiped.
2. **Register** the board on the server with no owner (`POST /api/v1/admin/devices`, needs the
   admin token). This runs while the board is being flashed, since a sleeping Render server
   takes ~50 s to wake.
3. **Send the identity** (device id, device key, claim code) over USB serial. The board stores it
   in NVS and restarts in Bluetooth setup mode as `WQ-Setup-xxxxxxxx`. Then add it from the
   mobile app (Devices → Add a board).

The identity is generated in the browser (`crypto.getRandomValues`), sent once to the server
(which stores only SHA-256 hashes) and once to the board, and never shown or saved. The
admin token is kept in the tab's memory only. A built-in serial monitor shows the board's logs.

## Run it

```powershell
cd flasher
npm install
npm run firmware   # compiles WaterQualityMonitorV2 -> public/firmware/ (needs arduino-cli / Arduino IDE)
npm run dev        # http://localhost:5173
```

Run `npm run firmware` again after changing the firmware; the page shows the version it will flash.
Close the Arduino IDE Serial Monitor first: only one program can use the port.

## Hosting it

`npm run build` produces a static site in `dist/` (firmware included). If you host it somewhere
other than `localhost:5173`, add that origin to the server's `WQ_CORS_ORIGINS` environment variable
(comma-separated) on Render, or the browser will block the registration call.
Web Serial needs HTTPS (or localhost).

## Protocol (firmware side: `WaterQualityMonitorV2/identity.h`)

```
board -> IDENT READY                         (every 2 s while it has no identity)
page  -> IDENT {"device_id":"wq-…","key":"…","claim_code":"…"}
board -> IDENT OK wq-…   (then restarts)      or   IDENT ERR <reason>
```

`tools/provision.py --port COMx` does the same from the command line.
