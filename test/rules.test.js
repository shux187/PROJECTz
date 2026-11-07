import { describe, expect, it } from "vitest";

import { ProblemError } from "../src/errors.js";
import { compileRule, triggerEvent, TRIGGER_TYPE, validateRule } from "../src/rules.js";

const VALID = { name: "too-many", match: { type: "order.*" }, window_seconds: 60, threshold: 3 };

/** @param {Record<string, unknown>} overrides */
const rule = (overrides = {}) =>
  /** @type {import("../src/rules.js").Rule} */ ({
    ...VALID,
    id: 1,
    from_seq: 0,
    created_at: 0,
    ...overrides,
  });

/** @param {Partial<import("../src/rules.js").EventRow>} overrides */
const row = (overrides = {}) => ({
  seq: 1,
  source: "/s",
  type: "order.created",
  subject: null,
  received_at: 0,
  raw: "{}",
  ...overrides,
});

describe("validating a rule", () => {
  it.each([
    ["the basics", {}],
    ["an exact type", { match: { type: "order.created" } }],
    ["every type", { match: { type: "*" } }],
    ["a source and subject", { match: { type: "a", source: "/s", subject: "u" } }],
    ["conditions", { where: { "customer.tier": "gold", amount: 5, paid: true } }],
    ["grouping", { group_by: "subject" }],
    ["the largest window", { window_seconds: 604800 }],
    ["the largest threshold", { threshold: 1000000 }],
  ])("accepts %s", (_name, overrides) => {
    expect(validateRule({ ...VALID, ...overrides })).toMatchObject({ name: "too-many" });
  });

  it.each([
    ["name", { name: "Upper" }],
    ["name", { name: "" }],
    ["name", { name: 5 }],
    ["name", { name: "x".repeat(65) }],
    ["rule", { extra: 1 }],
    ["match", { match: "order" }],
    ["match", { match: null }],
    ["match", { match: { type: "a", other: 1 } }],
    ["match.type", { match: {} }],
    ["match.type", { match: { type: "" } }],
    ["match.type", { match: { type: "a*" } }],
    ["match.type", { match: { type: "*.a" } }],
    ["match.type", { match: { type: "a.*.b" } }],
    ["match.type", { match: { type: "x".repeat(257) } }],
    ["match.source", { match: { type: "a", source: "" } }],
    ["match.subject", { match: { type: "a", subject: 5 } }],
    ["where", { where: "x" }],
    ["where", { where: { "": 1 } }],
    ["where", { where: { "a..b": 1 } }],
    ["where", { where: { a: null } }],
    ["where", { where: { a: {} } }],
    ["where", { where: { a: Number.POSITIVE_INFINITY } }],
    ["where", { where: Object.fromEntries(Array.from({ length: 9 }, (_, i) => [`k${i}`, 1])) }],
    ["window_seconds", { window_seconds: 0 }],
    ["window_seconds", { window_seconds: 1.5 }],
    ["window_seconds", { window_seconds: "60" }],
    ["window_seconds", { window_seconds: 604801 }],
    ["threshold", { threshold: 0 }],
    ["threshold", { threshold: 1000001 }],
    ["threshold", { threshold: undefined }],
    ["group_by", { group_by: "source" }],
  ])("refuses a bad %s: %j", (field, overrides) => {
    try {
      validateRule({ ...VALID, ...overrides });
      throw new Error("It should have been refused.");
    } catch (error) {
      expect(error).toBeInstanceOf(ProblemError);
      const { errors } = /** @type {{ errors: { field: string }[] }} */ (
        /** @type {ProblemError} */ (error).extras
      );
      expect(errors.map((entry) => entry.field)).toContain(field);
    }
  });

  it("refuses anything but an object", () => {
    for (const input of [null, [], "rule", 5]) {
      expect(() => validateRule(input)).toThrow("must be a JSON object");
    }
  });
});

describe("matching", () => {
  const noData = () => undefined;

  it("matches an exact type", () => {
    const compiled = compileRule(rule({ match: { type: "order.created" } }));
    expect(compiled.matches(row(), noData)).toBe(true);
    expect(compiled.matches(row({ type: "order.created.v2" }), noData)).toBe(false);
  });

  it("matches a prefix on a dot, not on any text", () => {
    const compiled = compileRule(rule({ match: { type: "order.*" } }));
    expect(compiled.matches(row({ type: "order.x.y" }), noData)).toBe(true);
    expect(compiled.matches(row({ type: "orders.x" }), noData)).toBe(false);
  });

  it("matches everything", () => {
    expect(compileRule(rule({ match: { type: "*" } })).matches(row({ type: "z" }), noData)).toBe(
      true,
    );
  });

  it("checks the source and subject", () => {
    const compiled = compileRule(rule({ match: { type: "*", source: "/s", subject: "u" } }));
    expect(compiled.matches(row({ subject: "u" }), noData)).toBe(true);
    expect(compiled.matches(row({ subject: "v" }), noData)).toBe(false);
    expect(compiled.matches(row({ subject: "u", source: "/t" }), noData)).toBe(false);
  });

  it("checks conditions on the event's data, strictly", () => {
    const compiled = compileRule(rule({ where: { "a.b": 1, c: "x" } }));
    expect(compiled.matches(row(), () => ({ a: { b: 1 }, c: "x" }))).toBe(true);
    expect(compiled.matches(row(), () => ({ a: { b: "1" }, c: "x" }))).toBe(false);
    expect(compiled.matches(row(), () => ({ a: 1, c: "x" }))).toBe(false);
    expect(compiled.matches(row(), () => ({ a: [{ b: 1 }], c: "x" }))).toBe(false);
    expect(compiled.matches(row(), () => "text")).toBe(false);
    expect(compiled.matches(row(), noData)).toBe(false);
  });

  it("can't reach anything but the data's own properties", () => {
    const compiled = compileRule(rule({ where: { "constructor.name": "Object" } }));
    expect(compiled.matches(row(), () => ({}))).toBe(false);
    const proto = compileRule(rule({ where: { "__proto__.x": 1 } }));
    expect(proto.matches(row(), () => JSON.parse('{"__proto__":{"x":1}}'))).toBe(true);
    expect(proto.matches(row(), () => ({}))).toBe(false);
  });

  it("only looks at the data when it needs to", () => {
    let looked = 0;
    const getData = () => {
      looked += 1;
      return {};
    };
    compileRule(rule({ match: { type: "other" }, where: { a: 1 } })).matches(row(), getData);
    compileRule(rule()).matches(row(), getData);
    expect(looked).toBe(0);
  });

  it("can't count an event with no subject against one", () => {
    const compiled = compileRule(rule({ group_by: "subject" }));
    expect(compiled.matches(row(), noData)).toBe(false);
    expect(compiled.matches(row({ subject: "u" }), noData)).toBe(true);
    expect(compiled.groupOf(row({ subject: "u" }))).toBe("u");
    expect(compileRule(rule()).groupOf(row({ subject: "u" }))).toBe("");
  });
});

describe("the event a trigger produces", () => {
  const compiled = compileRule(rule());

  it("is a valid event in the reserved namespace", () => {
    const trigger = triggerEvent(compiled, "", 60_000, row({ seq: 9, received_at: 61_000 }));
    expect(trigger.type).toBe(TRIGGER_TYPE);
    expect(JSON.parse(trigger.raw)).toMatchObject({
      specversion: "1.0",
      subject: "too-many",
      time: "1970-01-01T00:01:01.000Z",
      data: { rule_id: 1, trigger_seq: 9, group: null, window_start: "1970-01-01T00:01:00.000Z" },
    });
  });

  it("has the same ID however many times it's worked out", () => {
    const first = triggerEvent(compiled, "u", 60_000, row());
    const again = triggerEvent(compiled, "u", 60_000, row({ seq: 2 }));
    expect(again.id).toBe(first.id);
  });

  it("has a different ID for each window and group", () => {
    const ids = [
      triggerEvent(compiled, "", 60_000, row()).id,
      triggerEvent(compiled, "", 120_000, row()).id,
      triggerEvent(compiled, "a", 60_000, row()).id,
      triggerEvent(compiled, "b", 60_000, row()).id,
    ];
    expect(new Set(ids).size).toBe(4);
  });
});
