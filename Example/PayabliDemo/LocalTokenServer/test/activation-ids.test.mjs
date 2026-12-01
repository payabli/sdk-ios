import assert from "node:assert/strict";
import { beforeEach, describe, test } from "node:test";

import {
  activationIdReport,
  chooseDevice,
  forgetReportedActivationIds,
  maxReportFieldLength,
  reportActivationId,
  reportedActivationId
} from "../lib/activation-ids.mjs";
import { LocalTokenServerError } from "../lib/errors.mjs";

const isBadRequest = (error) => error instanceof LocalTokenServerError && error.statusCode === 400;

const older = { deviceId: "older-pending" };
const newer = { deviceId: "newer-pending" };

describe("chooseDevice", () => {
  test("a requested device wins over a reported one", () => {
    assert.deepEqual(
      chooseDevice({ requested: "requested-id", reported: "reported-id", pending: [newer] }),
      { deviceId: "requested-id", resolvedFrom: "request" }
    );
  });

  test("a reported device wins over a newer pending one", () => {
    assert.deepEqual(
      chooseDevice({ requested: "", reported: "reported-id", pending: [newer, older] }),
      { deviceId: "reported-id", resolvedFrom: "reported" }
    );
  });

  test("with nothing reported, the only pending device is used", () => {
    assert.deepEqual(
      chooseDevice({ requested: "", reported: "", pending: [older] }),
      { deviceId: "older-pending", resolvedFrom: "onlyPendingDevice" }
    );
  });

  test("with nothing reported, the newest of several pending devices is used and counted", () => {
    assert.deepEqual(
      chooseDevice({ requested: "", reported: "", pending: [newer, older] }),
      { deviceId: "newer-pending", resolvedFrom: "newestOf2Pending" }
    );
  });

  test("with nothing requested, reported or pending, no device is chosen", () => {
    assert.equal(chooseDevice({ requested: "", reported: "", pending: [] }), null);
  });
});

describe("reported activation IDs", () => {
  beforeEach(() => forgetReportedActivationIds());

  test("the latest report for an entry point is the one kept", () => {
    reportActivationId("entry-a", "first-id");
    reportActivationId("entry-a", "second-id");
    assert.equal(reportedActivationId("entry-a"), "second-id");
  });

  test("a report for one entry point does not answer another", () => {
    reportActivationId("entry-a", "a-id");
    assert.equal(reportedActivationId("entry-b"), "");
  });

  test("an entry point with no report answers empty", () => {
    assert.equal(reportedActivationId("entry-a"), "");
  });

  test("a report with no device ID is refused as a bad request and stores nothing", () => {
    assert.throws(
      () => reportActivationId("entry-a", ""),
      (error) => error instanceof LocalTokenServerError && error.statusCode === 400
    );
    assert.equal(reportedActivationId("entry-a"), "");
  });

  test("a report with no entry point is refused as a bad request", () => {
    assert.throws(
      () => reportActivationId("", "some-id"),
      (error) => error instanceof LocalTokenServerError && error.statusCode === 400
    );
  });

  test("a device ID at the length limit is kept", () => {
    const longest = "d".repeat(maxReportFieldLength);
    reportActivationId("entry-a", longest);
    assert.equal(reportedActivationId("entry-a"), longest);
  });

  test("a device ID over the length limit is refused as a bad request and stores nothing", () => {
    assert.throws(() => reportActivationId("entry-a", "d".repeat(maxReportFieldLength + 1)), isBadRequest);
    assert.equal(reportedActivationId("entry-a"), "");
  });

  test("an entry point over the length limit is refused as a bad request and stores nothing", () => {
    const entry = "e".repeat(maxReportFieldLength + 1);
    assert.throws(() => reportActivationId(entry, "some-id"), isBadRequest);
    assert.equal(reportedActivationId(entry), "");
  });
});

describe("activationIdReport", () => {
  test("reads the entry point and device ID, trimmed", () => {
    assert.deepEqual(
      activationIdReport({ entry: " entry-a ", deviceId: " some-id " }, "fallback"),
      { entry: "entry-a", deviceId: "some-id" }
    );
  });

  test("a body with no entry point takes the fallback", () => {
    assert.deepEqual(activationIdReport({ deviceId: "some-id" }, "fallback"), {
      entry: "fallback",
      deviceId: "some-id"
    });
  });

  test("a field that is not a string reads as missing", () => {
    assert.deepEqual(activationIdReport({ entry: 7, deviceId: ["some-id"] }, "fallback"), {
      entry: "fallback",
      deviceId: ""
    });
  });

  for (const [name, body] of [["null", null], ["an array", []], ["a string", "some-id"], ["a number", 7]]) {
    test(`a body that is ${name} is refused as a bad request`, () => {
      assert.throws(() => activationIdReport(body, "fallback"), isBadRequest);
    });
  }
});
