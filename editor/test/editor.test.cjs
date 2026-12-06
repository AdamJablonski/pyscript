// Tests the built editor (WebRuntime/editor) in Chromium with a stand-in for the Swift side.
// Run: node editor/test/editor.test.cjs   (needs the `playwright` package and Chromium)
const { chromium } = require("playwright");
const assert = require("node:assert/strict");
const path = require("node:path");

const page_url = "file://" + path.resolve(__dirname, "../../WebRuntime/editor/editor.html");
const results = [];

async function main() {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 390, height: 700 } });
  await page.addInitScript(() => {
    window.__msgs = [];
    window.webkit = { messageHandlers: { editor: { postMessage: (m) => window.__msgs.push(m) } } };
  });
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await page.goto(page_url);
  await page.waitForFunction(() => window.__msgs.some((m) => m.type === "ready"));

  const doc = () => page.evaluate(() => ciderEditor.getDoc());
  const msgs = (type) => page.evaluate((t) => window.__msgs.filter((m) => m.type === t), type);
  const labels = () => page.$$eval(".cm-completionLabel", (s) => s.map((x) => x.textContent));
  const setDoc = (text, name) => page.evaluate(([t, n]) => ciderEditor.setDoc(t, n), [text, name]);
  const typeAtEnd = async (text, name, typed) => {
    await setDoc(text, name);
    await page.click(".cm-content");
    await page.keyboard.press("Control+End");
    await page.keyboard.type(typed, { delay: 20 });
    await page.waitForTimeout(400);
  };
  const test = async (name, fn) => {
    try {
      await fn();
      results.push(["ok", name]);
    } catch (e) {
      results.push(["FAIL", name, e.message]);
    }
  };

  await test("edits are reported to Swift, loads from Swift are not echoed back", async () => {
    await setDoc("<h1>hi</h1>", "index.html");
    assert.equal((await msgs("change")).length, 0);
    await page.click(".cm-content");
    await page.keyboard.press("Control+End");
    await page.keyboard.type("!!");
    await page.waitForTimeout(300);
    assert.equal((await msgs("change")).pop().text, "<h1>hi</h1>!!");
  });

  await test("a new document has fresh undo history; replaceDoc is undoable", async () => {
    await setDoc("print(1)", "main.py");
    await page.evaluate(() => ciderEditor.command("undo"));
    assert.equal(await doc(), "print(1)");
    await page.evaluate(() => ciderEditor.replaceDoc("print(2)"));
    assert.equal(await doc(), "print(2)");
    await page.evaluate(() => ciderEditor.command("undo"));
    assert.equal(await doc(), "print(1)");
  });

  await test("cider. completes the native API, and accepting inserts a call", async () => {
    await typeAtEnd("", "app.js", "cider.");
    const top = await labels();
    for (const name of ["haptic", "files", "share", "shortcut", "runShortcut", "pip"]) assert.ok(top.includes(name), name);
    await page.keyboard.press("Escape");
    await page.keyboard.type("files.");
    await page.waitForTimeout(300);
    assert.deepEqual(await labels(), ["list", "read", "write"]);
    await page.keyboard.type("re");
    await page.waitForTimeout(300);
    await page.keyboard.press("Enter");
    await page.keyboard.type("notes.txt");
    assert.equal(await doc(), 'cider.files.read("notes.txt")');
  });

  await test("cider. completes in Python too", async () => {
    await typeAtEnd("x = 1\n", "main.py", "cider.hap");
    assert.ok((await labels()).includes("haptic"));
  });

  await test("project files complete inside strings", async () => {
    await page.evaluate(() => ciderEditor.setProjectFiles(["index.html", "main.py", "data.csv"]));
    await typeAtEnd("", "app.js", 'fetch("da');
    assert.deepEqual(await labels(), ["data.csv"]);
    await page.keyboard.press("Enter");
    assert.equal(await doc(), 'fetch("data.csv")');
  });

  await test("snippets: Python and the HTML page", async () => {
    await typeAtEnd("", "main.py", "wi");
    assert.ok((await labels()).includes("with open"));
    await typeAtEnd("", "index.html", "!");
    await page.keyboard.press("Enter");
    assert.match(await doc(), /^<!doctype html>\n<html lang="en">/);
  });

  await test("the key row fits the language and pairs wrap the selection", async () => {
    await setDoc("hello", "main.py");
    const py = await page.$$eval("#keybar button", (b) => b.map((x) => x.textContent));
    assert.ok(py.includes("self") && py.includes(":") && !py.includes("=>"));
    await setDoc("hello", "style.css");
    await page.click(".cm-content");
    await page.keyboard.press("Control+a");
    await page.evaluate(() => (document.getElementById("keybar").hidden = false));
    await page.click('#keybar button[title="{}"]');
    assert.equal(await doc(), "{hello}");
  });

  await test("format: JS, HTML, CSS, Python; undoable; reported to Swift", async () => {
    await setDoc("const a={b:1};function f(x){return x*2}", "app.js");
    assert.equal(await page.evaluate(() => ciderEditor.format()), true);
    assert.equal(await doc(), "const a = { b: 1 };\nfunction f(x) {\n  return x * 2;\n}\n");
    await page.waitForTimeout(300);
    assert.equal((await msgs("change")).pop().text, await doc());
    await page.evaluate(() => ciderEditor.command("undo"));
    assert.equal(await doc(), "const a={b:1};function f(x){return x*2}");
    await setDoc("<div><p>hi</p></div>", "index.html");
    await page.evaluate(() => ciderEditor.format());
    assert.equal(await doc(), "<div><p>hi</p></div>\n");
    await setDoc("a{color:red}", "style.css");
    await page.evaluate(() => ciderEditor.format());
    assert.equal(await doc(), "a {\n  color: red;\n}\n");
    await setDoc("def f():\n\treturn 1   \n\n\n", "main.py");
    await page.evaluate(() => ciderEditor.format());
    assert.equal(await doc(), "def f():\n    return 1\n");
  });

  await test("format errors are reported and leave the text unchanged", async () => {
    await setDoc("const = ;", "app.js");
    assert.equal(await page.evaluate(() => ciderEditor.format()), false);
    assert.equal(await doc(), "const = ;");
    assert.match((await msgs("formatError")).pop().message, /Unexpected token/);
    await setDoc("x", "notes.txt");
    await page.evaluate(() => ciderEditor.format());
    assert.match((await msgs("formatError")).pop().message, /isn't available/);
  });

  await test("focus mode: no gutters, centred prose, Markdown keys; survives a new document; turns off", async () => {
    const state = () =>
      page.evaluate(() => {
        const gutters = document.querySelector(".cm-gutters");
        const content = document.querySelector(".cm-content");
        const h1 = [...document.querySelectorAll(".cm-line")].find((l) => l.textContent.startsWith("# "));
        return {
          gutters: gutters ? getComputedStyle(gutters).display : "none",
          maxWidth: getComputedStyle(content).maxWidth,
          font: getComputedStyle(content).fontFamily,
          h1: h1 ? parseFloat(getComputedStyle(h1.querySelector("span") || h1).fontSize) : 0,
          body: parseFloat(getComputedStyle(content).fontSize),
          keys: [...document.querySelectorAll("#keybar button")].map((b) => b.textContent),
        };
      });
    await setDoc("# Title\n\nSome text", "notes.md");
    assert.notEqual((await state()).gutters, "none");
    await page.evaluate(() => ciderEditor.setFocus(true));
    let s = await state();
    assert.equal(s.gutters, "none");
    assert.notEqual(s.maxWidth, "none");
    assert.match(s.font, /serif/);
    assert.ok(s.h1 > s.body * 1.3, `heading ${s.h1}px vs body ${s.body}px`);
    assert.ok(s.keys.includes("- [ ] ") && s.keys.includes("**"));
    // A new document keeps focus mode; code files keep a monospaced font.
    await setDoc("let a = 1;", "app.js");
    s = await state();
    assert.equal(s.gutters, "none");
    assert.doesNotMatch(s.font, /serif/);
    await page.evaluate(() => ciderEditor.setFocus(false));
    s = await state();
    assert.notEqual(s.gutters, "none");
    assert.equal(s.maxWidth, "none");
  });

  await test("Markdown keys: bold wraps the selection, list continues on return", async () => {
    await setDoc("word", "notes.md");
    await page.click(".cm-content");
    await page.keyboard.press("Control+a");
    await page.evaluate(() => (document.getElementById("keybar").hidden = false));
    await page.click('#keybar button[title="**"]');
    assert.equal(await doc(), "**word**");
    await setDoc("- [ ] milk", "notes.md");
    await page.click(".cm-content");
    await page.keyboard.press("Control+End");
    await page.keyboard.press("Enter");
    await page.keyboard.type("eggs");
    assert.equal(await doc(), "- [ ] milk\n- [ ] eggs");
  });

  await test("no page errors", async () => assert.deepEqual(errors, []));
  await browser.close();
}

main()
  .catch((e) => results.push(["FAIL", "setup", e.message]))
  .finally(() => {
    for (const [status, name, detail] of results) console.log(`${status}  ${name}${detail ? "\n      " + detail : ""}`);
    const failed = results.filter((r) => r[0] === "FAIL").length;
    console.log(`\n${results.length - failed} passed, ${failed} failed`);
    process.exit(failed ? 1 : 0);
  });
