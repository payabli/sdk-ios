import assert from "node:assert/strict";
import { beforeEach, describe, test } from "node:test";

import {
  chooseDevice,
  forgetReportedActivationIds,
  reportActivationId,
  reportedActivationId
} from "../lib/activation-ids.mjs";
import { LocalTokenServerError } from "../lib/errors.mjs";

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
});
