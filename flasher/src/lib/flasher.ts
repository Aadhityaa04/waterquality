import { ESPLoader, Transport } from "esptool-js";

export interface FirmwareManifest {
  version: string;
  file: string;
  size: number;
  sha256: string;
  built: string;
}

export async function loadManifest(): Promise<FirmwareManifest> {
  const missing = new Error("No firmware found. Run  npm run firmware  in the flasher folder, then reload.");
  const r = await fetch("firmware/manifest.json", { cache: "no-store" });
  // the dev server answers unknown paths with index.html, so check the type too
  if (!r.ok || !(r.headers.get("content-type") ?? "").includes("json")) throw missing;
  return r.json().catch(() => Promise.reject(missing));
}

export async function loadFirmware(m: FirmwareManifest): Promise<Uint8Array> {
  const r = await fetch(`firmware/${m.file}`, { cache: "no-store" });
  if (!r.ok) throw new Error(`Could not load firmware/${m.file}.`);
  const data = new Uint8Array(await r.arrayBuffer());
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", data));
  const hex = Array.from(digest, (b) => b.toString(16).padStart(2, "0")).join("");
  if (hex !== m.sha256) throw new Error("The firmware file does not match its manifest (corrupt download?).");
  return data;
}

export interface ChipInfo {
  chip: string;
  mac: string;
  flash: string;
}

interface Hooks {
  log: (line: string) => void;
  progress: (pct: number) => void;
}

const terminal = (log: (l: string) => void) => {
  let partial = "";
  return {
    clean() {},
    write(d: string) {
      partial += d;
    },
    writeLine(d: string) {
      log(partial + d);
      partial = "";
    },
  };
};

/**
 * Erases the whole flash (old identity and Wi-Fi settings included), writes the merged
 * image at 0x0 and hard-resets the board. The port is closed again afterwards.
 */
export async function flashBoard(port: SerialPort, image: Uint8Array, hooks: Hooks): Promise<ChipInfo> {
  const transport = new Transport(port, false);
  const loader = new ESPLoader({ transport, baudrate: 921600, terminal: terminal(hooks.log) });
  try {
    const chip = await loader.main();
    const mac = await loader.chip.readMac(loader);
    const flash = (await loader.detectFlashSize()) ?? "unknown";
    hooks.log(`Erasing the whole flash (about 10–20 s)…`);
    await loader.writeFlash({
      fileArray: [{ data: image, address: 0x0 }],
      flashMode: "keep",
      flashFreq: "keep",
      flashSize: "keep",
      eraseAll: true,
      compress: true,
      reportProgress: (_i, written, total) => hooks.progress(Math.round((written / total) * 100)),
    });
    await loader.after("hard_reset");
    return { chip, mac, flash };
  } finally {
    await transport.disconnect().catch(() => {});
  }
}
