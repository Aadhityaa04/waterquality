// Builds the shared firmware image for the web flasher:
//   npm run firmware
// Compiles WaterQualityMonitorV2 with arduino-cli and copies the merged image
// (bootloader + partition table + app, flashed at 0x0) to public/firmware/ with a manifest.
// The image holds no per-board secrets: each board's identity is sent over USB after flashing.
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, "../..");
const sketch = join(root, "WaterQualityMonitorV2");
const buildDir = resolve(here, "../.firmware-build");
const outDir = resolve(here, "../public/firmware");
const FQBN = "esp32:esp32:lilygo_t_display:PartitionScheme=huge_app";

function findCli() {
  const which = spawnSync(process.platform === "win32" ? "where" : "which", ["arduino-cli"], { encoding: "utf8" });
  if (which.status === 0) return which.stdout.split(/\r?\n/)[0].trim();
  const ide = join(process.env.LOCALAPPDATA ?? "", "Programs/Arduino IDE/resources/app/lib/backend/resources/arduino-cli.exe");
  if (existsSync(ide)) return ide;
  throw new Error("arduino-cli not found (install it, or the Arduino IDE).");
}

function findLibraries() {
  for (const docs of [join(homedir(), "OneDrive/Documents"), join(homedir(), "Documents")]) {
    const libs = join(docs, "Arduino/libraries");
    if (existsSync(join(libs, "ArduinoJson"))) return libs;
  }
  return null;
}

const version = readFileSync(join(sketch, "config.h"), "utf8").match(/FIRMWARE_VERSION\s+"([^"]+)"/)?.[1];
if (!version) throw new Error("FIRMWARE_VERSION not found in config.h");

const args = ["compile", "--fqbn", FQBN, "--build-path", buildDir];
const libs = findLibraries();
if (libs) args.push("--libraries", libs);
args.push(sketch);
console.log(`Building firmware ${version}…`);
const r = spawnSync(findCli(), args, { stdio: "inherit" });
if (r.status !== 0) process.exit(r.status ?? 1);

const merged = join(buildDir, "WaterQualityMonitorV2.ino.merged.bin");
if (!existsSync(merged)) throw new Error(`${merged} was not produced`);
// The merged image is padded with 0xFF up to the full flash size. The page erases the whole
// flash first, so the padding is dropped (kept to a 4 KB boundary) to make flashing faster.
const full = readFileSync(merged);
let end = full.length;
while (end > 0 && full[end - 1] === 0xff) end--;
const data = full.subarray(0, Math.min(full.length, Math.ceil(end / 4096) * 4096));
const file = `wq-firmware-${version}.bin`;
mkdirSync(outDir, { recursive: true });
writeFileSync(join(outDir, file), data);
const manifest = {
  version,
  file,
  size: data.length,
  sha256: createHash("sha256").update(data).digest("hex"),
  built: new Date().toISOString(),
};
writeFileSync(join(outDir, "manifest.json"), JSON.stringify(manifest, null, 2) + "\n");
console.log(`Wrote public/firmware/${file} (${(data.length / 1024).toFixed(0)} KB) and manifest.json`);
