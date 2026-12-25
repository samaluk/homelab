#!/usr/bin/env bun
/**
 * Redeploy Komodo stacks whose watched files changed in the triggering push.
 *
 * Replaces the Komodo Action "ad-hoc: redeploy modified stacks". Komodo Actions
 * run Deno inside komodo-core, which aborts with `getentropy failed` on this
 * Synology host's 3.10.x kernel (no getrandom(2) syscall). The Komodo deploy
 * API itself is fine — only Action *execution* is broken — so this runs from a
 * modern kernel (GitHub Actions / local Bun) and drives Komodo over its API.
 *
 * Behavior:
 *   - Push trigger: the workflow passes the list of changed files (newline- or
 *     NUL-separated) in CHANGED_FILES. Only stacks whose watched files appear
 *     in that diff run DeployStackIfChanged. The summary reports the
 *     changed files per stack, so it reflects what actually happened.
 *   - Schedule / workflow_dispatch: no single diff is available, so CHANGED_FILES
 *     is empty and every non-excluded stack is checked as a drift reconciliation
 *     (Komodo's DeployStackIfChanged still no-ops stacks that haven't changed).
 *
 * Watched files for a stack = its `run_directory` joined with each `file_paths`
 * entry (default `compose.yaml` when file_paths is empty), plus any
 * `config_files[].path`. This mirrors the diff Komodo itself uses in
 * DeployStackIfChanged.
 *
 * Env (required): KOMODO_URL, KOMODO_API_KEY, KOMODO_API_SECRET
 * Env (optional): KOMODO_EXCLUSION_TAG (default: "template")
 *                 CHANGED_FILES (changed paths from the push; newline- or NUL-separated)
 *                 KOMODO_DRY_RUN ("1" to log without deploying)
 *
 * Each server runs one deploy at a time, and servers proceed in parallel. The
 * script follows every deploy to completion and fails when Komodo reports that
 * one failed. A burst of concurrent recreates saturates the NAS disk. Infisical
 * and Traefik go last, alone: other deploys read secrets from Infisical, and
 * this script reaches Komodo through Traefik.
 */
import { appendFile } from "node:fs/promises";
import { ensureLocalStorage } from "../../.agents/skills/homelab-komodo/scripts/komodo/polyfill.ts";

ensureLocalStorage();

const { KomodoClient } = await import("komodo_client");

const url = process.env.KOMODO_URL?.replace(/\/$/, "");
const key = process.env.KOMODO_API_KEY;
const secret = process.env.KOMODO_API_SECRET;
if (!url || !key || !secret) {
  console.error(
    "Missing KOMODO_URL / KOMODO_API_KEY / KOMODO_API_SECRET in the environment.",
  );
  process.exit(1);
}

const exclusionTagName = process.env.KOMODO_EXCLUSION_TAG?.trim() || "template";
const DEPLOY_TIMEOUT_MS = 15 * 60_000;
const SHARED_STACKS = ["infisical", "traefik"];
const dryRun = process.env.KOMODO_DRY_RUN === "1";

const changedFiles = (process.env.CHANGED_FILES ?? "")
  .split(/[\n\0]/)
  .map((p) => p.trim())
  .filter(Boolean);
// Drift mode = no push diff was computed (schedule / workflow_dispatch). A push
// whose diff genuinely matched no watched files is NOT drift — it deploys nothing.
const diffComputed = process.env.DIFF_COMPUTED === "1";
const driftMode = !diffComputed && changedFiles.length === 0;
const changedSet = new Set(changedFiles);

const komodo = KomodoClient(url, {
  type: "api-key",
  params: { key, secret },
});

interface StackTarget {
  name: string;
  host: string;
  watched: string[];
  changed: string[];
}

const skipped: string[] = [];
const targets: StackTarget[] = [];
const deployed: string[] = [];
const alreadyCurrent: string[] = [];
const failed: { name: string; error: string }[] = [];

console.log(`Komodo: ${url}`);
console.log(`Exclusion tag: "${exclusionTagName}"${dryRun ? "  (DRY RUN)" : ""}`);
console.log(
  driftMode
    ? "Mode: drift (no push diff supplied — checking every non-excluded stack)\n"
    : `Mode: diff (${changedFiles.length} changed file(s))\n`,
);

// GetTag throws if the tag name is not found. Fail closed so a typo never
// silently deploys templates.
let exclusionTagId: string | null = null;
try {
  const tag = await komodo.read("GetTag", { tag: exclusionTagName });
  exclusionTagId = tag?._id?.$oid ?? null;
} catch (err) {
  const msg =
    err && typeof err === "object" && "result" in err
      ? JSON.stringify((err as { result?: unknown }).result)
      : err instanceof Error
        ? err.message
        : String(err);
  console.error(`Could not resolve exclusion tag "${exclusionTagName}": ${msg}`);
  console.error("Refusing to deploy without a working exclusion filter. Aborting.");
  process.exit(2);
}
if (!exclusionTagId) {
  console.error(`Exclusion tag "${exclusionTagName}" has no _id.$oid. Aborting.`);
  process.exit(2);
}
console.log(`Exclusion tag id: ${exclusionTagId}\n`);

const stacks = await komodo.read("ListFullStacks", { limit: 0 });
console.log(`Found ${stacks.length} stack(s).`);

for (const stack of stacks) {
  const { name, tags, config: cfg } = stack;
  if (!tags || !cfg) throw new Error(`Komodo returned ${name} without its tags or config`);
  if (tags.includes(exclusionTagId)) {
    console.log(`Skipping  ${name} (excluded)`);
    skipped.push(name);
    continue;
  }

  // Resolve watched paths from the stack config (mirrors Komodo's diff).
  const runDir = (cfg.run_directory ?? "").replace(/^\.\/+/, "");
  const composeFiles =
    cfg.file_paths && cfg.file_paths.length > 0 ? cfg.file_paths : ["compose.yaml"];
  const watched = [
    ...composeFiles,
    ...(cfg.config_files ?? []).map((f) => f.path).filter(Boolean),
  ]
    .map((p) => normalizeRepoPath(runDir, p))
    .filter(Boolean);

  const changed = driftMode
    ? watched // in drift mode every watched file is treated as "in scope"
    : watched.filter((p) => changedSet.has(p) || [...changedSet].some((c) => c.startsWith(`${p}/`)));

  if (!driftMode && changed.length === 0) {
    console.log(`Unchanged ${name} — no watched file in diff`);
    continue;
  }

  targets.push({ name, host: cfg.swarm_id || cfg.server_id || "", watched, changed });
}

console.log("");
if (targets.length === 0) {
  console.log("No stacks to deploy.");
} else {
  console.log(`${targets.length} stack(s) to deploy:\n`);
}

const sharedTargets = targets.filter((t) => SHARED_STACKS.includes(t.name));
const targetsByHost = Map.groupBy(
  targets.filter((t) => !SHARED_STACKS.includes(t.name)),
  (t) => t.host,
);
await Promise.all(
  [...targetsByHost.values()].map(async (hostTargets) => {
    for (const t of hostTargets) await deploy(t);
  }),
);
for (const t of sharedTargets) await deploy(t);

console.log("");
const headline = dryRun ? `${targets.length} would deploy` : `${deployed.length} deployed, ${alreadyCurrent.length} already current`;
const unchangedCount = stacks.length - skipped.length - targets.length;
console.log(
  `Summary: ${headline}, ${unchangedCount} unchanged, ${skipped.length} skipped, ${failed.length} failed`,
);

if (process.env.GITHUB_STEP_SUMMARY) {
  const lines: string[] = [];
  lines.push(`### Komodo redeploy`);
  lines.push("");
  lines.push(`- Trigger: ${process.env.GITHUB_EVENT_NAME ?? "manual"}`);
  lines.push(`- Exclusion tag: \`${exclusionTagName}\` (\`${exclusionTagId}\`)`);
  lines.push(`- Mode: ${driftMode ? "drift (no push diff)" : `diff (${changedFiles.length} changed file(s))`}`);
  const countLine = dryRun
    ? `- Would deploy: **${targets.length}** · Unchanged: **${stacks.length - skipped.length - targets.length}** · Skipped: **${skipped.length}** · Failed: **${failed.length}**`
    : `- Deployed: **${deployed.length}** · Already current: **${alreadyCurrent.length}** · Unchanged: **${stacks.length - skipped.length - targets.length}** · Skipped: **${skipped.length}** · Failed: **${failed.length}**`;
  lines.push(countLine);

  if (changedFiles.length) {
    lines.push(`\n**Changed files in push:**`);
    for (const f of changedFiles) lines.push(`- \`${f}\``);
  }
  if (targets.length) {
    lines.push(`\n**${dryRun ? "Would deploy" : "Deployed"}:**`);
    lines.push("| Stack | Changed file(s) |");
    lines.push("|---|---|");
    const sanitize = (s: string) => s.replace(/[\r\n]+/g, " ").replace(/\|/g, "\\|");
    const deployedSet = new Set(deployed);
    const rows = dryRun ? targets : targets.filter((t) => deployedSet.has(t.name));
    for (const t of rows) {
      lines.push(`| ${sanitize(t.name)} | ${driftMode ? "_(drift)_" : sanitize(t.changed.join(", "))} |`);
    }
  }
  if (skipped.length) lines.push(`\n**Skipped (excluded):** ${skipped.join(", ")}`);
  if (failed.length) {
    lines.push(`\n**Failed:**`);
    lines.push("| Stack | Error |");
    lines.push("|---|---|");
    const sanitize = (s: string) => s.replace(/[\r\n]+/g, " ").replace(/\|/g, "\\|");
    for (const f of failed) lines.push(`| ${sanitize(f.name)} | ${sanitize(f.error)} |`);
  }
  await appendFile(process.env.GITHUB_STEP_SUMMARY, lines.join("\n") + "\n", "utf8");
}

if (failed.length > 0) process.exit(1);

async function deploy(t: StackTarget): Promise<void> {
  const label = driftMode ? t.name : `${t.name}  [${t.changed.join(", ")}]`;
  if (dryRun) {
    console.log(`Would deploy ${label}`);
    return;
  }
  console.log(`Deploying ${label}`);
  try {
    const update = await komodo.execute_and_poll(
      "DeployStackIfChanged",
      { stack: t.name },
      { timeout_ms: DEPLOY_TIMEOUT_MS },
    );
    if (!update.success) {
      throw new Error(`Komodo update ${update._id?.$oid} failed`);
    }
    (update.no_op ? alreadyCurrent : deployed).push(t.name);
    console.log(`  -> ${t.name}: ${update.no_op ? "already current" : "deployed"}`);
  } catch (err) {
    const msg =
      err && typeof err === "object" && "result" in err
        ? JSON.stringify((err as { result?: unknown }).result)
        : err instanceof Error
          ? err.message
          : String(err);
    console.log(`  -> ${t.name}: FAILED: ${msg}`);
    failed.push({ name: t.name, error: msg });
  }
}

function normalizeRepoPath(runDir: string, file: string): string {
  const f = file.replace(/^\.\/+/, "").trim();
  if (!f) return "";
  if (!runDir) return f;
  if (f.startsWith("/")) return f.replace(/^\/+/, "");
  return `${runDir.replace(/\/+$/, "")}/${f}`;
}
