/** A processor thread that does some work, then dies. */
import { parentPort } from "node:worker_threads";

parentPort?.postMessage({
  type: "progress",
  processed: 1,
  triggered: 0,
  deadLettered: 0,
  checkpoint: 1,
});
setTimeout(() => process.exit(1), 5);
