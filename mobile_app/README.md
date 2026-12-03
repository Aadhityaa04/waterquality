# Water Quality – Flutter app

Two jobs:
1. **Set up a new board** over Bluetooth LE (Wi-Fi name + password → board saves them and reboots).
2. **Sign in** to the FastAPI server (username/password → JWT) and view each board's readings and change how often it reports.

The project here contains only `pubspec.yaml` and `lib/`. Generate the platform folders once:

```powershell
cd mobile_app
flutter create --platforms=android,ios --org com.example .
flutter pub get
```

`flutter create .` keeps the existing `lib/` and `pubspec.yaml`. Then add the permissions below.

## Android – `android/app/src/main/AndroidManifest.xml`

Inside `<manifest>`, above `<application>`:

```xml
<uses-permission android:name="android.permission.INTERNET" />
<uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
<!-- Android 11 and older -->
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
```

In `android/app/build.gradle` set `minSdkVersion 21` (or higher).

## iOS – `ios/Runner/Info.plist`

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Bluetooth is used to send Wi-Fi settings to a new water-quality board.</string>
```

## Run

```powershell
flutter run
```

On the login screen enter the server URL (e.g. `https://waterquality-api-hr8d.onrender.com`), username and password.

## Setting up a board

1. Flash the board with `tools/provision.py` (it registers the board on the server, with no owner yet).
2. Power the board. A board with no Wi-Fi saved starts in setup mode and advertises `WQ-Setup-xxxxxxxx`.
   To re-enter setup mode later, hold the BOOT button (GPIO0) for 3 seconds while powering on.
3. In the app: **Devices → Add a board** → pick it → name it, enter Wi-Fi name and password → **Add board** (tap **Pair** if the phone asks; there is no PIN). The board is added to your account, joins the Wi-Fi and restarts.
4. The board tries the network for up to 20 s and reports `OK` (then reboots into normal mode) or `FAIL`.

The Wi-Fi password travels over an encrypted BLE link (LE Secure Connections, no PIN). Without a PIN,
someone within Bluetooth range while the board is in setup mode could add it first; a board that already
has an owner cannot be taken over, and setup mode only runs on first boot or after a BOOT-button reset. The ESP32 only supports 2.4 GHz Wi-Fi.
