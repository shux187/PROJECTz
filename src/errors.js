/** An error the API reports to its caller, as RFC 9457 problem details. */

/** @type {Map<number, string>} */
const TITLES = new Map([
  [400, "Bad Request"],
  [401, "Unauthorized"],
  [404, "Not Found"],
  [405, "Method Not Allowed"],
  [409, "Conflict"],
  [413, "Content Too Large"],
  [415, "Unsupported Media Type"],
  [422, "Unprocessable Content"],
  [500, "Internal Server Error"],
  [503, "Service Unavailable"],
]);

export class ProblemError extends Error {
  /**
   * @param {number} status
   * @param {string} code A stable, machine-readable name for this problem.
   * @param {string} detail Safe to show the caller, so it never repeats what they sent.
   * @param {{ headers?: Record<string, string>, extras?: Record<string, unknown> }} [options]
   */
  constructor(status, code, detail, options = {}) {
    super(detail);
    this.name = "ProblemError";
    this.status = status;
    this.code = code;
    this.detail = detail;
    this.headers = options.headers ?? {};
    this.extras = options.extras ?? {};
  }

  toBody() {
    return {
      type: `urn:eventflow:problem:${this.code}`,
      title: TITLES.get(this.status) ?? "Error",
      status: this.status,
      detail: this.detail,
      code: this.code,
      ...this.extras,
    };
  }
}
