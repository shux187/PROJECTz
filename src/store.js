/**
 * The durable log and everything derived from it, in SQLite through Node's built-in node:sqlite.
 *
 * Each thread has its own connection. WAL mode lets readers carry on during a write, and because
 * SQLite allows one writer at a time, sequence numbers become visible strictly in order, so a reader
 * that asks for everything after a sequence number can't miss a row that commits later.
 */

import { chmodSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";

import { sameEvent } from "./cloudevents.js";
import { ProblemError } from "./errors.js";

const BUSY_TIMEOUT_MS = 2000;

const MIGRATIONS = [
  `
  CREATE TABLE events (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    source TEXT NOT NULL,
    event_id TEXT NOT NULL,
    type TEXT NOT NULL,
    subject TEXT,
    received_at INTEGER NOT NULL,
    raw TEXT NOT NULL,
    UNIQUE (source, event_id)
  );
  CREATE INDEX events_type_seq ON events (type, seq);

  CREATE TABLE rules (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    definition TEXT NOT NULL,
    from_seq INTEGER NOT NULL,
    created_at INTEGER NOT NULL
  );

  CREATE TABLE rule_windows (
    rule_id INTEGER NOT NULL REFERENCES rules (id) ON DELETE CASCADE,
    group_key TEXT NOT NULL,
    window_start INTEGER NOT NULL,
    count INTEGER NOT NULL,
    trigger_seq INTEGER,
    PRIMARY KEY (rule_id, group_key, window_start)
  ) WITHOUT ROWID;
  CREATE INDEX rule_windows_start ON rule_windows (window_start);

  CREATE TABLE dead_letters (
    seq INTEGER PRIMARY KEY REFERENCES events (seq),
    error TEXT NOT NULL,
    failed_at INTEGER NOT NULL
  );

  CREATE TABLE processor_state (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    checkpoint INTEGER NOT NULL
  );
  INSERT INTO processor_state (id, checkpoint) VALUES (1, 0);
  `,
];

/** Another processor moved the checkpoint first, so this batch's work was thrown away. */
export class CheckpointMovedError extends Error {
  constructor() {
    super("The checkpoint moved while a batch was being processed.");
    this.name = "CheckpointMovedError";
  }
}

/**
 * @typedef {import("./cloudevents.js").ParsedEvent} ParsedEvent
 * @typedef {import("./rules.js").EventRow} EventRow
 * @typedef {import("./rules.js").Rule} Rule
 * @typedef {import("./rules.js").RuleDefinition} RuleDefinition
 *
 * @typedef {{ status: "accepted" | "duplicate" | "conflict", seq: number }} AppendResult
 *
 * @typedef {{
 *   rule_id: number,
 *   group_key: string,
 *   window_start: number,
 *   count: number,
 *   trigger_seq: number | null,
 * }} WindowRow
 *
 * @typedef {{
 *   ruleId: number,
 *   group: string,
 *   windowStart: number,
 *   count: number,
 *   trigger: { id: string, source: string, type: string, subject: string, raw: string } | null,
 * }} WindowChange
 */

/**
 * @template T
 * @param {unknown} row
 * @returns {T | undefined}
 */
const typed = (row) => /** @type {T | undefined} */ (row);

/** @param {{ id: number, name: string, definition: string, from_seq: number, created_at: number }} row */
function toRule(row) {
  const definition = /** @type {RuleDefinition} */ (JSON.parse(row.definition));
  return /** @type {Rule} */ ({
    ...definition,
    id: row.id,
    from_seq: row.from_seq,
    created_at: row.created_at,
  });
}

/** @param {DatabaseSync} db */
function prepareStatements(db) {
  return {
    insertEvent: db.prepare(`
      INSERT INTO events (source, event_id, type, subject, received_at, raw)
      VALUES (?, ?, ?, ?, ?, ?)
      RETURNING seq`),
    findEvent: db.prepare("SELECT seq, raw FROM events WHERE source = ? AND event_id = ?"),
    head: db.prepare("SELECT COALESCE(MAX(seq), 0) AS head FROM events"),
    read: db.prepare(`
      SELECT seq, source, type, subject, received_at, raw FROM events
      WHERE seq > ? ORDER BY seq LIMIT ?`),
    readByType: db.prepare(`
      SELECT seq, source, type, subject, received_at, raw FROM events
      WHERE type = ? AND seq > ? ORDER BY seq LIMIT ?`),
    getEvent: db.prepare(`
      SELECT seq, source, type, subject, received_at, raw FROM events WHERE seq = ?`),
    checkpoint: db.prepare("SELECT checkpoint FROM processor_state WHERE id = 1"),
    advance: db.prepare(
      "UPDATE processor_state SET checkpoint = ? WHERE id = 1 AND checkpoint = ?",
    ),
    countRules: db.prepare("SELECT COUNT(*) AS total FROM rules"),
    ruleByName: db.prepare("SELECT id FROM rules WHERE name = ?"),
    insertRule: db.prepare(`
      INSERT INTO rules (name, definition, from_seq, created_at) VALUES (?, ?, ?, ?)
      RETURNING id`),
    listRules: db.prepare(
      "SELECT id, name, definition, from_seq, created_at FROM rules ORDER BY id",
    ),
    getRule: db.prepare(
      "SELECT id, name, definition, from_seq, created_at FROM rules WHERE id = ?",
    ),
    deleteRule: db.prepare("DELETE FROM rules WHERE id = ?"),
    getWindow: db.prepare(`
      SELECT rule_id, group_key, window_start, count, trigger_seq FROM rule_windows
      WHERE rule_id = ? AND group_key = ? AND window_start = ?`),
    listWindows: db.prepare(`
      SELECT rule_id, group_key, window_start, count, trigger_seq FROM rule_windows
      WHERE rule_id = ? ORDER BY window_start DESC, group_key LIMIT ?`),
    upsertWindow: db.prepare(`
      INSERT INTO rule_windows (rule_id, group_key, window_start, count, trigger_seq)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT (rule_id, group_key, window_start) DO UPDATE SET
        count = excluded.count,
        trigger_seq = COALESCE(excluded.trigger_seq, trigger_seq)`),
    pruneWindows: db.prepare("DELETE FROM rule_windows WHERE window_start < ?"),
    insertDeadLetter: db.prepare(`
      INSERT OR REPLACE INTO dead_letters (seq, error, failed_at) VALUES (?, ?, ?)`),
    getDeadLetter: db.prepare("SELECT error, failed_at FROM dead_letters WHERE seq = ?"),
    countDeadLetters: db.prepare("SELECT COUNT(*) AS total FROM dead_letters"),
  };
}

export class Store {
  #db;
  /** @type {ReturnType<typeof prepareStatements>} */
  #s;

  /**
   * @param {string} path
   * @param {{ sync?: "full" | "normal", migrate?: boolean }} [options]
   */
  constructor(path, { sync = "full", migrate = true } = {}) {
    this.#db = new DatabaseSync(path);
    try {
      this.#db.exec(`
        PRAGMA busy_timeout = ${BUSY_TIMEOUT_MS};
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = ${sync === "normal" ? "NORMAL" : "FULL"};
        PRAGMA foreign_keys = ON;
      `);
      if (migrate) {
        this.#migrate();
        // Events can be sensitive. SQLite's WAL files take their permissions from this one.
        if (process.platform !== "win32") chmodSync(path, 0o600);
      }
      this.#s = prepareStatements(this.#db);
    } catch (error) {
      this.#db.close();
      throw error;
    }
  }

  #migrate() {
    const row = typed(this.#db.prepare("PRAGMA user_version").get());
    const version = /** @type {{ user_version: number }} */ (row).user_version;
    if (version > MIGRATIONS.length) {
      throw new Error(
        `This database is at schema version ${version}, and this version of the service only knows up to ${MIGRATIONS.length}.`,
      );
    }
    for (let next = version; next < MIGRATIONS.length; next += 1) {
      this.#transaction(() => {
        this.#db.exec(/** @type {string} */ (MIGRATIONS[next]));
        this.#db.exec(`PRAGMA user_version = ${next + 1}`);
      });
    }
  }

  /**
   * @template T
   * @param {() => T} work
   * @returns {T}
   */
  #transaction(work) {
    // IMMEDIATE takes the write lock now, rather than failing part way through for lack of it.
    this.#db.exec("BEGIN IMMEDIATE");
    try {
      const result = work();
      this.#db.exec("COMMIT");
      return result;
    } catch (error) {
      this.#db.exec("ROLLBACK");
      throw error;
    }
  }

  /**
   * Adds events in one transaction. Once this returns, they're committed.
   *
   * @param {Pick<ParsedEvent, "raw" | "id" | "source" | "type" | "subject">[]} events
   * @param {number} receivedAt
   * @returns {AppendResult[]}
   */
  appendMany(events, receivedAt) {
    const { insertEvent, findEvent } = this.#s;
    return this.#transaction(() =>
      events.map((event) => {
        // This looks first because the transaction already holds the write lock, so nothing can
        // slip in between. An ON CONFLICT insert would use up a sequence number each time it hit one.
        const existing = /** @type {{ seq: number, raw: string } | undefined} */ (
          findEvent.get(event.source, event.id)
        );
        if (existing !== undefined) {
          return {
            status: sameEvent(existing.raw, event.raw) ? "duplicate" : "conflict",
            seq: existing.seq,
          };
        }
        const row = /** @type {{ seq: number }} */ (
          insertEvent.get(event.source, event.id, event.type, event.subject, receivedAt, event.raw)
        );
        return { status: "accepted", seq: row.seq };
      }),
    );
  }

  /** @returns {number} */
  head() {
    return /** @type {{ head: number }} */ (this.#s.head.get()).head;
  }

  /**
   * Stops at `limit` rows, or once it has read `maxChars` of event text, always returning at least
   * one row if there is one. A short result doesn't mean there's nothing more.
   *
   * @param {{ after: number, limit: number, type?: string | undefined, maxChars?: number }} query
   * @returns {EventRow[]}
   */
  readEvents({ after, limit, type, maxChars = Number.POSITIVE_INFINITY }) {
    const { read, readByType } = this.#s;
    const rows = /** @type {Iterable<EventRow>} */ (
      /** @type {unknown} */ (
        type === undefined ? read.iterate(after, limit) : readByType.iterate(type, after, limit)
      )
    );
    /** @type {EventRow[]} */
    const output = [];
    let chars = 0;
    for (const row of rows) {
      output.push(row);
      chars += row.raw.length;
      if (chars >= maxChars) break;
    }
    return output;
  }

  /**
   * @param {number} seq
   * @returns {EventRow | undefined}
   */
  getEvent(seq) {
    return typed(this.#s.getEvent.get(seq));
  }

  /** @returns {number} */
  checkpoint() {
    return /** @type {{ checkpoint: number }} */ (this.#s.checkpoint.get()).checkpoint;
  }

  /**
   * A rule only sees events after the point it was created, as it has no window data from before.
   *
   * @param {RuleDefinition} definition
   * @param {{ maxRules: number, now: number }} options
   * @returns {Rule}
   */
  createRule(definition, { maxRules, now }) {
    const { countRules, ruleByName, insertRule, head } = this.#s;
    return this.#transaction(() => {
      if (/** @type {{ total: number }} */ (countRules.get()).total >= maxRules) {
        throw new ProblemError(409, "too_many_rules", `There can be at most ${maxRules} rules.`);
      }
      if (ruleByName.get(definition.name) !== undefined) {
        throw new ProblemError(409, "rule_exists", "There's already a rule with this name.");
      }
      const fromSeq = /** @type {{ head: number }} */ (head.get()).head;
      const row = /** @type {{ id: number }} */ (
        insertRule.get(definition.name, JSON.stringify(definition), fromSeq, now)
      );
      return /** @type {Rule} */ ({
        ...definition,
        id: row.id,
        from_seq: fromSeq,
        created_at: now,
      });
    });
  }

  /** @returns {Rule[]} */
  listRules() {
    const rows = this.#s.listRules.all();
    return /** @type {Parameters<typeof toRule>[0][]} */ (/** @type {unknown} */ (rows)).map(
      toRule,
    );
  }

  /**
   * @param {number} id
   * @returns {Rule | undefined}
   */
  getRule(id) {
    const row = typed(this.#s.getRule.get(id));
    return row === undefined
      ? undefined
      : toRule(/** @type {Parameters<typeof toRule>[0]} */ (row));
  }

  /**
   * @param {number} id
   * @returns {boolean} Whether there was such a rule.
   */
  deleteRule(id) {
    return Number(this.#s.deleteRule.run(id).changes) === 1;
  }

  /**
   * @param {number} ruleId
   * @param {string} group
   * @param {number} windowStart
   * @returns {WindowRow | undefined}
   */
  getWindow(ruleId, group, windowStart) {
    return typed(this.#s.getWindow.get(ruleId, group, windowStart));
  }

  /**
   * @param {number} ruleId
   * @param {number} limit
   * @returns {WindowRow[]}
   */
  listWindows(ruleId, limit) {
    return /** @type {WindowRow[]} */ (
      /** @type {unknown} */ (this.#s.listWindows.all(ruleId, limit))
    );
  }

  /**
   * @param {number} seq
   * @returns {{ error: string, failed_at: number } | undefined}
   */
  getDeadLetter(seq) {
    return typed(this.#s.getDeadLetter.get(seq));
  }

  /** @returns {number} */
  countDeadLetters() {
    return /** @type {{ total: number }} */ (this.#s.countDeadLetters.get()).total;
  }

  /**
   * Saves a batch's whole effect and moves the checkpoint in one transaction, so a crash can't count
   * an event twice or lose one. If another processor got there first, nothing is saved.
   *
   * @param {{
   *   from: number,
   *   to: number,
   *   windows: WindowChange[],
   *   dead: { seq: number, error: string }[],
   *   now: number,
   *   pruneBefore: number,
   * }} batch
   */
  applyBatch({ from, to, windows, dead, now, pruneBefore }) {
    const { advance, insertEvent, findEvent, upsertWindow, insertDeadLetter, pruneWindows } =
      this.#s;
    this.#transaction(() => {
      if (Number(advance.run(to, from).changes) !== 1) throw new CheckpointMovedError();
      for (const change of windows) {
        /** @type {number | null} */
        let triggerSeq = null;
        if (change.trigger !== null) {
          const { source, id, type, subject, raw } = change.trigger;
          const row = /** @type {{ seq: number }} */ (
            findEvent.get(source, id) ?? insertEvent.get(source, id, type, subject, now, raw)
          );
          triggerSeq = row.seq;
        }
        upsertWindow.run(change.ruleId, change.group, change.windowStart, change.count, triggerSeq);
      }
      for (const { seq, error } of dead) insertDeadLetter.run(seq, error, now);
      pruneWindows.run(pruneBefore);
    });
  }

  close() {
    this.#db.close();
  }
}
