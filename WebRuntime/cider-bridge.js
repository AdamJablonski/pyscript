// Injected into every running Cider app at document start.
// Forwards console output and errors to Cider, defines `window.cider`, and runs
// <script type="text/python"> / <script type="py"> blocks with Pyodide.
(() => {
  if (window.cider) return;

  const handlers = (window.webkit && window.webkit.messageHandlers) || {};
  const post = (msg) => {
    try {
      handlers.cider.postMessage(msg);
    } catch (_) {
      /* not running inside Cider */
    }
  };
  const call = (op, args = {}) => {
    if (!handlers.ciderAsync) return Promise.reject(new Error("cider APIs are only available inside Cider"));
    return handlers.ciderAsync.postMessage({ op, ...args });
  };

  const format = (value) => {
    if (value instanceof Error) return value.stack ? `${value.message}\n${value.stack}` : String(value);
    if (typeof value === "string") return value;
    if (value === undefined) return "undefined";
    if (typeof value === "function") return `[Function ${value.name || "anonymous"}]`;
    if (typeof Element !== "undefined" && value instanceof Element) return `<${value.tagName.toLowerCase()}>`;
    try {
      return JSON.stringify(value, null, 2);
    } catch (_) {
      return String(value);
    }
  };

  for (const level of ["log", "info", "warn", "error", "debug"]) {
    const original = console[level] ? console[level].bind(console) : () => {};
    console[level] = (...args) => {
      post({ type: "console", level, message: args.map(format).join(" ") });
      original(...args);
    };
  }

  window.addEventListener(
    "error",
    (event) => {
      // Resource load errors (img/script 404) have no message; report the element instead.
      if (!event.message && event.target && event.target !== window) {
        const t = event.target;
        post({ type: "error", message: `Failed to load ${t.tagName.toLowerCase()}: ${t.src || t.href || ""}` });
        return;
      }
      post({
        type: "error",
        message: event.message || "Unknown error",
        source: event.filename || "",
        line: event.lineno || 0,
        column: event.colno || 0,
        stack: event.error && event.error.stack ? String(event.error.stack) : null,
      });
    },
    true,
  );

  window.addEventListener("unhandledrejection", (event) => {
    const reason = event.reason;
    post({
      type: "error",
      message: `Unhandled promise rejection: ${format(reason)}`,
      stack: reason && reason.stack ? String(reason.stack) : null,
    });
  });

  // ---------- Python (Pyodide) ----------

  const PYODIDE_URL = window.__CIDER_PYODIDE_URL__ || "/__cider/runtime/pyodide/";
  let pyodidePromise = null;

  /** Reports a Python exception with the file/line of the innermost user frame. */
  const reportPythonError = (err, fallbackFile) => {
    const text = String((err && err.message) || err);
    const frames = [...text.matchAll(/File "([^"]+)", line (\d+)/g)].filter((m) => !m[1].startsWith("/lib/") && !m[1].startsWith("<frozen"));
    const last = frames[frames.length - 1];
    const lines = text.trim().split("\n");
    post({
      type: "error",
      message: lines[lines.length - 1] || text,
      source: last ? last[1].replace(/^\/home\/pyodide\//, "") : fallbackFile || "",
      line: last ? Number(last[2]) : 0,
      column: 0,
      stack: text,
    });
  };

  const loadScript = (src) =>
    new Promise((resolve, reject) => {
      const s = document.createElement("script");
      s.src = src;
      s.onload = resolve;
      s.onerror = () => reject(new Error(`Could not load ${src}. Is the Python runtime downloaded? (Settings → Python)`));
      document.head.appendChild(s);
    });

  /** Loads Pyodide once. Options: {packages: ["numpy", ...]} */
  const python = async (options = {}) => {
    if (!pyodidePromise) {
      pyodidePromise = (async () => {
        post({ type: "console", level: "info", message: "Starting Python…" });
        if (!window.loadPyodide) await loadScript(PYODIDE_URL + "pyodide.js");
        const py = await window.loadPyodide({
          indexURL: PYODIDE_URL,
          stdout: (line) => post({ type: "console", level: "log", message: line }),
          stderr: (line) => post({ type: "console", level: "warn", message: line }),
        });
        return py;
      })();
    }
    const py = await pyodidePromise;
    if (options.packages && options.packages.length) await py.loadPackage(options.packages);
    return py;
  };

  /** Runs Python source, loading imported packages first. Returns the last expression's value. */
  const runPython = async (code, { filename = "<cider>", globals } = {}) => {
    const py = await python();
    try {
      await py.loadPackagesFromImports(code);
      return await py.runPythonAsync(code, { filename, globals });
    } catch (err) {
      reportPythonError(err, filename);
      throw err;
    }
  };

  const runPythonScripts = async () => {
    const scripts = [...document.querySelectorAll('script[type="text/python"], script[type="py"], script[type="mpy"]')];
    for (const script of scripts) {
      const src = script.getAttribute("src");
      let code = script.textContent;
      let filename = "<inline>";
      if (src) {
        const res = await fetch(src);
        if (!res.ok) {
          post({ type: "error", message: `Could not load Python file ${src} (${res.status})` });
          continue;
        }
        code = await res.text();
        filename = src.replace(/^\.?\//, "");
      }
      try {
        await runPython(code, { filename });
      } catch (_) {
        /* reported */
      }
    }
  };

  document.addEventListener("DOMContentLoaded", () => {
    if (document.querySelector('script[type="text/python"], script[type="py"], script[type="mpy"]')) {
      runPythonScripts();
    }
  });

  // ---------- Public API ----------

  window.cider = Object.freeze({
    version: "0.2.0",
    platform: "ios",
    /** Vibrate. style: light | medium | heavy | success | warning | error */
    haptic(style = "medium") {
      post({ type: "haptic", style: String(style) });
    },
    python,
    runPython,
    files: Object.freeze({
      read: (path) => call("files.read", { path }),
      write: (path, text) => call("files.write", { path, text: String(text) }),
      list: () => call("files.list"),
    }),
    clipboard: Object.freeze({
      read: () => call("clipboard.read"),
      write: (text) => call("clipboard.write", { text: String(text) }),
    }),
    /** Share sheet. {text, url, file} */
    share: (options) => call("share", typeof options === "string" ? { text: options } : options || {}),
    /** Local notification after `seconds`. */
    notify: (title, body = "", seconds = 1) => call("notify", { title: String(title), body: String(body), seconds }),
    /** One-shot location: {latitude, longitude, accuracy, altitude} */
    location: () => call("location"),
    /** Runs a shortcut from the Shortcuts app and returns its text output. */
    runShortcut: (name, input) => call("runShortcut", { name: String(name), input: input == null ? null : String(input) }),
    /** Input and output when the app runs from a Shortcuts action. */
    shortcut: Object.freeze({
      input: () => call("shortcut.input"),
      output: (value) =>
        call("shortcut.output", { value: typeof value === "string" ? value : JSON.stringify(value) }),
    }),
  });
})();
