import path from "path";
import { spawn, spawnSync } from "child_process";
import { GIT_PUBLISH } from "./constants.js";

// Why a publish step cannot go on; the client words each one for the person.
export const PUBLISH_CODE = {
  ghMissing: "ghMissing",
  ghLoggedOut: "ghLoggedOut",
  detached: "detached",
  noRemote: "noRemote",
  pushFailed: "pushFailed",
  badInput: "badInput",
  prFailed: "prFailed"
};

const SAFE_REF = /^[A-Za-z0-9][A-Za-z0-9._/-]{0,199}$/;
const PR_URL = /https?:\/\/\S+\/pull\/\d+/;

const childPath = () => [...new Set([...(process.env.PATH || "").split(path.delimiter), ...GIT_PUBLISH.extraPath])]
  .filter(Boolean).join(path.delimiter);

const probe = (bin) => {
  try {
    const r = spawnSync(bin, ["--version"], { encoding: "utf-8", windowsHide: true, timeout: 5000, env: { ...process.env, PATH: childPath() } });
    return !r.error && r.status === 0;
  } catch { return false; }
};

export function resolveGhBin() {
  if (probe("gh")) return "gh";
  return GIT_PUBLISH.ghCandidates.find(probe) || null;
}

/** A runner for the GitHub CLI, or one with `available: false` when it is not installed. */
export function makeGhRunner(bin = resolveGhBin()) {
  const run = (args, cwd) => new Promise((resolve) => {
    if (!bin) return resolve({ code: -1, stdout: "", stderr: "gh not found" });
    const env = { ...process.env, PATH: childPath(), GH_PROMPT_DISABLED: "1", GH_NO_UPDATE_NOTIFIER: "1", NO_COLOR: "1" };
    const child = spawn(bin, args, { cwd, env, windowsHide: true, stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "", stderr = "";
    const timer = setTimeout(() => child.kill("SIGKILL"), GIT_PUBLISH.ghTimeoutMs);
    child.stdout.on("data", (d) => { stdout += d.toString(); });
    child.stderr.on("data", (d) => { stderr += d.toString(); });
    child.on("error", (e) => { clearTimeout(timer); resolve({ code: -1, stdout, stderr: e.message }); });
    child.on("close", (code) => { clearTimeout(timer); resolve({ code: code ?? -1, stdout, stderr }); });
  });
  run.available = !!bin;
  return run;
}

const text = (r) => (r.stdout + r.stderr).trim();

// Nobody can answer a prompt the host's git would show, so it fails at once instead of hanging the request.
const pushEnv = () => ({
  GIT_TERMINAL_PROMPT: "0",
  ...(process.env.GIT_SSH_COMMAND ? {} : { GIT_SSH_COMMAND: "ssh -o BatchMode=yes" })
});

async function currentBranch(repoPath, runGit) {
  const r = await runGit(["branch", "--show-current"], repoPath);
  return r.code === 0 ? r.stdout.trim() : "";
}

async function configValue(repoPath, runGit, key) {
  const r = await runGit(["config", "--get", key], repoPath);
  return r.code === 0 ? r.stdout.trim() || null : null;
}

/** The branch's upstream as git keeps it: the remote ("." for a local branch) and the remote branch's full ref. */
async function upstreamOf(repoPath, branch, runGit) {
  const remote = await configValue(repoPath, runGit, `branch.${branch}.remote`);
  const merge = await configValue(repoPath, runGit, `branch.${branch}.merge`);
  return remote && merge ? { remote, merge } : null;
}

async function listRemotes(repoPath, runGit) {
  const r = await runGit(["remote"], repoPath);
  return r.code === 0 ? r.stdout.split("\n").map((s) => s.trim()).filter(Boolean) : null;
}

function pickRemote(remotes) {
  if (!remotes) return null;
  if (remotes.includes(GIT_PUBLISH.defaultRemote)) return GIT_PUBLISH.defaultRemote;
  return remotes.length === 1 ? remotes[0] : null;
}

/**
 * Pushes the checked-out branch to the remote branch of the same name. A branch that was never pushed (every task
 * folder's branch) gets its upstream set on `origin`, or on the only remote there is. So does a branch whose upstream is
 * another branch (made with `git checkout -b x origin/main`): a plain push would go to that branch, which git refuses,
 * and a pull request needs the branch under its own name.
 */
export async function pushBranch(repoPath, { runGit }) {
  const branch = await currentBranch(repoPath, runGit);
  if (!branch) return { success: false, code: PUBLISH_CODE.detached, error: "Not on a branch" };
  const upstream = await upstreamOf(repoPath, branch, runGit);
  if (upstream && upstream.remote !== "." && upstream.merge === `refs/heads/${branch}`) {
    const r = await runGit(["push"], repoPath, pushEnv());
    if (r.code !== 0) return { success: false, code: PUBLISH_CODE.pushFailed, output: text(r), error: r.stderr.trim() };
    return { success: true, output: text(r), setUpstream: false };
  }
  const remotes = await listRemotes(repoPath, runGit);
  const remote = upstream && remotes?.includes(upstream.remote) ? upstream.remote : pickRemote(remotes);
  if (!remote) return { success: false, code: PUBLISH_CODE.noRemote, error: "No remote to push to (none, or several and none is origin)" };
  const r = await runGit(["push", "--set-upstream", remote, `HEAD:refs/heads/${branch}`], repoPath, pushEnv());
  if (r.code !== 0) return { success: false, code: PUBLISH_CODE.pushFailed, output: text(r), error: r.stderr.trim() };
  return { success: true, output: text(r), setUpstream: true, remote };
}

function parsePr(stdout) {
  try {
    const rows = JSON.parse(stdout);
    const pr = Array.isArray(rows) ? rows[0] : null;
    if (!pr || typeof pr.url !== "string" || !/^https?:\/\//.test(pr.url)) return null;
    return { number: Number(pr.number) || null, url: pr.url, state: String(pr.state || ""), title: String(pr.title || "") };
  } catch { return null; }
}

/**
 * Whether a pull request can be opened from here, and the one already open for the branch.
 * `gh`: "missing" | "loggedOut" | "ready". `prError` explains a lookup that failed for another reason than "none yet".
 */
export async function prStatus(repoPath, { runGit, runGh }) {
  if (!runGh.available) return { success: true, gh: "missing" };
  const auth = await runGh(["auth", "status"], repoPath);
  if (auth.code !== 0) return { success: true, gh: "loggedOut", detail: text(auth) };
  const branch = await currentBranch(repoPath, runGit);
  if (!branch) return { success: true, gh: "ready", branch: null, pr: null };
  // `pr list --head` and not `pr view <branch>`: view reads a branch called "42" as pull request number 42.
  const list = await runGh(["pr", "list", `--head=${branch}`, "--state=open", "--limit=1", "--json=number,url,state,title"], repoPath);
  if (list.code === 0) return { success: true, gh: "ready", branch, pr: parsePr(list.stdout) };
  return { success: true, gh: "ready", branch, pr: null, prError: text(list) };
}

/**
 * Pushes the branch and opens a pull request for it. Without a title, gh fills title and body from the commits.
 * An open pull request for the branch is returned as it is (`existing: true`).
 */
export async function createPr(repoPath, { title, body, base, draft } = {}, { runGit, runGh }) {
  if (title != null && (typeof title !== "string" || title.length > GIT_PUBLISH.maxTitle)) return { success: false, code: PUBLISH_CODE.badInput, error: "Bad title" };
  if (body != null && (typeof body !== "string" || body.length > GIT_PUBLISH.maxBody)) return { success: false, code: PUBLISH_CODE.badInput, error: "Bad body" };
  if (base != null && (typeof base !== "string" || !SAFE_REF.test(base) || base.includes(".."))) return { success: false, code: PUBLISH_CODE.badInput, error: "Bad base branch" };

  const status = await prStatus(repoPath, { runGit, runGh });
  if (status.gh === "missing") return { success: false, code: PUBLISH_CODE.ghMissing, error: "GitHub CLI (gh) is not installed" };
  if (status.gh === "loggedOut") return { success: false, code: PUBLISH_CODE.ghLoggedOut, error: "GitHub CLI is not signed in", output: status.detail };
  if (!status.branch) return { success: false, code: PUBLISH_CODE.detached, error: "Not on a branch" };
  if (status.pr) return { success: true, existing: true, url: status.pr.url, pr: status.pr };

  const pushed = await pushBranch(repoPath, { runGit });
  if (!pushed.success) return pushed;

  const args = ["pr", "create", `--head=${status.branch}`];
  const trimmed = title?.trim();
  if (trimmed) args.push(`--title=${trimmed}`, `--body=${body ?? ""}`);
  else args.push("--fill");
  if (base) args.push(`--base=${base}`);
  if (draft === true) args.push("--draft");
  const r = await runGh(args, repoPath);
  const url = text(r).match(PR_URL)?.[0] ?? null;
  if (r.code !== 0 || !url) return { success: false, code: PUBLISH_CODE.prFailed, output: text(r), error: r.stderr.trim() || "gh pr create failed" };
  return { success: true, existing: false, url, pushOutput: pushed.output };
}
