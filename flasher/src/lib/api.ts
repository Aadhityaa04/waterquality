import type { Identity } from "./identity";

// Registers a board with no owner (POST /api/v1/admin/devices). The server keeps only
// SHA-256 hashes of the key and claim code. Free Render instances take ~50 s to wake.
export async function registerBoard(serverUrl: string, adminToken: string, id: Identity, name: string) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 120_000);
  let res: Response;
  try {
    res = await fetch(serverUrl.replace(/\/+$/, "") + "/api/v1/admin/devices", {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Admin-Token": adminToken },
      body: JSON.stringify({ ...id, name }),
      signal: ctrl.signal,
    });
  } catch (e) {
    throw new Error(
      ctrl.signal.aborted
        ? "The server did not answer within 2 minutes."
        : "Could not reach the server. Check the URL, and that the server allows this page (WQ_CORS_ORIGINS).",
    );
  } finally {
    clearTimeout(timer);
  }
  if (res.ok) return;
  const detail = await res.json().then((j) => j.detail, () => "");
  if (res.status === 403) throw new Error("The server refused the admin token.");
  throw new Error(`The server refused the registration (${res.status})${detail ? `: ${detail}` : ""}.`);
}

export async function checkServer(serverUrl: string): Promise<boolean> {
  try {
    const r = await fetch(serverUrl.replace(/\/+$/, "") + "/health");
    return r.ok;
  } catch {
    return false;
  }
}
