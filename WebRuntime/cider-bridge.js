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

  const info = (message) => post({ type: "console", level: "info", message });
  // Pyodide reports "Loading numpy, pandas" / "Loaded numpy, pandas"; show the first, skip the rest.
  const packageMessage = (msg) => {
    if (/^Loading /.test(msg)) info(msg.replace(/^Loading /, "Loading Python packages: ") + "…");
    else if (/error|fail/i.test(msg)) post({ type: "console", level: "warn", message: msg });
  };

  /** Loads Pyodide once. Options: {packages: ["numpy", ...]} */
  const python = async (options = {}) => {
    if (!pyodidePromise) {
      pyodidePromise = (async () => {
        info("Starting Python…");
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
    if (options.packages && options.packages.length) {
      await py.loadPackage(options.packages, { messageCallback: packageMessage });
    }
    return py;
  };

  /** Installs packages: Pyodide's own builds when available, otherwise pure-Python wheels from PyPI. */
  const pip = async (...names) => {
    const list = names.flat().map((n) => String(n).trim()).filter(Boolean);
    if (!list.length) return;
    const py = await python({ packages: ["micropip"] });
    info(`Installing ${list.join(", ")}…`);
    const micropip = py.pyimport("micropip");
    try {
      await micropip.install(list);
    } finally {
      micropip.destroy();
    }
  };

  // ---- Project modules: `import helpers` loads helpers.py from the project ----
  let stdlibNames = null;
  const written = new Set();
  const moduleNames = (code) => {
    const names = new Set();
    for (const m of code.matchAll(/^[ \t]*(?:from[ \t]+([\w.]+)[ \t]+import|import[ \t]+([^\n#]+))/gm)) {
      if (m[1]) {
        if (!m[1].startsWith(".")) names.add(m[1]);
      } else {
        for (const part of m[2].split(",")) {
          const name = part.trim().split(/\s+/)[0];
          if (/^[\w.]+$/.test(name)) names.add(name);
        }
      }
    }
    return [...names];
  };
  const fetchText = async (path) => {
    try {
      const res = await fetch(path);
      return res.ok ? await res.text() : null;
    } catch (_) {
      return null;
    }
  };
  /** Copies project .py files that the code imports into Python's working folder, recursively. */
  const syncProjectModules = async (py, code) => {
    if (!stdlibNames) stdlibNames = new Set(py.runPython("import sys; list(sys.stdlib_module_names)").toJs());
    for (const dotted of moduleNames(code)) {
      const parts = dotted.split(".");
      if (stdlibNames.has(parts[0]) || parts[0] === "js" || parts[0] === "pyodide" || parts[0] === "micropip") continue;
      // a.b.c → a/__init__.py, a/b/__init__.py, a/b/c.py (or a/b/c/__init__.py)
      for (let i = 1; i <= parts.length; i++) {
        const base = parts.slice(0, i).join("/");
        for (const path of [`${base}.py`, `${base}/__init__.py`]) {
          if (written.has(path)) continue;
          written.add(path);
          const text = await fetchText(path);
          if (text === null) continue;
          const dir = path.includes("/") ? path.slice(0, path.lastIndexOf("/")) : "";
          if (dir) py.FS.mkdirTree(dir);
          py.FS.writeFile(path, text);
          await syncProjectModules(py, text);
        }
      }
    }
  };

  /** Runs Python source, loading imported packages first. Returns the last expression's value. */
  const runPython = async (code, { filename = "<cider>", globals } = {}) => {
    const py = await python();
    try {
      await syncProjectModules(py, code);
      py.runPython("import importlib; importlib.invalidate_caches()");
      await py.loadPackagesFromImports(code, { messageCallback: packageMessage });
      return await py.runPythonAsync(code, { filename, globals });
    } catch (err) {
      reportPythonError(err, filename);
      throw err;
    }
  };

  /** requirements.txt next to index.html: one package per line (PyPI names; # comments allowed). */
  const installRequirements = async () => {
    const text = await fetchText("requirements.txt");
    if (!text) return;
    const names = text
      .split("\n")
      .map((line) => line.replace(/#.*/, "").trim())
      .filter((line) => line && !line.startsWith("-"));
    try {
      await pip(names);
    } catch (err) {
      reportPythonError(err, "requirements.txt");
    }
  };

  const runPythonScripts = async () => {
    const scripts = [...document.querySelectorAll('script[type="text/python"], script[type="py"], script[type="mpy"]')];
    await installRequirements();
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
    document.dispatchEvent(new CustomEvent("cider:python-ready"));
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
    /** Installs Python packages (Pyodide builds or pure-Python wheels from PyPI). */
    pip,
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
      /** The input text when run from a Shortcuts action ("" if none), otherwise null. */
      input: () => call("shortcut.input"),
      output: (value) =>
        call("shortcut.output", { value: typeof value === "string" ? value : JSON.stringify(value) }),
    }),
  });
})();
