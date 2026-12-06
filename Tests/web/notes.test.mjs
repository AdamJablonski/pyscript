// The Notes template's Markdown renderer: output and safety. Run: node Tests/web/notes.test.mjs
import assert from "node:assert/strict";
import { render, toggleTask } from "../../Templates/notes/notes.js";

const md = [
  "# Title *x*", "", "Some **bold** and _it_ and `<b>` code.",
  "- [ ] one", "- [x] two", "1. a", "2. b", "> quote",
  "```", "<script>alert(1)</script>", "```", "---",
  "[ok](https://e.com) [rel](ideas.md) [bad](javascript:alert(1)) [bad2](JavaScript://%0aalert(1)) [d](data:text/html,x)",
  "<img src=x onerror=alert(1)>",
].join("\n");
const html = render(md);

// Nothing from the note becomes markup or a script URL.
assert.doesNotMatch(html, /<script|<img|javascript:|data:/i);
assert.match(html, /&lt;script&gt;alert\(1\)&lt;\/script&gt;/);
assert.match(html, /&lt;img src=x onerror=alert\(1\)&gt;/);
// Formatting.
assert.match(html, /<h1>Title <em>x<\/em><\/h1>/);
assert.match(html, /<strong>bold<\/strong> and <em>it<\/em> and <code>&lt;b&gt;<\/code>/);
assert.match(html, /<ol>\n<li>a<\/li>\n<li>b<\/li>\n<\/ol>/);
assert.match(html, /<blockquote>quote<\/blockquote>/);
assert.match(html, /<a href="https:\/\/e.com">ok<\/a> <a href="ideas.md">rel<\/a>/);
// Checklists point back at their source line, and toggling edits only that line.
assert.match(html, /data-line="3">one/);
assert.match(html, /data-line="4" checked>two/);
assert.equal(toggleTask(md, 3, true).split("\n")[3], "- [x] one");
assert.equal(toggleTask(md, 4, false).split("\n")[4], "- [ ] two");
assert.equal(toggleTask(md, 3, true).split("\n").length, md.split("\n").length);
assert.equal(render("2 * 3 * 4 and a*b*c"), "<p>2 * 3 * 4 and a*b*c</p>");
console.log("notes renderer: ok");
