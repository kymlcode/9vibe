// Cloud Connect HTTP endpoints: localhost link management + Relay-JWT-authenticated mint endpoint.
import { jsonOk, jsonErr, parseJsonBody } from "../lib/router.js";
import {
  clearCloudLink, getCloudLink, handleMintRequest, hasExternalApprovedDevice,
  setCloudLink, setRequireDeviceApproval, signCloudLinkOwnership,
} from "../lib/cloudConnect.js";
import { headOf } from "../cli/utils/apiKey.js";
import { loadKey } from "../cli/utils/state.js";

function sendJsonStatus(res, status, body) {
  res.setHeader("Content-Type", "application/json");
  res.setHeader("Cache-Control", "no-store");
  res.writeHead(status);
  res.end(JSON.stringify(body));
}

export function handleCloudLinkGet(req, res) {
  const link = getCloudLink();
  const apiKeyHead = headOf(loadKey()?.key || "") || null;
  const hasPairedPhone = hasExternalApprovedDevice();
  jsonOk(res, {
    ok: true,
    linked: Boolean(link),
    apiKeyHead,
    hasPairedPhone,
    cloudLink: link,
  });
}

export async function handleCloudLinkPost(req, res) {
  const body = await parseJsonBody(req, res);
  if (!body) return;
  try {
    const cloudLink = setCloudLink({
      userId: body.userId,
      issuer: body.issuer,
      relayMintPublicKey: body.relayMintPublicKey,
      requireDeviceApproval: typeof body.requireDeviceApproval === "boolean" ? body.requireDeviceApproval : undefined,
    });
    const apiKeyHead = headOf(loadKey()?.key || "") || null;
    const hasPairedPhone = hasExternalApprovedDevice(body.ownDeviceId || null) || body.hasPairedPhone === true;
    const hostProof = apiKeyHead
      ? signCloudLinkOwnership({ userId: cloudLink.userId, hasPairedPhone })
      : null;
    jsonOk(res, {
      ok: true,
      linked: true,
      apiKeyHead,
      hasPairedPhone,
      cloudLink,
      hostProof,
    });
  } catch (e) {
    jsonErr(res, 400, e?.message || "Invalid Cloud Connect link configuration");
  }
}

export function handleCloudLinkDelete(req, res) {
  clearCloudLink();
  jsonOk(res, { ok: true, linked: false });
}

export async function handleCloudDeviceApprovalPost(req, res) {
  const body = await parseJsonBody(req, res);
  if (!body) return;
  if (typeof body.requireDeviceApproval !== "boolean") {
    jsonErr(res, 400, "requireDeviceApproval must be a boolean");
    return;
  }
  const updated = setRequireDeviceApproval(body.requireDeviceApproval);
  if (!updated) {
    jsonErr(res, 404, "Cloud Connect is not linked on this computer");
    return;
  }
  jsonOk(res, { ok: true, cloudLink: updated });
}

export async function handleCloudMintPost(req, res) {
  const body = await parseJsonBody(req, res);
  if (!body) return;
  const result = handleMintRequest(body.proof);
  sendJsonStatus(res, result.status, result.body);
}
