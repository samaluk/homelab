import { createKomodoClient } from "../../.agents/skills/homelab-komodo/scripts/komodo/client.ts";

const [version, ...expectedServers] = process.argv.slice(2);
if (!version || expectedServers.length === 0) {
  throw new Error("Pass the expected version and at least one Komodo server");
}

const komodo = createKomodoClient();
const deadline = Date.now() + 180_000;
do {
  try {
    const core = await komodo.core_version();
    const servers = await komodo.read("ListServers", {});
    if (
      core === version &&
      expectedServers.every((name) =>
        servers.some((server) =>
          server.name === name && server.info.state === "Ok" && server.info.version === version
        )
      )
    ) {
      console.log("Komodo %s is healthy on %s", version, expectedServers.join(", "));
      process.exit(0);
    }
  } catch {}
  await Bun.sleep(5_000);
} while (Date.now() < deadline);

throw new Error("Core or the expected Periphery agents did not report the target release");
