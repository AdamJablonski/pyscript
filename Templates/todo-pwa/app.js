// A to-do list saved in localStorage. It works the same in Cider and as an exported web app.
const KEY = "todos";
const cider = window.cider; // undefined outside Cider

let todos = load();

const list = document.querySelector("#list");
const form = document.querySelector("#add");
const input = document.querySelector("#text");

function load() {
  try {
    return JSON.parse(localStorage.getItem(KEY)) ?? [];
  } catch {
    return [];
  }
}

function save() {
  localStorage.setItem(KEY, JSON.stringify(todos));
  render();
}

function render() {
  list.replaceChildren();
  if (todos.length === 0) {
    const empty = document.createElement("li");
    empty.className = "empty";
    empty.textContent = "Nothing to do 🎉";
    list.append(empty);
  }
  for (const todo of todos) {
    const item = document.createElement("li");
    item.classList.toggle("done", todo.done);

    const label = document.createElement("label");
    const box = document.createElement("input");
    box.type = "checkbox";
    box.checked = todo.done;
    box.addEventListener("change", () => {
      todo.done = box.checked;
      if (todo.done) cider?.haptic("success");
      save();
    });
    const text = document.createElement("span");
    text.textContent = todo.text;
    label.append(box, text);

    const remove = document.createElement("button");
    remove.className = "ghost delete";
    remove.textContent = "✕";
    remove.setAttribute("aria-label", `Delete ${todo.text}`);
    remove.addEventListener("click", () => {
      todos = todos.filter((t) => t !== todo);
      cider?.haptic("light");
      save();
    });

    item.append(label, remove);
    list.append(item);
  }
  const open = todos.filter((t) => !t.done).length;
  document.querySelector("#count").textContent = `${open} to do`;
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  const text = input.value.trim();
  if (!text) return;
  todos.push({ text, done: false, created: Date.now() });
  input.value = "";
  cider?.haptic("light");
  save();
});

document.querySelector("#clear").addEventListener("click", () => {
  todos = todos.filter((t) => !t.done);
  save();
});

document.querySelector("#share").addEventListener("click", async () => {
  const text = todos.map((t) => `${t.done ? "☑" : "☐"} ${t.text}`).join("\n") || "Nothing to do";
  if (cider) await cider.share(text);
  else if (navigator.share) await navigator.share({ text });
  else await navigator.clipboard.writeText(text);
});

// From Shortcuts ("Run Cider Project"): the input is added as a task, the open tasks are returned.
cider?.shortcut.input().then((value) => {
  if (value === null) return; // not running from Shortcuts
  if (value.trim()) {
    todos.push({ text: value.trim(), done: false, created: Date.now() });
    save();
  }
  cider.shortcut.output(todos.filter((t) => !t.done).map((t) => t.text).join("\n"));
});

render();
