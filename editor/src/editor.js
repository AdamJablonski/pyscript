// Cider code editor: CodeMirror 6 configured for touch, bridged to Swift.
//
// Swift → JS: window.ciderEditor.{setDoc, replaceDoc, setFontSize, setProjectFiles, format, command, insert, focus, blur}
// JS → Swift: webkit.messageHandlers.editor.postMessage({type: "ready" | "change" | "formatError", ...})

import { basicSetup } from "codemirror";
import { EditorState, Compartment, Annotation } from "@codemirror/state";
import { EditorView, keymap } from "@codemirror/view";
import { indentWithTab, undo, redo, indentMore, indentLess, toggleComment, cursorCharLeft, cursorCharRight, cursorLineUp, cursorLineDown } from "@codemirror/commands";
import { openSearchPanel } from "@codemirror/search";
import { indentUnit, syntaxHighlighting, HighlightStyle } from "@codemirror/language";
import { tags } from "@lezer/highlight";
import { html } from "@codemirror/lang-html";
import { css } from "@codemirror/lang-css";
import { javascript } from "@codemirror/lang-javascript";
import { python } from "@codemirror/lang-python";
import { json } from "@codemirror/lang-json";
import { markdown } from "@codemirror/lang-markdown";
import { oneDark } from "@codemirror/theme-one-dark";
import { ciderCompletions, fileCompletions, setProjectFiles, pythonSnippets, htmlSnippets, snippetSource, keysFor, insertKey } from "./assist.js";

const post = (msg) => {
  try {
    window.webkit.messageHandlers.editor.postMessage(msg);
  } catch (_) {
    /* running outside Cider (e.g. in a desktop browser for debugging) */
  }
};

/** Marks transactions that came from Swift so they are not echoed back. */
const fromHost = Annotation.define();

export function languageFor(fileName = "") {
  const ext = fileName.split(".").pop().toLowerCase();
  switch (ext) {
    case "html":
    case "htm":
    case "svg":
    case "xml":
      return html();
    case "css":
      return css();
    case "js":
    case "mjs":
    case "cjs":
      return javascript();
    case "jsx":
      return javascript({ jsx: true });
    case "ts":
      return javascript({ typescript: true });
    case "tsx":
      return javascript({ typescript: true, jsx: true });
    case "py":
      return python();
    case "json":
    case "webmanifest":
      return json();
    case "md":
    case "markdown":
      return markdown();
    default:
      return [];
  }
}

const language = new Compartment();
const theme = new Compartment();
const fontSize = new Compartment();
const readOnly = new Compartment();
const focus = new Compartment();

const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");
const themeFor = (dark) => (dark ? oneDark : []);
const fontTheme = (px) =>
  EditorView.theme({
    "&": { fontSize: `${px}px` },
    ".cm-content": { fontFamily: "ui-monospace, Menlo, monospace" },
    ".cm-gutters": { fontFamily: "ui-monospace, Menlo, monospace" },
  });

let changeTimer = null;
const flushChange = () => {
  clearTimeout(changeTimer);
  changeTimer = null;
  post({ type: "change", text: view.state.doc.toString() });
};

let currentFontSize = 14;
let currentReadOnly = false;
let currentFileName = "";
let currentFocus = false;

const isProse = (fileName) => /\.(md|markdown|txt)$/i.test(fileName);

/** Larger Markdown headings and softer markup for writing. */
const proseHighlight = HighlightStyle.define([
  { tag: tags.heading1, fontSize: "1.6em", fontWeight: "700" },
  { tag: tags.heading2, fontSize: "1.35em", fontWeight: "700" },
  { tag: tags.heading3, fontSize: "1.15em", fontWeight: "600" },
  { tag: [tags.heading4, tags.heading5, tags.heading6], fontWeight: "600" },
  { tag: tags.strong, fontWeight: "700" },
  { tag: tags.emphasis, fontStyle: "italic" },
  { tag: tags.strikethrough, textDecoration: "line-through" },
  { tag: tags.link, textDecoration: "underline" },
  { tag: [tags.processingInstruction, tags.meta, tags.contentSeparator], opacity: "0.45" },
  { tag: tags.monospace, fontFamily: "ui-monospace, Menlo, monospace" },
]);

/** Distraction-free writing: no gutters or line highlight, a centred column, and the cursor kept
 *  away from the screen edges. Prose files (Markdown, text) also get a reading font. */
function focusExtensions(on, fileName) {
  if (!on) return [];
  const prose = isProse(fileName);
  return [
    EditorView.theme({
      // "&.cm-editor" raises specificity above the font-size theme's .cm-content rule.
      "&.cm-editor .cm-gutters": { display: "none" },
      "&.cm-editor .cm-activeLine": { backgroundColor: "transparent" },
      "&.cm-editor .cm-content": {
        maxWidth: "38em",
        margin: "0 auto",
        padding: "max(56px, env(safe-area-inset-top)) 22px 45vh",
        lineHeight: prose ? "1.65" : "1.5",
        ...(prose ? { fontFamily: "ui-serif, 'New York', Georgia, serif" } : {}),
      },
      "&.cm-editor .cm-line": { padding: "0" },
      "&.cm-focused .cm-matchingBracket": { backgroundColor: "transparent" },
    }),
    prose ? syntaxHighlighting(proseHighlight) : [],
    EditorView.scrollMargins.of((view) => ({ top: 80, bottom: Math.round(view.scrollDOM.clientHeight * 0.35) })),
  ];
}

/** Completion sources for a file, on top of the language's own (keywords, local names, HTML tags). */
function completionsFor(fileName) {
  const sources = [{ autocomplete: ciderCompletions }, { autocomplete: fileCompletions }];
  const ext = fileName.split(".").pop().toLowerCase();
  if (ext === "py") sources.push({ autocomplete: snippetSource(pythonSnippets) });
  if (ext === "html" || ext === "htm") sources.push({ autocomplete: snippetSource(htmlSnippets) });
  return EditorState.languageData.of(() => sources);
}

const buildState = (doc, fileName) =>
  EditorState.create({
    doc,
    extensions: [
      basicSetup,
      keymap.of([indentWithTab]),
      indentUnit.of("  "),
      EditorView.lineWrapping,
      EditorState.tabSize.of(2),
      language.of(languageFor(fileName)),
      completionsFor(fileName),
      theme.of(themeFor(darkQuery.matches)),
      fontSize.of(fontTheme(currentFontSize)),
      readOnly.of(EditorState.readOnly.of(currentReadOnly)),
      focus.of(focusExtensions(currentFocus, fileName)),
      EditorView.contentAttributes.of({
        autocapitalize: "off",
        autocorrect: "off",
        spellcheck: "false",
      }),
      EditorView.updateListener.of((update) => {
        if (!update.docChanged) return;
        if (update.transactions.some((tr) => tr.annotation(fromHost))) return;
        clearTimeout(changeTimer);
        changeTimer = setTimeout(flushChange, 150);
      }),
      EditorView.domEventHandlers({
        blur: () => {
          if (changeTimer) flushChange();
        },
      }),
    ],
  });

const view = new EditorView({
  parent: document.getElementById("editor"),
  state: buildState("", ""),
});

darkQuery.addEventListener("change", (e) => {
  view.dispatch({ effects: theme.reconfigure(themeFor(e.matches)) });
});

// ---------- Extra key row above the software keyboard ----------

const run = (command) => () => command(view);
const insertText = (text) => () => {
  const { from, to } = view.state.selection.main;
  view.dispatch({
    changes: { from, to, insert: text },
    selection: { anchor: from + text.length },
    scrollIntoView: true,
  });
};

const keyButton = (key) => {
  const button = document.createElement("button");
  button.type = "button";
  button.textContent = key.label;
  button.title = key.title;
  button.setAttribute("aria-label", key.title);
  // Keep focus (and the keyboard) in the editor.
  button.addEventListener("pointerdown", (e) => e.preventDefault());
  button.addEventListener("mousedown", (e) => e.preventDefault());
  button.addEventListener("click", (e) => {
    e.preventDefault();
    key.action();
    view.focus();
  });
  return button;
};

/** The key row: navigation, keys for the file's language (pairs wrap the selection), then tools. */
function keysForFile(fileName) {
  return [
    { label: "⇥", title: "Indent", action: run(indentMore) },
    { label: "⇤", title: "Outdent", action: run(indentLess) },
    { label: "←", title: "Left", action: run(cursorCharLeft) },
    { label: "→", title: "Right", action: run(cursorCharRight) },
    { label: "↑", title: "Up", action: run(cursorLineUp) },
    { label: "↓", title: "Down", action: run(cursorLineDown) },
    ...keysFor(fileName).map((k) => ({ label: k, title: k, action: () => insertKey(view, k) })),
    { label: "//", title: "Toggle comment", action: run(toggleComment) },
    { label: "✦", title: "Format", action: () => window.ciderEditor.format() },
    { label: "↶", title: "Undo", action: run(undo) },
    { label: "↷", title: "Redo", action: run(redo) },
    { label: "⌕", title: "Find", action: run(openSearchPanel) },
    { label: "⌄", title: "Hide keyboard", action: () => view.contentDOM.blur() },
  ];
}

const bar = document.getElementById("keybar");
const buildBar = (fileName) => {
  bar.replaceChildren(...keysForFile(fileName).map(keyButton));
  bar.scrollLeft = 0;
};
buildBar("");

const vv = window.visualViewport;
const placeBar = () => {
  const keyboardUp = vv && window.innerHeight - vv.height > 120 && view.hasFocus;
  bar.hidden = !keyboardUp;
  if (keyboardUp) {
    bar.style.top = `${vv.offsetTop + vv.height - bar.offsetHeight}px`;
    document.body.style.paddingBottom = `${bar.offsetHeight}px`;
  } else {
    document.body.style.paddingBottom = "0";
  }
};
if (vv) {
  vv.addEventListener("resize", placeBar);
  vv.addEventListener("scroll", placeBar);
}
view.contentDOM.addEventListener("focus", () => setTimeout(placeBar, 50));
view.contentDOM.addEventListener("blur", () => setTimeout(placeBar, 50));

// ---------- API for Swift ----------

/** Replaces only the changed middle part so the cursor and undo stay sensible. */
function replaceRange(current, text, host) {
  let start = 0;
  while (start < current.length && start < text.length && current[start] === text[start]) start++;
  let endA = current.length;
  let endB = text.length;
  while (endA > start && endB > start && current[endA - 1] === text[endB - 1]) {
    endA--;
    endB--;
  }
  view.dispatch({
    changes: { from: start, to: endA, insert: text.slice(start, endB) },
    annotations: host ? fromHost.of(true) : [],
    scrollIntoView: true,
    userEvent: host ? undefined : "input.format",
  });
}

let formatterPromise = null;
/** Loads format.js (Prettier) on first use. */
function loadFormatter() {
  if (window.ciderFormat) return Promise.resolve(window.ciderFormat);
  formatterPromise ??= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "format.js";
    script.onload = () => (window.ciderFormat ? resolve(window.ciderFormat) : reject(new Error("Formatter didn't load.")));
    script.onerror = () => {
      formatterPromise = null;
      reject(new Error("Formatter didn't load."));
    };
    document.head.appendChild(script);
  });
  return formatterPromise;
}

const commands = {
  undo,
  redo,
  find: openSearchPanel,
  format: () => window.ciderEditor.format(),
  indent: indentMore,
  outdent: indentLess,
  comment: toggleComment,
};

window.ciderEditor = {
  /** Loads a new document (new file): resets history. */
  setDoc(text, fileName) {
    clearTimeout(changeTimer);
    changeTimer = null;
    currentFileName = fileName || "";
    view.setState(buildState(text, currentFileName));
    view.scrollDOM.scrollTop = 0;
    buildBar(currentFileName);
  },
  /** Project file paths, offered as completions inside strings. */
  setProjectFiles(files) {
    setProjectFiles(files);
  },
  /** Formats the document (Prettier; Python is tidied). Resolves to true if it changed. */
  async format() {
    try {
      const before = view.state.doc.toString();
      const formatter = await loadFormatter();
      const after = await formatter(before, currentFileName);
      if (view.state.doc.toString() !== before) return false; // edited meanwhile
      if (after === before) return false;
      replaceRange(before, after, false);
      return true;
    } catch (error) {
      const message = String((error && error.message) || error).split("\n")[0];
      post({ type: "formatError", message });
      return false;
    }
  },
  /** Replaces the text of the current document (e.g. an applied AI edit), undoable. */
  replaceDoc(text) {
    const current = view.state.doc.toString();
    if (current === text) return;
    replaceRange(current, text, true);
  },
  getDoc() {
    return view.state.doc.toString();
  },
  setFontSize(px) {
    currentFontSize = px;
    view.dispatch({ effects: fontSize.reconfigure(fontTheme(px)) });
  },
  /** Distraction-free mode (see focusExtensions). */
  setFocus(flag) {
    currentFocus = !!flag;
    view.dispatch({ effects: focus.reconfigure(focusExtensions(currentFocus, currentFileName)) });
    document.body.classList.toggle("focus", currentFocus);
  },
  setReadOnly(flag) {
    currentReadOnly = !!flag;
    view.dispatch({ effects: readOnly.reconfigure(EditorState.readOnly.of(!!flag)) });
  },
  command(name) {
    const cmd = commands[name];
    if (cmd) cmd(view);
  },
  insert(text) {
    insertText(text)();
  },
  focus() {
    view.focus();
  },
  blur() {
    view.contentDOM.blur();
  },
  /** Moves the cursor to a 1-based line (used to jump to errors). */
  goToLine(line) {
    const n = Math.max(1, Math.min(view.state.doc.lines, line | 0));
    const pos = view.state.doc.line(n).from;
    view.dispatch({ selection: { anchor: pos }, scrollIntoView: true });
    view.focus();
  },
};

post({ type: "ready" });
