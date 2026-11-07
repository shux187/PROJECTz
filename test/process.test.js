/** The real program, run as a real process, killed for real. */

import { spawn, spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { once } from "node:events";
import { readFileSync, readdirSync } from "node:fs";
import { createServer } from "node:net";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { DatabaseSync } from "node:sqlite";

import { describe, expect, it } from "vitest";

import { API_KEY, AUTH, CE_JSON, event, eventually, onCleanup, tempDb } from "./support.js";

const ROOT = dirname(dirname(fileURLToPath(import.meta.url)));
const BIN = join(ROOT, "bin", "eventflow.js");
const FLAGS = ["--disable-warning=ExperimentalWarning"];

/** @param {string} dbPath */
async function launch(dbPath) {
  const child = spawn(process.execPath, [...FLAGS, BIN], {
    env: {
      ...process.env,
      EVENTFLOW_API_KEY: API_KEY,
      EVENTFLOW_PORT: "0",
      EVENTFLOW_DB: dbPath,
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  onCleanup(() => {
    child.kill("SIGKILL");
  });
  let output = "";
  child.stdout.setEncoding("utf8").on("data", (text) => (output += text));
  child.stderr.setEncoding("utf8").on("data", (text) => (output += text));
  const line = await eventually(() =>
    output.split("\n").find((one) => one.includes('"message":"listening"')),
  );
  const { port } = JSON.parse(line);
  return { child, base: `http://127.0.0.1:${port}`, output: () => output };
}

/** @param {Record<string, string>} env */
function runBadly(env) {
  return spawnSync(process.execPath, [...FLAGS, BIN], {
    env: { ...process.env, EVENTFLOW_API_KEY: API_KEY, ...env },
    encoding: "utf8",
    timeout: 20_000,
  });
}

describe("starting up", () => {
  it("refuses bad settings, without repeating a secret", () => {
    const result = runBadly({ EVENTFLOW_API_KEY: "too-short-secret" });
    expect(result.status).toBe(2);
    expect(result.stderr).toContain("EVENTFLOW_API_KEY must be at least 32 characters");
    expect(result.stderr).not.toContain("too-short-secret");
  });

  it("refuses a database from a newer version", () => {
    const dbPath = tempDb();
    const raw = new DatabaseSync(dbPath);
    raw.exec("PRAGMA user_version = 99");
    raw.close();
    const result = runBadly({ EVENTFLOW_DB: dbPath });
    expect(result.status).toBe(1);
    expect(result.stdout).toContain("schema version 99");
  });

  it("stops if its port is taken", async () => {
    const blocker = createServer();
    onCleanup(() => void blocker.close());
    blocker.listen(0, "127.0.0.1");
    await once(blocker, "listening");
    const { port } = /** @type {import("node:net").AddressInfo} */ (blocker.address());
    const child = spawn(process.execPath, [...FLAGS, BIN], {
      env: {
        ...process.env,
        EVENTFLOW_API_KEY: API_KEY,
        EVENTFLOW_PORT: String(port),
        EVENTFLOW_DB: tempDb(),
      },
      stdio: "ignore",
    });
    const [code] = await once(child, "exit");
    expect(code).toBe(1);
  });
});

describe("a crash", () => {
  it("loses no acknowledged event, and counts each one exactly once", async () => {
    const dbPath = tempDb();
    let running = await launch(dbPath);
    const rule = await fetch(`${running.base}/v1/rules`, {
      method: "POST",
      headers: { ...AUTH, "content-type": "application/json" },
      body: JSON.stringify({
        name: "all-orders",
        match: { type: "order.*" },
        // Long enough that the whole test falls in one or two windows.
        window_seconds: 604800,
        threshold: 100,
      }),
    });
    expect(rule.status).toBe(201);

    /** @type {Set<string>} */
    const acknowledged = new Set();
    /** @type {Set<string>} */
    const sent = new Set();
    const sender = async (/** @type {string} */ base) => {
      for (;;) {
        const id = randomUUID();
        sent.add(id);
        try {
          const response = await fetch(`${base}/v1/events`, {
            method: "POST",
            headers: CE_JSON,
            body: JSON.stringify(event({ id })),
          });
          if (response.status === 202) acknowledged.add(id);
        } catch {
          return;
        }
      }
    };

    // Several senders, killed with no warning while they're all mid-request, twice.
    for (let round = 0; round < 2; round += 1) {
      const target = acknowledged.size + 300;
      const senders = Array.from({ length: 8 }, () => sender(running.base));
      await eventually(() => acknowledged.size >= target, 20_000);
      running.child.kill("SIGKILL");
      await once(running.child, "exit");
      await Promise.all(senders);
      running = await launch(dbPath);
    }

    // Everything acknowledged survived, and the processor finishes what it hadn't reached.
    const head = await eventually(async () => {
      const metrics = await (await fetch(`${running.base}/metrics`, { headers: AUTH })).text();
      const value = (/** @type {string} */ name) =>
        Number(new RegExp(`^${name} (\\d+)$`, "m").exec(metrics)?.[1]);
      const lag = value("eventflow_processor_lag_events");
      return lag === 0 && value("eventflow_log_head");
    }, 20_000);

    running.child.kill("SIGKILL");
    await once(running.child, "exit");

    const raw = new DatabaseSync(dbPath);
    onCleanup(() => raw.close());
    const ids = new Set(
      /** @type {{ event_id: string }[]} */ (
        /** @type {unknown} */ (
          raw.prepare("SELECT event_id FROM events WHERE type = 'order.created'").all()
        )
      ).map((row) => row.event_id),
    );
    const missing = [...acknowledged].filter((id) => !ids.has(id));
    expect(missing).toEqual([]);
    // Anything stored was at least sent. Some may never have been acknowledged, which is allowed.
    expect([...ids].filter((id) => !sent.has(id))).toEqual([]);

    const total = /** @type {{ total: number }} */ (
      raw.prepare("SELECT SUM(count) AS total FROM rule_windows").get()
    ).total;
    expect(total).toBe(ids.size);
    const triggers = /** @type {{ total: number, windows: number }} */ (
      raw
        .prepare(
          "SELECT COUNT(*) AS total, (SELECT COUNT(*) FROM rule_windows) AS windows FROM events WHERE type = 'eventflow.rule.triggered'",
        )
        .get()
    );
    expect(triggers.total).toBeLessThanOrEqual(triggers.windows);
    expect(triggers.total).toBeGreaterThanOrEqual(1);
    expect(head).toBe(ids.size + triggers.total);
  }, 120_000);
});

describe("a clean shutdown", () => {
  it.skipIf(process.platform === "win32")(
    "finishes on SIGTERM, with exit code 0, leaving the database ready to reopen",
    async () => {
      const dbPath = tempDb();
      const first = await launch(dbPath);
      await fetch(`${first.base}/v1/events`, {
        method: "POST",
        headers: CE_JSON,
        body: JSON.stringify(event({ id: "kept" })),
      });
      first.child.kill("SIGTERM");
      const [code] = await once(first.child, "exit");
      expect(code).toBe(0);
      expect(first.output()).toContain('"message":"stopped"');

      const second = await launch(dbPath);
      const list = await (await fetch(`${second.base}/v1/events`, { headers: AUTH })).json();
      expect(/** @type {any} */ (list).events[0].event.id).toBe("kept");
    },
  );
});

describe("the dependency claim", () => {
  /** @param {string} folder */
  const sources = (folder) =>
    readdirSync(join(ROOT, folder))
      .filter((name) => name.endsWith(".js"))
      .map((name) => join(ROOT, folder, name));

  it("has no runtime dependencies", () => {
    const manifest = JSON.parse(readFileSync(join(ROOT, "package.json"), "utf8"));
    expect(manifest.dependencies).toBeUndefined();
    expect(manifest.private).toBe(true);
  });

  it("only imports Node's own modules and its own files", () => {
    for (const file of [...sources("src"), ...sources("bin")]) {
      const text = readFileSync(file, "utf8");
      for (const match of text.matchAll(/^import .*?from "([^"]+)"/gms)) {
        expect(match[1]).toMatch(/^(node:|\.\.?\/)/);
      }
    }
  });
});
