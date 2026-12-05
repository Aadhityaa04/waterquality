#pragma once
// Board identity: device id, device key and claim code.
//
// One firmware image serves every board; the identity lives in NVS (namespace "ident").
// A freshly flashed board has none, so it waits for one on the USB serial port:
//
//   board -> "IDENT READY"                                    (every 2 s)
//   host  -> IDENT {"device_id":"wq-1a2b3c4d","key":"...","claim_code":"..."}
//   board -> "IDENT OK wq-1a2b3c4d"  and restarts            (or "IDENT ERR <reason>")
//
// The web flasher (flasher/) and tools/provision.py send it. An identity is written once:
// changing it needs a full flash erase. The BOOT-button reset clears only Wi-Fi settings.
// The key and claim code are never printed.
#include <Arduino.h>
#include <Preferences.h>
#include <ArduinoJson.h>
#include "log.h"

String gDeviceId, gDeviceKey, gClaimCode;

namespace identity {

inline bool urlSafe(const String &s, size_t minLen, size_t maxLen) {
  if (s.length() < minLen || s.length() > maxLen) return false;
  for (size_t i = 0; i < s.length(); i++) {
    char c = s[i];
    if (!(isalnum((unsigned char)c) || c == '-' || c == '_')) return false;
  }
  return true;
}

inline bool validId(const String &id) {
  if (id.length() != 11 || !id.startsWith("wq-")) return false;
  for (size_t i = 3; i < 11; i++)
    if (!isxdigit((unsigned char)id[i]) || isupper((unsigned char)id[i])) return false;
  return true;
}

inline bool valid(const String &id, const String &key, const String &claim) {
  return validId(id) && urlSafe(key, 32, 128) && urlSafe(claim, 16, 128);
}

inline bool load() {
  Preferences p;
  p.begin("ident", true);
  gDeviceId = p.getString("id", "");
  gDeviceKey = p.getString("key", "");
  gClaimCode = p.getString("claim", "");
  p.end();
  return valid(gDeviceId, gDeviceKey, gClaimCode);
}

inline void handleLine(const String &line) {
  if (!line.startsWith("IDENT ")) return;
  JsonDocument doc;
  if (deserializeJson(doc, line.substring(6))) { Serial.println("IDENT ERR bad json"); return; }
  String id = doc["device_id"] | "", key = doc["key"] | "", claim = doc["claim_code"] | "";
  if (!valid(id, key, claim)) { Serial.println("IDENT ERR invalid identity"); return; }

  Preferences p;
  p.begin("ident", false);
  bool ok = p.putString("id", id) && p.putString("key", key) && p.putString("claim", claim);
  p.end();
  if (!ok || !load() || gDeviceId != id) { Serial.println("IDENT ERR could not save"); return; }
  Serial.printf("IDENT OK %s\n", id.c_str());
  LOG("IDENT", "Identity saved: device %s. Restarting", id.c_str());
  Serial.flush();
  delay(300);
  ESP.restart();
}

// Never returns: restarts once an identity is saved.
inline void waitForIdentity() {
  LOG("IDENT", "This board has no identity yet. Use the web flasher (flasher/) or tools/provision.py");
  String line;
  uint32_t lastPrompt = 0;
  for (;;) {
    if (millis() - lastPrompt > 2000) { Serial.println("IDENT READY"); lastPrompt = millis(); }
    while (Serial.available()) {
      char c = Serial.read();
      if (c == '\n') { line.trim(); handleLine(line); line = ""; }
      else if (c != '\r' && line.length() < 512) line += c;
    }
    delay(10);
  }
}

}  // namespace identity
