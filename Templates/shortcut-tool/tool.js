// Text transformations that work both in the page and as a Shortcuts action.
// From Shortcuts, start the input with "mode:" to pick an action, e.g. "slug: My Post Title".
export const actions = {
  "clean-list": {
    title: "Clean up a list",
    run: (text) => text.split("\n").map((l) => l.replace(/^[\s*•\-–\d.)]+/, "").trim()).filter(Boolean).map((l) => `• ${l}`).join("\n"),
  },
  "title-case": {
    title: "Title Case",
    run: (text) => text.toLowerCase().replace(/\b(\p{L})/gu, (c) => c.toUpperCase()),
  },
  slug: {
    title: "URL slug",
    run: (text) => text.normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, ""),
  },
  sort: {
    title: "Sort lines",
    run: (text) => text.split("\n").map((l) => l.trim()).filter(Boolean).sort((a, b) => a.localeCompare(b)).join("\n"),
  },
  stats: {
    title: "Count words",
    run: (text) => {
      const words = text.trim() ? text.trim().split(/\s+/).length : 0;
      const minutes = Math.max(1, Math.round(words / 230));
      return `${words} words, ${text.length} characters, ${text.split("\n").length} lines, about ${minutes} min to read`;
    },
  },
};

/** "slug: Hello" → ["slug", "Hello"]; anything else uses the default action. */
export function parse(input, fallback = "clean-list") {
  const match = /^([a-z-]+):\s*([\s\S]*)$/.exec(input.trim());
  if (match && actions[match[1]]) return [match[1], match[2]];
  return [fallback, input];
}

const cider = window.cider;
const mode = document.querySelector("#mode");
const input = document.querySelector("#input");
const output = document.querySelector("#output");

for (const [id, action] of Object.entries(actions)) mode.add(new Option(action.title, id));
mode.value = localStorage.getItem("mode") || "clean-list";

function update() {
  output.value = actions[mode.value].run(input.value);
  localStorage.setItem("mode", mode.value);
}
mode.addEventListener("change", update);
input.addEventListener("input", update);
update();

document.querySelector("#copy").addEventListener("click", async () => {
  if (cider) await cider.clipboard.write(output.value);
  else await navigator.clipboard.writeText(output.value);
  cider?.haptic("success");
});
document.querySelector("#share").addEventListener("click", () => cider?.share(output.value));

// Running from Shortcuts: take the input, return the result.
cider?.shortcut.input().then((value) => {
  if (value === null) return; // opened normally
  const [id, text] = parse(value, mode.value);
  cider.shortcut.output(actions[id].run(text));
});
