// One folder and branch per task: creating, recognising and deleting them, with real git in a temp directory.
// Run: node host/test/taskWorktree.test.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

// The socket handlers use the home folder: never the real one.
const testHome = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "taskwt-home-")));
process.env.HOME = testHome;
process.env.VIBE9_HOME = path.join(testHome, ".9vibe");
process.on("exit", () => fs.rmSync(testHome, { recursive: true, force: true }));
const { addTaskWorktree, isTaskWorktree, placeOfTask, readCheckout, taskSlug, worktreeLosses } = await import("../features/fileExplorer/taskWorktree.js");
const { runGit, setupGitHandlers } = await import("../features/fileExplorer/handlers/GitHandler.js");
const { isSensitivePath } = await import("../features/fileExplorer/pathGuard.js");
const { terminalsInWorktree } = await import("../features/fileExplorer/gitRepoScan.js");
const { getTerminalSessions } = await import("../features/terminal/terminalSocket.js");

let pass = 0, fail = 0;
const test = async (name, run) => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "taskwt-")));
  try { await run(dir); pass++; console.log(`  ✓ ${name}`); }
  catch (e) { fail++; console.error(`  ✗ ${name}\n    ${e.stack}`); }
  finally { fs.rmSync(dir, { recursive: true, force: true }); }
};
const git = (cwd, ...args) => execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.invalid", ...args], { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
const makeRepo = (dir, name = "shop") => {
  const repo = path.join(dir, name);
  fs.mkdirSync(path.join(repo, "apps", "web"), { recursive: true });
  git(repo, "init", "-q", "-b", "main");
  fs.writeFileSync(path.join(repo, "a.txt"), "one\n");
  fs.writeFileSync(path.join(repo, "apps", "web", "b.txt"), "one\n");
  git(repo, "add", ".");
  git(repo, "commit", "-q", "-m", "first");
  return repo;
};
const day = new Date(2026, 11, 4);

await test("a name becomes a short folder name, and one without letters gets the date", () => {
  assert.equal(taskSlug("Fix: Login page!"), "fix-login-page");
  assert.equal(taskSlug("  Café --- menu "), "cafe-menu");
  assert.equal(taskSlug("修复登录", day), "task-1204");
  assert.equal(taskSlug(undefined, day), "task-1204");
  assert.equal(taskSlug("../../etc/passwd"), "etc-passwd");
  assert.equal(taskSlug("--force"), "force");
  assert.ok(taskSlug("a ".repeat(200)).length <= 40);
  assert.ok(!taskSlug("a ".repeat(200)).endsWith("-"));
});

await test("two tasks get their own folder and branch, and do not see each other's changes", async (home) => {
  const repo = makeRepo(home);
  fs.writeFileSync(path.join(repo, "a.txt"), "not committed\n");
  const one = await addTaskWorktree({ repoPath: repo, name: "Login page", runGit, home });
  const two = await addTaskWorktree({ repoPath: repo, name: "Login page", runGit, home });
  assert.deepEqual(one, { success: true, path: path.join(home, ".tao/worktrees/shop/login-page"), cwd: path.join(home, ".tao/worktrees/shop/login-page"), branch: "tao/login-page" });
  assert.equal(two.branch, "tao/login-page-2");
  fs.writeFileSync(path.join(one.path, "a.txt"), "from one\n");
  assert.equal(fs.readFileSync(path.join(two.path, "a.txt"), "utf8"), "one\n");
  assert.equal(fs.readFileSync(path.join(repo, "a.txt"), "utf8"), "not committed\n");
  assert.equal(git(repo, "branch", "--show-current").trim(), "main");
});

await test("a branch left over from a deleted folder is not reused", async (home) => {
  const repo = makeRepo(home);
  git(repo, "branch", "tao/menu");
  assert.equal((await addTaskWorktree({ repoPath: repo, name: "menu", runGit, home })).branch, "tao/menu-2");
});

await test("a folder inside the project starts in the same folder of the copy", async (home) => {
  const repo = makeRepo(home);
  const task = await addTaskWorktree({ repoPath: path.join(repo, "apps", "web"), name: "x", runGit, home });
  assert.equal(task.cwd, path.join(task.path, "apps", "web"));
  // A folder git does not know is not in the copy.
  fs.mkdirSync(path.join(repo, "untracked"));
  const other = await addTaskWorktree({ repoPath: path.join(repo, "untracked"), name: "y", runGit, home });
  assert.equal(other.cwd, other.path);
});

await test("it starts from the named branch, and a task inside a task belongs to the same project", async (home) => {
  const repo = makeRepo(home);
  git(repo, "checkout", "-q", "-b", "release");
  fs.writeFileSync(path.join(repo, "a.txt"), "release\n");
  git(repo, "commit", "-qam", "release");
  git(repo, "checkout", "-q", "main");
  const task = await addTaskWorktree({ repoPath: repo, name: "x", base: "release", runGit, home });
  assert.equal(fs.readFileSync(path.join(task.path, "a.txt"), "utf8"), "release\n");
  const nested = await addTaskWorktree({ repoPath: task.path, name: "y", runGit, home });
  assert.equal(nested.path, path.join(home, ".tao/worktrees/shop/y"));
  assert.equal(readCheckout(nested.path, home).worktree.main, repo);
});

await test("it says why it cannot", async (home) => {
  const plain = path.join(home, "plain");
  fs.mkdirSync(plain);
  assert.equal((await addTaskWorktree({ repoPath: plain, name: "x", runGit, home })).code, "not-a-repo");
  git(plain, "init", "-q");
  assert.equal((await addTaskWorktree({ repoPath: plain, name: "x", runGit, home })).code, "no-commit");
  const repo = makeRepo(home);
  for (const base of ["nope", "--help", "-b", "main --force", "a..b"]) {
    assert.equal((await addTaskWorktree({ repoPath: repo, name: "x", base, runGit, home })).code, "no-such-base", base);
  }
  assert.ok(!fs.existsSync(path.join(home, ".tao")));
});

await test("the session list can tell branch and working folder", async (home) => {
  const repo = makeRepo(home);
  assert.deepEqual(readCheckout(path.join(repo, "apps"), home), { branch: "main", worktree: null });
  const task = await addTaskWorktree({ repoPath: repo, name: "x", runGit, home });
  assert.deepEqual(readCheckout(task.path, home), { branch: "tao/x", worktree: { path: task.path, main: repo, isTask: true } });
  const own = path.join(home, "my-own");
  git(repo, "worktree", "add", "-q", "-b", "mine", own);
  assert.equal(readCheckout(own, home).worktree.isTask, false);
  git(repo, "checkout", "-q", "--detach");
  assert.deepEqual(readCheckout(repo, home), { branch: null, worktree: null });
  assert.equal(readCheckout(home, home), null);
  assert.equal(readCheckout(null, home), null);
  // A submodule is not a working copy of another checkout.
  git(repo, "checkout", "-q", "main");
  const outer = makeRepo(home, "outer");
  git(outer, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", repo, "sub");
  assert.deepEqual(readCheckout(path.join(outer, "sub"), home), { branch: "main", worktree: null });
  const ofSub = await addTaskWorktree({ repoPath: path.join(outer, "sub"), name: "z", runGit, home });
  assert.equal(readCheckout(ofSub.path, home).worktree.main, path.join(outer, "sub"), "its git directory is far away");
  // The reftable format keeps the branch in a file of its own.
  fs.writeFileSync(path.join(repo, ".git", "HEAD"), "ref: refs/heads/.invalid\n");
  assert.equal(readCheckout(repo, home).branch, null);
});

await test("a session is listed in the project's workspace for the same folder", async (home) => {
  const repo = makeRepo(home);
  const task = await addTaskWorktree({ repoPath: repo, name: "x", runGit, home });
  const link = path.join(home, "link");
  fs.symlinkSync(repo, link);
  const web = path.join(task.path, "apps", "web");
  const at = (dir, ...paths) => placeOfTask(dir, paths.map((p) => ({ id: p, path: p })), home);
  assert.deepEqual(at(web, repo, path.join(repo, "apps")), { workspaceId: path.join(repo, "apps"), root: repo }, "the closest one");
  assert.deepEqual(at(task.path, path.join(repo, "apps")), { workspaceId: null, root: repo }, "one for a part of it does not hold the whole");
  assert.equal(at(web, link).workspaceId, link, "opened through a link");
  const own = path.join(home, "my-own");
  git(repo, "worktree", "add", "-q", "-b", "mine", own);
  assert.deepEqual([at(own, repo), at(repo, repo), at(null, repo), at(path.join(home, ".tao", "worktrees"), repo)], [null, null, null, null]);
  // A worktree an agent made inside its task folder still belongs to the project, but is not ours to offer for deletion.
  const inner = path.join(task.path, ".claude", "worktrees", "y");
  git(task.path, "worktree", "add", "-q", "-b", "y", inner);
  assert.deepEqual([isTaskWorktree(task.path, home), isTaskWorktree(inner, home), at(inner, repo).workspaceId], [true, false, repo]);
});

await test("every answer spells the folder as git does, also when the home folder is a link", async (dir) => {
  const repo = makeRepo(dir);
  fs.mkdirSync(path.join(dir, "real-home"));
  const home = path.join(dir, "home");
  fs.symlinkSync(path.join(dir, "real-home"), home);
  const task = await addTaskWorktree({ repoPath: path.join(repo, "apps"), name: "x", runGit, home });
  const listed = git(repo, "worktree", "list", "--porcelain").split("\n").filter((l) => l.startsWith("worktree ")).at(-1).slice(9);
  const linked = path.join(home, ".tao", "worktrees", "shop", "x");
  assert.deepEqual([task.path, task.cwd, readCheckout(linked, home).worktree.path], [listed, path.join(listed, "apps"), listed]);
});

await test("a link in the project that points out of it does not lead out of the copy", async (home) => {
  const repo = makeRepo(home);
  fs.mkdirSync(path.join(home, "other"));
  fs.symlinkSync(path.join(home, "other"), path.join(repo, "away"));
  fs.mkdirSync(path.join(home, ".tao", "worktrees", "shop"), { recursive: true });
  fs.mkdirSync(path.join(home, ".tao", "worktrees", "other"));
  const task = await addTaskWorktree({ repoPath: path.join(repo, "away"), name: "x", runGit, home });
  assert.equal(task.cwd, task.path);
});

await test("a checkout that fails leaves nothing behind, and a hook that fails does not matter", async (home) => {
  const repo = makeRepo(home);
  fs.writeFileSync(path.join(repo, ".gitattributes"), "*.txt filter=broken\n");
  git(repo, "add", ".");
  git(repo, "commit", "-qm", "filter");
  git(repo, "config", "filter.broken.smudge", "false");
  git(repo, "config", "filter.broken.required", "true");
  const failed = await addTaskWorktree({ repoPath: repo, name: "x", runGit, home });
  assert.deepEqual([failed.success, !!failed.error], [false, true]);
  assert.deepEqual([fs.existsSync(path.join(home, ".tao/worktrees/shop/x")), git(repo, "branch", "--list", "tao/*")], [false, ""]);
  git(repo, "config", "--unset", "filter.broken.required");
  git(repo, "config", "--unset", "filter.broken.smudge");
  fs.writeFileSync(path.join(repo, ".git", "hooks", "post-checkout"), "#!/bin/sh\nexit 3\n", { mode: 0o755 });
  const made = await addTaskWorktree({ repoPath: repo, name: "x", runGit, home });
  assert.deepEqual([made.success, made.branch, fs.existsSync(path.join(made.path, "a.txt"))], [true, "tao/x", true]);
});

const lossesOf = async (dir) => {
  const { changedCount, ownCommits } = await worktreeLosses(dir, runGit);
  return { changedCount, ownCommits };
};

await test("what deleting would lose: files not committed and commits nobody else has", async (home) => {
  const repo = makeRepo(home);
  const task = await addTaskWorktree({ repoPath: repo, name: "x", runGit, home });
  assert.deepEqual(await lossesOf(task.path), { changedCount: 0, ownCommits: 0 });
  fs.writeFileSync(path.join(task.path, "a.txt"), "two\n");
  git(task.path, "commit", "-qam", "second");
  fs.writeFileSync(path.join(task.path, "a.txt"), "three\n");
  fs.mkdirSync(path.join(task.path, "new"));
  fs.writeFileSync(path.join(task.path, "new", "1"), "");
  fs.writeFileSync(path.join(task.path, "new", "2"), "");
  assert.deepEqual(await lossesOf(task.path), { changedCount: 3, ownCommits: 1 });
  git(repo, "merge", "-q", "tao/x");
  assert.equal((await lossesOf(task.path)).ownCommits, 0);
  assert.deepEqual(await lossesOf(path.join(home, "gone")), { changedCount: null, ownCommits: null });
});

await test("a terminal that belongs to the project but stands in the working folder counts as inside it", () => {
  const sessions = [
    { id: "task", workspacePath: "/repo", cwd: "/home/.tao/worktrees/repo/x/src" },
    { id: "main", workspacePath: "/repo", cwd: "/repo" },
    { id: "similar", workspacePath: null, cwd: "/home/.tao/worktrees/repo/x-2" }
  ];
  assert.deepEqual(terminalsInWorktree("/home/.tao/worktrees/repo/x", sessions).map((s) => s.id), ["task"]);
});

await test("the file explorer may show the working folders", () => {
  assert.equal(isSensitivePath(path.join(os.homedir(), ".tao", "worktrees", "shop", "x")), false);
});

await test("through the socket: create, list, look what would be lost, refuse, delete", async (dir) => {
  const handlers = new Map();
  setupGitHandlers({ on: (event, run) => handlers.set(event, run), emit() {} });
  const ask = (event, data) => new Promise((resolve) => handlers.get(event)(data, resolve));
  const repo = makeRepo(dir);
  const task = await ask("gitTaskWorktreeAdd", { repoPath: repo, name: "Menu" });
  assert.deepEqual([task.success, task.path, task.branch], [true, path.join(testHome, ".tao/worktrees/shop/menu"), "tao/menu"]);
  const list = await ask("gitWorktreeList", { repoPath: repo });
  assert.deepEqual(list.worktrees.map((w) => [w.isMain, w.isTask, w.branch]), [[true, false, "main"], [false, true, "tao/menu"]]);

  const sessions = getTerminalSessions();
  sessions.set("s1", { name: "Claude", cwd: path.join(task.path, "apps"), workspacePath: repo });
  fs.writeFileSync(path.join(task.path, "a.txt"), "changed\n");
  const remove = { repoPath: repo, worktreePath: task.path, deleteBranch: task.branch };
  const probe = await ask("gitWorktreeRemove", { ...remove, probe: true });
  assert.deepEqual([probe.changedCount, probe.ownCommits, probe.sessions.map((s) => s.name)], [1, 0, ["Claude"]]);
  assert.deepEqual((await ask("gitWorktreeRemove", remove)).busy, [{ id: "s1", name: "Claude" }]);
  const refused = await ask("gitWorktreeRemove", { ...remove, confirmed: true });
  assert.deepEqual([refused.success, refused.changedCount, /use --force/.test(refused.error), sessions.has("s1")], [false, 1, true, true], "and the session goes on");
  sessions.delete("s1");
  assert.deepEqual(await ask("gitWorktreeRemove", { ...remove, confirmed: true, force: true }), { success: true });
  assert.equal(fs.existsSync(task.path), false);
  assert.equal(git(repo, "branch", "--list", "tao/*").trim(), "");

  const kept = await ask("gitTaskWorktreeAdd", { repoPath: repo, name: "Menu" });
  fs.writeFileSync(path.join(kept.path, "a.txt"), "done\n");
  git(kept.path, "commit", "-qam", "work");
  assert.equal((await ask("gitWorktreeRemove", { repoPath: repo, worktreePath: kept.path, deleteBranch: kept.branch, confirmed: true })).branchKept, true);
  assert.equal(git(repo, "log", "-1", "--format=%s", "tao/menu").trim(), "work", "commits survive the folder");

  // Started from a branch that is not in the project's checkout: git's own safe delete would keep the empty task branch.
  git(repo, "checkout", "-q", "-b", "release");
  git(repo, "commit", "-q", "--allow-empty", "-m", "release");
  git(repo, "checkout", "-q", "main");
  const late = await ask("gitTaskWorktreeAdd", { repoPath: repo, name: "late", base: "release" });
  assert.deepEqual(await ask("gitWorktreeRemove", { repoPath: repo, worktreePath: late.path, deleteBranch: late.branch }), { success: true });
  assert.equal(git(repo, "branch", "--list", "tao/late"), "");

  for (const bad of [undefined, null, {}, { repoPath: 5 }, { repoPath: repo, base: {} }, { repoPath: path.join(testHome, ".ssh") }, { repoPath: dir }]) {
    assert.equal((await ask("gitTaskWorktreeAdd", bad)).success, false, JSON.stringify(bad));
  }
  handlers.get("gitTaskWorktreeAdd")({ repoPath: repo });
});

await test("deleting: nothing goes that the person was not told about", async (dir) => {
  const handlers = new Map();
  setupGitHandlers({ on: (event, run) => handlers.set(event, run), emit() {} });
  const ask = (event, data) => new Promise((resolve) => handlers.get(event)(data, resolve));
  const repo = makeRepo(dir, "store");
  fs.writeFileSync(path.join(repo, ".gitignore"), ".claude/\n");
  git(repo, "add", ".");
  git(repo, "commit", "-qm", "ignore");
  const make = (name) => ask("gitTaskWorktreeAdd", { repoPath: repo, name });
  const remove = (task, more) => ask("gitWorktreeRemove", { repoPath: repo, worktreePath: task.path, deleteBranch: task.branch, confirmed: true, ...more });
  const branches = () => git(repo, "branch", "--format=%(refname:short)").trim().split("\n");

  // Commits on no branch get one.
  const loose = await make("loose");
  git(loose.path, "checkout", "-q", "--detach");
  git(loose.path, "commit", "-q", "--allow-empty", "-m", "loose work");
  const head = git(loose.path, "rev-parse", "HEAD").trim();
  assert.equal((await remove(loose, { probe: true })).ownCommits, 1);
  assert.equal((await remove(loose)).success, true);
  assert.equal(git(repo, "log", "-1", "--format=%s", `tao/saved-${head.slice(0, 12)}`).trim(), "loose work");
  assert.ok(!branches().includes("tao/loose"), "its own branch has nothing");

  // A worktree inside it, which git ignores, counts too.
  const outer = await make("outer");
  const inner = path.join(outer.path, ".claude", "worktrees", "inner");
  git(outer.path, "worktree", "add", "-q", "-b", "inner", inner);
  git(outer.path, "worktree", "lock", inner);
  fs.writeFileSync(path.join(inner, "a.txt"), "half done\n");
  assert.equal((await remove(outer, { probe: true })).changedCount, 1);
  assert.equal((await remove(outer)).success, false);
  assert.ok(fs.existsSync(inner));
  // More than the person saw: not deleted.
  fs.writeFileSync(path.join(outer.path, "b.txt"), "");
  const sessions = getTerminalSessions();
  sessions.set("s2", { name: "Claude", cwd: outer.path, workspacePath: repo });
  const grown = await remove(outer, { force: true, seenChanges: 1 });
  assert.deepEqual([grown.success, grown.changedCount, sessions.has("s2"), fs.existsSync(inner)], [false, 2, true, true]);
  sessions.delete("s2");
  assert.equal((await remove(outer, { force: true, seenChanges: 2 })).success, true);
  assert.equal((await ask("gitWorktreeList", { repoPath: repo })).worktrees.length, 1, "the inner one is gone from git's list as well");
  assert.ok(branches().includes("inner"));

  // The person's own branch is not the task's.
  git(repo, "branch", "my-feature");
  const other = await make("other");
  git(other.path, "checkout", "-q", "my-feature");
  assert.equal((await remove(other, { deleteBranch: undefined })).success, true);
  assert.deepEqual([branches().includes("my-feature"), branches().includes("tao/other")], [true, false]);

  // Locked, and the project itself: refused while the sessions still run.
  const locked = await make("locked");
  git(repo, "worktree", "lock", locked.path);
  sessions.set("s3", { name: "Claude", cwd: locked.path });
  sessions.set("s4", { name: "Claude", cwd: repo });
  assert.match((await remove(locked, { force: true })).error, /locked/);
  assert.match((await ask("gitWorktreeRemove", { repoPath: path.join(dir, "nowhere"), worktreePath: repo, confirmed: true, force: true })).error, /project itself/);
  assert.deepEqual([sessions.has("s3"), sessions.has("s4"), fs.existsSync(repo)], [true, true, true]);
  sessions.delete("s3");
  sessions.delete("s4");

  // A session that stands in the folder by another spelling of its path counts as inside.
  const linked = await make("linked");
  const link = path.join(dir, "spelled-otherwise");
  fs.symlinkSync(linked.path, link);
  sessions.set("s5", { name: "Claude", cwd: path.join(link, "apps") });
  assert.deepEqual((await remove(linked, { confirmed: false })).busy?.map((s) => s.id), ["s5"]);
  sessions.delete("s5");
});

await test("a folder with submodules can be deleted, and their commits that were not pushed count", async (dir) => {
  const handlers = new Map();
  setupGitHandlers({ on: (event, run) => handlers.set(event, run), emit() {} });
  const ask = (event, data) => new Promise((resolve) => handlers.get(event)(data, resolve));
  const library = makeRepo(dir, "library");
  const repo = makeRepo(dir, "app");
  git(repo, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", library, "lib");
  git(repo, "commit", "-qm", "library");
  const task = await ask("gitTaskWorktreeAdd", { repoPath: repo, name: "x" });
  git(task.path, "-c", "protocol.file.allow=always", "submodule", "--quiet", "update", "--init");
  const remove = (more) => ask("gitWorktreeRemove", { repoPath: repo, worktreePath: task.path, deleteBranch: task.branch, confirmed: true, ...more });
  assert.equal((await remove({ probe: true })).changedCount, 0);
  git(path.join(task.path, "lib"), "commit", "-q", "--allow-empty", "-m", "only here");
  git(task.path, "commit", "-qam", "points at it");
  assert.equal((await remove({ probe: true })).changedCount, 1);
  assert.equal((await remove()).success, false);
  git(path.join(task.path, "lib"), "push", "-q", "origin", "HEAD:refs/heads/new");
  git(path.join(task.path, "lib"), "fetch", "-q");
  assert.deepEqual(await remove(), { success: true, branchKept: true });
  assert.equal(fs.existsSync(task.path), false);
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
