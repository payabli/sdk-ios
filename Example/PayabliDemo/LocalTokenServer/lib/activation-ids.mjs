// The activation ID each entry point's app last reported, and which device an activation code is for.
//
// Held in memory only, so a restart forgets every report.

import { LocalTokenServerError } from "./errors.mjs";
import { stringValue } from "./settings.mjs";

const reportedIds = new Map();

/** The longest `entry` or `deviceId` a report may carry. */
export const maxReportFieldLength = 128;

/**
 * Reads a report's body.
 * @param {unknown} body The parsed JSON body.
 * @param {string} fallbackEntry The entry point used when the body names none.
 * @returns {{entry: string, deviceId: string}} The two fields, trimmed.
 * @throws {LocalTokenServerError} 400 when the body is not a JSON object.
 */
export function activationIdReport(body, fallbackEntry) {
  if (body === null || typeof body !== "object" || Array.isArray(body)) {
    throw new LocalTokenServerError(400, "The request body must be a JSON object.");
  }
  return { entry: stringValue(body.entry) || fallbackEntry, deviceId: stringValue(body.deviceId) };
}

/**
 * Keeps the activation ID an app reported, replacing any earlier one for the entry point.
 * @param {string} entry The entry point the device is enrolled under.
 * @param {string} deviceId The activation ID the session published.
 */
export function reportActivationId(entry, deviceId) {
  if (!entry) {
    throw new LocalTokenServerError(400, "Pass entry in the request, or set PAYABLI_ENTRY.");
  }
  if (!deviceId) {
    throw new LocalTokenServerError(400, "Pass deviceId in the request.");
  }
  if (entry.length > maxReportFieldLength || deviceId.length > maxReportFieldLength) {
    throw new LocalTokenServerError(400, `entry and deviceId are at most ${maxReportFieldLength} characters.`);
  }
  reportedIds.set(entry, deviceId);
}

/**
 * @param {string} entry The entry point to read.
 * @returns {string} The latest activation ID reported for the entry point, or "" when none was.
 */
export function reportedActivationId(entry) {
  return reportedIds.get(entry) || "";
}

/** Forgets every report. For tests. */
export function forgetReportedActivationIds() {
  reportedIds.clear();
}

/**
 * Picks the device an activation code is requested for: the requested one, then the reported one,
 * then the newest pending one.
 * @param {{requested: string, reported: string, pending: Array<{deviceId: string}>}} candidates
 *   `pending` is newest first, and is read only when nothing was requested or reported.
 * @returns {{deviceId: string, resolvedFrom: string} | null} The choice and how it was made, or null
 *   when there is no candidate.
 */
export function chooseDevice({ requested, reported, pending }) {
  if (requested) {
    return { deviceId: requested, resolvedFrom: "request" };
  }
  if (reported) {
    return { deviceId: reported, resolvedFrom: "reported" };
  }
  if (!pending || pending.length === 0) {
    return null;
  }
  return {
    deviceId: pending[0].deviceId,
    resolvedFrom: pending.length === 1 ? "onlyPendingDevice" : `newestOf${pending.length}Pending`
  };
}
