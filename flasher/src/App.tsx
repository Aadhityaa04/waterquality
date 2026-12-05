import { useCallback, useEffect, useRef, useState } from "react";
import { checkServer, registerBoard } from "./lib/api";
import { flashBoard, loadFirmware, loadManifest, type ChipInfo, type FirmwareManifest } from "./lib/flasher";
import { bluetoothName, newIdentity, type Identity } from "./lib/identity";
import { SerialConsole, sendIdentity } from "./lib/serialConsole";
import "./App.css";

type StepState = "idle" | "running" | "done" | "error";
interface Step {
  state: StepState;
  detail?: string;
}
type StepKey = "flash" | "register" | "identity";
const STEP_TITLES: Record<StepKey, string> = {
  flash: "Erase the board and write the firmware",
  register: "Register the board on the server",
  identity: "Give the board its identity",
};
const freshSteps = (): Record<StepKey, Step> => ({ flash: { state: "idle" }, register: { state: "idle" }, identity: { state: "idle" } });

const DEFAULT_SERVER = "https://waterquality-api-hr8d.onrender.com";
const MAX_LOG = 600;
const hasSerial = typeof navigator !== "undefined" && "serial" in navigator;

// A board being set up: kept across retries so a failed run never registers two ids.
interface Pending {
  identity: Identity;
  registered: boolean;
}

export default function App() {
  const [manifest, setManifest] = useState<FirmwareManifest | null>(null);
  const [manifestError, setManifestError] = useState("");
  const [serverUrl, setServerUrl] = useState(() => localStorage.getItem("wq.server") ?? DEFAULT_SERVER);
  const [serverUp, setServerUp] = useState<boolean | null>(null);
  const [adminToken, setAdminToken] = useState(""); // memory only, never stored
  const [boardName, setBoardName] = useState("");
  const [port, setPort] = useState<SerialPort | null>(null);
  const [portLabel, setPortLabel] = useState("");
  const [steps, setSteps] = useState(freshSteps);
  const [progress, setProgress] = useState(0);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [chip, setChip] = useState<ChipInfo | null>(null);
  const [done, setDone] = useState<Identity | null>(null);
  const [logs, setLogs] = useState<string[]>([]);
  const [monitoring, setMonitoring] = useState(false);
  const pending = useRef<Pending | null>(null);
  const consoleRef = useRef<SerialConsole | null>(null);
  const logBox = useRef<HTMLDivElement>(null);

  const log = useCallback((line: string) => {
    setLogs((l) => (l.length >= MAX_LOG ? [...l.slice(-MAX_LOG + 1), line] : [...l, line]));
  }, []);
  const setStep = (k: StepKey, state: StepState, detail?: string) => setSteps((s) => ({ ...s, [k]: { state, detail } }));

  useEffect(() => {
    loadManifest().then(setManifest, (e) => setManifestError(e.message));
  }, []);

  useEffect(() => {
    localStorage.setItem("wq.server", serverUrl);
    setServerUp(null);
    const t = setTimeout(() => checkServer(serverUrl).then(setServerUp), 600);
    return () => clearTimeout(t);
  }, [serverUrl]);

  useEffect(() => {
    const el = logBox.current;
    if (el && el.scrollHeight - el.scrollTop - el.clientHeight < 80) el.scrollTop = el.scrollHeight;
  }, [logs]);

  async function stopMonitor() {
    const c = consoleRef.current;
    consoleRef.current = null;
    setMonitoring(false);
    if (c) await c.close();
  }

  async function startMonitor(p: SerialPort) {
    const c = new SerialConsole(p);
    await c.open();
    c.onLine(log);
    consoleRef.current = c;
    setMonitoring(true);
    return c;
  }

  async function choosePort() {
    setError("");
    try {
      await stopMonitor();
      const p = await navigator.serial.requestPort();
      const info = p.getInfo();
      setPort(p);
      setChip(null);
      setPortLabel(
        info.usbVendorId
          ? `USB ${info.usbVendorId.toString(16).padStart(4, "0")}:${(info.usbProductId ?? 0).toString(16).padStart(4, "0")}`
          : "Serial port",
      );
    } catch (e) {
      if ((e as Error).name !== "NotFoundError") setError((e as Error).message);
    }
  }

  async function toggleMonitor() {
    if (!port) return;
    setError("");
    try {
      if (monitoring) await stopMonitor();
      else {
        log("— serial monitor opened (115200 baud) —");
        await startMonitor(port);
      }
    } catch (e) {
      setError(`Could not open the port: ${(e as Error).message}. Close the Arduino IDE Serial Monitor or any other program using it.`);
    }
  }

  async function run() {
    if (!port || !manifest) return;
    setError("");
    setDone(null);
    setBusy(true);
    setSteps(freshSteps());
    setProgress(0);
    await stopMonitor();

    if (!pending.current) pending.current = { identity: newIdentity(), registered: false };
    const job = pending.current;
    const id = job.identity;
    log(`— setting up board ${id.device_id} —`);

    try {
      const image = await loadFirmware(manifest);

      // The server may need ~50 s to wake up, so register while the board is being flashed.
      setStep("register", "running", job.registered ? "Already registered" : "Contacting the server…");
      const reg = job.registered
        ? Promise.resolve()
        : registerBoard(serverUrl, adminToken.trim(), id, boardName.trim()).then(() => {
            job.registered = true;
          });
      reg.then(
        () => setStep("register", "done", `${id.device_id}, no owner yet`),
        (e) => setStep("register", "error", e.message),
      );

      setStep("flash", "running", "Connecting to the board…");
      const flash = flashBoard(port, image, {
        log: (l) => log(`› ${l}`),
        progress: (p) => {
          setProgress(p);
          setStep("flash", "running", `Writing… ${p}%`);
        },
      });
      flash.then(
        (c) => {
          setChip(c);
          setStep("flash", "done", `Firmware ${manifest.version} on ${c.chip}`);
        },
        (e) => setStep("flash", "error", flashHint(e)),
      );

      const [r, f] = await Promise.allSettled([reg, flash]);
      if (f.status === "rejected") throw new Error(flashHint(f.reason));
      if (r.status === "rejected") throw r.reason;

      setStep("identity", "running", "Waiting for the board to start…");
      const con = await startMonitor(port);
      await sendIdentity(con, id);
      setStep("identity", "done", `Saved; the board restarted as ${bluetoothName(id.device_id)}`);
      setDone(id);
      pending.current = null;
    } catch (e) {
      const msg = (e as Error).message;
      setError(msg);
      setSteps((s) => {
        const next = { ...s };
        (Object.keys(next) as StepKey[]).forEach((k) => {
          if (next[k].state === "running") next[k] = { state: "error", detail: msg };
        });
        return next;
      });
    } finally {
      setBusy(false);
    }
  }

  function nextBoard() {
    pending.current = null;
    setDone(null);
    setSteps(freshSteps());
    setProgress(0);
    setBoardName("");
    setChip(null);
  }

  const ready = hasSerial && !!port && !!manifest && adminToken.trim().length >= 32 && !busy;
  const retrying = !!pending.current && !busy && !done;

  return (
    <div className="page">
      <header className="top">
        <div className="brand">
          <span className="logo" aria-hidden>
            <svg viewBox="0 0 24 24" width="22" height="22">
              <path d="M12 2.5c3.6 4.3 6.5 7.9 6.5 11.3A6.5 6.5 0 0 1 5.5 13.8C5.5 10.4 8.4 6.8 12 2.5z" fill="currentColor" />
            </svg>
          </span>
          <div>
            <h1>Board flasher</h1>
            <p className="sub">Water Quality · set up a new ESP32 board over USB</p>
          </div>
        </div>
        <span className={`chip ${manifest ? "ok" : "warn"}`}>
          {manifest ? `Firmware ${manifest.version}` : "No firmware"}
        </span>
      </header>

      {!hasSerial && (
        <div className="banner error">
          This browser cannot talk to USB serial ports. Open this page in <b>Chrome</b> or <b>Edge</b> on a computer.
        </div>
      )}
      {manifestError && <div className="banner error">{manifestError}</div>}

      <main className="grid">
        <section className="card">
          <h2>
            <span className="num">1</span> Server
          </h2>
          <label>
            Server URL
            <div className="row">
              <input value={serverUrl} onChange={(e) => setServerUrl(e.target.value.trim())} spellCheck={false} disabled={busy} />
              <span className={`dot ${serverUp === null ? "" : serverUp ? "ok" : "bad"}`} title={serverUp ? "Server answered" : "No answer yet (a sleeping server takes ~50 s to wake)"} />
            </div>
          </label>
          <label>
            Admin token
            <input
              type="password"
              value={adminToken}
              onChange={(e) => setAdminToken(e.target.value)}
              placeholder="WQ_ADMIN_TOKEN from the Render dashboard"
              autoComplete="off"
              disabled={busy}
            />
            <small>Kept only in this tab's memory and sent only to the server above.</small>
          </label>
          <label>
            <span>
              Board name <span className="opt">(optional)</span>
            </span>
            <input value={boardName} onChange={(e) => setBoardName(e.target.value)} placeholder="e.g. Tank 2 — can also be set in the app" disabled={busy} maxLength={60} />
          </label>
        </section>

        <section className="card">
          <h2>
            <span className="num">2</span> Board
          </h2>
          <p className="hint">Plug the board in with a USB data cable, then pick its port (often “USB Single Serial” or “CH9102”).</p>
          <div className="row">
            <button className="secondary" onClick={choosePort} disabled={!hasSerial || busy}>
              {port ? "Change port" : "Choose port"}
            </button>
            {port && <span className="muted">{portLabel}</span>}
          </div>
          {chip && (
            <dl className="facts">
              <dt>Chip</dt>
              <dd>{chip.chip}</dd>
              <dt>MAC</dt>
              <dd>{chip.mac}</dd>
              <dt>Flash</dt>
              <dd>{chip.flash}</dd>
            </dl>
          )}
          <div className="warnbox">
            Flashing <b>erases the whole board</b>: any old identity and Wi-Fi settings are wiped and it becomes a new
            board with a new ID. If it was in someone's app before, remove it there.
          </div>
        </section>

        <section className="card wide">
          <h2>
            <span className="num">3</span> Flash and register
          </h2>
          <ol className="steps">
            {(Object.keys(STEP_TITLES) as StepKey[]).map((k) => (
              <li key={k} className={steps[k].state}>
                <span className="icon" aria-hidden>
                  {steps[k].state === "done" ? "✓" : steps[k].state === "error" ? "!" : steps[k].state === "running" ? "" : "·"}
                </span>
                <div>
                  <div className="title">{STEP_TITLES[k]}</div>
                  {steps[k].detail && <div className="detail">{steps[k].detail}</div>}
                  {k === "flash" && steps.flash.state === "running" && progress > 0 && (
                    <div className="bar">
                      <div style={{ width: `${progress}%` }} />
                    </div>
                  )}
                </div>
              </li>
            ))}
          </ol>

          {error && <div className="banner error">{error}</div>}

          {done ? (
            <div className="success">
              <h3>Board ready</h3>
              <dl className="facts">
                <dt>Device ID</dt>
                <dd>{done.device_id}</dd>
                <dt>Bluetooth name</dt>
                <dd>{bluetoothName(done.device_id)}</dd>
              </dl>
              <p>
                In the mobile app open <b>Devices → Add a board</b>, pick <b>{bluetoothName(done.device_id)}</b> and enter the
                Wi-Fi details. The board is added to whoever claims it there.
              </p>
              <button onClick={nextBoard}>Set up another board</button>
            </div>
          ) : (
            <div className="row">
              <button onClick={run} disabled={!ready}>
                {busy ? "Working…" : retrying ? "Retry" : "Flash and register"}
              </button>
              {!busy && !ready && hasSerial && (
                <span className="muted">
                  {!manifest ? "No firmware built." : !port ? "Choose the board's port." : adminToken.trim().length < 32 ? "Enter the admin token." : ""}
                </span>
              )}
            </div>
          )}
        </section>

        <section className="card wide">
          <div className="row spread">
            <h2>Serial monitor</h2>
            <div className="row">
              <button className="secondary small" onClick={toggleMonitor} disabled={!port || busy}>
                {monitoring ? "Stop" : "Start"}
              </button>
              <button className="secondary small" onClick={() => setLogs([])}>
                Clear
              </button>
            </div>
          </div>
          <div className="log" ref={logBox}>
            {logs.length === 0 ? (
              <span className="muted">The board's logs (115200 baud) and flashing output appear here.</span>
            ) : (
              logs.map((l, i) => (
                <div key={i} className={lineClass(l)}>
                  {l}
                </div>
              ))
            )}
          </div>
        </section>
      </main>
      <footer>The device key and claim code are made in this browser, sent once to the server (which stores only hashes) and to the board over USB, and never shown.</footer>
    </div>
  );
}

function lineClass(l: string) {
  if (l.startsWith("›") || l.startsWith("—")) return "ln tool";
  if (/\b(error|fail|failed|panic)\b/i.test(l)) return "ln err";
  if (/^IDENT/.test(l)) return "ln ident";
  return "ln";
}

function flashHint(e: unknown): string {
  const msg = (e as Error)?.message ?? String(e);
  if (/Failed to open|already open|Access denied|NetworkError/i.test(msg))
    return "Could not open the port. Close the Arduino IDE Serial Monitor (or anything else using it) and try again.";
  if (/timed out|Failed to connect|sync/i.test(msg))
    return "The board did not enter download mode. Hold BOOT, tap RST, release BOOT, then retry.";
  return msg;
}
