/**
 * Splits a request into lines as it arrives, so a large batch is never held in memory. Being an
 * async generator, it only reads more when the caller asks, which passes backpressure to the sender.
 */

import { ProblemError } from "./errors.js";

const NEWLINE = 0x0a;
const CARRIAGE_RETURN = 0x0d;

/**
 * @typedef {{ line: number, bytes: Buffer | null }} Line A null `bytes` means the line was too long.
 */

/**
 * @param {AsyncIterable<Buffer>} chunks
 * @param {{ maxLineBytes: number, maxTotalBytes: number }} limits
 * @returns {AsyncGenerator<Line>}
 */
export async function* readLines(chunks, { maxLineBytes, maxTotalBytes }) {
  /** @type {Buffer[]} */
  let parts = [];
  let partsLength = 0;
  let tooLong = false;
  let total = 0;
  let line = 0;

  /** @returns {Line | null} */
  const finishLine = () => {
    line += 1;
    const wasTooLong = tooLong;
    const bytes = wasTooLong ? null : Buffer.concat(parts, partsLength);
    parts = [];
    partsLength = 0;
    tooLong = false;
    if (bytes === null) return { line, bytes };
    const end = bytes.at(-1) === CARRIAGE_RETURN ? bytes.length - 1 : bytes.length;
    // A blank line still counts, so the line numbers in errors match the sender's file.
    return end === 0 ? null : { line, bytes: bytes.subarray(0, end) };
  };

  /** @param {Buffer} piece */
  const addToLine = (piece) => {
    if (tooLong) return;
    partsLength += piece.length;
    // The extra byte allows for a carriage return that isn't part of the event.
    if (partsLength > maxLineBytes + 1) {
      parts = [];
      partsLength = 0;
      tooLong = true;
    } else {
      parts.push(piece);
    }
  };

  for await (const chunk of chunks) {
    total += chunk.length;
    if (total > maxTotalBytes) {
      throw new ProblemError(
        413,
        "batch_too_large",
        `A batch can be at most ${maxTotalBytes} bytes.`,
      );
    }
    let from = 0;
    for (;;) {
      const at = chunk.indexOf(NEWLINE, from);
      if (at === -1) break;
      addToLine(chunk.subarray(from, at));
      from = at + 1;
      const finished = finishLine();
      if (finished !== null) yield finished;
    }
    if (from < chunk.length) addToLine(chunk.subarray(from));
  }
  if (partsLength > 0 || tooLong) {
    const finished = finishLine();
    if (finished !== null) yield finished;
  }
}
