// A folder and branch of its own for one task (a git worktree), so several agents can change the same repository at once.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { TASK_WORKTREE } from "./constants.js";
import { isInside, parseWorktreeList, realpath } from "./gitRepoScan.js";
import { findGitRoot, matchWorkspacePath } from "../terminal/workspaceMigration.js";

const refused = (code, error) => ({ success: false, code, error });
const taskRoot = (home) => path.join(home, ...TASK_WORKTREE.dir);
/** ["shop", "menu", ...] for a path in the task folder of the repository shop, [] for any other. */
const taskPath = (dir, home) => {
  const root = realpath(taskRoot(home));
  const real = realpath(dir);
  return real !== root && isInside(real, root) ? path.relative(root, real).split(path.sep) : [];
};

/**
 * Made by addTaskWorktree. Anything else is the person's own, and is never offered for deletion together with a session;
 * neither is a worktree that an agent made inside its task folder.
 */
export const isTaskWorktree = (dir, home = os.homedir()) => taskPath(dir, home).length === 2;

/** Letters and digits only: the name becomes a folder and a branch. A name without any gets the date. */
export function taskSlug(name, now = new Date()) {
  const slug = String(name ?? "").normalize("NFKD").toLowerCase().replace(/[^a-z0-9]+/g, "-")
    .slice(0, TASK_WORKTREE.maxSlug).replace(/^-+|-+$/g, "");
  const twoDigits = (n) => String(n).padStart(2, "0");
  return slug || `task-${twoDigits(now.getMonth() + 1)}${twoDigits(now.getDate())}`;
}

/**
 * @param {string} repoPath the project, or a folder inside it: the task then starts in the same folder of its copy
 * @param {string} [name] what the task is called
 * @param {string} [base] branch, tag or commit to start from; without it, what is checked out in repoPath
 */
export async function addTaskWorktree({ repoPath, name, base, runGit, home = os.homedir(), now = new Date() }) {
  const checkout = findGitRoot(repoPath);
  if (!checkout) return refused("not-a-repo", "Not a git repository");
  const listed = await runGit(["worktree", "list", "--porcelain"], checkout);
  if (listed.code !== 0) return { success: false, error: listed.stderr.trim() };
  const start = base?.startsWith("-") ? null : await runGit(["rev-parse", "--verify", "--quiet", `${base || "HEAD"}^{commit}`], checkout);
  if (start?.code !== 0) {
    return base ? refused("no-such-base", `There is no branch or commit named ${base}`) : refused("no-commit", "The repository has no commit yet");
  }

  const repoName = path.basename(parseWorktreeList(listed.stdout)[0].path).replace(/\.git$/, "");
  const folder = path.join(taskRoot(home), repoName);
  const slug = taskSlug(name, now);
  for (let n = 1; n <= TASK_WORKTREE.maxTries; n++) {
    const unique = n === 1 ? slug : `${slug}-${n}`;
    const target = path.join(folder, unique);
    const branch = TASK_WORKTREE.branchPrefix + unique;
    if (fs.existsSync(target)) continue;
    if ((await runGit(["show-ref", "--verify", "--quiet", `refs/heads/${branch}`], checkout)).code === 0) continue;
    const commit = start.stdout.trim();
    const added = await runGit(["worktree", "add", "--no-track", "-b", branch, target, commit], checkout);
    // A post-checkout hook of the project that fails makes the command fail, with the folder complete.
    if (added.code !== 0 && !(fs.existsSync(target) && (await runGit(["diff", "--quiet", "HEAD"], target)).code === 0)) {
      await runGit(["worktree", "remove", "--force", target], checkout);
      await runGit(["update-ref", "-d", `refs/heads/${branch}`, commit], checkout);
      return { success: false, error: added.stderr.trim() };
    }
    const inside = path.relative(realpath(checkout), realpath(repoPath));
    const made = realpath(target);
    const sameFolder = path.join(made, inside);
    // A link inside the project can point out of it.
    const exists = !inside.startsWith("..") && !path.isAbsolute(inside) && fs.existsSync(sameFolder);
    return { success: true, path: made, cwd: exists ? sameFolder : made, branch };
  }
  return refused("name-taken", `Too many tasks are named ${slug}`);
}

/** The folder a repository's git directory belongs to: next to it, or named in its settings (a submodule). A bare one has none. */
function projectOfGitDir(gitDir) {
  if (path.basename(gitDir) === ".git") return path.dirname(gitDir);
  const named = /^\s*worktree\s*=\s*(.+?)\s*$/m.exec(fs.readFileSync(path.join(gitDir, "config"), "utf8"))?.[1];
  return named ? path.resolve(gitDir, named) : gitDir;
}

/**
 * The branch a folder is on, and which repository it is a working copy of. Reads a few small files and starts no process,
 * because the session list asks for every session.
 * @returns {{branch: string|null, worktree: {path: string, main: string, isTask: boolean}|null}|null} null outside a repository
 */
export function readCheckout(dir, home = os.homedir()) {
  const root = findGitRoot(dir);
  if (!root) return null;
  try {
    const dotGit = path.join(root, ".git");
    let gitDir = dotGit;
    let worktree = null;
    if (fs.statSync(dotGit).isFile()) {
      gitDir = path.resolve(root, fs.readFileSync(dotGit, "utf8").replace(/^gitdir:/, "").trim());
      // A submodule has such a file too, but shares nothing with another checkout.
      const commonFile = path.join(gitDir, "commondir");
      if (fs.existsSync(commonFile)) {
        const common = path.resolve(gitDir, fs.readFileSync(commonFile, "utf8").trim());
        // The spelling `git worktree list` has, so that a client can match the two.
        worktree = { path: realpath(root), main: projectOfGitDir(common), isTask: isTaskWorktree(root, home) };
      }
    }
    const head = fs.readFileSync(path.join(gitDir, "HEAD"), "utf8").trim();
    const branch = /^ref: refs\/heads\/(.+)$/.exec(head)?.[1] ?? null;
    // Repositories in the reftable format keep the branch elsewhere and have this word here.
    return { branch: branch === ".invalid" ? null : branch, worktree };
  } catch {
    // Being deleted right now, or not readable: the list shows the session without a branch.
    return null;
  }
}

/**
 * Where a session in a task's folder is listed: with the project, in the workspace of the same folder there.
 * @returns {{workspaceId: string|null, root: string}|null} null for every other folder
 */
export function placeOfTask(dir, workspaces, home = os.homedir()) {
  if (typeof dir !== "string" || !taskPath(dir, home).length) return null;
  const worktree = readCheckout(dir, home)?.worktree;
  // A bare repository has no project folder to list it with.
  if (!worktree || !fs.existsSync(path.join(worktree.main, ".git"))) return null;
  const same = path.join(realpath(worktree.main), path.relative(realpath(worktree.path), realpath(dir)));
  const known = workspaces.filter((w) => w?.path).map((w) => ({ id: w.id, path: realpath(w.path) })).filter((w) => isInside(same, w.path));
  return { workspaceId: matchWorkspacePath(known, same)?.id ?? null, root: worktree.main };
}

const UNKNOWN = { changedCount: null, ownCommits: null, looseHeads: [], nested: [], hasSubmodules: false, blocked: null };

/**
 * What deleting a working folder would take with it. Other working folders inside it count too: agents make such.
 * - changedCount: files in no commit, and commits of submodules that were not pushed (a submodule's commits live in the
 *   folder only). null when git could not tell.
 * - ownCommits: commits no other branch, tag or remote has. They stay, on their branch.
 * - looseHeads: where such commits are on no branch at all. saveLooseHeads gives them one.
 * - nested: the other working folders inside it.
 * - blocked: why git will not delete the folder in any case.
 */
export async function worktreeLosses(worktreePath, runGit) {
  const listed = await runGit(["worktree", "list", "--porcelain"], worktreePath);
  if (listed.code !== 0) return UNKNOWN;
  const root = realpath(worktreePath);
  const trees = parseWorktreeList(listed.stdout).filter((t) => fs.existsSync(t.path) && isInside(realpath(t.path), root));
  const own = trees.find((t) => realpath(t.path) === root);
  if (!own) return UNKNOWN;
  const total = {
    ...UNKNOWN, changedCount: 0, looseHeads: [],
    nested: trees.filter((t) => t !== own).map((t) => t.path),
    blocked: own.isMain ? "is the project itself" : own.locked ? "is locked in git" : null
  };
  for (const tree of trees) {
    const losses = await checkoutLosses(tree, runGit);
    if (!losses) return { ...UNKNOWN, blocked: total.blocked };
    total.changedCount += losses.changedCount;
    total.hasSubmodules ||= losses.hasSubmodules;
    if (!tree.branch && losses.ownCommits) total.looseHeads.push(tree.head);
    if (tree === own) total.ownCommits = losses.ownCommits;
  }
  return total;
}

async function checkoutLosses({ path: dir, branch }, runGit) {
  const status = await runGit(["status", "--porcelain", "--no-renames", "-uall", "--ignore-submodules=none"], dir);
  if (status.code !== 0) return null;
  const others = [...(branch ? [`--exclude=${branch}`] : []), "--branches", "--remotes", "--tags"];
  // Fails on a branch without any commit, which has nothing to lose.
  const own = await runGit(["rev-list", "--count", "HEAD", "--not", ...others], dir);
  let unpushed = [];
  if (fs.existsSync(path.join(dir, ".gitmodules"))) {
    const counts = await runGit(["submodule", "foreach", "--quiet", "--recursive", "git rev-list --count HEAD --branches --not --remotes"], dir);
    if (counts.code !== 0) return null;
    unpushed = counts.stdout.split("\n").filter(Boolean).map(Number);
  }
  return {
    changedCount: status.stdout.split("\n").filter(Boolean).length + unpushed.reduce((sum, n) => sum + n, 0),
    ownCommits: own.code === 0 ? Number(own.stdout.trim()) : 0,
    hasSubmodules: unpushed.length > 0
  };
}

/**
 * Why a folder is not deleted, null when it may be. Asked before the sessions inside are closed.
 * `seenChanges`: the changedCount the person agreed to lose; a client that does not send it agrees to any.
 */
export function removalRefusal(dir, { changedCount, blocked }, { force, seenChanges }) {
  if (blocked) return { error: `'${dir}' ${blocked}` };
  const accepted = force ? (typeof seenChanges === "number" ? seenChanges : Infinity) : 0;
  if (accepted === Infinity || (changedCount !== null && changedCount <= accepted)) return null;
  if (changedCount === null) return { error: `git could not tell whether '${dir}' has changes` };
  // Git's own words: clients look for them.
  return { changedCount, error: `'${dir}' contains modified or untracked files, use --force to delete it` };
}

/** Gives commits that are on no branch one, or they would go with the folder. */
export async function saveLooseHeads(heads, repo, runGit) {
  for (const head of heads) {
    const saved = await runGit(["update-ref", `refs/heads/${TASK_WORKTREE.savedPrefix}${head.slice(0, 12)}`, head], repo);
    if (saved.code !== 0) throw new Error(saved.stderr.trim());
  }
}

/** Deletes a task's branch when all its commits are also on another branch, tag or remote. */
export async function deleteTaskBranch(branch, repo, runGit) {
  const ref = `refs/heads/${branch}`;
  if ((await runGit(["show-ref", "--verify", "--quiet", ref], repo)).code !== 0) return true;
  const own = await runGit(["rev-list", "--count", ref, "--not", `--exclude=${branch}`, "--branches", "--remotes", "--tags"], repo);
  if (own.code !== 0 || Number(own.stdout.trim()) > 0) return false;
  return (await runGit(["branch", "-D", branch], repo)).code === 0;
}
