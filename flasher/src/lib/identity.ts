// A board's identity, made in the browser with the Web Crypto random generator.
// Same shapes as tools/provision.py: id "wq-" + 8 hex, 256-bit key, 128-bit claim code.
export interface Identity {
  device_id: string;
  key: string;
  claim_code: string;
}

function randomBytes(n: number): Uint8Array {
  const b = new Uint8Array(n);
  crypto.getRandomValues(b);
  return b;
}

function base64Url(bytes: Uint8Array): string {
  let s = "";
  bytes.forEach((b) => (s += String.fromCharCode(b)));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function newIdentity(): Identity {
  const hex = Array.from(randomBytes(4), (b) => b.toString(16).padStart(2, "0")).join("");
  return {
    device_id: `wq-${hex}`,
    key: base64Url(randomBytes(32)),        // 43 chars
    claim_code: base64Url(randomBytes(16)), // 22 chars
  };
}

export const bluetoothName = (deviceId: string) => `WQ-Setup-${deviceId.slice(3)}`;
