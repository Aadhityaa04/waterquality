/*
 * ESP32 IoT System with Water Quality Sensors
 * ------------------------------------------------------------------
 * Reconstructed from the firmware dumped off the LilyGO T-Display
 * (Ghidra decompile of app0, Arduino-ESP32 core 3.2.1). Logic, timings,
 * pins, Modbus frames, constants and serial messages follow the original
 * binary; see ../backup/FINDINGS.md and ../ghidra_work/sketch_area.c.
 *
 * Board: "LilyGO T-Display", Partition scheme: "No OTA (2MB APP/2MB SPIFFS)"
 * Libraries (Library Manager):
 *   - Firebase Arduino Client Library for ESP8266 and ESP32 (Mobizt)
 *   - MQTT (Joel Gaehwiler, "arduino-mqtt")
 *   - ArduinoJson (Benoit Blanchon, v7)
 *   - Adafruit NeoPixel
 *   - OneWire, DallasTemperature
 *
 * Copy secrets.h.example -> secrets.h and fill in your credentials.
 */

#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <Preferences.h>
#include <time.h>
#include <sys/time.h>
#include <Firebase_ESP_Client.h>
#include <addons/TokenHelper.h>
#include <MQTTClient.h>
#include <ArduinoJson.h>
#include <Adafruit_NeoPixel.h>
#include <OneWire.h>
#include <DallasTemperature.h>
#include "secrets.h"

// ===================== Pins (from disassembly) =====================
#define LED_PIN          13   // blinks after each successful publish
#define NEOPIXEL_PIN      5   // 12-LED status strip
#define NEOPIXEL_COUNT   12
#define ONE_WIRE_PIN      4   // DS18B20 temperature probe
#define PH_ANALOG_PIN    36   // analog pH probe (fallback when Modbus pH fails)
#define RS485_RX_PIN     26
#define RS485_TX_PIN     27
#define RS485_DE_PIN     25   // HIGH while transmitting
#define MODBUS_BAUD    4800

// Modbus slave addresses
#define DO_ADDR   1
#define ORP_ADDR  2
#define PH_ADDR   3

// ===================== Identity / topics =====================
#define FIREBASE_DEVICE_ID "1234567890123"   // key under /deviceFeedFrequencies
#define MQTT_IMEI          "1234567890124"   // "imei" field in the MQTT payload
#define DEVICE_LAT  11.11
#define DEVICE_LON  11.11
#define AWS_IOT_PUBLISH_TOPIC   "esp32/pub"
#define AWS_IOT_SUBSCRIBE_TOPIC "esp32/sub"

// ===================== Timing =====================
#define WIFI_CHECK_MS        10000UL
#define NTP_RETRY_MS         60000UL
#define SENSOR_READ_MS        2000UL
#define FIREBASE_READ_MS    300000UL   // 5 minutes (messages say "hourly")
#define STATUS_PRINT_MS      30000UL
#define SCHEDULE_CHECK_MS     1000UL
#define MAX_TRANSMISSIONS_PER_DAY 1440

static const char *SEP = "========================================";

// ===================== Globals =====================
OneWire oneWire(ONE_WIRE_PIN);
DallasTemperature tempSensors(&oneWire);
WiFiClientSecure net;
MQTTClient mqtt(1024, 1024);
Adafruit_NeoPixel strip(NEOPIXEL_COUNT, NEOPIXEL_PIN, NEO_RGB + NEO_KHZ800);
FirebaseData   fbdo;
FirebaseAuth   fbAuth;
FirebaseConfig fbConfig;
Preferences    prefs;
String firebasePath = "/deviceFeedFrequencies";

// Status flags (drive the NeoPixel groups)
bool wifiConnected  = false;   // LEDs 0-2
bool firebaseLed    = false;   // LEDs 3-5
bool mqttLed        = false;   // LEDs 6-8
bool systemLed      = true;    // LEDs 9-11 (never changes)

bool timeSynced     = false;
bool firebaseReady  = false;
bool mqttConnected  = false;
bool cacheLoaded    = false;
bool scheduleCalculated = false;

struct Schedule {
  int freqCount = 0;
  int intervalSec = 0;
  unsigned long lastUpdate = 0;   // millis()
  bool isValid = false;
} schedule;
String freqDuration = "";

int lastTriggeredMinute = -1;
int currentTransmissionIndex = 0;
int lastDay = -1;

// Sensor values
float phValue = 0, phModbus = -1, orpValue = -9999;
float tdsValue = 0;          // never measured in the original firmware (always 0)
float turbidityValue = 0;    // never measured in the original firmware (always 0)
float temperature = 0;
float doValue = -1, o2Saturation = -1, doSingle = -1;
int   phFormatIndex = -1;    // cached auto-detected pH register format

unsigned long lastWifiCheck = 0, lastNtpRetry = 0, lastSensorRead = 0;
unsigned long lastFirebaseRead = 0, lastStatusPrint = 0, lastScheduleCheck = 0;
int timeStatusCounter = 0;

// ===================== NeoPixel status =====================
void updateLEDs() {
  const uint32_t ON = 0x00FF00, OFF = 0xFF0000;   // green / red
  for (int i = 0; i < 3; i++)  strip.setPixelColor(i, wifiConnected ? ON : OFF);
  for (int i = 3; i < 6; i++)  strip.setPixelColor(i, firebaseLed   ? ON : OFF);
  for (int i = 6; i < 9; i++)  strip.setPixelColor(i, mqttLed       ? ON : OFF);
  for (int i = 9; i < 12; i++) strip.setPixelColor(i, systemLed     ? ON : OFF);
  strip.show();
}

// ===================== Modbus RTU (raw frames) =====================
uint16_t modbusCRC(const uint8_t *buf, int len) {
  uint16_t crc = 0xFFFF;
  for (int i = 0; i < len; i++) {
    crc ^= buf[i];
    for (int b = 0; b < 8; b++) crc = (crc & 1) ? (crc >> 1) ^ 0xA001 : crc >> 1;
  }
  return crc;
}

bool checkCRC(const uint8_t *buf, int len) {
  uint16_t crc = modbusCRC(buf, len - 2);
  return buf[len - 2] == (crc & 0xFF) && buf[len - 1] == (crc >> 8);
}

void clearRS485Buffer() {
  unsigned long start = millis();
  while (Serial2.available() && millis() - start < 50) { Serial2.read(); delay(1); }
}

void sendFrame(const uint8_t *frame) {
  clearRS485Buffer();
  digitalWrite(RS485_DE_PIN, HIGH);
  delay(5);
  Serial2.write(frame, 8);
  Serial2.flush();
  delay(5);
  digitalWrite(RS485_DE_PIN, LOW);
}

void buildRequest(uint8_t *f, uint8_t addr, uint16_t reg, uint16_t count) {
  f[0] = addr; f[1] = 0x03;
  f[2] = reg >> 8; f[3] = reg & 0xFF;
  f[4] = count >> 8; f[5] = count & 0xFF;
  uint16_t crc = modbusCRC(f, 6);
  f[6] = crc & 0xFF; f[7] = crc >> 8;
}

// Reads for up to 500 ms (or 20 bytes). Returns bytes received.
int readResponse(uint8_t *buf) {
  memset(buf, 0, 20);
  unsigned long start = millis();
  int n = 0;
  while (millis() - start < 500 && n < 20) {
    if (Serial2.available() > 0) { buf[n++] = Serial2.read(); delay(2); }
  }
  return n;
}

float beFloat(const uint8_t *p) {
  uint32_t raw = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
  float f; memcpy(&f, &raw, 4); return f;
}

// pH: 2 registers from address 3. Format (byte order x divisor) auto-detected once.
struct PhFormat { bool bigEndian; float divisor; };
const PhFormat PH_FORMATS[8] = {
  {true, 100.0f}, {false, 100.0f}, {true, 10.0f}, {false, 10.0f},
  {true, 1000.0f}, {false, 1000.0f}, {true, 1.0f}, {false, 1.0f}
};

float phScore(float ph) {
  if (ph >= 6.0f && ph <= 9.0f) return 100.0f;
  if ((ph >= 4.0f && ph < 6.0f) || (ph > 9.0f && ph <= 11.0f)) return 50.0f;
  if ((ph >= 0.0f && ph < 4.0f) || (ph > 11.0f && ph <= 14.0f)) return 10.0f;
  return 0;
}

float readPHModbus() {
  uint8_t req[8], buf[20];
  buildRequest(req, PH_ADDR, 0x0000, 2);
  sendFrame(req);
  int n = readResponse(buf);
  if (n < 9 || buf[0] != PH_ADDR || buf[1] != 0x03 || buf[2] != 0x04 || !checkCRC(buf, 9)) return -1.0f;

  uint16_t le = buf[3] | (buf[4] << 8), be = (buf[3] << 8) | buf[4];
  if (phFormatIndex == -1) {
    float best = 0; int bestIdx = -1;
    for (int i = 0; i < 8; i++) {
      float v = (PH_FORMATS[i].bigEndian ? be : le) / PH_FORMATS[i].divisor;
      float s = phScore(v);
      if (s > best) { best = s; bestIdx = i; }
    }
    if (best <= 0) return -1.0f;
    phFormatIndex = bestIdx;
  }
  const PhFormat &f = PH_FORMATS[phFormatIndex];
  float ph = (f.bigEndian ? be : le) / f.divisor;
  return (ph < 0 || ph > 14.0f) ? -1.0f : ph;
}

// ORP: 1 register from address 2, signed mV, valid -1999..1999
float readORP() {
  uint8_t req[8], buf[20];
  buildRequest(req, ORP_ADDR, 0x0000, 1);
  sendFrame(req);
  int n = readResponse(buf);
  if (n < 7 || buf[0] != ORP_ADDR || buf[1] != 0x03 || buf[2] != 0x02 || !checkCRC(buf, 7)) return -9999.0f;
  int16_t v = (int16_t)((buf[3] << 8) | buf[4]);
  if (v < -1999 || v > 1999) return -9999.0f;
  return (float)v;
}

// DO: 6 registers from address 1 = 3 big-endian floats [saturation(0-2), DO mg/L, temp]
float readDO() {
  uint8_t req[8], buf[20];
  buildRequest(req, DO_ADDR, 0x0000, 6);
  sendFrame(req);
  int n = readResponse(buf);
  if (n < 17 || buf[0] != DO_ADDR || buf[1] != 0x03 || buf[2] != 0x0C || !checkCRC(buf, 17)) return -1.0f;
  float d = beFloat(&buf[7]);
  return (d >= 0 && d <= 50.0f) ? d : -1.0f;
}

bool readDOFull(float *dissolvedOxygen, float *saturation, float *doTemp) {
  const uint8_t req[8] = {0x01, 0x03, 0x00, 0x00, 0x00, 0x06, 0xC5, 0xC8};
  uint8_t buf[20];
  sendFrame(req);
  delay(100);
  int n = readResponse(buf);
  if (n < 17 || buf[0] != 0x01 || buf[1] != 0x03 || buf[2] != 0x0C) {
    *dissolvedOxygen = *saturation = *doTemp = -1.0f;
    return false;
  }
  float sat = beFloat(&buf[3]), d = beFloat(&buf[7]), t = beFloat(&buf[11]);
  if (sat < 0 || sat > 2.0f || d < 0 || d > 50.0f || t < -50.0f || t > 100.0f) {
    *dissolvedOxygen = *saturation = *doTemp = -1.0f;
    return false;
  }
  *dissolvedOxygen = d;
  *saturation = 100.0f * sat;
  *doTemp = t;
  return true;
}

void initSensors() {
  Serial2.begin(MODBUS_BAUD, SERIAL_8N1, RS485_RX_PIN, RS485_TX_PIN);
  pinMode(RS485_DE_PIN, OUTPUT);
  digitalWrite(RS485_DE_PIN, LOW);
  Serial.println("Water quality sensors initialized");
  Serial.printf("DO Sensor  - Address: 0x%02X\n", DO_ADDR);
  Serial.printf("ORP Sensor - Address: 0x%02X\n", ORP_ADDR);
  Serial.printf("pH Sensor  - Address: 0x%02X\n", PH_ADDR);
}

// DS18B20 temperature + analog pH (averaged over 10 samples)
void readAnalogSensors() {
  tempSensors.begin();
  tempSensors.requestTemperatures();
  temperature = tempSensors.getTempCByIndex(0);

  long sum = 0;
  for (int i = 0; i < 10; i++) { sum += analogRead(PH_ANALOG_PIN); delay(10); }
  float voltage = (float)((double)sum * (3.18 / 4096.0) / 10.0);
  phValue = (float)(7.0 + (2.5 - voltage) / 0.18);
  if (phModbus >= 0.0f) phValue = phModbus;   // prefer Modbus pH when valid
}

void readModbusSensors() {
  doSingle = readDO();
  delay(200);
  orpValue = readORP();
  delay(200);
  phModbus = readPHModbus();
  delay(200);
  float doTemp;
  if (!readDOFull(&doValue, &o2Saturation, &doTemp)) {
    doValue = doSingle;
    o2Saturation = -1.0f;
  }
}

void readSensors() {
  readAnalogSensors();
  readModbusSensors();
  Serial.printf("Sensors - pH: %.2f (Modbus: %.2f) | ORP: %.0f mV | DO: %.2f mg/L | O2Sat: %.1f%% | Temp: %.1f\n",
                phValue, phModbus, orpValue, doValue, o2Saturation, temperature);
}

// ===================== Wi-Fi =====================
void printWiFiInfo() {
  Serial.println();
  Serial.println("=== WIFI CONNECTED SUCCESSFULLY ===");
  Serial.println("IP Address: " + WiFi.localIP().toString());
  Serial.println("Gateway: " + WiFi.gatewayIP().toString());
  Serial.println("Subnet: " + WiFi.subnetMask().toString());
  Serial.println("DNS: " + WiFi.dnsIP().toString());
  Serial.println("Signal Strength: " + String(WiFi.RSSI()) + " dBm");
  Serial.println(SEP);
}

bool connectWiFi() {
  WiFi.mode(WIFI_STA);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  Serial.print("Connecting to WiFi");
  int attempts = 0;
  while (WiFi.status() != WL_CONNECTED && attempts < 40) {
    delay(500);
    Serial.print(".");
    attempts++;
  }
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println(" failed");
    wifiConnected = false;
    updateLEDs();
    return false;
  }
  Serial.println();
  wifiConnected = true;
  updateLEDs();
  printWiFiInfo();
  return true;
}

// ===================== Time =====================
bool setFallbackTime() {
  struct tm t = {};
  t.tm_year = 2024 - 1900; t.tm_mon = 11; t.tm_mday = 12;   // 2024-12-12 00:00:00
  time_t base = mktime(&t);
  struct timeval tv = { (time_t)(base + millis() / 1000), 0 };
  settimeofday(&tv, nullptr);
  time_t now = time(nullptr);
  struct tm lt; localtime_r(&now, &lt);
  Serial.printf("Fallback time set: %04d-%02d-%02d %02d:%02d:%02d IST\n",
                lt.tm_year + 1900, lt.tm_mon + 1, lt.tm_mday, lt.tm_hour, lt.tm_min, lt.tm_sec);
  timeSynced = true;
  return true;
}

bool syncTime() {
  Serial.println("Synchronizing time with NTP (India)...");
  configTime(19800, 0, "pool.ntp.org", "time.google.com", "time.cloudflare.com");
  Serial.print("Waiting for time sync");
  time_t now = time(nullptr);
  int attempts = 0;
  while (now <= 999999999 && attempts < 30) {
    delay(1000);
    Serial.print(".");
    now = time(nullptr);
    attempts++;
    if (attempts % 5 == 0) Serial.printf(" [%d/30] ", attempts);
  }
  Serial.println();
  if (now <= 999999999) {
    Serial.println("NTP sync failed - setting fallback time");
    setFallbackTime();
  } else {
    Serial.println("Time synchronized successfully!");
    struct tm t; localtime_r(&now, &t);
    Serial.printf("Current Local Time (IST): %02d:%02d:%02d on %04d-%02d-%02d\n",
                  t.tm_hour, t.tm_min, t.tm_sec, t.tm_year + 1900, t.tm_mon + 1, t.tm_mday);
    Serial.printf("Unix timestamp: %ld\n", (long)now);
    timeSynced = true;
  }
  return true;
}

// ===================== Schedule =====================
bool hasValidSchedule() { return schedule.isValid && schedule.freqCount > 0; }

String railwayTime(int index) {
  if (!schedule.isValid || index >= schedule.freqCount) return "Invalid";
  int s = index * schedule.intervalSec;
  char buf[16];
  snprintf(buf, sizeof(buf), "%02d%02d hrs", s / 3600, (s % 3600) / 60);
  return String(buf);
}

void saveScheduleCache() {
  if (!schedule.isValid) { Serial.println("No schedule to cache"); return; }
  Serial.println("Saving schedule parameters to cache...");
  prefs.begin("schedule", false);
  prefs.clear();
  prefs.putInt("freq_count", schedule.freqCount);
  prefs.putInt("interval_sec", schedule.intervalSec);
  prefs.putString("freq_duration", freqDuration);
  prefs.putULong("last_update", schedule.lastUpdate);
  prefs.putBool("is_valid", schedule.isValid);
  prefs.end();
  cacheLoaded = true;
  Serial.printf("Schedule cached: %d transmissions, %d sec intervals\n", schedule.freqCount, schedule.intervalSec);
}

void printSampleTimes() {
  int n = min(schedule.freqCount, 10);
  for (int i = 0; i < n; i++) Serial.printf("%d. %s\n", i + 1, railwayTime(i).c_str());
  if (schedule.freqCount > 10) Serial.printf("... and %d more transmissions\n", schedule.freqCount - 10);
}

void loadScheduleCache() {
  Serial.println("Loading schedule parameters from cache...");
  prefs.begin("schedule", true);
  schedule.freqCount   = prefs.getInt("freq_count", 0);
  schedule.intervalSec = prefs.getInt("interval_sec", 0);
  freqDuration         = prefs.getString("freq_duration", "");
  schedule.lastUpdate  = prefs.getULong("last_update", 0);
  schedule.isValid     = prefs.getBool("is_valid", false);
  prefs.end();
  if (schedule.isValid && schedule.freqCount > 0) {
    cacheLoaded = true;
    Serial.printf("Schedule loaded: %d transmissions every %d seconds\n", schedule.freqCount, schedule.intervalSec);
    Serial.printf("Last updated %lu ms ago\n", millis() - schedule.lastUpdate);
    Serial.println("=== SAMPLE TRANSMISSION TIMES ===");
    printSampleTimes();
    Serial.println("===============================");
  } else {
    cacheLoaded = false;
    Serial.println("No valid cached schedule found");
  }
}

// The original also loads from a second namespace, "time", at boot.
void loadScheduleFromPreferences() {
  Serial.println("Loading transmission schedule from Preferences...");
  prefs.begin("time", true);
  int count = prefs.getInt("freq_count", 0);
  if (count == 0) {
    Serial.println("No saved schedule found");
    prefs.end();
    return;
  }
  schedule.freqCount   = count;
  schedule.intervalSec = prefs.getInt("interval_sec", 0);
  freqDuration         = prefs.getString("freq_duration", "");
  schedule.lastUpdate  = prefs.getULong("last_update", 0);
  schedule.isValid     = schedule.freqCount > 0 && schedule.intervalSec > 0;
  prefs.end();
  if (!schedule.isValid) {
    Serial.println("Invalid schedule parameters loaded");
  } else {
    cacheLoaded = true;
    scheduleCalculated = true;
    Serial.printf("Schedule loaded: %d transmissions every %d seconds\n", schedule.freqCount, schedule.intervalSec);
  }
}

void calculateSchedule(int feedFreqSec, int count, const String &duration) {
  Serial.println("=== CALCULATING TRANSMISSION SCHEDULE ===");
  Serial.printf("Data Feed Frequency: %d seconds\n", feedFreqSec);
  Serial.printf("Frequency Count: %d\n", count);
  Serial.printf("Frequency Duration: %s\n", duration.c_str());

  if (duration != "Day" || count < 1 || count > MAX_TRANSMISSIONS_PER_DAY) {
    Serial.println("Invalid parameters for daily schedule calculation");
    Serial.printf("Valid range: 1-%d transmissions per day\n", MAX_TRANSMISSIONS_PER_DAY);
    schedule.isValid = false;
    scheduleCalculated = false;
    return;
  }
  int interval = 86400 / count;
  schedule.freqCount = count;
  schedule.intervalSec = interval;
  freqDuration = duration;
  schedule.isValid = true;
  schedule.lastUpdate = millis();
  scheduleCalculated = true;

  Serial.printf("Interval between transmissions: %d seconds (%.1f minutes)\n", interval, interval / 60.0);
  Serial.println("=== CALCULATED TRANSMISSION SCHEDULE ===");
  Serial.printf("Total transmissions per day: %d\n", count);
  if (count <= 20) {
    Serial.println("Transmission times:");
    for (int i = 0; i < count; i++) Serial.printf("%d. %s\n", i + 1, railwayTime(i).c_str());
  } else {
    Serial.println("First 10 transmission times:");
    for (int i = 0; i < 10; i++) Serial.printf("%d. %s\n", i + 1, railwayTime(i).c_str());
    Serial.println("...");
    Serial.println("Last 5 transmission times:");
    for (int i = count - 5; i < count; i++) Serial.printf("%d. %s\n", i + 1, railwayTime(i).c_str());
  }
  Serial.println(SEP);
}

void initializeFallbackSchedule() {
  Serial.println("Initializing fallback schedule...");
  calculateSchedule(3600, 24, "Day");
  saveScheduleCache();
  Serial.println("Fallback schedule initialized and cached");
}

String getNextTransmissionTime() {
  if (!hasValidSchedule()) return "No cached schedule available";
  time_t now = time(nullptr);
  struct tm t; localtime_r(&now, &t);
  int secNow = t.tm_hour * 3600 + t.tm_min * 60 + t.tm_sec;
  int s = 0;
  for (int i = 0; i < schedule.freqCount; i++) {
    if (secNow < s) return railwayTime(i);
    s += schedule.intervalSec;
  }
  return railwayTime(0) + " (tomorrow)";
}

// Fires once in the first 30 s of each scheduled minute.
bool isTransmissionTime() {
  if (!hasValidSchedule() || !timeSynced) return false;
  time_t now = time(nullptr);
  struct tm t; localtime_r(&now, &t);
  int minuteOfDay = t.tm_hour * 60 + t.tm_min;
  int intervalMin = schedule.intervalSec / 60;
  if (intervalMin <= 0 || minuteOfDay % intervalMin != 0 || t.tm_sec >= 30) return false;
  if (lastTriggeredMinute == minuteOfDay) return false;
  currentTransmissionIndex = minuteOfDay / intervalMin;
  if (currentTransmissionIndex >= schedule.freqCount) return false;

  Serial.printf("TRANSMISSION TIME REACHED (MINUTE-BASED): %s\n", railwayTime(currentTransmissionIndex).c_str());
  Serial.printf("Transmission %d of %d for today\n", currentTransmissionIndex + 1, schedule.freqCount);
  Serial.printf("Current Local Time (IST): %02d:%02d:%02d\n", t.tm_hour, t.tm_min, t.tm_sec);
  lastTriggeredMinute = minuteOfDay;
  return true;
}

// ===================== Firebase =====================
bool initFirebase() {
  Serial.println("Initializing Firebase...");
  fbConfig.service_account.data.client_email = FIREBASE_CLIENT_EMAIL;
  fbConfig.service_account.data.project_id   = FIREBASE_PROJECT_ID;
  fbConfig.service_account.data.private_key  = FIREBASE_PRIVATE_KEY;
  fbConfig.database_url = FIREBASE_DATABASE_URL;
  fbConfig.token_status_callback = tokenStatusCallback;
  Firebase.begin(&fbConfig, &fbAuth);
  Firebase.reconnectWiFi(true);

  Serial.print("Waiting for Firebase");
  for (int i = 0; i < 20 && !Firebase.ready(); i++) { delay(500); Serial.print("."); }
  Serial.println();
  bool ok = Firebase.ready();
  if (!ok) {
    firebaseLed = false;
    updateLEDs();
  } else {
    firebaseReady = true;
    firebaseLed = true;
    updateLEDs();
    Serial.println("Firebase ready - will read data hourly");
  }
  return ok;
}

void parseFirebaseData(FirebaseJson &json) {
  FirebaseJsonData r;
  String base = FIREBASE_DEVICE_ID;
  int feedFreq = 0, count = 0;
  String duration = "", deviceId = "";

  if (json.get(r, base + "/dataFeedFrequencyInSeconds")) {
    feedFreq = r.intValue;
    Serial.printf("Data Feed Frequency: %d seconds\n", feedFreq);
  }
  if (json.get(r, base + "/frequencyCount")) {
    count = r.intValue;
    Serial.printf("Frequency Count: %d\n", count);
  }
  if (json.get(r, base + "/frequencyDuration")) {
    duration = r.stringValue;
    Serial.printf("Frequency Duration: %s\n", duration.c_str());
  }
  if (json.get(r, base + "/deviceId")) {
    deviceId = r.stringValue;
    Serial.printf("Device ID: %s\n", deviceId.c_str());
  }

  if (count > 0 && duration.length() > 0) {
    calculateSchedule(feedFreq, count, duration);
  } else {
    Serial.println("Incomplete schedule data from Firebase - using fallback");
    initializeFallbackSchedule();
  }
}

void readFirebaseData() {
  if (!firebaseReady) {
    Serial.println("Firebase not ready, skipping hourly read");
    return;
  }
  Serial.println("HOURLY: Reading schedule data from Firebase...");
  if (Firebase.RTDB.getJSON(&fbdo, firebasePath.c_str())) {
    if (fbdo.dataType() == "json") {
      FirebaseJson &json = fbdo.jsonObject();
      String pretty;
      json.toString(pretty, true);
      Serial.println("Firebase Data (Hourly Read):");
      Serial.println(pretty);
      parseFirebaseData(json);
      saveScheduleCache();
      Serial.println("Firebase data read and cached successfully");
    }
  } else {
    Serial.println("Firebase hourly read failed: " + fbdo.errorReason());
    Serial.println("Continuing with cached schedule or fallback");
  }
}

// ===================== AWS IoT (MQTT) =====================
void messageHandler(String &topic, String &payload) {
  Serial.println("MQTT: " + topic + " - " + payload);
}

bool connectAWS() {
  if (!timeSynced) {
    Serial.println("Time not synchronized, skipping MQTT");
    mqttLed = false;
    updateLEDs();
    return false;
  }
  net.setCACert(AWS_ROOT_CA);
  net.setCertificate(AWS_DEVICE_CERT);
  net.setPrivateKey(AWS_PRIVATE_KEY);
  mqtt.begin(AWS_IOT_ENDPOINT, 8883, net);
  mqtt.onMessage(messageHandler);

  Serial.print("Connecting to AWS IoT");
  unsigned long start = millis();
  while (!mqtt.connect(AWS_THING_NAME)) {
    if (millis() - start > 10000) {
      Serial.println(" - timeout");
      mqttLed = false;
      updateLEDs();
      return false;
    }
    Serial.print(".");
    delay(100);
  }
  mqtt.subscribe(AWS_IOT_SUBSCRIBE_TOPIC);
  Serial.println(" connected");
  mqttConnected = true;
  mqttLed = true;
  updateLEDs();
  return true;
}

bool publishSensorData() {
  if (!timeSynced || !mqttConnected) {
    mqttLed = false;
    updateLEDs();
    return false;
  }
  Serial.println("Publishing sensor data to AWS MQTT...");

  float phOut = (phModbus >= 0.0f) ? phModbus : phValue;
  JsonDocument doc;
  doc["imei"]                 = MQTT_IMEI;
  doc["timestamp"]            = (long long)time(nullptr);
  doc["ph"]                   = phOut;
  doc["orp"]                  = orpValue;
  doc["totaldissolvedsolids"] = tdsValue;
  doc["turbidity"]            = turbidityValue;
  doc["dissolvedoxygen"]      = doValue;
  doc["oxygensaturation"]     = o2Saturation;
  doc["temperature"]          = temperature;
  doc["transmission_index"]   = currentTransmissionIndex + 1;
  doc["visible_sat"]          = -1;
  doc["lat"]                  = DEVICE_LAT;
  doc["lon"]                  = DEVICE_LON;

  char buffer[1024];
  size_t n = serializeJson(doc, buffer, sizeof(buffer));
  if (n < sizeof(buffer)) buffer[n] = 0;

  if (!mqtt.publish(AWS_IOT_PUBLISH_TOPIC, buffer, strlen(buffer), false, 0)) {
    mqttLed = false;
    updateLEDs();
    Serial.println("MQTT publish failed");
    return false;
  }
  Serial.println("MQTT message published successfully");
  Serial.printf("Data: pH=%.2f | ORP=%.0f mV | TDS=%.1f | Temp=%.1fC | Turbidity=%.1f | DO=%.2f | O2Sat=%.1f%%\n",
                phOut, orpValue, tdsValue, temperature, turbidityValue, doValue, o2Saturation);
  if (hasValidSchedule()) {
    Serial.printf("Railway Time: %s | Transmission %d/%d (calculated)\n",
                  railwayTime(currentTransmissionIndex).c_str(), currentTransmissionIndex + 1, schedule.freqCount);
  } else {
    Serial.printf("Transmission %d (fallback mode)\n", currentTransmissionIndex + 1);
  }
  mqttLed = true;
  updateLEDs();
  digitalWrite(LED_PIN, HIGH); delay(250);
  digitalWrite(LED_PIN, LOW);  delay(250);
  return true;
}

// ===================== Status / maintenance =====================
void printMemoryStatus() {
  Serial.printf("Memory Status: Free Heap: %d bytes | Min Free: %d bytes\n", ESP.getFreeHeap(), ESP.getMinFreeHeap());
  Serial.printf("Largest Free Block: %d bytes | Heap Size: %d bytes\n", ESP.getMaxAllocHeap(), ESP.getHeapSize());
}

void printSystemStatus() {
  Serial.printf("Status: WiFi=%s | Time=%s | Firebase=%s | MQTT=%s | Cache=%s\n",
                WiFi.status() == WL_CONNECTED ? "OK" : "FAIL",
                timeSynced ? "OK" : "FAIL",
                firebaseReady ? "OK" : "FAIL",
                mqttConnected ? "OK" : "FAIL",
                hasValidSchedule() ? "VALID" : "INVALID");
  printMemoryStatus();
  Serial.printf("Sensors: pH=%.2f | TDS=%.1f | Temp=%.1fC | Turbidity=%.1f | DO=%.2f | O2Sat=%.1f%%\n",
                phValue, tdsValue, temperature, turbidityValue, doValue, o2Saturation);
  unsigned long now = millis();
  unsigned long ago  = (now - lastFirebaseRead) / 60000UL;
  unsigned long next = (lastFirebaseRead + FIREBASE_READ_MS - now) / 60000UL;
  if (hasValidSchedule())
    Serial.printf("Firebase: Last read %lu min ago, next in %lu min | Schedule: %d transmissions every %d sec\n",
                  ago, next, schedule.freqCount, schedule.intervalSec);
  else
    Serial.printf("Firebase: Last read %lu min ago, next in %lu min | No valid schedule\n", ago, next);
}

void printTimeStatus() {
  if (!timeSynced) { Serial.println("Time not synchronized yet"); return; }
  time_t now = time(nullptr);
  struct tm t; localtime_r(&now, &t);
  char railway[16], date[16];
  snprintf(railway, sizeof(railway), "%02d%02d hrs", t.tm_hour, t.tm_min);
  snprintf(date, sizeof(date), "%04d-%02d-%02d", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday);
  String next = hasValidSchedule() ? getNextTransmissionTime() : String("No schedule available");
  Serial.printf("Local Time (IST): %s %s | Next transmission: %s | Cache: %s | Unix: %ld\n",
                date, railway, next.c_str(), hasValidSchedule() ? "VALID" : "INVALID", (long)now);
}

void checkConnections() {
  if (!firebaseReady && Firebase.ready()) {
    firebaseReady = true;
    Serial.println("Firebase connection recovered");
  }
  if (mqttConnected && !mqtt.connected()) {
    Serial.println("MQTT reconnecting...");
    mqttConnected = false;
    connectAWS();
  }
}

void checkWiFi() {
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("WiFi reconnecting...");
    if (connectWiFi()) {
      syncTime();
      initFirebase();
      connectAWS();
    }
  }
}

// ===================== setup / loop =====================
void setup() {
  Serial.begin(115200);
  analogSetAttenuation(ADC_11db);
  strip.begin();
  delay(1000);
  updateLEDs();
  pinMode(LED_PIN, OUTPUT);
  initSensors();
  delay(1000);

  Serial.println("ESP32 IoT System with Water Quality Sensors Starting...");
  Serial.println("Features: Hardcoded WiFi | Hourly Firebase Read | Water Quality Sensors | AWS MQTT");
  Serial.println("Water Quality Sensors: pH, ORP, DO via Modbus RTU");
  Serial.println(SEP);
  printMemoryStatus();
  loadScheduleFromPreferences();
  loadScheduleCache();

  Serial.println("Using hardcoded WiFi credentials");
  if (!connectWiFi()) {
    Serial.println("WiFi connection failed - initializing offline fallback schedule");
    setFallbackTime();
    initializeFallbackSchedule();
  } else {
    syncTime();
    if (!initFirebase()) {
      Serial.println("Firebase init failed - using cached or fallback schedule");
    } else {
      readFirebaseData();
    }
    if (!hasValidSchedule()) {
      Serial.println("No valid cache available - initializing fallback schedule");
      initializeFallbackSchedule();
    }
    connectAWS();
  }
  Serial.println("System initialization complete");
  Serial.println(SEP);
  printSystemStatus();
  printTimeStatus();
  updateLEDs();
}

void loop() {
  unsigned long now = millis();
  updateLEDs();
  checkConnections();

  if (now - lastWifiCheck > WIFI_CHECK_MS) {
    lastWifiCheck = now;
    checkWiFi();
    if (!timeSynced && WiFi.status() == WL_CONNECTED && now - lastNtpRetry > NTP_RETRY_MS) {
      lastNtpRetry = now;
      Serial.println("Retrying NTP sync...");
      syncTime();
    }
  }

  if (now - lastSensorRead > SENSOR_READ_MS) {
    lastSensorRead = now;
    readSensors();
  }

  if (firebaseReady && now - lastFirebaseRead > FIREBASE_READ_MS) {
    lastFirebaseRead = now;
    Serial.println("HOURLY TRIGGER: Reading Firebase data...");
    readFirebaseData();
  }

  if (now - lastStatusPrint > STATUS_PRINT_MS) {
    lastStatusPrint = now;
    printSystemStatus();
  }

  if (now - lastScheduleCheck > SCHEDULE_CHECK_MS) {
    lastScheduleCheck = now;
    if (timeSynced) {
      time_t t = time(nullptr);
      struct tm lt; localtime_r(&t, &lt);
      if (lt.tm_mday != lastDay) {
        lastDay = lt.tm_mday;
        lastTriggeredMinute = -1;
        Serial.println("New day detected - resetting transmission flag");
      }
    }
    if (timeStatusCounter + 1 < 30) {
      timeStatusCounter++;
    } else {
      timeStatusCounter = 0;
      printTimeStatus();
    }
    if (isTransmissionTime()) {
      Serial.println("SCHEDULED TRANSMISSION TIME REACHED (CALCULATED)!");
      Serial.println(SEP);
      if (!mqttConnected) {
        Serial.println("MQTT not connected - attempting to reconnect...");
        connectAWS();
      }
      if (mqttConnected) publishSensorData();
      Serial.println(SEP);
      delay(1000);
    }
  }

  if (mqttConnected) mqtt.loop();
  delay(50);
}
