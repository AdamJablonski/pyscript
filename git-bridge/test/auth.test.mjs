// Checks which hosts receive the Git token. Run: node git-bridge/test/auth.test.mjs (after npm ci)
import { build } from "esbuild";
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";

const entry = fileURLToPath(new URL("../src/git-bridge.js", import.meta.url));
const out = await build({ entryPoints: [entry], bundle: true, format: "esm", platform: "browser", write: false, logLevel: "error" });
globalThis.window = globalThis;
const { authFor } = await import("data:text/javascript;base64," + Buffer.from(out.outputFiles[0].text).toString("base64"));

const creds = { username: "x-access-token", password: "T" };
const github = authFor("T", "github.com");
assert.deepEqual(github("https://github.com/me/app.git"), creds);
assert.deepEqual(github("https://GitHub.com/me/app.git"), creds);
for (const url of ["https://gitlab.com/me/app.git", "https://github.com.evil.example/x", "https://evil.example/github.com", "not a url"]) {
  assert.equal(github(url), undefined, `token sent to ${url}`);
}
assert.deepEqual(authFor("T")("https://gitlab.com/x"), creds, "a pasted token works with any host");
assert.equal(authFor("", "github.com"), undefined, "no token, no credentials");
console.log("auth: ok");
