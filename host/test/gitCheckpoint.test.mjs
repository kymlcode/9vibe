import { describe, it } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import {
  isGitRepository,
  captureGitCheckpoint,
  listGitCheckpoints,
  hasGitCheckpoint,
  previewGitCheckpoint,
  restoreGitCheckpoint,
  restoreFilesFromHistory,
  clearGitCheckpoints
} from "../features/ai/gitCheckpoint.js";

function createTempRepo() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-cp-test-"));
  execFileSync("git", ["init", "-q"], { cwd: dir });
  execFileSync("git", ["config", "user.name", "Test User"], { cwd: dir });
  execFileSync("git", ["config", "user.email", "test@example.com"], { cwd: dir });
  fs.writeFileSync(path.join(dir, "app.txt"), "v1\n");
  fs.writeFileSync(path.join(dir, "keep.txt"), "initial\n");
  execFileSync("git", ["add", "."], { cwd: dir });
  execFileSync("git", ["commit", "-q", "-m", "init"], { cwd: dir });
  return dir;
}

describe("gitCheckpoint (isolated pre-turn snapshots)", () => {
  it("captures, previews, and cleanly restores modified and newly added files without touching real .git/index", async () => {
    const repo = createTempRepo();
    const sid = "sess-cp-1";
    try {
      assert.equal(await isGitRepository(repo), true);

      // Stage an unrelated change in the user's real index to verify our isolated temp index leaves it intact.
      fs.writeFileSync(path.join(repo, "keep.txt"), "staged-by-user\n");
      execFileSync("git", ["add", "keep.txt"], { cwd: repo });
      const stagedBefore = execFileSync("git", ["diff", "--cached", "--name-only"], { cwd: repo, encoding: "utf8" }).trim();
      assert.equal(stagedBefore, "keep.txt");

      // Capture turn 0 checkpoint before agent edits.
      const cp0 = await captureGitCheckpoint(repo, sid, 0);
      assert.ok(cp0?.commitSha);
      assert.equal(await hasGitCheckpoint(repo, sid, 0), true);

      // Simulate agent turn 0 modifying app.txt and creating a brand-new untracked file.
      fs.writeFileSync(path.join(repo, "app.txt"), "v2-modified-by-agent\n");
      fs.writeFileSync(path.join(repo, "generated.txt"), "brand-new\n");

      // Capture turn 1 checkpoint before second edit.
      const cp1 = await captureGitCheckpoint(repo, sid, 1);
      assert.ok(cp1?.commitSha);
      const list = await listGitCheckpoints(repo, sid);
      assert.deepEqual(list.map((c) => c.turnIndex), [0, 1]);

      // Preview diff vs turn 0.
      const preview = await previewGitCheckpoint(repo, sid, 0);
      assert.equal(preview.ok, true);
      const paths = preview.files.map((f) => f.path).sort();
      assert.deepEqual(paths, ["app.txt", "generated.txt"]);

      // Restore turn 0: app.txt reverted to v1, generated.txt deleted, real .git/index still untouched.
      const restored = await restoreGitCheckpoint(repo, sid, 0);
      assert.equal(restored.ok, true);
      assert.equal(restored.removedCount, 1);
      assert.equal(fs.readFileSync(path.join(repo, "app.txt"), "utf8"), "v1\n");
      assert.equal(fs.existsSync(path.join(repo, "generated.txt")), false);

      const stagedAfter = execFileSync("git", ["diff", "--cached", "--name-only"], { cwd: repo, encoding: "utf8" }).trim();
      assert.equal(stagedAfter, "keep.txt");

      // Restoring turn 0 prunes refs >= 0.
      assert.deepEqual(await listGitCheckpoints(repo, sid), []);
    } finally {
      await clearGitCheckpoints(repo, sid);
      fs.rmSync(repo, { recursive: true, force: true });
    }
  });

  it("returns false / null gracefully outside a git repository", async () => {
    const nonRepo = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-nonrepo-"));
    try {
      assert.equal(await isGitRepository(nonRepo), false);
      assert.equal(await captureGitCheckpoint(nonRepo, "s1", 0), null);
      assert.deepEqual(await listGitCheckpoints(nonRepo, "s1"), []);
    } finally {
      fs.rmSync(nonRepo, { recursive: true, force: true });
    }
  });

  it("restoreFilesFromHistory reverts discarded turn edits while preserving unrelated user changes", async () => {
    const repo = createTempRepo();
    try {
      // Unrelated dirty user file that AI never touched — must stay untouched!
      fs.writeFileSync(path.join(repo, "keep.txt"), "user-dirty-edit\n");
      // Turn 0 edits app.txt ("v1\n" -> "turn0\n"); Turn 1 edits app.txt ("turn0\n" -> "turn1\n") and creates extra.txt
      fs.writeFileSync(path.join(repo, "app.txt"), "turn1\n");
      fs.writeFileSync(path.join(repo, "extra.txt"), "created-in-turn1\n");

      const events = [
        { event: "user_message", data: { text: "first prompt" } },
        { event: "tool_start", data: { name: "Edit", input: { file_path: "app.txt", old_string: "v1\n", new_string: "turn0\n" } } },
        { event: "user_message", data: { text: "second prompt" } },
        { event: "tool_start", data: { name: "Edit", input: { file_path: "app.txt", old_string: "turn0\n", new_string: "turn1\n" } } },
        { event: "tool_start", data: { name: "Write", input: { file_path: "extra.txt", content: "created-in-turn1\n" } } }
      ];

      // Rewind to before Turn 1 (forwardTurnIndex = 1): app.txt goes back to "turn0\n", extra.txt is deleted, keep.txt stays!
      const res = await restoreFilesFromHistory(repo, events, 1);
      assert.equal(res.ok, true);
      assert.equal(fs.readFileSync(path.join(repo, "app.txt"), "utf8"), "turn0\n");
      assert.equal(fs.existsSync(path.join(repo, "extra.txt")), false);
      assert.equal(fs.readFileSync(path.join(repo, "keep.txt"), "utf8"), "user-dirty-edit\n");
    } finally {
      fs.rmSync(repo, { recursive: true, force: true });
    }
  });
});
