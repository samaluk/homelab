import { expect, test } from "bun:test";

type Outcome = "deployed" | "no_op" | "failed";
type FakeStack = { server: string; outcome?: Outcome; excluded?: boolean };

async function redeploy(stacks: Record<string, FakeStack>, changed: string[]) {
  const updates = new Map<string, { polls: number; name: string }>();
  const running = new Map<string, number>();
  const peak: Record<string, number> = {};
  const started: string[] = [];
  const runningAtStart: Record<string, number> = {};

  const answer = (type: string, params: Record<string, string> & { limit?: number }) => {
    if (type === "GetTag") return { _id: { $oid: "excluded" } };
    if (type === "ListFullStacks") {
      const { limit = 50 } = params;
      return Object.entries(stacks)
        .map(([name, stack]) => ({
          name,
          tags: stack.excluded ? ["excluded"] : [],
          config: { server_id: stack.server, swarm_id: "", run_directory: name },
        }))
        .slice(0, limit || undefined);
    }
    if (type === "DeployStackIfChanged") {
      const host = stacks[params.stack].server;
      const count = (running.get(host) ?? 0) + 1;
      running.set(host, count);
      peak[host] = Math.max(peak[host] ?? 0, count);
      started.push(params.stack);
      runningAtStart[params.stack] = [...running.values()].reduce((sum, n) => sum + n, 0) - 1;
      updates.set(params.stack, { polls: 0, name: params.stack });
      return { _id: { $oid: params.stack }, status: "InProgress", success: true };
    }
    if (type === "GetUpdate") {
      const update = updates.get(params.id)!;
      const { server: host, outcome = "deployed" } = stacks[update.name];
      update.polls += 1;
      if (update.polls < 2) return { _id: { $oid: params.id }, status: "InProgress", success: true };
      running.set(host, running.get(host)! - 1);
      return {
        _id: { $oid: params.id },
        status: "Complete",
        success: outcome !== "failed",
        no_op: outcome === "no_op",
      };
    }
    throw new Error(`Unexpected request ${type}`);
  };

  await using server = Bun.serve({
    port: 0,
    async fetch(request) {
      const body = await request.json();
      const variant = new URL(request.url).pathname.split("/")[2];
      return Response.json(answer(variant ?? body.type, variant ? body : body.params));
    },
  });

  const child = Bun.spawn([
    process.execPath,
    "--preload",
    `${import.meta.dir}/fast-polling.preload.ts`,
    `${import.meta.dir}/redeploy-modified-stacks.ts`,
  ], {
    env: {
      PATH: process.env.PATH,
      KOMODO_URL: server.url.origin,
      KOMODO_API_KEY: "test-key",
      KOMODO_API_SECRET: "test-secret",
      CHANGED_FILES: changed.map((name) => `${name}/compose.yaml`).join("\n"),
      DIFF_COMPUTED: "1",
    },
    stdout: "pipe",
    stderr: "pipe",
  });
  const [output, exitCode] = await Promise.all([new Response(child.stdout).text(), child.exited]);
  return { peak, started, runningAtStart, output, exitCode };
}

test.concurrent("a burst runs one deploy at a time on each server", async () => {
  const run = await redeploy(
    {
      plex: { server: "nas" },
      sonarr: { server: "nas" },
      radarr: { server: "nas" },
      forgejo: { server: "debian" },
      miniflux: { server: "debian" },
      immich: { server: "nas" },
      base: { server: "nas", excluded: true },
    },
    ["plex", "sonarr", "radarr", "forgejo", "miniflux", "base"],
  );

  expect(run.peak).toEqual({ nas: 1, debian: 1 });
  expect(run.started.toSorted()).toEqual(["forgejo", "miniflux", "plex", "radarr", "sonarr"]);
  expect(run.started.slice(0, 2).toSorted()).toEqual(["forgejo", "plex"]);
  expect(run.output).toContain("Summary: 5 deployed, 0 already current, 1 unchanged, 1 skipped, 0 failed");
  expect(run.exitCode).toBe(0);
}, 20_000);

test.concurrent("a failed deploy fails the run without blocking the next stack", async () => {
  const run = await redeploy(
    {
      plex: { server: "nas", outcome: "failed" },
      sonarr: { server: "nas" },
      radarr: { server: "nas", outcome: "no_op" },
    },
    ["plex", "sonarr", "radarr"],
  );

  expect(run.started).toEqual(["plex", "sonarr", "radarr"]);
  expect(run.output).toContain("Summary: 1 deployed, 1 already current, 0 unchanged, 0 skipped, 1 failed");
  expect(run.exitCode).toBe(1);
}, 20_000);

test.concurrent("Infisical and Traefik wait until every other deploy has finished", async () => {
  const run = await redeploy(
    {
      infisical: { server: "debian" },
      traefik: { server: "debian" },
      plex: { server: "nas" },
      sonarr: { server: "nas" },
    },
    ["infisical", "traefik", "plex", "sonarr"],
  );

  expect(run.started).toEqual(["plex", "sonarr", "infisical", "traefik"]);
  expect(run.runningAtStart).toEqual({ plex: 0, sonarr: 0, infisical: 0, traefik: 0 });
}, 20_000);

test.concurrent("a stack past Komodo's default page of 50 still deploys", async () => {
  const names = Array.from({ length: 51 }, (_, i) => `stack-${i}`);
  const run = await redeploy(
    Object.fromEntries(names.map((name) => [name, { server: "nas" }])),
    ["stack-50"],
  );

  expect(run.started).toEqual(["stack-50"]);
  expect(run.output).toContain("Summary: 1 deployed, 0 already current, 50 unchanged, 0 skipped, 0 failed");
}, 20_000);
