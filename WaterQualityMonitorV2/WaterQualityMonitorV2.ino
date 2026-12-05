/*
 * Water Quality Monitor v2 (LilyGO T-Display / ESP32)
 * ------------------------------------------------------------------
 * First boot (first_run == true in NVS):
 *   Starts BLE setup mode. The mobile app pairs (no PIN: "Just Works" pairing,
 *   the link is still encrypted), reads the device id + claim code (to add the
 *   board to the user's account), writes Wi-Fi SSID + password and sends "SAVE".
 *   The board tests the credentials, stores them, sets first_run = false
 *   and reboots.
 * Normal boot:
 *   Core 0: sensor task (Modbus/DS18B20/analog pH) + LED task.
 *   Core 1: network task (Wi-Fi, NTP, schedule + uploads to the API).
 *   (BLE is only used in setup mode and also runs on core 1.)
 * Hold the left button (GPIO0) for 3 s while powering on to redo Wi-Fi setup.
 *
 * Board: "LilyGO T-Display", Partition scheme: "Huge APP (3MB No OTA/1MB SPIFFS)"
 * Libraries: ArduinoJson 7, Adafruit NeoPixel, OneWire, DallasTemperature
 * One firmware image for every board: the identity (device id, key, claim code) is
 * written once over USB serial by the web flasher (flasher/) and kept in NVS; see identity.h.
 * Logs: Serial Monitor at 115200 baud (see log.h).
 */
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <Preferences.h>
#include <ArduinoJson.h>
#include <Adafruit_NeoPixel.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <BLESecurity.h>
#include <time.h>
#include <esp_mac.h>
#include "config.h"
#include "log.h"
#include "sensors.h"

#include "identity.h"

// Defined before any function so the Arduino builder's auto-generated prototypes can see it.
struct PendingReading { time_t ts; SensorData d; int index; };

// ===================== Shared state =====================
Preferences prefs;
Adafruit_NeoPixel strip(NEOPIXEL_COUNT, NEOPIXEL_PIN, NEO_RGB + NEO_KHZ800);

SemaphoreHandle_t dataMutex;
SensorData latestData;               // written by sensor task (core 0), read by network task (core 1)

volatile bool provisioningMode = false;
volatile int  provState = 0;         // 0 waiting, 1 phone connected, 2 testing Wi-Fi, 3 saved, 4 failed
volatile bool wifiOk = false;
volatile bool serverOk = false;
volatile bool lastUploadOk = false;
volatile bool sensorsOk = false;
volatile bool blinkRequest = false;

// ===================== LED task (core 0) =====================
void ledTask(void *) {
  pinMode(LED_PIN, OUTPUT);
  strip.begin();
  uint32_t tick = 0;
  for (;;) {
    tick++;
    if (provisioningMode) {
      // Setup mode: blue pulse while waiting, solid blue when a phone is connected,
      // yellow while testing Wi-Fi, green = saved, red = failed.
      uint32_t c;
      switch (provState) {
        case 1:  c = strip.Color(0, 0, 255); break;
        case 2:  c = strip.Color(255, 160, 0); break;
        case 3:  c = strip.Color(0, 255, 0); break;
        case 4:  c = strip.Color(255, 0, 0); break;
        default: c = (tick / 10) % 2 ? strip.Color(0, 0, 255) : 0; break;
      }
      for (int i = 0; i < NEOPIXEL_COUNT; i++) strip.setPixelColor(i, c);
    } else {
      const uint32_t ON = strip.Color(0, 255, 0), OFF = strip.Color(255, 0, 0);
      for (int i = 0; i < 3; i++)  strip.setPixelColor(i, wifiOk ? ON : OFF);        // Wi-Fi
      for (int i = 3; i < 6; i++)  strip.setPixelColor(i, serverOk ? ON : OFF);      // server reachable
      for (int i = 6; i < 9; i++)  strip.setPixelColor(i, lastUploadOk ? ON : OFF);  // last upload
      for (int i = 9; i < 12; i++) strip.setPixelColor(i, sensorsOk ? ON : OFF);     // sensors answering
    }
    strip.show();

    if (blinkRequest) {
      blinkRequest = false;
      digitalWrite(LED_PIN, HIGH); vTaskDelay(pdMS_TO_TICKS(250));
      digitalWrite(LED_PIN, LOW);
    }
    vTaskDelay(pdMS_TO_TICKS(50));
  }
}

// ===================== Sensor task (core 0) =====================
void sensorTask(void *) {
  sensors::begin();
  for (;;) {
    SensorData d = sensors::readAll();
    sensorsOk = !isnan(d.dissolvedOxygen) || !isnan(d.orp) || d.phModbus >= 0;
    if (xSemaphoreTake(dataMutex, pdMS_TO_TICKS(1000)) == pdTRUE) {
      latestData = d;
      xSemaphoreGive(dataMutex);
    }
    static uint32_t lastLog = 0;
    if (lastLog == 0 || millis() - lastLog >= LOG_SENSOR_EVERY_MS) {
      lastLog = millis();
      LOG("SENSOR", "pH %.2f (%s) | ORP %.0f mV | DO %.2f mg/L | O2 sat %.1f %% | temp %.1f C",
          d.ph, d.phModbus >= 0 ? "probe" : "analog", d.orp, d.dissolvedOxygen, d.oxygenSaturation, d.temperature);
    }
    vTaskDelay(pdMS_TO_TICKS(2000));
  }
}

// ===================== API client =====================
bool apiRequest(const char *method, const String &path, const String &body, String &response, int &code) {
  String url = String(API_BASE_URL) + path;
  uint32_t t0 = millis();
  LOG("HTTP", "%s %s ...", method, path.c_str());
  HTTPClient http;
  WiFiClientSecure secure;
  WiFiClient plain;
  if (url.startsWith("https://")) {
    if (strlen(API_ROOT_CA) > 0) secure.setCACert(API_ROOT_CA);
    else secure.setInsecure();   // testing only, see config.h
    if (!http.begin(secure, url)) { code = -1; LOG("HTTP", "bad URL %s", url.c_str()); return false; }
  } else {
    if (!http.begin(plain, url)) { code = -1; LOG("HTTP", "bad URL %s", url.c_str()); return false; }
  }
  // Render's free plan sleeps after 15 min idle; its proxy holds the request while the
  // service wakes (~50 s), so wait up to 60 s. Failed uploads stay queued and are retried.
  http.setConnectTimeout(15000);
  http.setTimeout(60000);
  http.addHeader("X-Device-Id", gDeviceId);
  http.addHeader("X-Device-Key", gDeviceKey);
  if (strcmp(method, "POST") == 0) {
    http.addHeader("Content-Type", "application/json");
    code = http.POST(body);
  } else {
    code = http.GET();
  }
  response = code > 0 ? http.getString() : http.errorToString(code);
  http.end();
  bool ok = code >= 200 && code < 300;
  uint32_t ms = millis() - t0;
  if (ok) LOG("HTTP", "%s %s -> %d in %lu ms%s", method, path.c_str(), code, (unsigned long)ms,
              ms > 20000 ? " (server was asleep, Render free plan)" : "");
  else LOG("HTTP", "%s %s -> %d in %lu ms: %s%s", method, path.c_str(), code, (unsigned long)ms,
           response.substring(0, 160).c_str(),
           code == 401 ? "  [board not registered, or board was not registered when it was flashed]" :
           code < 0    ? "  [no connection to the server]" : "");
  return ok;
}

// ===================== Schedule =====================
int frequencyCount = DEFAULT_FREQUENCY_COUNT;   // sends per day
int lastTriggeredMinute = -1;
int lastDay = -1;

void loadSchedule() {
  prefs.begin("schedule", true);
  frequencyCount = prefs.getInt("freq_count", DEFAULT_FREQUENCY_COUNT);
  prefs.end();
  LOG("SCHED", "Stored schedule: %d sends per day (about every %.1f min)", frequencyCount, 1440.0f / frequencyCount);
}

// Minutes after midnight of the next send slot at or after minute m (for logs).
int nextSlotMinute(int m) {
  for (int i = 0; i < 1440; i++) {
    int x = (m + i) % 1440;
    if ((long)x * frequencyCount % 1440 < frequencyCount) return x;
  }
  return -1;
}

String nextSendText() {
  time_t now = time(nullptr);
  if (now < 1000000000) return "after the clock is set";
  struct tm t; localtime_r(&now, &t);
  int m = t.tm_hour * 60 + t.tm_min + (t.tm_sec >= 30 ? 1 : 0);
  int n = nextSlotMinute(m % 1440);
  char buf[24];
  snprintf(buf, sizeof buf, "%02d:%02d", n / 60, n % 60);
  return String(buf);
}

void fetchSchedule() {
  String resp; int code;
  if (!apiRequest("GET", "/api/v1/device/schedule", "", resp, code)) {
    serverOk = code > 0 && code != 401;   // 401 = this board isn't registered on the server
    LOG("SCHED", "Could not fetch the schedule; keeping %d sends per day", frequencyCount);
    return;
  }
  serverOk = true;
  JsonDocument doc;
  if (deserializeJson(doc, resp)) return;
  int count = doc["frequency_count"] | 0;
  if (count >= 1 && count <= 1440 && count != frequencyCount) {
    frequencyCount = count;
    prefs.begin("schedule", false);
    prefs.putInt("freq_count", count);
    prefs.end();
    LOG("SCHED", "New schedule from the app: %d sends per day (about every %.1f min), next send %s",
        count, 1440.0f / count, nextSendText().c_str());
  } else {
    LOG("SCHED", "Schedule unchanged: %d sends per day, next send %s", frequencyCount, nextSendText().c_str());
  }
}

// Fires once, in the first 30 s of each scheduled minute. The frequencyCount slots are spread
// evenly over the 1440 minutes of the day, so counts that do not divide 1440 (e.g. 7 or
// 1000 a day) are still evenly spaced.
bool transmissionDue(int &index) {
  time_t now = time(nullptr);
  if (now < 1000000000) return false;            // clock not set yet
  struct tm t; localtime_r(&now, &t);
  if (t.tm_mday != lastDay) { lastDay = t.tm_mday; lastTriggeredMinute = -1; }
  int minuteOfDay = t.tm_hour * 60 + t.tm_min;
  // A new slot starts in this minute when floor(m * count / 1440) steps up, which is
  // exactly when (m * count) mod 1440 < count.
  long scaled = (long)minuteOfDay * frequencyCount;
  if (scaled % 1440 >= frequencyCount || t.tm_sec >= 30 || minuteOfDay == lastTriggeredMinute) return false;
  index = scaled / 1440;
  lastTriggeredMinute = minuteOfDay;
  return true;
}

// ===================== Upload with offline buffer =====================
const int PENDING_MAX = 48;
PendingReading pending[PENDING_MAX];
int pendingHead = 0, pendingCount = 0;

void queueReading(const PendingReading &r) {
  int slot = (pendingHead + pendingCount) % PENDING_MAX;
  pending[slot] = r;
  if (pendingCount < PENDING_MAX) pendingCount++;
  else {
    pendingHead = (pendingHead + 1) % PENDING_MAX;   // drop the oldest when full
    LOG("SEND", "Offline buffer full (%d readings): dropped the oldest", PENDING_MAX);
  }
}

void setOrNull(JsonDocument &doc, const char *key, float v) {
  if (isnan(v)) doc[key] = nullptr; else doc[key] = v;
}

bool postReading(const PendingReading &r) {
  JsonDocument doc;
  doc["timestamp"] = (long long)r.ts;
  setOrNull(doc, "ph", r.d.ph);
  setOrNull(doc, "orp", r.d.orp);
  setOrNull(doc, "dissolved_oxygen", r.d.dissolvedOxygen);
  setOrNull(doc, "oxygen_saturation", r.d.oxygenSaturation);
  setOrNull(doc, "temperature", r.d.temperature);
  doc["transmission_index"] = r.index + 1;
  String body, resp; int code;
  serializeJson(doc, body);
  bool ok = apiRequest("POST", "/api/v1/device/readings", body, resp, code);
  if (ok) LOG("SEND", "Reading #%d uploaded (taken %ld s ago)", r.index + 1, (long)(time(nullptr) - r.ts));
  serverOk = code > 0 && code != 401;
  return ok;
}

void flushPending() {
  if (pendingCount > 0 && WiFi.status() == WL_CONNECTED) LOG("SEND", "Sending %d stored reading(s)", pendingCount);
  while (pendingCount > 0 && WiFi.status() == WL_CONNECTED) {
    if (!postReading(pending[pendingHead])) return;
    pendingHead = (pendingHead + 1) % PENDING_MAX;
    pendingCount--;
  }
}

// ===================== Network task (core 1) =====================
void onWiFiEvent(WiFiEvent_t event, WiFiEventInfo_t info) {
  switch (event) {
    case ARDUINO_EVENT_WIFI_STA_CONNECTED:
      LOG("WIFI", "Joined \"%.*s\" on channel %d", info.wifi_sta_connected.ssid_len,
          (const char *)info.wifi_sta_connected.ssid, info.wifi_sta_connected.channel);
      break;
    case ARDUINO_EVENT_WIFI_STA_GOT_IP:
      LOG("WIFI", "Got IP %s, gateway %s, signal %d dBm", WiFi.localIP().toString().c_str(),
          WiFi.gatewayIP().toString().c_str(), WiFi.RSSI());
      break;
    case ARDUINO_EVENT_WIFI_STA_DISCONNECTED: {
      uint8_t r = info.wifi_sta_disconnected.reason;
      LOG("WIFI", "Disconnected, reason %d %s", r, wifiReasonText(r));
      break;
    }
    default: break;
  }
}

bool connectWiFi(const String &ssid, const String &pass, uint32_t timeoutMs) {
  static bool handlerSet = false;
  if (!handlerSet) { WiFi.onEvent(onWiFiEvent); handlerSet = true; }
  LOG("WIFI", "Connecting to \"%s\" (password %d chars, timeout %lu s)...", ssid.c_str(), pass.length(),
      (unsigned long)(timeoutMs / 1000));
  WiFi.mode(WIFI_STA);
  WiFi.begin(ssid.c_str(), pass.c_str());
  uint32_t start = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - start < timeoutMs) vTaskDelay(pdMS_TO_TICKS(250));
  bool ok = WiFi.status() == WL_CONNECTED;
  if (!ok) LOG("WIFI", "Could not connect within %lu s (status %d)", (unsigned long)(timeoutMs / 1000), WiFi.status());
  return ok;
}

void networkTask(void *) {
  prefs.begin("wqcfg", true);
  String ssid = prefs.getString("ssid", "");
  String pass = prefs.getString("pass", "");
  prefs.end();
  loadSchedule();

  bool timeConfigured = false, timeLogged = false;
  uint32_t lastScheduleFetch = 0, lastWifiAttempt = 0, lastStatus = 0;

  for (;;) {
    if (WiFi.status() != WL_CONNECTED) {
      wifiOk = false;
      if (lastWifiAttempt == 0 || millis() - lastWifiAttempt > 30000) {
        lastWifiAttempt = millis();
        if (!connectWiFi(ssid, pass, 20000)) {
          LOG("WIFI", "Retrying in 30 s (to change Wi-Fi: hold the BOOT button for 3 s while powering on)");
        }
      }
    } else {
      wifiOk = true;
      if (!timeConfigured) {
        configTime(19800, 0, "pool.ntp.org", "time.google.com", "time.cloudflare.com");   // IST
        timeConfigured = true;
        LOG("TIME", "Requesting time from NTP (IST, UTC+5:30)");
      }
      if (!timeLogged && time(nullptr) > 1000000000) {
        timeLogged = true;
        time_t now = time(nullptr); struct tm t; localtime_r(&now, &t);
        // snprintf, not strftime: newlib's strftime is linked into IRAM (3 KB) and overflows it.
        char buf[32];
        snprintf(buf, sizeof buf, "%04d-%02d-%02d %02d:%02d:%02d", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday,
                 t.tm_hour, t.tm_min, t.tm_sec);
        LOG("TIME", "Clock set: %s IST; next send %s", buf, nextSendText().c_str());
      }
      if (lastScheduleFetch == 0 || millis() - lastScheduleFetch > 5UL * 60 * 1000) {
        lastScheduleFetch = millis();
        fetchSchedule();
      }
      flushPending();
    }

    int index;
    if (transmissionDue(index)) {
      PendingReading r{time(nullptr), {}, index};
      if (xSemaphoreTake(dataMutex, pdMS_TO_TICKS(1000)) == pdTRUE) {
        r.d = latestData;
        xSemaphoreGive(dataMutex);
      }
      LOG("SEND", "Scheduled send %d of %d today", index + 1, frequencyCount);
      if (WiFi.status() == WL_CONNECTED && postReading(r)) {
        lastUploadOk = true;
        blinkRequest = true;
      } else {
        lastUploadOk = false;
        queueReading(r);
        LOG("SEND", "Upload failed; stored for later (%d waiting, max %d)", pendingCount, PENDING_MAX);
      }
      LOG("SEND", "Next send %s", nextSendText().c_str());
    }
    if (lastStatus == 0 || millis() - lastStatus >= LOG_STATUS_EVERY_MS) {
      lastStatus = millis();
      LOG("STAT", "up %lus | heap %u free (min %u) | Wi-Fi %s %d dBm | server %s | sensors %s | %d queued | next send %s",
          (unsigned long)(millis() / 1000), ESP.getFreeHeap(), ESP.getMinFreeHeap(),
          WiFi.status() == WL_CONNECTED ? "on" : "off", WiFi.status() == WL_CONNECTED ? WiFi.RSSI() : 0,
          serverOk ? "ok" : "not ok", sensorsOk ? "ok" : "not ok", pendingCount, nextSendText().c_str());
    }
    vTaskDelay(pdMS_TO_TICKS(1000));
  }
}

// ===================== BLE setup mode =====================
#define SVC_UUID    "5f6d4f53-5f43-4f4e-4649-475f53455256"
#define SSID_UUID   "5f6d4f53-5f43-4f4e-4649-475f53534944"
#define PASS_UUID   "5f6d4f53-5f43-4f4e-4649-475f50415353"
#define CMD_UUID    "5f6d4f53-5f43-4f4e-4649-475f434d4400"
#define STATUS_UUID "5f6d4f53-5f43-4f4e-4649-475f53544154"
#define INFO_UUID   "5f6d4f53-5f43-4f4e-4649-475f494e464f"

String provSsid, provPass;
volatile bool saveRequested = false;
BLECharacteristic *statusChar;

void setStatus(const char *s) {
  statusChar->setValue(s);
  statusChar->notify();
  LOG("BLE", "Status -> app: %s", s);
}

String macText(const uint8_t *a) {
  char b[18];
  snprintf(b, sizeof b, "%02X:%02X:%02X:%02X:%02X:%02X", a[0], a[1], a[2], a[3], a[4], a[5]);
  return String(b);
}

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *, esp_ble_gatts_cb_param_t *param) override {
    provState = 1;
    LOG("BLE", "Phone connected (%s)", macText(param->connect.remote_bda).c_str());
  }
  void onDisconnect(BLEServer *s, esp_ble_gatts_cb_param_t *param) override {
    if (provState == 1) provState = 0;
    LOG("BLE", "Phone disconnected (reason 0x%02X); advertising again", param->disconnect.reason);
    s->getAdvertising()->start();
  }
};

// Pairing without a PIN ("Just Works"): accept the phone's request and log the outcome.
class SecurityCallbacks : public BLESecurityCallbacks {
  uint32_t onPassKeyRequest() override { return 0; }
  void onPassKeyNotify(uint32_t) override {}
  bool onSecurityRequest() override { LOG("BLE", "Phone asked to pair"); return true; }
  bool onConfirmPIN(uint32_t) override { return true; }
  void onAuthenticationComplete(esp_ble_auth_cmpl_t r) override {
    if (r.success) LOG("BLE", "Paired with %s, link encrypted", macText(r.bd_addr).c_str());
    else LOG("BLE", "Pairing with %s failed (reason 0x%02X)", macText(r.bd_addr).c_str(), r.fail_reason);
  }
};

class InfoCallbacks : public BLECharacteristicCallbacks {
  void onRead(BLECharacteristic *) override { LOG("BLE", "App read the board info (device id + claim code)"); }
};

class WriteCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    String v = c->getValue();
    String uuid = c->getUUID().toString();
    if (uuid == SSID_UUID) { provSsid = v; LOG("BLE", "Received Wi-Fi name \"%s\"", v.c_str()); }
    else if (uuid == PASS_UUID) { provPass = v; LOG("BLE", "Received Wi-Fi password (%d chars)", v.length()); }
    else if (uuid == CMD_UUID) {
      LOG("BLE", "Received command \"%s\"", v.c_str());
      if (v == "SAVE") saveRequested = true;
    }
  }
};

void runSetupMode() {
  provisioningMode = true;
  String name = String("WQ-Setup-") + gDeviceId.substring(3);
  LOG("BLE", "Setup mode: advertising as \"%s\" - open the app, Devices -> Add a board", name.c_str());

  BLEDevice::init(name.c_str());
  // No PIN: "Just Works" pairing with LE Secure Connections. The link is encrypted (the Wi-Fi
  // password is not sent in the clear) but not protected against an active attacker in
  // range during setup; boards are only in setup mode on first boot or after a BOOT-button reset.
  BLEDevice::setSecurityCallbacks(new SecurityCallbacks());
  BLESecurity::setCapability(ESP_IO_CAP_NONE);
  BLESecurity::setAuthenticationMode(true, false, true);   // bonding, no MITM, secure connections

  BLEServer *server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());
  BLEService *svc = server->createService(SVC_UUID);
  auto *cb = new WriteCallbacks();
  const uint32_t ENC_W = ESP_GATT_PERM_WRITE_ENCRYPTED;
  BLECharacteristic *ssidC = svc->createCharacteristic(SSID_UUID, BLECharacteristic::PROPERTY_WRITE);
  ssidC->setAccessPermissions(ENC_W); ssidC->setCallbacks(cb);
  BLECharacteristic *passC = svc->createCharacteristic(PASS_UUID, BLECharacteristic::PROPERTY_WRITE);
  passC->setAccessPermissions(ENC_W); passC->setCallbacks(cb);
  BLECharacteristic *cmdC = svc->createCharacteristic(CMD_UUID, BLECharacteristic::PROPERTY_WRITE);
  cmdC->setAccessPermissions(ENC_W); cmdC->setCallbacks(cb);
  statusChar = svc->createCharacteristic(STATUS_UUID, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  statusChar->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED);
  statusChar->addDescriptor(new BLE2902());
  statusChar->setValue("READY");
  BLECharacteristic *infoC = svc->createCharacteristic(INFO_UUID, BLECharacteristic::PROPERTY_READ);
  infoC->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED);
  infoC->setCallbacks(new InfoCallbacks());
  // Readable only over the encrypted link: the claim code lets the app add this board to
  // the signed-in account (POST /api/v1/devices/claim).
  JsonDocument info;
  info["device_id"] = gDeviceId;
  info["claim_code"] = gClaimCode;
  info["fw"] = FIRMWARE_VERSION;
  String infoJson;
  serializeJson(info, infoJson);
  infoC->setValue(infoJson.c_str());
  svc->start();
  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SVC_UUID);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();
  LOG("BLE", "Advertising; waiting for the app");

  for (;;) {
    if (saveRequested) {
      saveRequested = false;
      if (provSsid.isEmpty()) { LOG("BLE", "SAVE without a Wi-Fi name"); setStatus("FAIL:no ssid"); continue; }
      provState = 2;
      setStatus("TESTING");
      if (connectWiFi(provSsid, provPass, 20000)) {
        prefs.begin("wqcfg", false);
        prefs.putString("ssid", provSsid);
        prefs.putString("pass", provPass);
        prefs.putBool("first_run", false);
        prefs.end();
        LOG("BLE", "Wi-Fi works; saved. Restarting into normal mode");
        provState = 3;
        setStatus("OK");
        delay(2000);              // let the app receive the notification
        ESP.restart();
      } else {
        WiFi.disconnect(true);
        LOG("BLE", "Wi-Fi test failed; telling the app (it can retry)");
        provState = 4;
        setStatus("FAIL:wifi");
        delay(1500);
        provState = 1;
      }
    }
    delay(100);
  }
}

// ===================== setup / loop =====================
bool resetButtonHeld() {
  pinMode(RESET_BUTTON_PIN, INPUT_PULLUP);
  if (digitalRead(RESET_BUTTON_PIN) != LOW) return false;
  uint32_t start = millis();
  while (millis() - start < 3000) {
    if (digitalRead(RESET_BUTTON_PIN) != LOW) return false;
    delay(20);
  }
  return true;
}

void setup() {
  Serial.begin(115200);
  delay(300);
  Serial.println();
  bool haveIdentity = identity::load();
  LOG("BOOT", "Water Quality Monitor v%s, device %s", FIRMWARE_VERSION,
      haveIdentity ? gDeviceId.c_str() : "(no identity yet)");
  LOG("BOOT", "Reset reason: %s | %s rev %d, %d cores, %lu MHz | flash %lu KB | heap %u free",
      resetReasonText(esp_reset_reason()), ESP.getChipModel(), ESP.getChipRevision(), ESP.getChipCores(),
      (unsigned long)ESP.getCpuFreqMHz(), (unsigned long)(ESP.getFlashChipSize() / 1024), ESP.getFreeHeap());
  uint8_t mac[6];
  esp_read_mac(mac, ESP_MAC_WIFI_STA);   // from eFuse; WiFi.macAddress() is zeros before Wi-Fi starts
  LOG("BOOT", "Wi-Fi MAC %s | server %s", macText(mac).c_str(), API_BASE_URL);
  if (!haveIdentity) identity::waitForIdentity();   // never returns; restarts once saved
  dataMutex = xSemaphoreCreateMutex();

  if (resetButtonHeld()) {
    LOG("BOOT", "BOOT button held 3 s: clearing Wi-Fi settings, entering setup mode");
    prefs.begin("wqcfg", false);
    prefs.clear();
    prefs.end();
  }

  prefs.begin("wqcfg", true);
  bool firstRun = prefs.getBool("first_run", true);
  String savedSsid = prefs.getString("ssid", "");
  bool haveSsid = savedSsid.length() > 0;
  prefs.end();
  LOG("BOOT", "Saved settings: first_run=%s, Wi-Fi %s", firstRun ? "yes" : "no",
      haveSsid ? ("\"" + savedSsid + "\"").c_str() : "(none)");

  xTaskCreatePinnedToCore(ledTask, "leds", 3072, nullptr, 1, nullptr, 0);

  if (firstRun || !haveSsid) {
    runSetupMode();   // never returns; reboots after a successful save
  }

  LOG("BOOT", "Normal mode: sensors + LEDs on core 0, Wi-Fi + uploads on core 1");
  xTaskCreatePinnedToCore(sensorTask, "sensors", 6144, nullptr, 2, nullptr, 0);
  xTaskCreatePinnedToCore(networkTask, "network", 10240, nullptr, 2, nullptr, 1);
}

void loop() {
  vTaskDelete(nullptr);   // all work happens in the tasks above
}
