// The relay proof against the golden vectors (shared/vectors/9vibe/relayproof.json, written from the spec by gen-vectors.mjs).
// Local only: the server does not have shared/. Run: node backend/test/relayVectors.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import { test } from "node:test";
import { verifyRelayProof } from "../relay/auth.js";

const vectors = JSON.parse(fs.readFileSync(new URL("../../shared/vectors/9vibe/relayproof.json", import.meta.url), "utf8"));

test("the label in the vectors is the one the relay uses", () => {
  assert.equal(vectors.label, "9vibe-relay-v1");
});

for (const row of vectors.rows) {
  test(`vector: ${row.name} -> ${row.valid ? "accepted" : "refused"}`, () => {
    assert.equal(verifyRelayProof(vectors.ed, row.head, row.nonce, row.sig), row.valid);
  });
}
