/** Small helpers over node:http. There's no framework, so limits and failure modes stay visible. */

import { ProblemError } from "./errors.js";

/**
 * @typedef {import("node:http").IncomingMessage} Request
 * @typedef {import("node:http").ServerResponse} Response
 */

/**
 * The request's chunks, one at a time. Leaving a plain `for await` over a request early destroys
 * the socket, which would also destroy the chance to say why, so this asks it not to.
 *
 * @param {Request} req
 * @returns {AsyncIterable<Buffer>}
 */
export function chunksOf(req) {
  return /** @type {AsyncIterable<Buffer>} */ (req.iterator({ destroyOnReturn: false }));
}

/**
 * Refuses a body that says it's too large, before reading any of it.
 *
 * @param {Request} req
 * @param {number} maxBytes
 * @param {string} code
 */
export function checkContentLength(req, maxBytes, code = "body_too_large") {
  const declared = req.headers["content-length"];
  if (declared !== undefined && Number(declared) > maxBytes) {
    throw new ProblemError(413, code, `The body can be at most ${maxBytes} bytes.`);
  }
}

/**
 * @param {Request} req
 * @param {number} maxBytes
 * @returns {Promise<Buffer>}
 */
export async function readBody(req, maxBytes) {
  checkContentLength(req, maxBytes);
  /** @type {Buffer[]} */
  const chunks = [];
  let total = 0;
  for await (const chunk of chunksOf(req)) {
    total += chunk.length;
    if (total > maxBytes) {
      throw new ProblemError(413, "body_too_large", `The body can be at most ${maxBytes} bytes.`);
    }
    chunks.push(chunk);
  }
  return Buffer.concat(chunks, total);
}

/**
 * @param {Request} req
 * @param {string[]} allowed
 */
export function requireContentType(req, allowed) {
  const header = req.headers["content-type"] ?? "";
  const [type = "", ...parameters] = header.split(";").map((part) => part.trim().toLowerCase());
  const charsetIsFine = parameters.every(
    (parameter) => !parameter.startsWith("charset=") || /^charset="?utf-8"?$/.test(parameter),
  );
  if (!allowed.includes(type) || !charsetIsFine) {
    throw new ProblemError(
      415,
      "unsupported_media_type",
      `Send this as ${allowed.join(" or ")}, in UTF-8.`,
    );
  }
}

/**
 * @param {string} target The request line's target, such as /v1/events?after=3.
 * @returns {{ path: string, search: string }}
 */
export function splitTarget(target) {
  const at = target.indexOf("?");
  return at === -1
    ? { path: target, search: "" }
    : { path: target.slice(0, at), search: target.slice(at + 1) };
}

/**
 * Unknown and repeated parameters are refused, so a typo can't quietly return the wrong events.
 *
 * @param {string} search
 * @param {string[]} allowed
 * @returns {Map<string, string>}
 */
export function parseQuery(search, allowed) {
  /** @type {Map<string, string>} */
  const values = new Map();
  for (const [key, value] of new URLSearchParams(search)) {
    if (!allowed.includes(key)) {
      const expected = allowed.length === 0 ? "none" : allowed.join(", ");
      throw new ProblemError(
        400,
        "invalid_query",
        `There's an unknown query parameter. Allowed: ${expected}.`,
      );
    }
    if (values.has(key)) {
      throw new ProblemError(400, "invalid_query", `${key} can only be given once.`);
    }
    values.set(key, value);
  }
  return values;
}

/**
 * @param {string} text
 * @param {string} name
 * @returns {number}
 */
export function parseSequence(text, name) {
  if (!/^[0-9]{1,15}$/.test(text)) {
    throw new ProblemError(400, "invalid_query", `${name} must be a sequence number.`);
  }
  return Number(text);
}

/**
 * @param {string | undefined} text
 * @param {number} fallback
 * @param {number} max
 * @returns {number}
 */
export function parseLimit(text, fallback, max) {
  if (text === undefined) return fallback;
  const value = /^[0-9]{1,6}$/.test(text) ? Number(text) : 0;
  if (value < 1 || value > max) {
    throw new ProblemError(400, "invalid_query", `limit must be a whole number from 1 to ${max}.`);
  }
  return value;
}

/**
 * @param {Response} res
 * @param {number} status
 * @param {string} text
 * @param {string} contentType
 * @param {Record<string, string>} [headers]
 */
export function sendText(res, status, text, contentType, headers = {}) {
  res.writeHead(status, {
    "Content-Type": contentType,
    "Content-Length": Buffer.byteLength(text),
    ...headers,
  });
  res.end(text);
}

/**
 * @param {Response} res
 * @param {number} status
 * @param {unknown} body
 * @param {Record<string, string>} [headers]
 */
export function sendJson(res, status, body, headers = {}) {
  sendText(res, status, JSON.stringify(body), "application/json", headers);
}

/**
 * @param {Response} res
 * @param {ProblemError} problem
 */
export function sendProblem(res, problem) {
  sendText(
    res,
    problem.status,
    JSON.stringify(problem.toBody()),
    "application/problem+json",
    problem.headers,
  );
}
