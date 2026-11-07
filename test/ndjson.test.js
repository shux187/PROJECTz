import { describe, expect, it } from "vitest";

import { readLines } from "../src/ndjson.js";

const LIMITS = { maxLineBytes: 10, maxTotalBytes: 1000 };

/**
 * @param {(string | Buffer)[]} pieces
 * @param {{ maxLineBytes: number, maxTotalBytes: number }} [limits]
 */
async function lines(pieces, limits = LIMITS) {
  async function* chunks() {
    for (const piece of pieces) yield Buffer.from(piece);
  }
  const output = [];
  for await (const { line, bytes } of readLines(chunks(), limits)) {
    output.push([line, bytes === null ? null : bytes.toString()]);
  }
  return output;
}

describe("splitting into lines", () => {
  it("handles lines and chunks that don't line up", async () => {
    expect(await lines(["ab\ncd", "e\n", "f", "g\nh"])).toEqual([
      [1, "ab"],
      [2, "cde"],
      [3, "fg"],
      [4, "h"],
    ]);
  });

  it("removes a carriage return", async () => {
    expect(await lines(["ab\r\ncd\r", "\n"])).toEqual([
      [1, "ab"],
      [2, "cd"],
    ]);
  });

  it("counts blank lines without returning them, so line numbers match the sender's", async () => {
    expect(await lines(["\n\r\nab\n\n\ncd\n"])).toEqual([
      [3, "ab"],
      [6, "cd"],
    ]);
  });

  it("doesn't split a character across chunks", async () => {
    const bytes = Buffer.from("é\n");
    expect(await lines([bytes.subarray(0, 1), bytes.subarray(1)])).toEqual([[1, "é"]]);
  });

  it("returns nothing for nothing", async () => {
    expect(await lines([])).toEqual([]);
    expect(await lines(["\n"])).toEqual([]);
  });
});

describe("limits", () => {
  it("allows a line at the limit, with or without a carriage return", async () => {
    const line = "x".repeat(10);
    expect(await lines([`${line}\n${line}\r\n`])).toEqual([
      [1, line],
      [2, line],
    ]);
  });

  it("marks a long line, without keeping it, and carries on", async () => {
    expect(await lines([`${"x".repeat(12)}\nok\n`])).toEqual([
      [1, null],
      [2, "ok"],
    ]);
  });

  it("marks a long line that arrives in pieces", async () => {
    expect(await lines(["xxxxxx", "xxxxxx", "xxxxxx\nok\n"])).toEqual([
      [1, null],
      [2, "ok"],
    ]);
  });

  it("marks a long last line with no newline", async () => {
    expect(await lines(["x".repeat(20)])).toEqual([[1, null]]);
  });

  it("stops at the total limit", async () => {
    await expect(lines(["ab\n", "cd\n"], { maxLineBytes: 10, maxTotalBytes: 5 })).rejects.toThrow(
      "at most 5 bytes",
    );
  });

  it("allows exactly the total limit", async () => {
    expect(await lines(["ab\ncd\n"], { maxLineBytes: 10, maxTotalBytes: 6 })).toHaveLength(2);
  });

  it("only reads as much as the caller asks for", async () => {
    let read = 0;
    async function* chunks() {
      for (let index = 0; index < 100; index += 1) {
        read += 1;
        yield Buffer.from("line\n");
      }
    }
    for await (const { line } of readLines(chunks(), LIMITS)) {
      if (line === 3) break;
    }
    expect(read).toBe(3);
  });
});
