#pragma once
// ---------------------------------------------------------------
//  Edit these for your deployment.
// ---------------------------------------------------------------

// Base URL of the FastAPI server (no trailing slash).
// Use https:// in production. http:// is fine on a local network for testing.
// Render's default URL for the service named in render.yaml. If Render reports a
// different URL after the first deploy (it adds a suffix when the name is taken), copy it here.
#define API_BASE_URL "https://waterquality-api.onrender.com"

// Root CA of your server's TLS certificate (PEM). Leave empty to skip
// certificate checking (testing only: the connection is encrypted but the
// server is not verified).
static const char API_ROOT_CA[] = "";

// Sends per day used until the server's schedule has been fetched once.
#define DEFAULT_FREQUENCY_COUNT 24

// ---------------------------------------------------------------
//  Pins (same wiring as the original firmware)
// ---------------------------------------------------------------
#define LED_PIN          13   // blinks after each successful upload
#define NEOPIXEL_PIN      5   // 12-LED status strip (NEO_RGB)
#define NEOPIXEL_COUNT   12
#define ONE_WIRE_PIN      4   // DS18B20
#define PH_ANALOG_PIN    36   // analog pH probe
#define RS485_RX_PIN     26
#define RS485_TX_PIN     27
#define RS485_DE_PIN     25
#define MODBUS_BAUD    4800
#define RESET_BUTTON_PIN  0   // T-Display left button (BOOT): hold 3 s at power-up to redo Wi-Fi setup

#define DO_ADDR   1
#define ORP_ADDR  2
#define PH_ADDR   3

#define FIRMWARE_VERSION "2.0.0"
