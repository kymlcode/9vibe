import { describe, it } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { runGit } from "../features/fileExplorer/handlers/GitHandler.js";
import { pushBranch, prStatus, createPr, PUBLISH_CODE } from "../features/fileExplorer/gitPublish.js";

const git = (cwd, ...args) => execFileSync("git", args, { cwd, encoding: "utf-8" }).trim();

function repoWithRemote({ remote = "origin" } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-publish-"));
  const bare = path.join(root, "remote.git");
  const work = path.join(root, "work");
  execFileSync("git", ["init", "-q", "--bare", bare]);
  execFileSync("git", ["init", "-q", "-b", "main", work]);
  git(work, "config", "user.name", "Test");
  git(work, "config", "user.email", "test@example.invalid");
  fs.writeFileSync(path.join(work, "a.txt"), "1\n");
  git(work, "add", ".");
  git(work, "commit", "-q", "-m", "init");
  if (remote) {
    git(work, "remote", "add", remote, bare);
    git(work, "push", "-q", "-u", remote, "main");
  }
  return { root, bare, work };
}

// Records calls and answers like gh would.
function fakeGh(answers = {}) {
  const calls = [];
  const run = async (args) => {
    calls.push(args);
    const key = args.slice(0, 2).join(" ");
    const a = answers[key] ?? { code: 0, stdout: "", stderr: "" };
    return typeof a === "function" ? a(args) : a;
  };
  run.available = true;
  run.calls = calls;
  return run;
}

describe("pushBranch", () => {
  it("sets the upstream for a branch that was never pushed", async () => {
    const { work, bare } = repoWithRemote();
    git(work, "checkout", "-q", "-b", "tao/task-1");
    fs.writeFileSync(path.join(work, "b.txt"), "2\n");
    git(work, "add", ".");
    git(work, "commit", "-q", "-m", "task");
    const r = await pushBranch(work, { runGit });
    assert.equal(r.success, true, JSON.stringify(r));
    assert.equal(r.setUpstream, true);
    assert.equal(git(work, "rev-parse", "--abbrev-ref", "@{u}"), "origin/tao/task-1");
    assert.equal(git(bare, "rev-parse", "tao/task-1"), git(work, "rev-parse", "HEAD"));
  });

  it("plain push when the upstream exists", async () => {
    const { work, bare } = repoWithRemote();
    fs.writeFileSync(path.join(work, "a.txt"), "3\n");
    git(work, "commit", "-q", "-am", "more");
    const r = await pushBranch(work, { runGit });
    assert.equal(r.success, true, JSON.stringify(r));
    assert.equal(r.setUpstream, false);
    assert.equal(git(bare, "rev-parse", "main"), git(work, "rev-parse", "HEAD"));
  });

  it("pushes a branch made from another remote branch under its own name, not to that branch", async () => {
    const { work, bare } = repoWithRemote();
    const mainBefore = git(bare, "rev-parse", "main");
    // `git checkout -b x origin/main` makes origin/main the upstream of x.
    git(work, "checkout", "-q", "-b", "feature/x", "origin/main");
    assert.equal(git(work, "rev-parse", "--abbrev-ref", "@{u}"), "origin/main");
    git(work, "commit", "-q", "--allow-empty", "-m", "x");
    const r = await pushBranch(work, { runGit });
    assert.equal(r.success, true, JSON.stringify(r));
    assert.equal(r.setUpstream, true);
    assert.equal(git(bare, "rev-parse", "feature/x"), git(work, "rev-parse", "HEAD"));
    assert.equal(git(bare, "rev-parse", "main"), mainBefore, "main is not touched");
    assert.equal(git(work, "rev-parse", "--abbrev-ref", "@{u}"), "origin/feature/x");
  });

  it("uses the only remote when there is no origin, refuses with none or several", async () => {
    const { work } = repoWithRemote({ remote: "upstream" });
    git(work, "checkout", "-q", "-b", "feature");
    assert.equal((await pushBranch(work, { runGit })).remote, "upstream");

    const lone = repoWithRemote({ remote: null });
    const none = await pushBranch(lone.work, { runGit });
    assert.equal(none.code, PUBLISH_CODE.noRemote);

    const { work: two, bare } = repoWithRemote({ remote: "a" });
    git(two, "remote", "add", "b", bare);
    git(two, "checkout", "-q", "-b", "feature");
    assert.equal((await pushBranch(two, { runGit })).code, PUBLISH_CODE.noRemote);
  });

  it("refuses on a detached HEAD", async () => {
    const { work } = repoWithRemote();
    git(work, "checkout", "-q", "--detach");
    assert.equal((await pushBranch(work, { runGit })).code, PUBLISH_CODE.detached);
  });

  it("reports a refused push as a failure, not success", async () => {
    const { work, root } = repoWithRemote();
    // Someone else pushed to main meanwhile.
    const other = path.join(root, "other");
    execFileSync("git", ["clone", "-q", path.join(root, "remote.git"), other]);
    git(other, "config", "user.name", "O");
    git(other, "config", "user.email", "o@example.invalid");
    fs.writeFileSync(path.join(other, "a.txt"), "theirs\n");
    git(other, "commit", "-q", "-am", "theirs");
    git(other, "push", "-q");
    fs.writeFileSync(path.join(work, "a.txt"), "mine\n");
    git(work, "commit", "-q", "-am", "mine");
    const r = await pushBranch(work, { runGit });
    assert.equal(r.success, false);
    assert.equal(r.code, PUBLISH_CODE.pushFailed);
  });
});

describe("prStatus", () => {
  it("says gh is missing or signed out", async () => {
    const { work } = repoWithRemote();
    const missing = async () => ({ code: -1, stdout: "", stderr: "" });
    missing.available = false;
    assert.equal((await prStatus(work, { runGit, runGh: missing })).gh, "missing");
    const out = fakeGh({ "auth status": { code: 1, stdout: "", stderr: "You are not logged into any GitHub hosts" } });
    assert.equal((await prStatus(work, { runGit, runGh: out })).gh, "loggedOut");
  });

  it("finds the open pull request of the branch by head, and tells none apart from an error", async () => {
    const { work } = repoWithRemote();
    git(work, "checkout", "-q", "-b", "42");
    const pr = { number: 7, url: "https://github.com/o/r/pull/7", state: "OPEN", title: "T" };
    const found = fakeGh({ "pr list": { code: 0, stdout: JSON.stringify([pr]), stderr: "" } });
    const s = await prStatus(work, { runGit, runGh: found });
    assert.deepEqual(s.pr, pr);
    // A branch called "42" must be looked up as a branch, not as pull request number 42.
    assert.deepEqual(found.calls[1], ["pr", "list", "--head=42", "--state=open", "--limit=1", "--json=number,url,state,title"]);

    const none = fakeGh({ "pr list": { code: 0, stdout: "[]", stderr: "" } });
    const n = await prStatus(work, { runGit, runGh: none });
    assert.equal(n.pr, null);
    assert.equal(n.prError, undefined);

    const notWeb = fakeGh({ "pr list": { code: 0, stdout: JSON.stringify([{ ...pr, url: "file:///etc/passwd" }]), stderr: "" } });
    assert.equal((await prStatus(work, { runGit, runGh: notWeb })).pr, null, "only a web link counts as a pull request");

    const bad = fakeGh({ "pr list": { code: 1, stdout: "", stderr: "none of the git remotes configured for this repository point to a known GitHub host" } });
    assert.match((await prStatus(work, { runGit, runGh: bad })).prError, /known GitHub host/);
  });
});

describe("createPr", () => {
  const noPr = { "pr list": { code: 0, stdout: "[]", stderr: "" } };

  it("pushes a new branch, then opens the pull request with gh filling from the commits", async () => {
    const { work, bare } = repoWithRemote();
    git(work, "checkout", "-q", "-b", "tao/x");
    fs.writeFileSync(path.join(work, "c.txt"), "c\n");
    git(work, "add", ".");
    git(work, "commit", "-q", "-m", "x");
    const gh = fakeGh({ ...noPr, "pr create": { code: 0, stdout: "https://github.com/o/r/pull/12\n", stderr: "" } });
    const r = await createPr(work, {}, { runGit, runGh: gh });
    assert.equal(r.success, true, JSON.stringify(r));
    assert.equal(r.url, "https://github.com/o/r/pull/12");
    assert.equal(git(bare, "rev-parse", "tao/x"), git(work, "rev-parse", "HEAD"));
    const create = gh.calls.find((a) => a[1] === "create");
    assert.deepEqual(create, ["pr", "create", "--head=tao/x", "--fill"]);
  });

  it("passes title, body, base and draft as single arguments", async () => {
    const { work } = repoWithRemote();
    git(work, "checkout", "-q", "-b", "f");
    const gh = fakeGh({ ...noPr, "pr create": { code: 0, stdout: "https://github.com/o/r/pull/3", stderr: "" } });
    const r = await createPr(work, { title: "--draft; rm -rf", body: "line\n--base=x", base: "main", draft: true }, { runGit, runGh: gh });
    assert.equal(r.success, true, JSON.stringify(r));
    assert.deepEqual(gh.calls.find((a) => a[1] === "create"),
      ["pr", "create", "--head=f", "--title=--draft; rm -rf", "--body=line\n--base=x", "--base=main", "--draft"]);
  });

  it("returns the open pull request instead of making a second one", async () => {
    const { work } = repoWithRemote();
    const pr = { number: 9, url: "https://github.com/o/r/pull/9", state: "OPEN", title: "T" };
    const gh = fakeGh({ "pr list": { code: 0, stdout: JSON.stringify([pr]), stderr: "" } });
    const r = await createPr(work, {}, { runGit, runGh: gh });
    assert.equal(r.existing, true);
    assert.equal(r.url, pr.url);
    assert.equal(gh.calls.some((a) => a[1] === "create"), false);
  });

  it("refuses bad input before running anything", async () => {
    const { work } = repoWithRemote();
    const gh = fakeGh();
    for (const opts of [{ base: "-x" }, { base: "a..b" }, { base: 5 }, { title: 3 }, { title: "x".repeat(300) }]) {
      assert.equal((await createPr(work, opts, { runGit, runGh: gh })).code, PUBLISH_CODE.badInput, JSON.stringify(opts));
    }
    assert.equal(gh.calls.length, 0);
  });

  it("stops with a reason when gh is signed out, the push fails, or gh gives no link", async () => {
    const { work } = repoWithRemote();
    const out = fakeGh({ "auth status": { code: 1, stdout: "", stderr: "not logged in" } });
    assert.equal((await createPr(work, {}, { runGit, runGh: out })).code, PUBLISH_CODE.ghLoggedOut);

    const lone = repoWithRemote({ remote: null });
    const g1 = fakeGh(noPr);
    assert.equal((await createPr(lone.work, {}, { runGit, runGh: g1 })).code, PUBLISH_CODE.noRemote);
    assert.equal(g1.calls.some((a) => a[1] === "create"), false);

    const g2 = fakeGh({ ...noPr, "pr create": { code: 1, stdout: "", stderr: "GraphQL: No commits between main and main" } });
    const r = await createPr(work, {}, { runGit, runGh: g2 });
    assert.equal(r.code, PUBLISH_CODE.prFailed);
    assert.match(r.error, /No commits/);
  });
});
