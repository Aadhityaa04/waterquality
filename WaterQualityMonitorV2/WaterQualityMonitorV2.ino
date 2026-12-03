/*
 * Water Quality Monitor v2 (LilyGO T-Display / ESP32)
 * ------------------------------------------------------------------
 * First boot (first_run == true in NVS):
 *   Starts BLE setup mode. The mobile app connects (6-digit PIN from
 *   device_secret.h), reads the device id + claim code (to add the board to
 *   the user's account), writes Wi-Fi SSID + password and sends "SAVE".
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
 * Before building: run tools/provision.py to create device_secret.h.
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
#include "config.h"
#include "sensors.h"

#if __has_include("device_secret.h")
#include "device_secret.h"
#else
#error "device_secret.h missing: run  python tools/provision.py  to generate this board's identity"
#endif
#ifndef CLAIM_CODE
#error "device_secret.h has no CLAIM_CODE: re-run  python tools/provision.py --force  (boards are now claimed from the app)"
#endif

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
    Serial.printf("[core %d] pH=%.2f (modbus %.2f) ORP=%.0f DO=%.2f O2Sat=%.1f Temp=%.1f\n", xPortGetCoreID(),
                  d.ph, d.phModbus, d.orp, d.dissolvedOxygen, d.oxygenSaturation, d.temperature);
    vTaskDelay(pdMS_TO_TICKS(2000));
  }
}

// ===================== API client =====================
bool apiRequest(const char *method, const String &path, const String &body, String &response, int &code) {
  String url = String(API_BASE_URL) + path;
  HTTPClient http;
  WiFiClientSecure secure;
  WiFiClient plain;
  if (url.startsWith("https://")) {
    if (strlen(API_ROOT_CA) > 0) secure.setCACert(API_ROOT_CA);
    else secure.setInsecure();   // testing only, see config.h
    if (!http.begin(secure, url)) { code = -1; return false; }
  } else {
    if (!http.begin(plain, url)) { code = -1; return false; }
  }
  // Render's free plan sleeps after 15 min idle; its proxy holds the request while the
  // service wakes (~50 s), so wait up to 60 s. Failed uploads stay queued and are retried.
  http.setConnectTimeout(15000);
  http.setTimeout(60000);
  http.addHeader("X-Device-Id", DEVICE_ID);
  http.addHeader("X-Device-Key", DEVICE_KEY);
  if (strcmp(method, "POST") == 0) {
    http.addHeader("Content-Type", "application/json");
    code = http.POST(body);
  } else {
    code = http.GET();
  }
  response = code > 0 ? http.getString() : http.errorToString(code);
  http.end();
  return code >= 200 && code < 300;
}

// ===================== Schedule =====================
int frequencyCount = DEFAULT_FREQUENCY_COUNT;   // sends per day
int lastTriggeredMinute = -1;
int lastDay = -1;

void loadSchedule() {
  prefs.begin("schedule", true);
  frequencyCount = prefs.getInt("freq_count", DEFAULT_FREQUENCY_COUNT);
  prefs.end();
}

void fetchSchedule() {
  String resp; int code;
  if (!apiRequest("GET", "/api/v1/device/schedule", "", resp, code)) {
    Serial.printf("Schedule fetch failed (%d): %s\n", code, resp.c_str());
    serverOk = code > 0 && code != 401;   // 401 = this board isn't registered on the server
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
    Serial.printf("New schedule: %d sends per day (about every %.1f min)\n", count, 1440.0f / count);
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
  else pendingHead = (pendingHead + 1) % PENDING_MAX;   // drop the oldest when full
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
  Serial.printf("[core %d] POST reading -> %d %s\n", xPortGetCoreID(), code, ok ? "" : resp.c_str());
  serverOk = code > 0 && code != 401;
  return ok;
}

void flushPending() {
  while (pendingCount > 0 && WiFi.status() == WL_CONNECTED) {
    if (!postReading(pending[pendingHead])) return;
    pendingHead = (pendingHead + 1) % PENDING_MAX;
    pendingCount--;
  }
}

// ===================== Network task (core 1) =====================
bool connectWiFi(const String &ssid, const String &pass, uint32_t timeoutMs) {
  WiFi.mode(WIFI_STA);
  WiFi.begin(ssid.c_str(), pass.c_str());
  uint32_t start = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - start < timeoutMs) vTaskDelay(pdMS_TO_TICKS(250));
  return WiFi.status() == WL_CONNECTED;
}

void networkTask(void *) {
  prefs.begin("wqcfg", true);
  String ssid = prefs.getString("ssid", "");
  String pass = prefs.getString("pass", "");
  prefs.end();
  loadSchedule();

  bool timeConfigured = false;
  uint32_t lastScheduleFetch = 0, lastWifiAttempt = 0;

  for (;;) {
    if (WiFi.status() != WL_CONNECTED) {
      wifiOk = false;
      if (lastWifiAttempt == 0 || millis() - lastWifiAttempt > 30000) {
        lastWifiAttempt = millis();
        Serial.printf("[core %d] Connecting to Wi-Fi \"%s\"...\n", xPortGetCoreID(), ssid.c_str());
        if (connectWiFi(ssid, pass, 20000)) {
          Serial.println("Wi-Fi connected, IP " + WiFi.localIP().toString());
        } else {
          Serial.println("Wi-Fi connect failed, retrying in 30 s (hold GPIO0 at boot to re-run setup)");
        }
      }
    } else {
      wifiOk = true;
      if (!timeConfigured) {
        configTime(19800, 0, "pool.ntp.org", "time.google.com", "time.cloudflare.com");   // IST
        timeConfigured = true;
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
      Serial.printf("Transmission %d of %d\n", index + 1, frequencyCount);
      if (WiFi.status() == WL_CONNECTED && postReading(r)) {
        lastUploadOk = true;
        blinkRequest = true;
      } else {
        lastUploadOk = false;
        queueReading(r);
        Serial.printf("Stored for later (%d waiting)\n", pendingCount);
      }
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
  Serial.printf("BLE status: %s\n", s);
}

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *) override { provState = 1; }
  void onDisconnect(BLEServer *s) override {
    if (provState == 1) provState = 0;
    s->getAdvertising()->start();
  }
};

class WriteCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    String v = c->getValue();
    String uuid = c->getUUID().toString();
    if (uuid == SSID_UUID) provSsid = v;
    else if (uuid == PASS_UUID) provPass = v;
    else if (uuid == CMD_UUID && v == "SAVE") saveRequested = true;
  }
};

void runSetupMode() {
  provisioningMode = true;
  String name = String("WQ-Setup-") + String(DEVICE_ID).substring(3);
  Serial.printf("First run: BLE setup mode as \"%s\" (PIN %06d)\n", name.c_str(), BLE_PIN);

  BLEDevice::init(name.c_str());
  // Passkey pairing with the fixed 6-digit PIN from device_secret.h (printed on the board label):
  // bonding + MITM protection + LE Secure Connections; the board "displays" the PIN, the phone types it.
  BLESecurity::setPassKey(true, BLE_PIN);
  BLESecurity::setCapability(ESP_IO_CAP_OUT);
  BLESecurity::setAuthenticationMode(true, true, true);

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
  // Readable only over the PIN-paired, encrypted link: the claim code lets the app add this
  // board to the signed-in account (POST /api/v1/devices/claim).
  infoC->setValue((String("{\"device_id\":\"") + DEVICE_ID + "\",\"claim_code\":\"" CLAIM_CODE
                   "\",\"fw\":\"" FIRMWARE_VERSION "\"}").c_str());
  svc->start();
  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SVC_UUID);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();

  for (;;) {
    if (saveRequested) {
      saveRequested = false;
      if (provSsid.isEmpty()) { setStatus("FAIL:no ssid"); continue; }
      provState = 2;
      setStatus("TESTING");
      if (connectWiFi(provSsid, provPass, 20000)) {
        prefs.begin("wqcfg", false);
        prefs.putString("ssid", provSsid);
        prefs.putString("pass", provPass);
        prefs.putBool("first_run", false);
        prefs.end();
        provState = 3;
        setStatus("OK");
        delay(2000);              // let the app receive the notification
        ESP.restart();
      } else {
        WiFi.disconnect(true);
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
  Serial.printf("\nWater Quality Monitor v%s, device %s\n", FIRMWARE_VERSION, DEVICE_ID);
  dataMutex = xSemaphoreCreateMutex();

  if (resetButtonHeld()) {
    Serial.println("Button held: clearing Wi-Fi settings");
    prefs.begin("wqcfg", false);
    prefs.clear();
    prefs.end();
  }

  prefs.begin("wqcfg", true);
  bool firstRun = prefs.getBool("first_run", true);
  bool haveSsid = prefs.getString("ssid", "").length() > 0;
  prefs.end();

  xTaskCreatePinnedToCore(ledTask, "leds", 3072, nullptr, 1, nullptr, 0);

  if (firstRun || !haveSsid) {
    runSetupMode();   // never returns; reboots after a successful save
  }

  xTaskCreatePinnedToCore(sensorTask, "sensors", 6144, nullptr, 2, nullptr, 0);
  xTaskCreatePinnedToCore(networkTask, "network", 10240, nullptr, 2, nullptr, 1);
}

void loop() {
  vTaskDelete(nullptr);   // all work happens in the tasks above
}
