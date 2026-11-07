import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["test/**/*.test.js"],
    testTimeout: 30_000,
    coverage: {
      provider: "v8",
      include: ["src/**/*.js"],
      // The worker's entry point runs on a real thread, which this coverage can't see. Everything it
      // does is in processor-core.js, and test/app.test.js and test/process.test.js exercise it.
      exclude: ["src/processor-worker.js"],
      reporter: ["text", "json-summary", "lcov"],
      thresholds: { lines: 90, functions: 90, statements: 90, branches: 90 },
    },
  },
});
