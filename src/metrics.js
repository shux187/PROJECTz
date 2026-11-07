/** Counters and gauges, in Prometheus's text format. */

const COUNTERS = {
  eventflow_http_requests_total: "HTTP requests, by route and status.",
  eventflow_events_accepted_total: "Events added to the log.",
  eventflow_events_duplicate_total: "Events that were already in the log.",
  eventflow_events_rejected_total: "Events refused, by reason.",
};

/** @typedef {keyof typeof COUNTERS} CounterName */

/** @param {string} value */
const escapeLabel = (value) =>
  value.replaceAll("\\", "\\\\").replaceAll('"', '\\"').replaceAll("\n", "\\n");

export class Metrics {
  /** @type {Map<CounterName, Map<string, number>>} */
  #counters = new Map();

  /**
   * @param {CounterName} name
   * @param {Record<string, string | number>} [labels] Only from a fixed set, never from a request.
   * @param {number} [amount]
   */
  increment(name, labels = {}, amount = 1) {
    const text = Object.entries(labels)
      .map(([key, value]) => `${key}="${escapeLabel(String(value))}"`)
      .join(",");
    const series = this.#counters.get(name) ?? new Map();
    series.set(text, (series.get(text) ?? 0) + amount);
    this.#counters.set(name, series);
  }

  /**
   * @param {{ name: string, help: string, value: number }[]} gauges
   * @returns {string}
   */
  render(gauges) {
    const lines = [];
    for (const [name, help] of Object.entries(COUNTERS)) {
      lines.push(`# HELP ${name} ${help}`, `# TYPE ${name} counter`);
      const series = this.#counters.get(/** @type {CounterName} */ (name));
      if (series === undefined) {
        lines.push(`${name} 0`);
      } else {
        for (const [labels, value] of series) {
          lines.push(`${name}${labels === "" ? "" : `{${labels}}`} ${value}`);
        }
      }
    }
    for (const { name, help, value } of gauges) {
      lines.push(`# HELP ${name} ${help}`, `# TYPE ${name} gauge`, `${name} ${value}`);
    }
    return `${lines.join("\n")}\n`;
  }
}
