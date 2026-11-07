/**
 * The whole service in one run: starts the real program on a temporary database, sends events, and
 * watches a rule trigger through the live stream. Run it with `npm run demo`.
 */

import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { mkdtempSync, rmSync } from "node:fs";
import { get } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = dirname(dirname(fileURLToPath(import.meta.url)));
const folder = mkdtempSync(join(tmpdir(), "eventflow-demo-"));
const apiKey = randomBytes(32).toString("hex");

const server = spawn(
  process.execPath,
  ["--disable-warning=ExperimentalWarning", join(root, "bin", "eventflow.js")],
  {
    env: {
      ...process.env,
      EVENTFLOW_API_KEY: apiKey,
      EVENTFLOW_PORT: "0",
      EVENTFLOW_DB: join(folder, "events.db"),
      EVENTFLOW_LOG_LEVEL: "info",
    },
    stdio: ["ignore", "pipe", "inherit"],
  },
);

const base = await new Promise((resolve, reject) => {
  server.once("exit", () => reject(new Error("The server stopped.")));
  let output = "";
  server.stdout.setEncoding("utf8").on("data", (text) => {
    output += text;
    const line = output.split("\n").find((one) => one.includes('"message":"listening"'));
    if (line !== undefined) resolve(`http://127.0.0.1:${JSON.parse(line).port}`);
  });
});

const auth = { authorization: `Bearer ${apiKey}` };
/**
 * @param {string} id
 * @param {string} subject
 */
const failedPayment = (id, subject) => ({
  specversion: "1.0",
  id,
  source: "/payments/eu-west",
  type: "payment.failed",
  subject,
  data: { amount: "BIG", currency: "EUR" },
});
/**
 * JSON.stringify would round this number, so it goes in as text. The point is what the service does
 * with one.
 *
 * @param {unknown} value
 */
const toJson = (value) => JSON.stringify(value).replace('"BIG"', "12345678901234567890");
const json = (/** @type {Response} */ response) => /** @type {Promise<any>} */ (response.json());

try {
  const rule = await json(
    await fetch(`${base}/v1/rules`, {
      method: "POST",
      headers: { ...auth, "content-type": "application/json" },
      body: JSON.stringify({
        name: "repeated-payment-failures",
        match: { type: "payment.*" },
        group_by: "subject",
        window_seconds: 3600,
        threshold: 3,
      }),
    }),
  );
  console.log(`Created rule ${rule.id}: 3 payment events for one customer, within an hour`);

  // Starting the stream first means its trigger can't be missed.
  const triggered = new Promise((resolve, reject) => {
    const req = get(`${base}/v1/stream?type=eventflow.rule.triggered`, { headers: auth }, (res) => {
      res.setEncoding("utf8");
      res.on("data", (text) => {
        const match = /^data: (.*)$/m.exec(text);
        if (match !== null) {
          resolve(JSON.parse(/** @type {string} */ (match[1])));
          req.destroy();
        }
      });
    });
    req.on("error", reject);
  });
  await new Promise((resolve) => setTimeout(resolve, 100));

  const post = (/** @type {unknown} */ body) =>
    fetch(`${base}/v1/events`, {
      method: "POST",
      headers: { ...auth, "content-type": "application/cloudevents+json" },
      body: toJson(body),
    });

  const first = await post(failedPayment("p-1", "customer-42"));
  console.log(`Sent p-1: ${first.status}, seq ${(await json(first)).seq}`);
  const again = await post(failedPayment("p-1", "customer-42"));
  console.log(`Sent p-1 again: ${again.status}, duplicate ${(await json(again)).duplicate}`);

  const batch = [
    failedPayment("p-2", "customer-42"),
    failedPayment("p-3", "customer-7"),
    { specversion: "1.0", id: "", source: "/payments", type: "payment.failed" },
    failedPayment("p-4", "customer-42"),
  ];
  const summary = await json(
    await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: { ...auth, "content-type": "application/x-ndjson" },
      body: batch.map(toJson).join("\n"),
    }),
  );
  console.log(
    `Sent a batch: ${summary.accepted} accepted, ${summary.rejected} rejected (line ${summary.errors[0].line}: ${summary.errors[0].errors[0].field} ${summary.errors[0].errors[0].message})`,
  );

  const { event } = /** @type {any} */ (await triggered);
  console.log(
    `The stream delivered: ${event.type}, rule ${event.subject}, group ${event.data.group}`,
  );

  const stored = await (await fetch(`${base}/v1/events/1`, { headers: auth })).text();
  console.log(`A number too large for JavaScript is intact: ${/"amount":\d+/.exec(stored)?.[0]}`);

  const { windows } = await json(
    await fetch(`${base}/v1/rules/${rule.id}/windows`, { headers: auth }),
  );
  for (const window of windows) {
    console.log(`Window for ${window.group}: ${window.count} events`);
  }
} finally {
  server.removeAllListeners("exit");
  const exited = once(server, "exit");
  // SIGTERM on Windows ends a process at once, which the crash tests show is safe too.
  server.kill("SIGTERM");
  await exited;
  rmSync(folder, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
}
