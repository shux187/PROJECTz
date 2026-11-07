/**
 * Rules: "tell me when this many matching events arrive within a window". A rule is data, never code,
 * and its patterns aren't regular expressions, so nobody can make the processor do unbounded work.
 */

import { createHash } from "node:crypto";

import { ProblemError } from "./errors.js";
import { RESERVED_SOURCE_PREFIX } from "./cloudevents.js";

const NAME = /^[a-z0-9][a-z0-9._-]{0,63}$/;
const TYPE_PATTERN = /^(?:\*|[^*\s]+\.\*|[^*\s]+)$/;
const MAX_WINDOW_SECONDS = 7 * 24 * 60 * 60;
const MAX_THRESHOLD = 1_000_000;
const MAX_WHERE = 8;
const MAX_TEXT = 256;
const RULE_FIELDS = new Set(["name", "match", "where", "window_seconds", "threshold", "group_by"]);
const MATCH_FIELDS = new Set(["type", "source", "subject"]);

export const TRIGGER_TYPE = "eventflow.rule.triggered";
export const TRIGGER_SOURCE = `${RESERVED_SOURCE_PREFIX}rules`;

/**
 * @typedef {{
 *   name: string,
 *   match: { type: string, source?: string, subject?: string },
 *   where?: Record<string, string | number | boolean>,
 *   window_seconds: number,
 *   threshold: number,
 *   group_by?: "subject",
 * }} RuleDefinition
 *
 * @typedef {RuleDefinition & { id: number, from_seq: number, created_at: number }} Rule
 *
 * @typedef {{ seq: number, source: string, type: string, subject: string | null, received_at: number, raw: string }} EventRow
 *
 * @typedef {{
 *   id: number,
 *   name: string,
 *   fromSeq: number,
 *   windowMs: number,
 *   windowSeconds: number,
 *   threshold: number,
 *   matches: (row: EventRow, getData: () => unknown) => boolean,
 *   groupOf: (row: EventRow) => string,
 * }} CompiledRule
 */

/** @param {unknown} value */
const isRecord = (value) => value !== null && typeof value === "object" && !Array.isArray(value);

/** @param {unknown} value */
const isShortText = (value) =>
  typeof value === "string" && value !== "" && value.length <= MAX_TEXT && value.isWellFormed();

/**
 * @param {unknown} input
 * @returns {RuleDefinition}
 */
export function validateRule(input) {
  /** @type {{ field: string, message: string }[]} */
  const errors = [];
  /** @param {string} field @param {string} message */
  const fail = (field, message) => errors.push({ field, message });

  if (!isRecord(input)) {
    throw new ProblemError(422, "invalid_rule", "A rule must be a JSON object.");
  }
  const body = /** @type {Record<string, unknown>} */ (input);
  for (const key of Object.keys(body)) {
    if (!RULE_FIELDS.has(key)) fail("rule", "has a field this service doesn't know");
  }

  if (typeof body["name"] !== "string" || !NAME.test(body["name"])) {
    fail("name", "must be up to 64 lower-case letters, digits, '.', '_' or '-'");
  }

  const match = body["match"];
  if (!isRecord(match)) {
    fail("match", "must be an object with a type");
  } else {
    const fields = /** @type {Record<string, unknown>} */ (match);
    for (const key of Object.keys(fields)) {
      if (!MATCH_FIELDS.has(key)) fail("match", "can only have type, source and subject");
    }
    const type = fields["type"];
    if (!isShortText(type) || !TYPE_PATTERN.test(/** @type {string} */ (type))) {
      fail("match.type", "must be an exact type, a prefix like order.*, or *");
    }
    for (const key of ["source", "subject"]) {
      if (fields[key] !== undefined && !isShortText(fields[key])) {
        fail(`match.${key}`, "must be a non-empty string of at most 256 characters");
      }
    }
  }

  const where = body["where"];
  if (where !== undefined) {
    if (!isRecord(where)) {
      fail("where", "must be an object of data paths and values");
    } else {
      const entries = Object.entries(/** @type {Record<string, unknown>} */ (where));
      if (entries.length > MAX_WHERE) fail("where", `can have at most ${MAX_WHERE} conditions`);
      for (const [path, value] of entries) {
        if (!isShortText(path) || path.split(".").some((part) => part === "")) {
          fail("where", "paths look like customer.tier");
        }
        // JSON.parse turns 1e999 into Infinity, which wouldn't survive being saved.
        const isValue =
          typeof value === "string" ||
          typeof value === "boolean" ||
          (typeof value === "number" && Number.isFinite(value));
        if (!isValue) fail("where", "values must be strings, finite numbers or booleans");
      }
    }
  }

  const windowSeconds = body["window_seconds"];
  if (
    !Number.isInteger(windowSeconds) ||
    /** @type {number} */ (windowSeconds) < 1 ||
    /** @type {number} */ (windowSeconds) > MAX_WINDOW_SECONDS
  ) {
    fail("window_seconds", `must be a whole number from 1 to ${MAX_WINDOW_SECONDS}`);
  }
  const threshold = body["threshold"];
  if (
    !Number.isInteger(threshold) ||
    /** @type {number} */ (threshold) < 1 ||
    /** @type {number} */ (threshold) > MAX_THRESHOLD
  ) {
    fail("threshold", `must be a whole number from 1 to ${MAX_THRESHOLD}`);
  }
  if (body["group_by"] !== undefined && body["group_by"] !== "subject") {
    fail("group_by", "can only be subject");
  }

  if (errors.length > 0) {
    throw new ProblemError(422, "invalid_rule", "This isn't a valid rule.", { extras: { errors } });
  }
  return /** @type {RuleDefinition} */ (/** @type {unknown} */ (body));
}

/**
 * Walks own properties only, so a path can't reach `__proto__` or `constructor`.
 *
 * @param {unknown} data
 * @param {string} path
 * @returns {unknown}
 */
function lookUp(data, path) {
  let current = data;
  for (const part of path.split(".")) {
    if (!isRecord(current) || !Object.hasOwn(/** @type {object} */ (current), part)) {
      return undefined;
    }
    current = /** @type {Record<string, unknown>} */ (current)[part];
  }
  return current;
}

/**
 * @param {string} pattern
 * @returns {(type: string) => boolean}
 */
function typeMatcher(pattern) {
  if (pattern === "*") return () => true;
  if (pattern.endsWith(".*")) {
    const prefix = pattern.slice(0, -1);
    return (type) => type.startsWith(prefix);
  }
  return (type) => type === pattern;
}

/**
 * @param {Rule} rule
 * @returns {CompiledRule}
 */
export function compileRule(rule) {
  const matchesType = typeMatcher(rule.match.type);
  const { source, subject } = rule.match;
  const conditions = Object.entries(rule.where ?? {});
  const groupBySubject = rule.group_by === "subject";
  return {
    id: rule.id,
    name: rule.name,
    fromSeq: rule.from_seq,
    windowMs: rule.window_seconds * 1000,
    windowSeconds: rule.window_seconds,
    threshold: rule.threshold,
    matches(row, getData) {
      if (!matchesType(row.type)) return false;
      if (source !== undefined && row.source !== source) return false;
      if (subject !== undefined && row.subject !== subject) return false;
      // An event with no subject can't be counted against one.
      if (groupBySubject && row.subject === null) return false;
      return conditions.every(([path, value]) => lookUp(getData(), path) === value);
    },
    groupOf(row) {
      return groupBySubject ? /** @type {string} */ (row.subject) : "";
    },
  };
}

/**
 * The event a rule adds to the log when it triggers. Its ID comes from the window, so processing the
 * same events again can't produce a second one.
 *
 * @param {CompiledRule} rule
 * @param {string} group
 * @param {number} windowStart
 * @param {EventRow} row The event that reached the threshold.
 */
export function triggerEvent(rule, group, windowStart, row) {
  const groupPart =
    group === "" ? "" : `:${createHash("sha256").update(group).digest("hex").slice(0, 32)}`;
  const id = `rule-${rule.id}:${windowStart}${groupPart}`;
  const event = {
    specversion: "1.0",
    id,
    source: TRIGGER_SOURCE,
    type: TRIGGER_TYPE,
    time: new Date(row.received_at).toISOString(),
    subject: rule.name,
    datacontenttype: "application/json",
    data: {
      rule_id: rule.id,
      rule: rule.name,
      threshold: rule.threshold,
      window_seconds: rule.windowSeconds,
      window_start: new Date(windowStart).toISOString(),
      group: group === "" ? null : group,
      trigger_seq: row.seq,
    },
  };
  return {
    id,
    source: TRIGGER_SOURCE,
    type: TRIGGER_TYPE,
    subject: rule.name,
    raw: JSON.stringify(event),
  };
}
