#!/usr/bin/env node
/** Starts the service, and shuts it down cleanly on SIGTERM or SIGINT. */

import { createApp } from "../src/app.js";
import { ConfigError, loadConfig } from "../src/config.js";
import { createLogger } from "../src/log.js";

/** @type {import("../src/config.js").Config} */
let config;
try {
  config = loadConfig();
} catch (error) {
  if (!(error instanceof ConfigError)) throw error;
  for (const problem of error.problems) console.error(`Configuration: ${problem}`);
  process.exit(2);
}

const log = createLogger({ level: config.logLevel });

// Carrying on after one of these could mean carrying on with broken state.
process.on("uncaughtException", (error) => {
  log.error("uncaught exception", { error });
  process.exit(1);
});

/** @type {ReturnType<typeof createApp>} */
let app;
try {
  app = createApp({ config, log });
} catch (error) {
  log.error("couldn't start", { error });
  process.exit(1);
}

const address = await app.listen();
log.info("listening", { host: address.address, port: address.port, db: config.dbPath });

let stopping = false;
for (const signal of /** @type {const} */ (["SIGTERM", "SIGINT"])) {
  process.on(signal, () => {
    // A second signal means whoever sent it doesn't want to wait.
    if (stopping) process.exit(1);
    stopping = true;
    log.info("shutting down", { signal });
    app.close().then(
      () => {
        log.info("stopped");
        process.exitCode = 0;
      },
      (/** @type {unknown} */ error) => {
        log.error("shutdown failed", { error });
        process.exit(1);
      },
    );
  });
}
