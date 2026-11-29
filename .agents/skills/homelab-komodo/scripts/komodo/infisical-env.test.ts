import { expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const hook = fileURLToPath(new URL("./infisical-env.sh", import.meta.url));
const secret = (secretKey: string, secretValue: string) => ({ secretKey, secretValue });

function runHook(folderResponse: object | null, rootResponse: object) {
  const temporary = mkdtempSync(join(tmpdir(), "komodo-infisical-"));
  const workspace = join(temporary, "example-stack");
  try {
    mkdirSync(workspace);
    const dotenv = join(workspace, ".env");
    writeFileSync(dotenv, "OLD=unchanged\n");
    writeFileSync(join(temporary, "curl"), String.raw`#!/usr/bin/env bash
case " $* " in
  *"/api/v1/auth/universal-auth/login "*) cat >/dev/null; printf '{"accessToken":"fixture-token"}' ;;
  *" secretPath=/ "*) cat >/dev/null; printf '%s' "$ROOT_RESPONSE" ;;
  *" secretPath=/example-stack "*) cat >/dev/null; test -n "$FOLDER_RESPONSE" && printf '%s' "$FOLDER_RESPONSE" ;;
  *) exit 1 ;;
esac
`, { mode: 0o700 });
    const result = spawnSync("bash", [hook], {
      cwd: workspace,
      env: {
        ...process.env,
        KOMODO_STACK_NAME: "",
        PATH: temporary + ":" + process.env.PATH,
        ROOT_RESPONSE: JSON.stringify(rootResponse),
        FOLDER_RESPONSE: folderResponse ? JSON.stringify(folderResponse) : "",
      },
      encoding: "utf8",
    });
    return {
      result,
      contents: readFileSync(dotenv, "utf8"),
      mode: statSync(dotenv).mode & 0o777,
      files: readdirSync(workspace),
    };
  } finally {
    rmSync(temporary, { recursive: true, force: true });
  }
}

test("stack values override shared values and local secrets override imports", () => {
  const literal = "line one\n $HOME # \"quote\" \\backslash";
  const { result, contents, mode, files } = runHook(
    {
      imports: [{ secrets: [secret("OVERRIDE", "import"), secret("IMPORTED", "present")] }],
      secrets: [secret("OVERRIDE", literal)],
    },
    { secrets: [secret("OVERRIDE", "root"), secret("SHARED", "value")] },
  );
  expect(result.status).toBe(0);
  expect(contents).toContain('IMPORTED="present"\n');
  expect(contents).toContain('SHARED="value"\n');
  expect(contents).toContain("OVERRIDE=" + JSON.stringify(literal.replace("$HOME", () => "$$HOME")) + "\n");
  expect(contents.match(/OVERRIDE=/g)).toHaveLength(1);
  expect(mode).toBe(0o600);
  expect(files).toEqual([".env"]);
});

test("an unavailable, empty, or unreadable export leaves the previous .env intact", () => {
  for (const invalid of [
    null,
    { secrets: [] },
    { secrets: [{ ...secret("SECRET", "hidden"), secretValueHidden: true }] },
  ]) {
    const { result, contents, files } = runHook(invalid, { secrets: [] });
    expect(result.status).toBe(1);
    expect(contents).toBe("OLD=unchanged\n");
    expect(files).toEqual([".env"]);
  }
});
