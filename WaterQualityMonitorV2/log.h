#pragma once
// Serial logging: open the Serial Monitor at 115200 baud.
//
//   [   12.345] [WIFI ] c1 Connected to "MyNet", IP 192.168.1.20, RSSI -61 dBm
//    ^ seconds since boot  ^ area  ^ CPU core
//
// Areas: BOOT, IDENT, BLE, WIFI, TIME, HTTP, SCHED, SEND, SENSOR, STAT. Secrets (device key,
// claim code, Wi-Fi password) are never printed. Set LOG_SENSOR_EVERY_MS / LOG_MODBUS_RAW
// in config.h to change how chatty the sensor logs are.
#include <Arduino.h>

// Integer seconds.milliseconds: no double maths (soft-float helpers live in scarce IRAM).
#define LOG(area, fmt, ...)                                                                  \
  do {                                                                                       \
    uint32_t _ms = millis();                                                                 \
    Serial.printf("[%5lu.%03lu] [%-6s] c%d " fmt "\n", (unsigned long)(_ms / 1000),          \
                  (unsigned long)(_ms % 1000), area, xPortGetCoreID(), ##__VA_ARGS__);       \
  } while (0)

// Wi-Fi disconnect reasons worth spelling out (esp_wifi_types.h).
inline const char *wifiReasonText(uint8_t r) {
  switch (r) {
    case 2:   return "auth expired";
    case 8:   return "left the network";
    case 15:  return "4-way handshake timeout (wrong password?)";
    case 200: return "beacon timeout (out of range?)";
    case 201: return "network not found (name wrong, or 5 GHz only?)";
    case 202: return "authentication failed (wrong password?)";
    case 203: return "association failed";
    case 204: return "handshake timeout (wrong password?)";
    case 205: return "connection failed";
    default:  return "";
  }
}

inline const char *resetReasonText(esp_reset_reason_t r) {
  switch (r) {
    case ESP_RST_POWERON:  return "power on";
    case ESP_RST_EXT:      return "external reset";
    case ESP_RST_SW:       return "software restart";
    case ESP_RST_PANIC:    return "crash (panic)";
    case ESP_RST_INT_WDT:  return "interrupt watchdog";
    case ESP_RST_TASK_WDT: return "task watchdog";
    case ESP_RST_WDT:      return "watchdog";
    case ESP_RST_DEEPSLEEP:return "deep sleep wake";
    case ESP_RST_BROWNOUT: return "brownout (power supply too weak?)";
    default:               return "other";
  }
}
