// Runs the shell scripts with stand-ins for `aws` and `terraform`, so no account is needed.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmodSync, cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, describe, test } from "node:test";

const repo = path.resolve(import.meta.dirname, "..");
const DIGEST = "sha256:" + "a".repeat(64);
const made = [];
after(() => made.forEach((dir) => rmSync(dir, { recursive: true, force: true })));

/** Runs a script in a copy of the repository. `aws` maps part of a command to its output. */
async function run(script, args = [], { aws = {}, terraform = {}, env = {} } = {}) {
  const dir = mkdtempSync(path.join(tmpdir(), "platform-test-"));
  made.push(dir);
  for (const item of ["scripts", "docs"]) cpSync(path.join(repo, item), path.join(dir, item), { recursive: true });
  mkdirSync(path.join(dir, "bin"));
  mkdirSync(path.join(dir, "terraform"));
  cpSync(path.join(repo, "terraform/common.tfvars"), path.join(dir, "terraform/common.tfvars"));
  cpSync(path.join(repo, "terraform/modules/service/run-task.sh"), path.join(dir, "scripts/run-task.sh"));

  const fake = (name, answers) => {
    const cases = Object.entries(answers).map(([match, output]) =>
      output === false ? `*'${match}'*) exit 1 ;;` : `*'${match}'*) echo '${output}' ;;`);
    const file = path.join(dir, "bin", name);
    writeFileSync(file, `#!/usr/bin/env bash\necho "${name} $*" >> "$CALLS"\ncase "$*" in\n${cases.join("\n")}\nesac\n`);
    chmodSync(file, 0o755);
  };
  fake("aws", { "get-caller-identity": "111122223333", ...aws });
  fake("terraform", terraform);
  writeFileSync(path.join(dir, "calls"), "");

  const child = spawn("bash", ["-c", `export PATH="$PWD/bin:$PATH" CALLS="$PWD/calls"; exec bash scripts/${script} "$@"`, script, ...args], {
    cwd: dir,
    env: { ...process.env, GITHUB_ACTIONS: "", WEB_DIGEST: "", ...env },
  });
  let output = "";
  child.stdout.on("data", (data) => (output += data));
  child.stderr.on("data", (data) => (output += data));
  const code = await new Promise((resolve) => child.on("close", resolve));
  return { code, output, dir, calls: readFileSync(path.join(dir, "calls"), "utf8") };
}

const hoursAgo = (hours) => new Date(Date.now() - hours * 3_600_000).toISOString();

describe("scripts", { concurrency: 4 }, () => {
test("each environment uses its own state, settings and running version", async () => {
  const { code, calls } = await run("tf.sh", ["staging", "plan"], { aws: { "/storeops-releases/staging/web": DIGEST } });
  assert.equal(code, 0);
  assert.match(calls, /init .*bucket=storeops-state-111122223333 .*key=staging\.tfstate/);
  assert.match(calls, new RegExp(`plan .*-var-file=staging\\.tfvars .*storeops/web@${DIGEST}`));
});

test("an environment without a release can be destroyed but not applied", async () => {
  const none = { aws: { "get-parameter": false } };
  const apply = await run("tf.sh", ["staging", "apply"], none);
  assert.equal(apply.code, 1);
  assert.match(apply.output, /no release yet/);
  assert.doesNotMatch(apply.calls, /terraform .* apply/);
  assert.equal((await run("tf.sh", ["staging", "destroy"], none)).code, 0);
});

test("a rolled-back release is not reported as a success", async () => {
  const { code, output } = await run("verify.sh", ["production"], {
    aws: { "describe-services": "web:6" },
    terraform: { web_url: "https://example.com", web_task_definition: "web:7" },
  });
  assert.equal(code, 1);
  assert.match(output, /rolled back/);
});

test("a drill refuses a backup that is too old, or missing", async () => {
  const old = await run("drill.sh", [], { aws: { "list-recovery-points": `arn:backup\t${hoursAgo(50)}` } });
  assert.equal(old.code, 1);
  assert.match(old.output, /daily backups have stopped/);
  const missing = await run("drill.sh", [], { aws: { "list-recovery-points": "None" } });
  assert.equal(missing.code, 1);
  assert.match(missing.output, /vault is empty/);
});

test("a drill restores the newest backup with production's version, and records it", async () => {
  // A small stand-in for the store app, which the smoke test visits.
  const site = createServer((request, response) => {
    let body = "";
    request.on("data", (data) => (body += data));
    request.on("end", () => {
      const signedIn = request.headers.cookie === "session=1";
      if (request.url === "/api/health") response.end('{"ok":true}');
      else if (request.url === "/api/auth/sign-in/email") {
        if (JSON.parse(body).password === "demo") response.setHeader("set-cookie", "session=1; Path=/");
        else response.statusCode = 401;
        response.end();
      } else if (request.url === "/s/northwind-coffee/orders" && signedIn) response.end("Order #1234");
      else response.writeHead(signedIn ? 404 : 307).end();
    });
  });
  await new Promise((resolve) => site.listen(0, "127.0.0.1", resolve));
  try {
    const { code, output, calls, dir } = await run("drill.sh", [], {
      aws: {
        "list-recovery-points": `arn:backup\t${hoursAgo(4.5)}`,
        "/storeops-releases/production/web": DIGEST,
        "describe-services": "web:7",
        DEMO_PASSWORD: "demo",
      },
      terraform: { web_url: `http://127.0.0.1:${site.address().port}`, web_task_definition: "web:7" },
    });
    assert.equal(code, 0, output);
    assert.match(calls, new RegExp(`apply .*drill\\.tfvars .*@${DIGEST} .*restore_snapshot=arn:backup`));
    assert.match(calls, /put-metric-data .*RestoreDrillSucceeded,Value=1/);
    assert.match(readFileSync(path.join(dir, "docs/DRILLS.md"), "utf8"), /\| 4 hours \| [01] minutes \| aaaaaaaaaaaa \|\n$/);
  } finally {
    site.close();
  }
});

test("a failed migration stops the release", async () => {
  const env = { CLUSTER: "c", TASK_DEFINITION: "t", SUBNETS: "s", SECURITY_GROUP: "g", LOG_GROUP: "/l" };
  const task = { "run-task": "arn:aws:ecs:task/c/abc", "stoppedReason": "Essential container exited" };
  const failed = await run("run-task.sh", [], { env, aws: { ...task, "describe-tasks": "STOPPED\t1" } });
  assert.equal(failed.code, 1);
  assert.match(failed.output, /exit code 1/);
  const worked = await run("run-task.sh", [], { env, aws: { ...task, "describe-tasks": "STOPPED\t0" } });
  assert.equal(worked.code, 0, worked.output);
});

test("an image with a critical vulnerability is refused", async () => {
  const found = await run("check-image.sh", ["web", DIGEST], { aws: { "describe-image-scan-findings": "CVE-2026-0001\thttps://example.com" } });
  assert.equal(found.code, 1);
  assert.equal((await run("check-image.sh", ["web", DIGEST], { aws: { "describe-image-scan-findings": "" } })).code, 0);
});
});
