// Cider Git bridge: isomorphic-git running in a hidden WKWebView.
// - fs:   promise API forwarded to Swift ("gitfs" handler, scoped to one project folder)
// - http: requests forwarded to Swift ("githttp" handler, URLSession; no CORS)
// Swift calls window.ciderGit.<op>(args) with callAsyncJavaScript and gets JSON back.

import { Buffer } from "buffer";
globalThis.Buffer = globalThis.Buffer || Buffer;

import git from "isomorphic-git";

// ---------- transport ----------

const handler = (name) => {
  const h = globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers[name];
  if (!h) throw new Error(`Swift handler '${name}' is not available`);
  return h;
};

export const toBase64 = (bytes) => Buffer.from(bytes).toString("base64");
export const fromBase64 = (b64) => new Uint8Array(Buffer.from(b64, "base64"));

const fsError = (err) => {
  const e = new Error(err.message || err.code);
  e.code = err.code;
  return e;
};

async function fsCall(op, args) {
  const reply = await handler("gitfs").postMessage({ op, ...args });
  if (reply && reply.error) throw fsError(reply.error);
  return reply;
}

class Stats {
  constructor(s) {
    Object.assign(this, s);
    this.mtime = new Date(s.mtimeMs);
    this.ctime = new Date(s.ctimeMs);
  }
  isFile() {
    return this.type === "file";
  }
  isDirectory() {
    return this.type === "dir";
  }
  isSymbolicLink() {
    return this.type === "symlink";
  }
}

const encodingOf = (opts) => (typeof opts === "string" ? opts : opts && opts.encoding);

export const fs = {
  promises: {
    async readFile(path, opts) {
      const enc = encodingOf(opts);
      const r = await fsCall("readFile", { path });
      const bytes = fromBase64(r.data);
      return enc === "utf8" || enc === "utf-8" ? Buffer.from(bytes).toString("utf8") : Buffer.from(bytes);
    },
    async writeFile(path, data, opts) {
      const bytes = typeof data === "string" ? Buffer.from(data, "utf8") : data;
      const mode = opts && typeof opts === "object" ? opts.mode : undefined;
      await fsCall("writeFile", { path, data: toBase64(bytes), mode });
    },
    async unlink(path) {
      await fsCall("unlink", { path });
    },
    async readdir(path) {
      return (await fsCall("readdir", { path })).entries;
    },
    async mkdir(path) {
      await fsCall("mkdir", { path });
    },
    async rmdir(path) {
      await fsCall("rmdir", { path });
    },
    async stat(path) {
      return new Stats(await fsCall("stat", { path }));
    },
    async lstat(path) {
      return new Stats(await fsCall("stat", { path }));
    },
    async readlink(path) {
      return (await fsCall("readlink", { path })).target;
    },
    async symlink(target, path) {
      await fsCall("symlink", { target, path });
    },
    async chmod(path, mode) {
      await fsCall("chmod", { path, mode });
    },
  },
};

async function collect(body) {
  if (!body) return null;
  const chunks = [];
  for await (const chunk of body) chunks.push(chunk);
  return Buffer.concat(chunks.map((c) => Buffer.from(c)));
}

export const http = {
  async request({ url, method = "GET", headers = {}, body }) {
    const payload = await collect(body);
    const r = await handler("githttp").postMessage({
      url,
      method,
      headers,
      body: payload ? toBase64(payload) : null,
    });
    if (r.error) throw new Error(r.error);
    const data = fromBase64(r.body || "");
    return {
      url: r.url || url,
      method,
      statusCode: r.statusCode,
      statusMessage: r.statusMessage || "",
      headers: r.headers || {},
      body: (async function* () {
        yield data;
      })(),
    };
  },
};

// ---------- operations ----------

const dir = "/";
const progressLog = (event) => {
  try {
    handler("gitlog").postMessage({ phase: event.phase, loaded: event.loaded, total: event.total || 0 });
  } catch (_) {}
};

/** Credentials for a 401. A token from "Sign in with GitHub" (tokenHost) is only sent to that host. */
export const authFor = (token, tokenHost) =>
  token
    ? (url) => {
        if (tokenHost) {
          let host = "";
          try {
            host = new URL(url).hostname.toLowerCase();
          } catch (_) {}
          if (host !== tokenHost) return undefined;
        }
        return { username: "x-access-token", password: token };
      }
    : undefined;

const STATUS = (head, workdir, stage) => {
  // https://isomorphic-git.org/docs/en/statusMatrix
  const key = `${head}${workdir}${stage}`;
  return (
    {
      "020": "untracked",
      "022": "added",
      "023": "added",
      "003": "added",
      "111": "unmodified",
      "121": "modified",
      "122": "modified",
      "123": "modified",
      "101": "deleted",
      "100": "deleted",
      "110": "deleted",
    }[key] || "modified"
  );
};

export const ops = {
  async isRepo() {
    try {
      await git.resolveRef({ fs, dir, ref: "HEAD" });
      return true;
    } catch (_) {
      try {
        await fs.promises.stat("/.git");
        return true;
      } catch (_) {
        return false;
      }
    }
  },

  async init({ defaultBranch = "main" } = {}) {
    await git.init({ fs, dir, defaultBranch });
    return true;
  },

  async clone({ url, ref, depth = 50, token, tokenHost }) {
    await git.clone({
      fs,
      http,
      dir,
      url,
      ref: ref || undefined,
      singleBranch: true,
      depth,
      onAuth: authFor(token, tokenHost),
      onProgress: progressLog,
    });
    return true;
  },

  async info() {
    const branch = (await git.currentBranch({ fs, dir, fullname: false })) || null;
    const branches = await git.listBranches({ fs, dir });
    const remotes = await git.listRemotes({ fs, dir });
    let head = null;
    try {
      head = await git.resolveRef({ fs, dir, ref: "HEAD" });
    } catch (_) {}
    return { branch, branches, remotes, head };
  },

  async status() {
    const matrix = await git.statusMatrix({ fs, dir });
    return matrix
      .map(([path, h, w, s]) => ({ path, status: STATUS(h, w, s) }))
      .filter((e) => e.status !== "unmodified");
  },

  async commitAll({ message, name, email }) {
    const matrix = await git.statusMatrix({ fs, dir });
    for (const [path, h, w] of matrix) {
      if (w === 0) {
        await git.remove({ fs, dir, filepath: path });
      } else if (h !== w || w === 2) {
        await git.add({ fs, dir, filepath: path });
      }
    }
    return await git.commit({ fs, dir, message, author: { name, email } });
  },

  async log({ depth = 20 } = {}) {
    try {
      const entries = await git.log({ fs, dir, depth });
      return entries.map((e) => ({
        oid: e.oid,
        message: e.commit.message,
        author: e.commit.author.name,
        timestamp: e.commit.author.timestamp,
      }));
    } catch (_) {
      return [];
    }
  },

  async readHead({ filepath }) {
    try {
      const oid = await git.resolveRef({ fs, dir, ref: "HEAD" });
      const { blob } = await git.readBlob({ fs, dir, oid, filepath });
      return Buffer.from(blob).toString("utf8");
    } catch (_) {
      return null;
    }
  },

  async setRemote({ url, remote = "origin" }) {
    await git.addRemote({ fs, dir, remote, url, force: true });
    return true;
  },

  async push({ token, tokenHost, remote = "origin", ref, force = false }) {
    const branch = ref || (await git.currentBranch({ fs, dir }));
    const r = await git.push({ fs, http, dir, remote, ref: branch, force, onAuth: authFor(token, tokenHost), onProgress: progressLog });
    if (r && r.ok === false) throw new Error(r.error || "Push was rejected");
    return { ok: true, refs: r ? Object.keys(r.refs || {}) : [] };
  },

  async pull({ token, tokenHost, name, email, remote = "origin" }) {
    const branch = await git.currentBranch({ fs, dir });
    await git.pull({
      fs,
      http,
      dir,
      remote,
      ref: branch,
      singleBranch: true,
      fastForward: true,
      author: { name, email },
      onAuth: authFor(token, tokenHost),
      onProgress: progressLog,
    });
    return true;
  },

  async createBranch({ name, checkout = true }) {
    await git.branch({ fs, dir, ref: name, checkout });
    return true;
  },

  async checkout({ ref, force = false }) {
    await git.checkout({ fs, dir, ref, force });
    return true;
  },

  async discard({ filepath }) {
    await git.checkout({ fs, dir, filepaths: [filepath], force: true });
    return true;
  },
};

// Errors cross to Swift as {error: {code, message}} so they stay readable.
globalThis.ciderGit = new Proxy(ops, {
  get(target, name) {
    const fn = target[name];
    if (typeof fn !== "function") return undefined;
    return async (args) => {
      try {
        return { ok: true, value: await fn(args || {}) };
      } catch (e) {
        return { ok: false, error: { code: e.code || e.name || "Error", message: e.message || String(e) } };
      }
    };
  },
});

try {
  handler("gitlog").postMessage({ phase: "ready", loaded: 0, total: 0 });
} catch (_) {}
