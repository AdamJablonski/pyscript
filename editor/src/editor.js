// Cider code editor: CodeMirror 6 configured for touch, bridged to Swift.
//
// Swift → JS: window.ciderEditor.{setDoc, replaceDoc, setFontSize, command, insert, focus, blur}
// JS → Swift: webkit.messageHandlers.editor.postMessage({type: "ready" | "change", ...})

import { basicSetup } from "codemirror";
import { EditorState, Compartment, Annotation } from "@codemirror/state";
import { EditorView, keymap } from "@codemirror/view";
import { indentWithTab, undo, redo, indentMore, indentLess, toggleComment, cursorCharLeft, cursorCharRight, cursorLineUp, cursorLineDown } from "@codemirror/commands";
import { openSearchPanel } from "@codemirror/search";
import { indentUnit } from "@codemirror/language";
import { html } from "@codemirror/lang-html";
import { css } from "@codemirror/lang-css";
import { javascript } from "@codemirror/lang-javascript";
import { python } from "@codemirror/lang-python";
import { json } from "@codemirror/lang-json";
import { markdown } from "@codemirror/lang-markdown";
import { oneDark } from "@codemirror/theme-one-dark";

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
      theme.of(themeFor(darkQuery.matches)),
      fontSize.of(fontTheme(currentFontSize)),
      readOnly.of(EditorState.readOnly.of(currentReadOnly)),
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

const KEYS = [
  { label: "⇥", title: "Indent", action: run(indentMore) },
  { label: "⇤", title: "Outdent", action: run(indentLess) },
  { label: "←", title: "Left", action: run(cursorCharLeft) },
  { label: "→", title: "Right", action: run(cursorCharRight) },
  { label: "↑", title: "Up", action: run(cursorLineUp) },
  { label: "↓", title: "Down", action: run(cursorLineDown) },
  ...["{", "}", "(", ")", "[", "]", "<", ">", "=", ";", ":", '"', "'", "`", "/", "\\", "|", "&", "!", "$", "#", "_", "-", "+", "*"].map(
    (c) => ({ label: c, title: c, action: insertText(c) }),
  ),
  { label: "//", title: "Toggle comment", action: run(toggleComment) },
  { label: "↶", title: "Undo", action: run(undo) },
  { label: "↷", title: "Redo", action: run(redo) },
  { label: "⌕", title: "Find", action: run(openSearchPanel) },
  { label: "⌄", title: "Hide keyboard", action: () => view.contentDOM.blur() },
];

const bar = document.getElementById("keybar");
for (const key of KEYS) {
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
  bar.appendChild(button);
}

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

const commands = {
  undo,
  redo,
  find: openSearchPanel,
  indent: indentMore,
  outdent: indentLess,
  comment: toggleComment,
};

window.ciderEditor = {
  /** Loads a new document (new file): resets history. */
  setDoc(text, fileName) {
    clearTimeout(changeTimer);
    changeTimer = null;
    view.setState(buildState(text, fileName));
    view.scrollDOM.scrollTop = 0;
  },
  /** Replaces the text of the current document (e.g. an applied AI edit), undoable. */
  replaceDoc(text) {
    const current = view.state.doc.toString();
    if (current === text) return;
    // Only replace the changed middle part so the cursor and undo stay sensible.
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
      annotations: fromHost.of(true),
      scrollIntoView: true,
    });
  },
  getDoc() {
    return view.state.doc.toString();
  },
  setFontSize(px) {
    currentFontSize = px;
    view.dispatch({ effects: fontSize.reconfigure(fontTheme(px)) });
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
