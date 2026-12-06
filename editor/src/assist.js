// Completions and snippets for Cider projects: the window.cider API, project file names in
// strings, and Python / HTML snippets.

import { snippetCompletion } from "@codemirror/autocomplete";

/** window.cider, as [signature, description] or nested namespaces. Kept in sync with cider-bridge.js. */
export const CIDER_API = {
  haptic: ['haptic("${medium}")', "Vibrate: light, medium, heavy, success, warning or error."],
  files: {
    read: ['read("${path}")', "await → text of a project file."],
    write: ['write("${path}", ${text})', "await → writes a project file (folders are created)."],
    list: ["list()", "await → all project file paths."],
  },
  clipboard: {
    read: ["read()", "await → the clipboard text."],
    write: ["write(${text})", "await → copies text."],
  },
  share: ["share(${text})", "await → shows the share sheet (text, or {text, url})."],
  notify: ['notify("${title}", "${body}", ${seconds})', "await → local notification after seconds."],
  location: ["location()", "await → {latitude, longitude, accuracy, altitude}."],
  runShortcut: ['runShortcut("${name}", ${input})', "await → runs a shortcut and returns its text output."],
  shortcut: {
    input: ["input()", "await → the Shortcuts action's input (\"\" if none), or null when not run from Shortcuts."],
    output: ["output(${value})", "Returns a value to the Shortcuts action."],
  },
  python: ["python()", "await → the Pyodide instance (loads Python once)."],
  runPython: ["runPython(${code})", "await → runs Python code and returns the last value."],
  pip: ['pip("${package}")', "await → installs Python packages (Pyodide builds or PyPI)."],
  platform: ["platform", '"ios"'],
};

function apiEntries(node) {
  return Object.entries(node).map(([name, value]) => {
    if (!Array.isArray(value)) {
      return { label: name, type: "namespace", detail: "cider." + name, info: "Namespace" };
    }
    const [signature, info] = value;
    const isFunction = signature.includes("(");
    const option = { label: name, type: isFunction ? "function" : "property", detail: signature.replace(/\$\{([^}]*)\}/g, "$1"), info };
    return isFunction ? snippetCompletion(signature, option) : option;
  });
}

/** Completes `cider.` / `cider.files.` etc. */
export function ciderCompletions(context) {
  const word = context.matchBefore(/\bcider(?:\.[A-Za-z_]*)+$/);
  if (!word) return null;
  const parts = word.text.split(".").slice(1);
  const typed = parts.pop();
  let node = CIDER_API;
  for (const part of parts) {
    node = node[part];
    if (!node || Array.isArray(node)) return null;
  }
  return { from: word.to - typed.length, options: apiEntries(node), validFor: /^[A-Za-z_]*$/ };
}

let projectFiles = [];
export function setProjectFiles(files) {
  projectFiles = Array.isArray(files) ? files.filter((f) => typeof f === "string") : [];
}

/** Completes project file paths inside quotes: src="…", fetch("…"), open("…"), import "./…". */
export function fileCompletions(context) {
  const match = context.matchBefore(/["'`](?:\.\/)?[\w\-./]*$/);
  if (!match || projectFiles.length === 0) return null;
  const quote = 1;
  const prefixDotSlash = match.text.slice(quote).startsWith("./") ? 2 : 0;
  // Only offer files when the string starts like a path, or completion was requested explicitly.
  if (match.text.length <= quote && !context.explicit) {
    const before = context.state.sliceDoc(Math.max(0, match.from - 12), match.from);
    if (!/(src=|href=|fetch\(|open\(|import |from |url\()\s*$/.test(before)) return null;
  }
  return {
    from: match.from + quote + prefixDotSlash,
    options: projectFiles.map((path) => ({ label: path, type: "text", detail: "project file", boost: path.includes("/") ? -1 : 0 })),
    validFor: /^[\w\-./]*$/,
  };
}

export const pythonSnippets = [
  snippetCompletion("def ${name}(${args}):\n\t${pass}", { label: "def", detail: "function", type: "keyword" }),
  snippetCompletion("async def ${name}(${args}):\n\t${pass}", { label: "async def", detail: "async function", type: "keyword" }),
  snippetCompletion("class ${Name}:\n\tdef __init__(self${, args}):\n\t\t${pass}", { label: "class", detail: "class", type: "keyword" }),
  snippetCompletion("for ${item} in ${items}:\n\t${pass}", { label: "for", detail: "loop", type: "keyword" }),
  snippetCompletion("if ${condition}:\n\t${pass}", { label: "if", detail: "block", type: "keyword" }),
  snippetCompletion("with open(\"${file}\") as f:\n\t${data} = f.read()", { label: "with open", detail: "read a file", type: "keyword" }),
  snippetCompletion("from js import document, cider", { label: "from js import", detail: "page and Cider APIs", type: "keyword" }),
  snippetCompletion("from pyodide.ffi import create_proxy", { label: "create_proxy", detail: "event handlers", type: "keyword" }),
  snippetCompletion(
    'from pyodide.http import pyfetch\nresponse = await pyfetch("${data.csv}")\n${text} = await response.string()',
    { label: "pyfetch", detail: "load a project file", type: "keyword" },
  ),
  snippetCompletion(
    'def ${on_click}(event):\n\t${pass}\n\ndocument.querySelector("${#button}").addEventListener("click", create_proxy(${on_click}))',
    { label: "on click", detail: "button handler", type: "keyword" },
  ),
];

export const htmlSnippets = [
  snippetCompletion(
    '<!doctype html>\n<html lang="en">\n<head>\n\t<meta charset="utf-8">\n\t<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">\n\t<title>${App}</title>\n\t<link rel="stylesheet" href="style.css">\n</head>\n<body>\n\t${}\n\t<script src="app.js" type="module"></script>\n</body>\n</html>',
    { label: "!", detail: "HTML page", type: "keyword" },
  ),
  snippetCompletion('<script type="text/python" src="${main.py}"></script>', { label: "python script", detail: "<script type=text/python>", type: "keyword" }),
];

export function snippetSource(snippets) {
  return (context) => {
    const word = context.matchBefore(/[!\w ]*$/);
    if (!word) return null;
    const text = word.text.trimStart();
    if (!text && !context.explicit) return null;
    return { from: word.to - text.length, options: snippets, validFor: /^[!\w ]*$/ };
  };
}

// ---------- Key row per language ----------

const PAIRS = {
  "()": ["(", ")"], "[]": ["[", "]"], "{}": ["{", "}"], '""': ['"', '"'], "''": ["'", "'"], "``": ["`", "`"], "<>": ["<", ">"],
  // Markdown: bold, italic (the "__" key inserts _…_), link.
  "**": ["**", "**"], "__": ["_", "_"], "[]()": ["[", "]()"],
};

export function keysFor(fileName = "") {
  const ext = fileName.split(".").pop().toLowerCase();
  switch (ext) {
    case "py":
      return ["()", "[]", "{}", ":", "=", '""', "'", "#", ".", ",", "_", "*", "+", "-", "/", "<", ">", "self", "f\"\""];
    case "html":
    case "htm":
    case "svg":
    case "xml":
      return ["<>", "</", "=", '""', "/", "!", "-", "{}", "()", ";", ":", "'", "#", "."];
    case "css":
      return ["{}", ":", ";", "#", ".", "-", "()", "%", '""', ",", "*", ">"];
    case "md":
    case "markdown":
    case "txt":
      return ["#", "- ", "- [ ] ", "**", "__", "``", "> ", "[]()", "1. ", "---", ":", "!", "?"];
    case "json":
    case "webmanifest":
      return ['""', ":", ",", "{}", "[]", "true", "false", "null"];
    default:
      return ["()", "{}", "[]", "=>", ";", ":", '""', "'", "``", "=", ".", ",", "!", "&", "|", "+", "-", "*", "/", "<", ">", "$", "_"];
  }
}

/** Inserts a key: pairs wrap the selection (or place the cursor between them). */
export function insertKey(view, key) {
  const { from, to } = view.state.selection.main;
  const pair = PAIRS[key];
  if (pair) {
    const selected = view.state.sliceDoc(from, to);
    view.dispatch({
      changes: { from, to, insert: pair[0] + selected + pair[1] },
      selection: selected ? { anchor: from + 1, head: from + 1 + selected.length } : { anchor: from + 1 },
      scrollIntoView: true,
      userEvent: "input",
    });
    return;
  }
  const text = key === 'f""' ? 'f""' : key;
  const cursor = key === 'f""' ? from + 2 : from + text.length;
  view.dispatch({ changes: { from, to, insert: text }, selection: { anchor: cursor }, scrollIntoView: true, userEvent: "input" });
}
