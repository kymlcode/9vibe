import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);
const GIT_TIMEOUT_MS = 10_000;
const GIT_MAX_BUFFER = 16 * 1024 * 1024;

// Isolated Git checkpoint service (1:1 architecture of T3 Code CheckpointCaptureService / CheckpointRollbackService).
// Captures pre-turn working-tree snapshots using a temporary GIT_INDEX_FILE so the user's real Git index,
// staged changes, branch, and stash are NEVER touched.
const REF_PREFIX = "refs/9vibe/checkpoints";

function safeSessionKey(sessionId) {
  return String(sessionId || "default").replace(/[^a-zA-Z0-9_-]/g, "_").slice(0, 80);
}

function refFor(sessionId, turnIndex) {
  return `${REF_PREFIX}/${safeSessionKey(sessionId)}/t-${turnIndex}`;
}

async function runGit(cwd, args, extraEnv = null) {
  const env = extraEnv ? { ...process.env, ...extraEnv } : process.env;
  const { stdout } = await execFileAsync("git", args, {
    cwd,
    env,
    timeout: GIT_TIMEOUT_MS,
    maxBuffer: GIT_MAX_BUFFER
  });
  return stdout;
}

export async function isGitRepository(cwd) {
  if (!cwd) return false;
  try {
    const out = await runGit(cwd, ["rev-parse", "--is-inside-work-tree"]);
    return out.trim() === "true";
  } catch {
    return false;
  }
}

async function resolveGitTopLevel(cwd) {
  try {
    const out = await runGit(cwd, ["rev-parse", "--show-toplevel"]);
    return out.trim() || null;
  } catch {
    return null;
  }
}

async function resolveHead(cwd) {
  try {
    const out = await runGit(cwd, ["rev-parse", "--verify", "HEAD"]);
    return out.trim() || null;
  } catch {
    return null;
  }
}

function makeTempIndexPath() {
  const rand = `${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
  return path.join(os.tmpdir(), `9vibe-git-idx-${rand}`);
}

/**
 * Captures the full working tree (tracked + non-ignored untracked files) into an isolated Git commit ref
 * before turn `turnIndex` runs. Never modifies the repository's HEAD, branch, or `.git/index`.
 */
export async function captureGitCheckpoint(cwd, sessionId, turnIndex) {
  if (!cwd || !sessionId || !Number.isInteger(turnIndex) || turnIndex < 0) return null;
  const repoRoot = await resolveGitTopLevel(cwd);
  if (!repoRoot) return null;

  const tmpIndex = makeTempIndexPath();
  const env = { GIT_INDEX_FILE: tmpIndex };
  try {
    const head = await resolveHead(repoRoot);
    if (head) {
      await runGit(repoRoot, ["read-tree", head], env);
    }
    // Stage the current working tree (modifications, deletions, untracked non-ignored files) into tmpIndex only.
    await runGit(repoRoot, ["add", "-A", "--", "."], env);
    const treeSha = (await runGit(repoRoot, ["write-tree"], env)).trim();
    if (!treeSha) return null;

    const commitArgs = ["commit-tree", treeSha, "-m", `9vibe checkpoint ${sessionId} turn ${turnIndex}`];
    if (head) commitArgs.push("-p", head);
    const commitSha = (await runGit(repoRoot, commitArgs, {
      GIT_AUTHOR_NAME: "9Vibe Checkpoint",
      GIT_AUTHOR_EMAIL: "checkpoint@9vibe.local",
      GIT_COMMITTER_NAME: "9Vibe Checkpoint",
      GIT_COMMITTER_EMAIL: "checkpoint@9vibe.local"
    })).trim();
    if (!commitSha) return null;

    const ref = refFor(sessionId, turnIndex);
    await runGit(repoRoot, ["update-ref", ref, commitSha]);
    return { ref, commitSha, treeSha, turnIndex, repoRoot };
  } catch {
    return null;
  } finally {
    try { fs.rmSync(tmpIndex, { force: true }); } catch {}
  }
}

export async function listGitCheckpoints(cwd, sessionId) {
  if (!cwd || !sessionId) return [];
  const repoRoot = await resolveGitTopLevel(cwd);
  if (!repoRoot) return [];
  try {
    const prefix = `${REF_PREFIX}/${safeSessionKey(sessionId)}/`;
    const out = await runGit(repoRoot, ["for-each-ref", "--format=%(refname) %(objectname)", prefix]);
    const results = [];
    for (const line of out.split("\n")) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      const [ref, sha] = trimmed.split(" ");
      const m = ref?.match(/\/t-(\d+)$/);
      if (m && sha) {
        results.push({ turnIndex: Number(m[1]), ref, commitSha: sha });
      }
    }
    results.sort((a, b) => a.turnIndex - b.turnIndex);
    return results;
  } catch {
    return [];
  }
}

export async function hasGitCheckpoint(cwd, sessionId, turnIndex) {
  if (!cwd || !sessionId || !Number.isInteger(turnIndex) || turnIndex < 0) return false;
  const repoRoot = await resolveGitTopLevel(cwd);
  if (!repoRoot) return false;
  try {
    const out = await runGit(repoRoot, ["rev-parse", "--verify", refFor(sessionId, turnIndex)]);
    return Boolean(out.trim());
  } catch {
    return false;
  }
}

/**
 * Computes which files differ between the current working tree and the stored checkpoint tree.
 */
export async function previewGitCheckpoint(cwd, sessionId, turnIndex) {
  const repoRoot = await resolveGitTopLevel(cwd);
  if (!repoRoot) return { ok: false, files: [], error: "Not a Git repository." };
  const ref = refFor(sessionId, turnIndex);
  let targetSha;
  try {
    targetSha = (await runGit(repoRoot, ["rev-parse", "--verify", ref])).trim();
  } catch {
    return { ok: false, files: [], error: "No file checkpoint captured for this turn." };
  }

  const tmpIndex = makeTempIndexPath();
  const env = { GIT_INDEX_FILE: tmpIndex };
  try {
    await runGit(repoRoot, ["add", "-A", "--", "."], env);
    const currentTree = (await runGit(repoRoot, ["write-tree"], env)).trim();
    const diffOut = await runGit(repoRoot, ["diff-tree", "-r", "--name-status", targetSha, currentTree]);
    const files = diffOut
      .split("\n")
      .map((line) => line.trim())
      .filter(Boolean)
      .map((line) => {
        const [status, ...rest] = line.split("\t");
        return { path: rest.join("\t"), status: status || "M" };
      })
      .filter((f) => f.path);
    return { ok: true, files, filesUnknown: false };
  } catch (err) {
    return { ok: false, files: [], error: err.message };
  } finally {
    try { fs.rmSync(tmpIndex, { force: true }); } catch {}
  }
}

/**
 * Restores the working tree cleanly to the exact snapshot stored at `turnIndex`, removing files added
 * after the checkpoint and restoring modified/deleted files, without altering HEAD or branches.
 */
export async function restoreGitCheckpoint(cwd, sessionId, turnIndex) {
  const repoRoot = await resolveGitTopLevel(cwd);
  if (!repoRoot) return { ok: false, error: "Not a Git repository." };
  const ref = refFor(sessionId, turnIndex);
  let targetSha;
  try {
    targetSha = (await runGit(repoRoot, ["rev-parse", "--verify", ref])).trim();
  } catch {
    return { ok: false, error: "No file checkpoint captured for this turn." };
  }

  const tmpCurrent = makeTempIndexPath();
  const tmpTarget = makeTempIndexPath();
  try {
    // 1. Diff target checkpoint against current working tree to find files added after the checkpoint.
    await runGit(repoRoot, ["add", "-A", "--", "."], { GIT_INDEX_FILE: tmpCurrent });
    const currentTree = (await runGit(repoRoot, ["write-tree"], { GIT_INDEX_FILE: tmpCurrent })).trim();
    const addedOut = await runGit(repoRoot, ["diff-tree", "-r", "--name-only", "--diff-filter=A", targetSha, currentTree]);
    const addedFiles = addedOut.split("\n").map((s) => s.trim()).filter(Boolean);

    // 2. Restore all files present in the checkpoint tree using an isolated temporary index.
    await runGit(repoRoot, ["read-tree", targetSha], { GIT_INDEX_FILE: tmpTarget });
    await runGit(repoRoot, ["checkout-index", "-a", "-f"], { GIT_INDEX_FILE: tmpTarget });

    // 3. Remove files that did not exist at the checkpoint (and prune empty directories created after it).
    for (const rel of addedFiles) {
      const abs = path.resolve(repoRoot, rel);
      if (!abs.startsWith(repoRoot + path.sep)) continue;
      try {
        fs.rmSync(abs, { force: true, recursive: true });
      } catch {}
    }

    // 4. Prune invalidated checkpoint refs >= turnIndex.
    const existing = await listGitCheckpoints(repoRoot, sessionId);
    for (const cp of existing) {
      if (cp.turnIndex >= turnIndex) {
        await runGit(repoRoot, ["update-ref", "-d", cp.ref]).catch(() => {});
      }
    }

    return { ok: true, restored: true, removedCount: addedFiles.length };
  } catch (err) {
    return { ok: false, error: err.message };
  } finally {
    try { fs.rmSync(tmpCurrent, { force: true }); } catch {}
    try { fs.rmSync(tmpTarget, { force: true }); } catch {}
  }
}

export async function clearGitCheckpoints(cwd, sessionId) {
  const existing = await listGitCheckpoints(cwd, sessionId);
  if (!existing.length) return;
  const repoRoot = await resolveGitTopLevel(cwd);
  if (!repoRoot) return;
  for (const cp of existing) {
    await runGit(repoRoot, ["update-ref", "-d", cp.ref]).catch(() => {});
  }
}

function extractOpFilePaths(ev, repoRoot) {
  const d = ev?.data || {};
  const candidates = [];
  if (ev.event === "diff") {
    if (d.file) candidates.push(d.file);
    if (d.path) candidates.push(d.path);
  } else if (ev.event === "tool_start" || ev.event === "tool_child") {
    const name = String(d.name || "").toLowerCase();
    const inp = d.input || {};
    if (
      name === "edit" || name === "write" || name === "multiedit" ||
      name === "file_change" || name === "apply_patch" ||
      name === "edit_file" || name === "write_file" || name === "write_to_file" ||
      name === "replace_file_content" || name === "multi_replace_file_content" || name === "sed_file"
    ) {
      for (const k of ["file_path", "path", "Path", "TargetFile", "AbsolutePath"]) {
        if (typeof inp[k] === "string" && inp[k].trim()) candidates.push(inp[k].trim());
      }
      if (Array.isArray(inp.paths)) {
        for (const p of inp.paths) if (typeof p === "string" && p.trim()) candidates.push(p.trim());
      }
    }
  }
  const out = [];
  for (const raw of candidates) {
    const abs = path.isAbsolute(raw) ? path.resolve(raw) : path.resolve(repoRoot, raw);
    if (abs === repoRoot || !abs.startsWith(repoRoot + path.sep)) continue;
    out.push({ abs, rel: path.relative(repoRoot, abs) });
  }
  return out;
}

function tryReverseStringEdit(ev, repoRoot) {
  if (ev?.event !== "tool_start" && ev?.event !== "tool_child") return false;
  const d = ev.data || {};
  const inp = d.input || {};
  const paths = extractOpFilePaths(ev, repoRoot);
  if (!paths.length) return false;
  const targetPath = paths[0].abs;
  if (!fs.existsSync(targetPath)) return false;

  const oldStr = inp.old_string ?? inp.Target ?? inp.TargetContent;
  const newStr = inp.new_string ?? inp.Replacement ?? inp.ReplacementContent;
  if (typeof oldStr === "string" && typeof newStr === "string" && newStr.length > 0 && oldStr !== newStr) {
    try {
      const cur = fs.readFileSync(targetPath, "utf8");
      if (cur.includes(newStr)) {
        fs.writeFileSync(targetPath, cur.replace(newStr, oldStr), "utf8");
        return true;
      }
    } catch {}
  }
  return false;
}

/**
 * Fallback file rollback for sessions/turns that predate `refs/9vibe/checkpoints`:
 * Reverts only the exact files modified or created by AI tool calls at or after `forwardTurnIndex`,
 * leaving any unrelated uncommitted user files in the repository untouched.
 */
export async function restoreFilesFromHistory(cwd, events, forwardTurnIndex) {
  if (!cwd || !Array.isArray(events) || !Number.isInteger(forwardTurnIndex) || forwardTurnIndex < 0) {
    return { ok: false, restored: false };
  }
  const repoRoot = await resolveGitTopLevel(cwd);
  if (!repoRoot) return { ok: false, restored: false, error: "Not a Git repository." };

  const keptFiles = new Set();
  const discardedEvents = [];
  const discardedFiles = new Map(); // rel -> abs
  let userTurn = -1;

  for (const ev of events) {
    if (!ev) continue;
    if (ev.event === "user_message") {
      userTurn += 1;
      continue;
    }
    if (userTurn < 0) continue;
    const touched = extractOpFilePaths(ev, repoRoot);
    if (!touched.length) continue;
    if (userTurn < forwardTurnIndex) {
      for (const f of touched) keptFiles.add(f.rel);
    } else {
      discardedEvents.push(ev);
      for (const f of touched) discardedFiles.set(f.rel, f.abs);
    }
  }

  if (discardedFiles.size === 0) {
    return { ok: true, restored: true, restoredCount: 0 };
  }

  // 1. Walk discarded edits newest-first and reverse exact string replacements first (handles files edited in both kept & discarded turns).
  const reversedRels = new Set();
  for (let i = discardedEvents.length - 1; i >= 0; i--) {
    const ev = discardedEvents[i];
    if (tryReverseStringEdit(ev, repoRoot)) {
      for (const f of extractOpFilePaths(ev, repoRoot)) reversedRels.add(f.rel);
    }
  }

  // 2. For files ONLY touched in discarded turns (`!keptFiles.has(rel)`), restore from Git HEAD if tracked, else remove newly created file.
  let restoredCount = reversedRels.size;
  const headExists = Boolean(await resolveHead(repoRoot));
  for (const [rel, abs] of discardedFiles.entries()) {
    if (keptFiles.has(rel)) continue;
    let inHead = false;
    if (headExists) {
      try {
        await runGit(repoRoot, ["cat-file", "-e", `HEAD:${rel.split(path.sep).join("/")}`]);
        inHead = true;
      } catch {
        inHead = false;
      }
    }
    if (inHead) {
      try {
        await runGit(repoRoot, ["checkout", "HEAD", "--", rel]);
        restoredCount += 1;
      } catch {}
    } else if (fs.existsSync(abs) && abs.startsWith(repoRoot + path.sep)) {
      try {
        fs.rmSync(abs, { force: true });
        restoredCount += 1;
      } catch {}
    }
  }

  return { ok: true, restored: true, restoredCount };
}
