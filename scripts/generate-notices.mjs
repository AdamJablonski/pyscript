// Regenerates the "npm packages" part of THIRD_PARTY_NOTICES.md from the
// production dependencies of the web bundles (editor/, git-bridge/, ...).
// Usage: node scripts/generate-notices.mjs   (run after `npm ci` in each folder)
import { readFileSync, writeFileSync, existsSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const bundles = ["editor", "git-bridge", "pyodide-loader"].filter((b) => existsSync(join(root, b, "package.json")));

const packages = new Map(); // name -> {version, license, text, bundles:Set}
function walk(bundle, dir, name) {
  const pkgDir = join(dir, "node_modules", name);
  const pj = join(pkgDir, "package.json");
  if (!existsSync(pj)) return;
  const pkg = JSON.parse(readFileSync(pj, "utf8"));
  const key = `${pkg.name}@${pkg.version}`;
  if (packages.has(key)) { packages.get(key).bundles.add(bundle); return; }
  const licenseFile = readdirSync(pkgDir).find((f) => /^(licen[cs]e|copying)(\.(md|txt))?$/i.test(f));
  packages.set(key, {
    name: pkg.name,
    version: pkg.version,
    license: typeof pkg.license === "string" ? pkg.license : pkg.license?.type ?? "see package",
    text: licenseFile ? readFileSync(join(pkgDir, licenseFile), "utf8").trim() : null,
    bundles: new Set([bundle]),
  });
  for (const dep of Object.keys(pkg.dependencies ?? {})) walk(bundle, dir, dep);
}

for (const bundle of bundles) {
  const dir = join(root, bundle);
  const pkg = JSON.parse(readFileSync(join(dir, "package.json"), "utf8"));
  for (const dep of Object.keys(pkg.dependencies ?? {})) walk(bundle, dir, dep);
}

const sorted = [...packages.values()].sort((a, b) => a.name.localeCompare(b.name));
let out = "| Package | Version | License | Used in |\n|---|---|---|---|\n";
for (const p of sorted) out += `| ${p.name} | ${p.version} | ${p.license} | ${[...p.bundles].join(", ")} |\n`;
out += "\n### npm license texts\n";
const seen = new Map();
for (const p of sorted) {
  if (!p.text) continue;
  const names = seen.get(p.text) ?? [];
  names.push(`${p.name}@${p.version}`);
  seen.set(p.text, names);
}
for (const [text, names] of seen) out += `\n#### ${names.join(", ")}\n\n\`\`\`\n${text}\n\`\`\`\n`;

const file = join(root, "THIRD_PARTY_NOTICES.md");
const doc = readFileSync(file, "utf8");
const start = "<!-- npm:start -->", end = "<!-- npm:end -->";
const updated = doc.replace(new RegExp(`${start}[\\s\\S]*${end}`), `${start}\n${out}${end}`);
writeFileSync(file, updated);
console.log(`${sorted.length} npm packages from ${bundles.join(", ")}`);
