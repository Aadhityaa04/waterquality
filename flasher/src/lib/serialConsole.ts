// Line-based serial console at 115200 baud: shows the board's logs and talks the
// identity protocol from WaterQualityMonitorV2/identity.h.
type LineListener = (line: string) => void;

export class SerialConsole {
  private reader: ReadableStreamDefaultReader<Uint8Array> | null = null;
  private listeners = new Set<LineListener>();
  private closing = false;
  private loop: Promise<void> | null = null;

  private port: SerialPort;

  constructor(port: SerialPort) {
    this.port = port;
  }

  async open() {
    await this.port.open({ baudRate: 115200 });
    this.closing = false;
    this.loop = this.readLoop();
  }

  onLine(fn: LineListener): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  private async readLoop() {
    const decoder = new TextDecoder();
    let buf = "";
    while (this.port.readable && !this.closing) {
      this.reader = this.port.readable.getReader();
      try {
        for (;;) {
          const { value, done } = await this.reader.read();
          if (done) break;
          buf += decoder.decode(value, { stream: true });
          let nl: number;
          while ((nl = buf.indexOf("\n")) >= 0) {
            const line = buf.slice(0, nl).replace(/\r$/, "");
            buf = buf.slice(nl + 1);
            this.listeners.forEach((fn) => fn(line));
          }
          if (buf.length > 4096) buf = "";
        }
      } catch {
        // framing/parity errors while the board resets: keep reading
      } finally {
        this.reader.releaseLock();
        this.reader = null;
      }
    }
  }

  async writeLine(text: string) {
    const writer = this.port.writable!.getWriter();
    try {
      await writer.write(new TextEncoder().encode(text + "\n"));
    } finally {
      writer.releaseLock();
    }
  }

  /** Resolves with the first line matching `test`, or rejects after `ms`. */
  waitFor(test: (line: string) => boolean, ms: number, what: string): Promise<string> {
    return new Promise((resolve, reject) => {
      const off = this.onLine((line) => {
        if (test(line)) {
          clearTimeout(timer);
          off();
          resolve(line);
        }
      });
      const timer = setTimeout(() => {
        off();
        reject(new Error(`No answer from the board (${what}) within ${ms / 1000} s.`));
      }, ms);
    });
  }

  async close() {
    this.closing = true;
    try {
      await this.reader?.cancel();
    } catch {
      /* already closed */
    }
    await this.loop?.catch(() => {});
    await this.port.close().catch(() => {});
  }
}

/** Sends the identity to a board waiting in "IDENT READY" state; resolves once it saved it. */
export async function sendIdentity(con: SerialConsole, identity: object & { device_id: string }) {
  await con.waitFor((l) => l.trim() === "IDENT READY", 20_000, "waiting for IDENT READY");
  const answer = con.waitFor((l) => l.startsWith("IDENT OK") || l.startsWith("IDENT ERR"), 10_000, "saving the identity");
  await con.writeLine("IDENT " + JSON.stringify(identity));
  const line = await answer;
  if (!line.startsWith(`IDENT OK ${identity.device_id}`)) {
    throw new Error(`The board did not accept the identity: ${line.replace(/^IDENT ERR\s*/, "")}`);
  }
}
