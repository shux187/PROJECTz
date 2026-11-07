/**
 * Checks events against CloudEvents 1.0.2 in its JSON format.
 *
 * An event is kept as the text that was sent, with only the whitespace between tokens removed. So a
 * number like 12345678901234567890, which JSON.parse would round, reaches consumers intact.
 */

import { ProblemError } from "./errors.js";

export const RESERVED_TYPE_PREFIX = "eventflow.";
export const RESERVED_SOURCE_PREFIX = "urn:eventflow:";

const MAX_DEPTH = 64;
const MAX_ID_LENGTH = 256;
const MAX_TYPE_LENGTH = 256;
const MAX_URI_LENGTH = 1024;
const MAX_SUBJECT_LENGTH = 1024;
const MAX_ATTRIBUTE_NAME_LENGTH = 64;
const INT32_MIN = -2147483648;
const INT32_MAX = 2147483647;

const CORE_ATTRIBUTES = new Set([
  "specversion",
  "id",
  "source",
  "type",
  "datacontenttype",
  "dataschema",
  "subject",
  "time",
  "data",
  "data_base64",
]);

// The characters the spec's String type disallows.
const DISALLOWED_CHARACTERS = /[\p{Cc}\p{Cs}\p{Noncharacter_Code_Point}]/u;
const ATTRIBUTE_NAME = /^[a-z0-9]+$/;
const URI_CHARACTERS = /^(?:[A-Za-z0-9\-._~:/?#[\]@!$&'()*+,;=]|%[0-9A-Fa-f]{2})+$/;
const URI_SCHEME = /^[A-Za-z][A-Za-z0-9+.-]*:/;
const MEDIA_TYPE = /^[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+(?:\s*;.*)?$/;
const BASE64 = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;
const RFC3339 =
  /^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(?:[Zz]|[+-](\d{2}):(\d{2}))$/;

const QUOTE = 0x22;
const BACKSLASH = 0x5c;
const OPEN_BRACE = 0x7b;
const CLOSE_BRACE = 0x7d;
const OPEN_BRACKET = 0x5b;
const CLOSE_BRACKET = 0x5d;
const COMMA = 0x2c;
const MINUS = 0x2d;
const ZERO = 0x30;
const NINE = 0x39;
const NUMBER_ENDS = ",]} \n\r\t";
// The JSON format only allows an integer's digits, so 1.0 and 1e2 aren't integers here.
const INTEGER_TEXT = /^-?(?:0|[1-9][0-9]*)$/;

const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });

/**
 * @typedef {{ raw: string, id: string, source: string, type: string, subject: string | null }} ParsedEvent
 * @typedef {{ field: string, message: string }} FieldError
 */

/**
 * Walks text that's already known to be valid JSON, in one pass. It removes the whitespace between
 * tokens, stops if the nesting gets too deep, looks for repeated keys, and notes how top-level
 * numbers were written, which the parsed value can't tell it.
 *
 * @param {string} text
 * @returns {{ text: string, tooDeep: boolean, repeatedKey: boolean, numbers: Map<string, string> }}
 */
export function scanJson(text) {
  let output = "";
  let from = 0;
  let repeatedKey = false;
  let expectKey = false;
  let topKey = "";
  /** @type {Map<string, string>} */
  const numbers = new Map();
  // A set of keys for each open object, and null for each open array.
  /** @type {(Set<string> | null)[]} */
  const open = [];

  for (let index = 0; index < text.length; index += 1) {
    const code = text.charCodeAt(index);
    if (code === QUOTE) {
      const start = index;
      index += 1;
      while (text.charCodeAt(index) !== QUOTE) {
        index += text.charCodeAt(index) === BACKSLASH ? 2 : 1;
      }
      if (expectKey) {
        // Decoded, so that "a" and "\u0061" count as the same key.
        const key = /** @type {string} */ (JSON.parse(text.slice(start, index + 1)));
        const keys = /** @type {Set<string>} */ (open.at(-1));
        if (keys.has(key)) repeatedKey = true;
        keys.add(key);
        if (open.length === 1) topKey = key;
        expectKey = false;
      }
    } else if (code === OPEN_BRACE || code === OPEN_BRACKET) {
      open.push(code === OPEN_BRACE ? new Set() : null);
      expectKey = code === OPEN_BRACE;
      if (open.length > MAX_DEPTH) return { text, tooDeep: true, repeatedKey, numbers };
    } else if (code === CLOSE_BRACE || code === CLOSE_BRACKET) {
      open.pop();
    } else if (code === COMMA) {
      expectKey = open.at(-1) !== null;
    } else if (code === 0x20 || code === 0x0a || code === 0x0d || code === 0x09) {
      output += text.slice(from, index);
      from = index + 1;
    } else if (open.length === 1 && (code === MINUS || (code >= ZERO && code <= NINE))) {
      let end = index + 1;
      while (end < text.length && !NUMBER_ENDS.includes(text.charAt(end))) end += 1;
      numbers.set(topKey, text.slice(index, end));
      index = end - 1;
    }
  }
  return {
    text: from === 0 ? text : output + text.slice(from),
    tooDeep: false,
    repeatedKey,
    numbers,
  };
}

/**
 * The same event always gives the same text, whatever order its keys were sent in, and however its
 * strings were escaped. Numbers stay as they were written: comparing them as parsed values would
 * make 12345678901234567890 and 12345678901234567891 the same, as they round to the same double.
 *
 * @param {string} text Valid JSON with no whitespace between tokens, as scanJson returns it.
 * @returns {string}
 */
export function canonicalJson(text) {
  let at = 0;

  const readString = () => {
    const start = at;
    at += 1;
    while (text.charCodeAt(at) !== QUOTE) at += text.charCodeAt(at) === BACKSLASH ? 2 : 1;
    at += 1;
    return /** @type {string} */ (JSON.parse(text.slice(start, at)));
  };

  /** @returns {string} */
  const readValue = () => {
    const first = text.charCodeAt(at);
    if (first === QUOTE) return JSON.stringify(readString());
    if (first === OPEN_BRACKET) {
      at += 1;
      const items = [];
      while (text.charCodeAt(at) !== CLOSE_BRACKET) {
        items.push(readValue());
        if (text.charCodeAt(at) === COMMA) at += 1;
      }
      at += 1;
      return `[${items.join(",")}]`;
    }
    if (first === OPEN_BRACE) {
      at += 1;
      /** @type {[string, string][]} */
      const members = [];
      while (text.charCodeAt(at) !== CLOSE_BRACE) {
        const key = readString();
        at += 1; // The colon.
        members.push([key, readValue()]);
        if (text.charCodeAt(at) === COMMA) at += 1;
      }
      at += 1;
      members.sort(([a], [b]) => (a < b ? -1 : 1));
      return `{${members.map(([key, value]) => `${JSON.stringify(key)}:${value}`).join(",")}}`;
    }
    const start = at;
    while (at < text.length && !NUMBER_ENDS.includes(text.charAt(at))) at += 1;
    return text.slice(start, at);
  };

  return readValue();
}

/**
 * Whether two stored events are the same event.
 *
 * @param {string} first
 * @param {string} second
 */
export function sameEvent(first, second) {
  return first === second || canonicalJson(first) === canonicalJson(second);
}

/** @param {number} year @param {number} month */
function daysInMonth(year, month) {
  if (month === 2) return (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0 ? 29 : 28;
  return [4, 6, 9, 11].includes(month) ? 30 : 31;
}

/**
 * RFC 3339 by hand, as Date.parse rolls 30 February over into March rather than refusing it.
 *
 * @param {string} text
 */
function isRfc3339(text) {
  const parts = RFC3339.exec(text);
  if (parts === null) return false;
  const numbers = parts.slice(1).map(Number);
  const [year = 0, month = 0, day = 0, hour = 0, minute = 0, second = 0] = numbers;
  const [offsetHour = 0, offsetMinute = 0] = numbers.slice(6);
  return (
    month >= 1 &&
    month <= 12 &&
    day >= 1 &&
    day <= daysInMonth(year, month) &&
    hour <= 23 &&
    minute <= 59 &&
    // 60 is a leap second, which RFC 3339 allows.
    second <= 60 &&
    // With no numeric offset these aren't numbers, and "Z" needs no checking.
    (parts[7] === undefined || (offsetHour <= 23 && offsetMinute <= 59))
  );
}

/**
 * @param {unknown} value
 * @returns {value is string}
 */
function isString(value) {
  return typeof value === "string" && !DISALLOWED_CHARACTERS.test(value);
}

/**
 * @param {Record<string, unknown>} event
 * @param {Map<string, string>} numbers How each top-level number was written.
 * @returns {FieldError[]}
 */
function validateAttributes(event, numbers) {
  /** @type {FieldError[]} */
  const errors = [];
  /** @param {string} field @param {string} message */
  const fail = (field, message) => errors.push({ field, message });

  /**
   * @param {string} field
   * @param {unknown} value
   * @param {number} limit
   */
  const checkString = (field, value, limit) => {
    if (!isString(value) || value === "") {
      fail(field, "must be a non-empty string of allowed characters");
    } else if (value.length > limit) {
      fail(field, `must be at most ${limit} characters`);
    }
  };

  if (event["specversion"] !== "1.0") fail("specversion", 'must be "1.0"');
  checkString("id", event["id"], MAX_ID_LENGTH);
  checkString("type", event["type"], MAX_TYPE_LENGTH);

  const source = event["source"];
  checkString("source", source, MAX_URI_LENGTH);
  if (typeof source === "string" && source !== "" && !URI_CHARACTERS.test(source)) {
    fail("source", "must be a URI reference");
  }

  // Attributes the sender set to null count as not set, as the JSON format says.
  const { datacontenttype, dataschema, subject, time, data, data_base64: base64 } = event;
  if (datacontenttype !== undefined && datacontenttype !== null) {
    if (typeof datacontenttype !== "string" || !MEDIA_TYPE.test(datacontenttype)) {
      fail("datacontenttype", "must be a media type");
    }
  }
  if (dataschema !== undefined && dataschema !== null) {
    if (
      !isString(dataschema) ||
      dataschema.length > MAX_URI_LENGTH ||
      !URI_SCHEME.test(dataschema) ||
      !URI_CHARACTERS.test(dataschema)
    ) {
      fail("dataschema", "must be an absolute URI");
    }
  }
  if (subject !== undefined && subject !== null) {
    checkString("subject", subject, MAX_SUBJECT_LENGTH);
  }
  if (time !== undefined && time !== null) {
    if (typeof time !== "string" || !isRfc3339(time)) fail("time", "must be an RFC 3339 timestamp");
  }
  if (data !== undefined && data !== null && base64 !== undefined && base64 !== null) {
    fail("data_base64", "can't be sent along with data");
  }
  if (base64 !== undefined && base64 !== null) {
    if (typeof base64 !== "string" || !BASE64.test(base64)) fail("data_base64", "must be Base64");
  }

  for (const [name, value] of Object.entries(event)) {
    if (CORE_ATTRIBUTES.has(name)) continue;
    // The name may be anything the sender typed, so it's left out of the message if it's bad.
    if (!ATTRIBUTE_NAME.test(name) || name.length > MAX_ATTRIBUTE_NAME_LENGTH) {
      fail("extension", "attribute names must be lower-case letters and digits");
    } else if (value === null || typeof value === "boolean") {
      continue;
    } else if (typeof value === "number") {
      if (!INTEGER_TEXT.test(numbers.get(name) ?? "") || value < INT32_MIN || value > INT32_MAX) {
        fail(name, "must be a 32-bit integer");
      }
    } else if (!isString(value)) {
      fail(name, "must be a string, boolean or integer");
    }
  }

  if (typeof event["type"] === "string" && event["type"].startsWith(RESERVED_TYPE_PREFIX)) {
    fail("type", `can't start with ${RESERVED_TYPE_PREFIX}, which this service uses itself`);
  }
  if (typeof source === "string" && source.startsWith(RESERVED_SOURCE_PREFIX)) {
    fail("source", `can't start with ${RESERVED_SOURCE_PREFIX}, which this service uses itself`);
  }
  return errors;
}

/**
 * @param {string} text
 * @returns {ParsedEvent}
 */
export function parseEventText(text) {
  /** @type {unknown} */
  let value;
  try {
    value = JSON.parse(text);
  } catch {
    // The parser's own message quotes the input, so it isn't used.
    throw new ProblemError(400, "invalid_json", "The body isn't valid JSON.");
  }
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new ProblemError(422, "invalid_event", "An event must be a JSON object.");
  }
  const scan = scanJson(text);
  if (scan.tooDeep) {
    throw new ProblemError(422, "invalid_event", `Events can nest at most ${MAX_DEPTH} levels.`);
  }
  if (scan.repeatedKey) {
    // Parsers disagree on which one wins, so a consumer could read a different event from this one.
    throw new ProblemError(422, "invalid_event", "An object can't have the same key twice.");
  }
  const event = /** @type {Record<string, unknown>} */ (value);
  const errors = validateAttributes(event, scan.numbers);
  if (errors.length > 0) {
    throw new ProblemError(422, "invalid_event", "This isn't a valid CloudEvent.", {
      extras: { errors },
    });
  }
  const { id, source, type, subject } = /** @type {Record<string, string>} */ (event);
  return {
    raw: scan.text,
    id: /** @type {string} */ (id),
    source: /** @type {string} */ (source),
    type: /** @type {string} */ (type),
    subject: subject ?? null,
  };
}

/**
 * @param {Uint8Array} bytes
 * @returns {ParsedEvent}
 */
export function parseEventBytes(bytes) {
  /** @type {string} */
  let text;
  try {
    text = decoder.decode(bytes);
  } catch {
    throw new ProblemError(400, "invalid_utf8", "The body isn't valid UTF-8.");
  }
  return parseEventText(text);
}
