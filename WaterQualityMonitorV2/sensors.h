#pragma once
// Sensor drivers, unchanged in behaviour from the original firmware
// (raw Modbus RTU frames on Serial2, DS18B20, analog pH).
#include <Arduino.h>
#include <OneWire.h>
#include <DallasTemperature.h>
#include "config.h"
#include "log.h"

struct SensorData {
  float ph = NAN;            // final pH (Modbus if valid, else analog)
  float phModbus = -1;
  float orp = NAN;           // mV
  float dissolvedOxygen = NAN;
  float oxygenSaturation = NAN;
  float temperature = NAN;
  bool  valid = false;
};

namespace sensors {

OneWire oneWire(ONE_WIRE_PIN);
DallasTemperature ds18b20(&oneWire);
int phFormatIndex = -1;

uint16_t crc16(const uint8_t *buf, int len) {
  uint16_t crc = 0xFFFF;
  for (int i = 0; i < len; i++) {
    crc ^= buf[i];
    for (int b = 0; b < 8; b++) crc = (crc & 1) ? (crc >> 1) ^ 0xA001 : crc >> 1;
  }
  return crc;
}

bool crcOk(const uint8_t *buf, int len) {
  uint16_t c = crc16(buf, len - 2);
  return buf[len - 2] == (c & 0xFF) && buf[len - 1] == (c >> 8);
}

void buildRequest(uint8_t *f, uint8_t addr, uint16_t reg, uint16_t count) {
  f[0] = addr; f[1] = 0x03; f[2] = reg >> 8; f[3] = reg & 0xFF; f[4] = count >> 8; f[5] = count & 0xFF;
  uint16_t c = crc16(f, 6);
  f[6] = c & 0xFF; f[7] = c >> 8;
}

// Logs a probe going offline / coming back (once per change, not every 2 s).
void noteProbe(const char *name, uint8_t addr, bool ok, const char *why, int bytes) {
  static uint8_t state[8] = {0};   // 0 unknown, 1 ok, 2 failing
  uint8_t now = ok ? 1 : 2;
  if (state[addr & 7] == now) return;
  state[addr & 7] = now;
  if (ok) LOG("SENSOR", "%s (Modbus addr %d) answering", name, addr);
  else LOG("SENSOR", "%s (Modbus addr %d) not answering: %s (%d bytes back) - check wiring/power/address",
           name, addr, why, bytes);
}

void dumpFrame(const char *dir, const uint8_t *b, int n) {
#if LOG_MODBUS_RAW
  char hex[64] = {0};
  for (int i = 0; i < n && i < 20; i++) sprintf(hex + i * 3, "%02X ", b[i]);
  LOG("MODBUS", "%s %s", dir, hex);
#endif
}

int transact(const uint8_t *req, uint8_t *buf, uint32_t extraDelayMs = 0) {
  unsigned long t0 = millis();
  while (Serial2.available() && millis() - t0 < 50) { Serial2.read(); delay(1); }
  digitalWrite(RS485_DE_PIN, HIGH);
  delay(5);
  Serial2.write(req, 8);
  Serial2.flush();
  delay(5);
  digitalWrite(RS485_DE_PIN, LOW);
  if (extraDelayMs) delay(extraDelayMs);
  memset(buf, 0, 20);
  int n = 0;
  t0 = millis();
  while (millis() - t0 < 500 && n < 20) {
    if (Serial2.available() > 0) { buf[n++] = Serial2.read(); delay(2); }
    else delay(1);
  }
  dumpFrame("->", req, 8);
  dumpFrame("<-", buf, n);
  return n;
}

float beFloat(const uint8_t *p) {
  uint32_t raw = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
  float f; memcpy(&f, &raw, 4); return f;
}

struct PhFormat { bool bigEndian; float divisor; };
const PhFormat PH_FORMATS[8] = {
  {true, 100}, {false, 100}, {true, 10}, {false, 10}, {true, 1000}, {false, 1000}, {true, 1}, {false, 1}};

float phScore(float ph) {
  if (ph >= 6 && ph <= 9) return 100;
  if ((ph >= 4 && ph < 6) || (ph > 9 && ph <= 11)) return 50;
  if ((ph >= 0 && ph < 4) || (ph > 11 && ph <= 14)) return 10;
  return 0;
}

float readPhModbus() {
  uint8_t req[8], buf[20];
  buildRequest(req, PH_ADDR, 0, 2);
  int n = transact(req, buf);
  if (n < 9 || buf[0] != PH_ADDR || buf[1] != 3 || buf[2] != 4 || !crcOk(buf, 9)) {
    noteProbe("pH probe", PH_ADDR, false, n == 0 ? "no reply" : (n < 9 ? "short reply" : "bad frame/CRC"), n);
    return -1;
  }
  noteProbe("pH probe", PH_ADDR, true, "", n);
  uint16_t le = buf[3] | (buf[4] << 8), be = (buf[3] << 8) | buf[4];
  if (phFormatIndex < 0) {
    float best = 0;
    for (int i = 0; i < 8; i++) {
      float s = phScore((PH_FORMATS[i].bigEndian ? be : le) / PH_FORMATS[i].divisor);
      if (s > best) { best = s; phFormatIndex = i; }
    }
    if (best <= 0) return -1;
    LOG("SENSOR", "pH probe data format: %s-endian / %.0f", PH_FORMATS[phFormatIndex].bigEndian ? "big" : "little",
        PH_FORMATS[phFormatIndex].divisor);
  }
  float ph = (PH_FORMATS[phFormatIndex].bigEndian ? be : le) / PH_FORMATS[phFormatIndex].divisor;
  return (ph < 0 || ph > 14) ? -1 : ph;
}

float readOrp() {
  uint8_t req[8], buf[20];
  buildRequest(req, ORP_ADDR, 0, 1);
  int n = transact(req, buf);
  if (n < 7 || buf[0] != ORP_ADDR || buf[1] != 3 || buf[2] != 2 || !crcOk(buf, 7)) {
    noteProbe("ORP probe", ORP_ADDR, false, n == 0 ? "no reply" : (n < 7 ? "short reply" : "bad frame/CRC"), n);
    return NAN;
  }
  noteProbe("ORP probe", ORP_ADDR, true, "", n);
  int16_t v = (int16_t)((buf[3] << 8) | buf[4]);
  return (v < -1999 || v > 1999) ? NAN : (float)v;
}

// DO sensor: 6 registers = [saturation 0-2, DO mg/L, temperature] as big-endian floats
bool readDo(float &dOut, float &satOut) {
  uint8_t req[8], buf[20];
  buildRequest(req, DO_ADDR, 0, 6);
  int n = transact(req, buf, 100);
  if (n < 17 || buf[0] != DO_ADDR || buf[1] != 3 || buf[2] != 12 || !crcOk(buf, 17)) {
    noteProbe("DO probe", DO_ADDR, false, n == 0 ? "no reply" : (n < 17 ? "short reply" : "bad frame/CRC"), n);
    return false;
  }
  noteProbe("DO probe", DO_ADDR, true, "", n);
  float sat = beFloat(&buf[3]), d = beFloat(&buf[7]);
  if (d < 0 || d > 50) return false;
  dOut = d;
  satOut = (sat >= 0 && sat <= 2) ? sat * 100.0f : NAN;
  return true;
}

void begin() {
  Serial2.begin(MODBUS_BAUD, SERIAL_8N1, RS485_RX_PIN, RS485_TX_PIN);
  pinMode(RS485_DE_PIN, OUTPUT);
  digitalWrite(RS485_DE_PIN, LOW);
  analogSetAttenuation(ADC_11db);
  ds18b20.begin();
  LOG("SENSOR", "RS-485 Modbus on RX %d / TX %d / DE %d at %d baud; DS18B20 on GPIO %d (%d found); analog pH on GPIO %d",
      RS485_RX_PIN, RS485_TX_PIN, RS485_DE_PIN, MODBUS_BAUD, ONE_WIRE_PIN, ds18b20.getDeviceCount(), PH_ANALOG_PIN);
}

SensorData readAll() {
  SensorData s;
  ds18b20.requestTemperatures();
  float t = ds18b20.getTempCByIndex(0);
  s.temperature = (t == DEVICE_DISCONNECTED_C) ? NAN : t;
  static int tempState = 0;
  if (tempState != (isnan(s.temperature) ? 2 : 1)) {
    tempState = isnan(s.temperature) ? 2 : 1;
    LOG("SENSOR", "DS18B20 temperature probe %s", tempState == 1 ? "answering" : "not found - check GPIO wiring and 4.7k pull-up");
  }

  long sum = 0;
  for (int i = 0; i < 10; i++) { sum += analogRead(PH_ANALOG_PIN); delay(10); }
  float v = (float)(sum * (3.18 / 4096.0) / 10.0);
  float phAnalog = (float)(7.0 + (2.5 - v) / 0.18);

  if (!readDo(s.dissolvedOxygen, s.oxygenSaturation)) { s.dissolvedOxygen = NAN; s.oxygenSaturation = NAN; }
  delay(200);
  s.orp = readOrp();
  delay(200);
  s.phModbus = readPhModbus();
  s.ph = (s.phModbus >= 0) ? s.phModbus : phAnalog;
  s.valid = true;
  return s;
}

}  // namespace sensors
