import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";

import { forgetReportedActivationIds, reportActivationId } from "../lib/activation-ids.mjs";
import { requestActivationCode } from "../lib/card-present.mjs";
import { LocalTokenServerError } from "../lib/errors.mjs";

// The upstream is a stub of fetch that records each path it is asked for and answers every one with
// the same envelope. accessToken is passed in, so no credential exchange runs.
const realFetch = globalThis.fetch;
let requestedPaths = [];

function answerEveryRequestWith(envelope) {
  globalThis.fetch = async (url) => {
    requestedPaths.push(new URL(url).pathname);
    return new Response(JSON.stringify(envelope), { status: 200 });
  };
}

const declined = { isSuccess: false, responseData: { resultCode: 400, resultText: "Device is not pending" } };
const issued = { isSuccess: true, responseData: { code: "012345", expiresAt: "later", alreadyIssued: false } };
const options = { entry: "entry-a", deviceId: "", accessToken: "test-token" };

describe("requestActivationCode with a reported activation ID", () => {
  beforeEach(() => {
    forgetReportedActivationIds();
    requestedPaths = [];
  });
  afterEach(() => {
    globalThis.fetch = realFetch;
  });

  test("asks for the reported device's challenge and lists no devices", async () => {
    reportActivationId("entry-a", "reported-id");
    answerEveryRequestWith(issued);

    const answer = await requestActivationCode(options);

    assert.equal(answer.deviceId, "reported-id");
    assert.equal(answer.resolvedFrom, "reported");
    assert.equal(requestedPaths.length, 1);
    assert.match(requestedPaths[0], /\/v2\/device\/taptopay\/activate\/challenge$/);
  });

  test("a declined challenge names the device and how it was chosen, and falls back to no other", async () => {
    reportActivationId("entry-a", "stale-id");
    answerEveryRequestWith(declined);

    await assert.rejects(requestActivationCode(options), (error) => {
      assert.ok(error instanceof LocalTokenServerError);
      assert.equal(error.statusCode, 400);
      assert.match(error.message, /stale-id/);
      assert.match(error.message, /resolvedFrom reported/);
      return true;
    });
    assert.equal(requestedPaths.length, 1);
    assert.match(requestedPaths[0], /\/activate\/challenge$/);
  });

  test("a requested device's declined challenge names it as requested", async () => {
    reportActivationId("entry-a", "reported-id");
    answerEveryRequestWith(declined);

    await assert.rejects(
      requestActivationCode({ ...options, deviceId: "requested-id" }),
      /requested-id \(resolvedFrom request\)/
    );
    assert.equal(requestedPaths.length, 1);
  });
});
