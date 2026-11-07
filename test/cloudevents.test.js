import { describe, expect, it } from "vitest";

import {
  canonicalJson,
  scanJson,
  parseEventBytes,
  parseEventText,
  sameEvent,
} from "../src/cloudevents.js";
import { ProblemError } from "../src/errors.js";
import { event } from "./support.js";

/** @param {() => unknown} action */
function problemFrom(action) {
  try {
    action();
  } catch (error) {
    if (error instanceof ProblemError) return error;
    throw error;
  }
  throw new Error("It should have been refused.");
}

describe("a valid event", () => {
  it("gives its attributes", () => {
    const parsed = parseEventText(JSON.stringify(event({ id: "A", subject: "s-1" })));
    expect(parsed).toMatchObject({
      id: "A",
      source: "/test",
      type: "order.created",
      subject: "s-1",
    });
  });

  it("has no subject unless it was sent one", () => {
    expect(parseEventText(JSON.stringify(event())).subject).toBeNull();
    expect(parseEventText(JSON.stringify(event({ subject: null }))).subject).toBeNull();
  });

  it("keeps a number JSON.parse would round, exactly as it was sent", () => {
    const text = `{ "specversion":"1.0", "id":"1", "source":"/s", "type":"t",
      "data": { "big": 12345678901234567890, "small": 0.1234567890123456789012 } }`;
    const { raw } = parseEventText(text);
    expect(raw).toContain('"big":12345678901234567890');
    expect(raw).toContain('"small":0.1234567890123456789012');
    expect(raw).not.toContain("\n");
  });

  it.each([
    [
      "null optional attributes",
      { subject: null, time: null, dataschema: null, datacontenttype: null },
    ],
    ["a full timestamp", { time: "2026-11-07T10:00:00Z" }],
    ["fractions and an offset", { time: "2026-11-07T10:00:00.123456+02:00" }],
    ["lower-case T and Z, which RFC 3339 allows", { time: "2026-11-07t10:00:00z" }],
    ["a leap second", { time: "2016-12-31T23:59:60Z" }],
    ["29 February in a leap year", { time: "2024-02-29T00:00:00Z" }],
    ["a century divisible by 400", { time: "2000-02-29T00:00:00Z" }],
    ["a media type", { datacontenttype: "application/json; charset=utf-8" }],
    ["a schema URI", { dataschema: "https://example.com/schema.json" }],
    ["a URN as a source", { source: "urn:uuid:6e8bc430-9c3a-11d9-9669-0800200c9a66" }],
    ["a percent escape in a source", { source: "/a%20b" }],
    ["Base64 data", { data: undefined, data_base64: "aGVsbG8=" }],
    ["null data with Base64", { data: null, data_base64: "aGVsbG8=" }],
    ["string, boolean and integer extensions", { ext1: "a", ext2: true, ext3: 2147483647 }],
    ["a null extension", { ext1: null }],
    ["no data at all", { data: undefined }],
    ["an emoji in an attribute", { subject: "\u{1f600}" }],
  ])("accepts %s", (_name, overrides) => {
    expect(() => parseEventText(JSON.stringify(event(overrides)))).not.toThrow();
  });

  it("accepts nesting up to the limit", () => {
    const data = `${"[".repeat(63)}${"]".repeat(63)}`;
    const text = `{"specversion":"1.0","id":"1","source":"/s","type":"t","data":${data}}`;
    expect(() => parseEventText(text)).not.toThrow();
  });
});

describe("an invalid event", () => {
  it.each([
    ["specversion", { specversion: "0.3" }],
    ["specversion", { specversion: 1 }],
    ["id", { id: undefined }],
    ["id", { id: "" }],
    ["id", { id: 7 }],
    ["id", { id: "a\nb" }],
    ["id", { id: "a\u0000b" }],
    ["id", { id: "\ud800" }],
    ["id", { id: "￾" }],
    ["id", { id: "\u{1ffff}" }],
    ["id", { id: "\u009f" }],
    ["id", { id: "x".repeat(257) }],
    ["source", { source: undefined }],
    ["source", { source: "" }],
    ["source", { source: "has space" }],
    ["source", { source: "/bad%zz" }],
    ["source", { source: `/${"x".repeat(1024)}` }],
    ["source", { source: "urn:eventflow:rules" }],
    ["type", { type: undefined }],
    ["type", { type: 5 }],
    ["type", { type: "x".repeat(257) }],
    ["type", { type: "eventflow.rule.triggered" }],
    ["datacontenttype", { datacontenttype: "json" }],
    ["datacontenttype", { datacontenttype: 5 }],
    ["dataschema", { dataschema: "/relative" }],
    ["dataschema", { dataschema: 5 }],
    ["dataschema", { dataschema: `https://example.com/${"x".repeat(1024)}` }],
    ["subject", { subject: "" }],
    ["subject", { subject: "x".repeat(1025) }],
    ["time", { time: "yesterday" }],
    ["time", { time: 5 }],
    ["time", { time: "2026-11-07T10:00:00" }],
    ["time", { time: "2026-02-30T10:00:00Z" }],
    ["time", { time: "2023-02-29T10:00:00Z" }],
    ["time", { time: "1900-02-29T10:00:00Z" }],
    ["time", { time: "2026-04-31T10:00:00Z" }],
    ["time", { time: "2026-13-01T10:00:00Z" }],
    ["time", { time: "2026-00-01T10:00:00Z" }],
    ["time", { time: "2026-11-00T10:00:00Z" }],
    ["time", { time: "2026-11-07T24:00:00Z" }],
    ["time", { time: "2026-11-07T10:60:00Z" }],
    ["time", { time: "2026-11-07T10:00:61Z" }],
    ["time", { time: "2026-11-07T10:00:00+24:00" }],
    ["time", { time: "2026-11-07T10:00:00+02:60" }],
    ["data_base64", { data_base64: "not base64!" }],
    ["data_base64", { data_base64: 5 }],
    ["data_base64", { data_base64: "aGVsbG8=", data: {} }],
    ["extension", { "Upper-Case": "a" }],
    ["extension", { [`a${"b".repeat(64)}`]: "a" }],
    ["ext1", { ext1: { nested: true } }],
    ["ext1", { ext1: [1] }],
    ["ext1", { ext1: 1.5 }],
    ["ext1", { ext1: 2147483648 }],
    ["ext1", { ext1: -2147483649 }],
    ["ext1", { ext1: "a\nb" }],
  ])("refuses a bad %s: %j", (field, overrides) => {
    const problem = problemFrom(() => parseEventText(JSON.stringify(event(overrides))));
    expect(problem.status).toBe(422);
    expect(problem.code).toBe("invalid_event");
    const errors = /** @type {{ field: string }[]} */ (problem.extras["errors"]);
    expect(errors.map((error) => error.field)).toContain(field);
  });

  it("reports every problem at once, without repeating what was sent", () => {
    const problem = problemFrom(() =>
      parseEventText(JSON.stringify(event({ id: "", type: "", subject: "", "BAD secret": "x" }))),
    );
    const text = JSON.stringify(problem.toBody());
    expect(text).not.toContain("secret");
    expect(/** @type {unknown[]} */ (problem.extras["errors"]).length).toBe(4);
  });

  it("refuses anything but an object", () => {
    for (const text of ["null", "[]", "5", '"text"', "true"]) {
      expect(problemFrom(() => parseEventText(text)).status).toBe(422);
    }
  });

  it("refuses nesting past the limit", () => {
    const data = `${"[".repeat(64)}${"]".repeat(64)}`;
    const text = `{"specversion":"1.0","id":"1","source":"/s","type":"t","data":${data}}`;
    expect(problemFrom(() => parseEventText(text)).detail).toContain("nest");
  });

  it("copes with absurd nesting", () => {
    const data = `${"[".repeat(200_000)}${"]".repeat(200_000)}`;
    const text = `{"specversion":"1.0","id":"1","source":"/s","type":"t","data":${data}}`;
    expect(problemFrom(() => parseEventText(text)).status).toBeGreaterThanOrEqual(400);
  });

  it("doesn't repeat invalid JSON in its message", () => {
    const problem = problemFrom(() => parseEventText('{"password":"hunter2"'));
    expect(problem.status).toBe(400);
    expect(problem.code).toBe("invalid_json");
    expect(JSON.stringify(problem.toBody())).not.toContain("hunter2");
  });

  it("refuses bytes that aren't UTF-8", () => {
    const problem = problemFrom(() => parseEventBytes(Buffer.from([0x7b, 0xff, 0x7d])));
    expect(problem.code).toBe("invalid_utf8");
  });

  it("refuses a byte order mark, which RFC 8259 says not to send", () => {
    const body = Buffer.concat([
      Buffer.from([0xef, 0xbb, 0xbf]),
      Buffer.from(JSON.stringify(event())),
    ]);
    expect(problemFrom(() => parseEventBytes(body)).code).toBe("invalid_json");
  });

  it("accepts the same event as plain bytes", () => {
    expect(parseEventBytes(Buffer.from(JSON.stringify(event({ id: "é" })))).id).toBe("é");
  });
});

describe("scanning", () => {
  it("only removes whitespace between tokens", () => {
    const text = '{ "a b" : [ 1 , "c \\" d" , { "e\\\\" : null } ]\r\n\t}';
    const scan = scanJson(text);
    expect(scan.text).toBe('{"a b":[1,"c \\" d",{"e\\\\":null}]}');
    expect(JSON.parse(scan.text)).toEqual(JSON.parse(text));
    expect(scan.tooDeep).toBe(false);
  });

  it("returns text with nothing to remove unchanged", () => {
    expect(scanJson('{"a":1}').text).toBe('{"a":1}');
  });

  it("notes how top-level numbers were written, and no others", () => {
    const { numbers } = scanJson('{"a":1.50,"b":{"c":2},"d":[3],"e":-4 ,"f":true,"g":"5"}');
    expect([...numbers]).toEqual([
      ["a", "1.50"],
      ["e", "-4"],
    ]);
  });

  it.each([
    ['{"a":1,"a":2}'],
    ['{"a":1,"\\u0061":2}'],
    ['{"x":{"a":1,"a":2}}'],
    ['{"x":[{"a":1,"a":2}]}'],
    ['{"a":{},"b":[],"a":1}'],
  ])("spots a repeated key in %s", (text) => {
    expect(scanJson(text).repeatedKey).toBe(true);
  });

  it.each([
    ['{"a":1,"b":{"a":2},"c":[{"a":3},{"a":4}]}'],
    ['{"a":"a","b":"a"}'],
    ['{"a":["a","a"]}'],
    ['{"a":"x,\\"a\\":1"}'],
  ])("doesn't mistake a value for a repeated key in %s", (text) => {
    expect(scanJson(text).repeatedKey).toBe(false);
  });
});

describe("repeated keys", () => {
  it.each([
    ["an ID", '{"specversion":"1.0","id":"a","id":"b","source":"/s","type":"t"}'],
    [
      "a reserved type, hidden from whoever reads the last one",
      '{"specversion":"1.0","id":"a","source":"/s","type":"eventflow.rule.triggered","type":"t"}',
    ],
    [
      "a reserved source",
      '{"specversion":"1.0","id":"a","source":"urn:eventflow:rules","source":"/s","type":"t"}',
    ],
    [
      "one inside the data",
      '{"specversion":"1.0","id":"a","source":"/s","type":"t","data":{"x":1,"x":2}}',
    ],
  ])("refuses %s", (_name, text) => {
    const problem = problemFrom(() => parseEventText(text));
    expect(problem.status).toBe(422);
    expect(problem.detail).toContain("same key twice");
  });
});

describe("extension integers", () => {
  /** @param {string} value */
  const text = (value) => `{"specversion":"1.0","id":"a","source":"/s","type":"t","ext1":${value}}`;

  it.each(["0", "-1", "2147483647", "-2147483648"])("accepts %s", (value) => {
    expect(() => parseEventText(text(value))).not.toThrow();
  });

  it.each(["1.0", "1e2", "1E2", "2147483648", "-2147483649", "0.5"])("refuses %s", (value) => {
    expect(problemFrom(() => parseEventText(text(value))).status).toBe(422);
  });
});

describe("comparing events", () => {
  it("ignores key order and how strings were escaped", () => {
    expect(canonicalJson('{"b":[1,{"d":1,"c":2}],"a":null}')).toBe(
      '{"a":null,"b":[1,{"c":2,"d":1}]}',
    );
    expect(sameEvent('{"a":1,"b":{"c":2,"d":3}}', '{"b":{"d":3,"c":2},"a":1}')).toBe(true);
    expect(sameEvent('{"a":"A"}', '{"a":"\\u0041"}')).toBe(true);
    expect(sameEvent('{"\\u0041":1}', '{"A":1}')).toBe(true);
  });

  it("handles every kind of value", () => {
    const text = '{"a":[],"b":{},"c":[[],{}],"d":true,"e":false,"f":null,"g":-1.5e3,"h":"x,]}"}';
    expect(canonicalJson(text)).toBe(text);
  });

  it("notices a difference", () => {
    expect(sameEvent('{"a":1}', '{"a":2}')).toBe(false);
    expect(sameEvent('{"a":[1,2]}', '{"a":[2,1]}')).toBe(false);
    expect(sameEvent('{"a":1}', '{"b":1}')).toBe(false);
  });

  it("doesn't let two numbers count as the same by rounding to the same double", () => {
    expect(sameEvent('{"n":12345678901234567890}', '{"n":12345678901234567891}')).toBe(false);
    expect(sameEvent('{"n":[0.1234567890123456789]}', '{"n":[0.1234567890123456788]}')).toBe(false);
  });

  it("treats numbers written differently as different", () => {
    expect(sameEvent('{"n":1}', '{"n":1.0}')).toBe(false);
  });
});
