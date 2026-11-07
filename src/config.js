/** Settings, all from the environment, checked before anything starts. */

const LOG_LEVELS = ["debug", "info", "warn", "error"];
const KIB = 1024;
const MIB = 1024 * KIB;

/**
 * @typedef {{
 *   apiKey: string,
 *   host: string,
 *   port: number,
 *   dbPath: string,
 *   sync: "full" | "normal",
 *   maxEventBytes: number,
 *   maxBatchBytes: number,
 *   maxStreams: number,
 *   maxRules: number,
 *   heartbeatMs: number,
 *   streamStallMs: number,
 *   shutdownMs: number,
 *   logLevel: "debug" | "info" | "warn" | "error",
 * }} Config
 */

export class ConfigError extends Error {
  /** @param {string[]} problems */
  constructor(problems) {
    super(problems.join("; "));
    this.name = "ConfigError";
    this.problems = problems;
  }
}

/**
 * @param {Record<string, string | undefined>} [env]
 * @returns {Config}
 */
export function loadConfig(env = process.env) {
  /** @type {string[]} */
  const problems = [];

  /**
   * @param {string} name
   * @param {number} fallback
   * @param {number} min
   * @param {number} max
   */
  const integer = (name, fallback, min, max) => {
    const text = env[name];
    if (text === undefined || text === "") return fallback;
    const value = Number(text);
    if (!/^[0-9]{1,15}$/.test(text) || value < min || value > max) {
      problems.push(`${name} must be a whole number from ${min} to ${max}`);
      return fallback;
    }
    return value;
  };

  // The value is never repeated in a message, as it's a secret even when it's a bad one.
  const apiKey = env["EVENTFLOW_API_KEY"] ?? "";
  if (apiKey.length < 32) problems.push("EVENTFLOW_API_KEY must be at least 32 characters");

  const sync = env["EVENTFLOW_SYNC"] || "full";
  if (sync !== "full" && sync !== "normal") problems.push("EVENTFLOW_SYNC must be full or normal");

  const logLevel = env["EVENTFLOW_LOG_LEVEL"] || "info";
  if (!LOG_LEVELS.includes(logLevel)) {
    problems.push(`EVENTFLOW_LOG_LEVEL must be one of ${LOG_LEVELS.join(", ")}`);
  }

  const dbPath = env["EVENTFLOW_DB"] || "eventflow.db";
  if (dbPath === ":memory:" || dbPath.startsWith("file:")) {
    // The processor thread opens its own connection, so this has to be a real file.
    problems.push("EVENTFLOW_DB must be a path to a file");
  }

  // The CloudEvents spec says consumers SHOULD accept at least 64 KByte.
  const maxEventBytes = integer("EVENTFLOW_MAX_EVENT_BYTES", 256 * KIB, 64 * KIB, 16 * MIB);
  const maxBatchBytes = integer("EVENTFLOW_MAX_BATCH_BYTES", 64 * MIB, 64 * KIB, 1024 * MIB);
  if (maxBatchBytes < maxEventBytes) {
    problems.push("EVENTFLOW_MAX_BATCH_BYTES can't be less than EVENTFLOW_MAX_EVENT_BYTES");
  }

  const config = {
    apiKey,
    host: env["EVENTFLOW_HOST"] || "127.0.0.1",
    port: integer("EVENTFLOW_PORT", 8080, 0, 65535),
    dbPath,
    sync: /** @type {"full" | "normal"} */ (sync),
    maxEventBytes,
    maxBatchBytes,
    maxStreams: integer("EVENTFLOW_MAX_STREAMS", 100, 1, 10_000),
    maxRules: integer("EVENTFLOW_MAX_RULES", 100, 1, 10_000),
    heartbeatMs: integer("EVENTFLOW_HEARTBEAT_MS", 15_000, 1, 3_600_000),
    streamStallMs: integer("EVENTFLOW_STREAM_STALL_MS", 30_000, 1, 3_600_000),
    shutdownMs: integer("EVENTFLOW_SHUTDOWN_MS", 10_000, 1, 3_600_000),
    logLevel: /** @type {Config["logLevel"]} */ (logLevel),
  };

  if (problems.length > 0) throw new ConfigError(problems);
  return Object.freeze(config);
}
