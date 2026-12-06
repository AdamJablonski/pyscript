// Shows the project's Markdown notes as pages. Checklist boxes can be ticked; the note is saved.

const escape = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Inline Markdown on already-escaped text: code, bold, italic, strike, links (http(s) or relative only). */
function inline(text) {
  const codes = [];
  let s = escape(text).replace(/`([^`]+)`/g, (_, c) => `\u0000${codes.push(c) - 1}\u0000`);
  s = s
    .replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>")
    .replace(/(^|[^*\w])\*(?![\s*])(.+?)\*(?!\w)/g, "$1<em>$2</em>")
    .replace(/(^|[^\w])_(.+?)_(?!\w)/g, "$1<em>$2</em>")
    .replace(/~~(.+?)~~/g, "<del>$1</del>")
    .replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (m, label, url) =>
      /^https?:\/\//i.test(url) || !/^[a-z][\w+.-]*:/i.test(url) ? `<a href="${url}">${label}</a>` : label);
  return s.replace(/\u0000(\d+)\u0000/g, (_, i) => `<code>${codes[i]}</code>`);
}

/** A small, safe Markdown renderer: headings, lists, checklists, quotes, code blocks, rules. */
export function render(markdown) {
  const out = [];
  const lines = markdown.replace(/\r\n?/g, "\n").split("\n");
  let list = null; // "ul" | "ol"
  let paragraph = [];
  const flush = () => {
    if (paragraph.length) out.push(`<p>${inline(paragraph.join(" "))}</p>`);
    paragraph = [];
  };
  const closeList = () => {
    if (list) out.push(`</${list}>`);
    list = null;
  };
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    let m;
    if (line.startsWith("```")) {
      flush(); closeList();
      const code = [];
      while (++i < lines.length && !lines[i].startsWith("```")) code.push(lines[i]);
      out.push(`<pre><code>${escape(code.join("\n"))}</code></pre>`);
    } else if ((m = line.match(/^(#{1,6})\s+(.*)$/))) {
      flush(); closeList();
      out.push(`<h${m[1].length}>${inline(m[2])}</h${m[1].length}>`);
    } else if (/^(-{3,}|\*{3,})\s*$/.test(line)) {
      flush(); closeList();
      out.push("<hr>");
    } else if ((m = line.match(/^\s*[-*+]\s+\[([ xX])\]\s+(.*)$/))) {
      flush();
      if (list !== "ul") { closeList(); out.push("<ul>"); list = "ul"; }
      const done = m[1] !== " ";
      out.push(`<li class="task${done ? " done" : ""}"><label><input type="checkbox" data-line="${i}"${done ? " checked" : ""}>${inline(m[2])}</label></li>`);
    } else if ((m = line.match(/^\s*[-*+]\s+(.*)$/)) || (m = line.match(/^\s*\d+[.)]\s+(.*)$/))) {
      flush();
      const kind = /^\s*\d/.test(line) ? "ol" : "ul";
      if (list !== kind) { closeList(); out.push(`<${kind}>`); list = kind; }
      out.push(`<li>${inline(m[1])}</li>`);
    } else if ((m = line.match(/^>\s?(.*)$/))) {
      flush(); closeList();
      out.push(`<blockquote>${inline(m[1])}</blockquote>`);
    } else if (!line.trim()) {
      flush(); closeList();
    } else {
      closeList();
      paragraph.push(line.trim());
    }
  }
  flush(); closeList();
  return out.join("\n");
}

/** Ticks or unticks the checklist item on `line`. */
export function toggleTask(markdown, line, done) {
  const lines = markdown.split("\n");
  lines[line] = lines[line].replace(/\[([ xX])\]/, done ? "[x]" : "[ ]");
  return lines.join("\n");
}

const inCider = typeof window !== "undefined" && window.cider && window.cider.files;

async function listNotes() {
  if (inCider) {
    const files = await cider.files.list();
    const notes = files.filter((f) => /\.(md|markdown)$/i.test(f)).sort((a, b) =>
      a === "notes.md" ? -1 : b === "notes.md" ? 1 : a.localeCompare(b));
    return notes.length ? notes : ["notes.md"];
  }
  return ["notes.md", "ideas.md"];
}

const read = (path) => (inCider ? cider.files.read(path) : fetch(path).then((r) => (r.ok ? r.text() : "")));

async function show(path, notes) {
  const nav = document.getElementById("list");
  nav.replaceChildren(...notes.map((n) => {
    const b = document.createElement("button");
    b.textContent = n.replace(/\.(md|markdown)$/i, "");
    b.setAttribute("aria-current", String(n === path));
    b.onclick = () => show(n, notes);
    return b;
  }));
  const main = document.getElementById("note");
  let text = await read(path);
  main.innerHTML = render(text) || '<p class="empty">This note is empty.</p>';
  main.querySelectorAll("input[type=checkbox]").forEach((box) => {
    if (!inCider) { box.disabled = true; return; }
    box.onchange = async () => {
      text = toggleTask(text, Number(box.dataset.line), box.checked);
      box.closest("li").classList.toggle("done", box.checked);
      await cider.files.write(path, text);
      cider.haptic("light");
    };
  });
}

if (typeof document !== "undefined") {
  listNotes()
    .then((notes) => show(notes[0], notes))
    .catch((e) => {
      document.getElementById("note").innerHTML = `<p class="empty">${escape(String(e.message || e))}</p>`;
    });
}
