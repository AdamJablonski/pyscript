// Injected into every running Cider app at document start.
// Forwards console output and errors to Cider, and defines `window.cider`.
(() => {
  if (window.cider) return;

  const post = (msg) => {
    try {
      window.webkit.messageHandlers.cider.postMessage(msg);
    } catch (_) {
      /* not running inside Cider */
    }
  };

  const format = (value) => {
    if (value instanceof Error) return value.stack ? `${value.message}\n${value.stack}` : String(value);
    if (typeof value === "string") return value;
    if (value === undefined) return "undefined";
    if (typeof value === "function") return `[Function ${value.name || "anonymous"}]`;
    if (value instanceof Element) return `<${value.tagName.toLowerCase()}>`;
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

  window.addEventListener("error", (event) => {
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
  }, true);

  window.addEventListener("unhandledrejection", (event) => {
    const reason = event.reason;
    post({
      type: "error",
      message: `Unhandled promise rejection: ${format(reason)}`,
      stack: reason && reason.stack ? String(reason.stack) : null,
    });
  });

  window.cider = Object.freeze({
    version: "0.1.0",
    platform: "ios",
    /** Vibrate. style: light | medium | heavy | success | warning | error */
    haptic(style = "medium") {
      post({ type: "haptic", style: String(style) });
    },
  });
})();
