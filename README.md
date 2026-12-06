# Cider

Cider is an AI-assisted app maker that runs on iPhone and iPad. You write small
HTML/JS or Python apps, run them in the app, get help from an on-device language
model, and keep them in Git, all without a Mac. Apps can also be run from Siri and
the Shortcuts app.

- Design: [docs/DESIGN.md](docs/DESIGN.md)
- Roadmap and tasks: [docs/TASKS.md](docs/TASKS.md)
- License: MIT ([LICENSE](LICENSE)); third-party components are listed in
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

## What's in it

- **Editor**: CodeMirror 6 with syntax highlighting, search, completions for the
  `cider.*` API and project file names, Python and HTML snippets, Prettier formatting,
  and a key row for the iOS keyboard that fits the file's language; file tree;
  autosave; Code / Split / Run layouts.
- **Focus mode** (More → Focus mode, ⇧⌘F): only the text, in a centred column with a
  reading font for Markdown, a word count and Markdown keys; ✕ or Esc leaves it.
- **Runner**: projects run in a WKWebView from `cider://app/`, with a console and
  errors that jump to the line in the editor.
- **Python**: Pyodide (CPython 3.14 for WebAssembly) is downloaded once on first use
  (Settings → Python) and then works offline.
- **AI assistant**: on-device models through MLX (Qwen3-4B by default, or Phi-4-mini,
  Qwen3-1.7B, Qwen2.5-Coder-3B or -1.5B), Apple Intelligence on iOS 26, or your own
  OpenAI-compatible or Anthropic API key. It proposes edits as diffs that you
  apply or undo, and a "Fix" button sends runtime errors back to it. With tools
  (on by default for cloud models), it lists, reads and searches files, stages edits,
  and runs the project or JavaScript/Python snippets to check its work before you
  review the result.
- **Git**: clone, commit, push, pull, branches and diffs; sign in to GitHub with a
  one-time code or use a personal access token (isomorphic-git; no native libraries).
- **Shortcuts and Siri**: run a project or a JS/Python snippet in the background and
  get its output, open or create projects, read and write files, ask the model, and
  pull or push.
- **Export**: share a project as a .zip, or as an installable offline web app (PWA).

## Build

You need a Mac with Xcode 26 or newer, once, to build and sign the app. After that,
all the work happens on the device. The on-device models need an iPhone with 8 GB
of RAM (iPhone 15 Pro or newer) and do not run in the simulator.

```sh
brew install xcodegen
xcodegen generate          # creates Cider.xcodeproj from project.yml
open Cider.xcodeproj       # set your team under Signing, then run
```

Run the tests from the command line:

```sh
xcodebuild test -project Cider.xcodeproj -scheme Cider \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -skipMacroValidation -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO
```

To turn on **Sign in with GitHub**, create an OAuth app on GitHub (Settings → Developer
settings → OAuth Apps), tick "Enable Device Flow", and build with its client ID:
`xcodebuild … GITHUB_CLIENT_ID=Ov23li…` (or enter it in the app under Settings → Git →
Advanced). The client ID is not a secret; the device flow has no client secret.

CI (`.github/workflows/ios.yml`) does the same on every push. To install through
TestFlight without a Mac, add the secrets listed in
`.github/workflows/testflight.yml` and run that workflow from the Actions tab.

The web bundles in `WebRuntime/` are built from `editor/` and `git-bridge/`
(`npm ci && npm run build` in each); CI checks they are up to date.

## Layout

```
App/          SwiftUI app: models, views, runtime, AI, Git, integration, App Intents
WebRuntime/   JS for running apps (cider-bridge.js), editor and Git bundles
Templates/    Starter projects (html-app, py-app)
editor/       CodeMirror bundle source
git-bridge/   isomorphic-git bundle source
Tests/        Unit tests
docs/         Design and tasks
```

## Writing apps in Cider

Every project is a folder. `index.html` is the entry point, and it is served from
`cider://app/`, so relative paths, ES modules and `fetch()` of project files all work.
`localStorage` and IndexedDB persist per project. Inside a running app:

```js
console.log("shown in Cider's console");
cider.haptic("success");                      // light | medium | heavy | success | warning | error
await cider.files.write("data/notes.txt", "hi");
const text = await cider.files.read("data/notes.txt");
await cider.clipboard.write("copied");
await cider.share("Look what I made");
await cider.notify("Timer", "Done!", 60);       // local notification in 60 s
const { latitude, longitude } = await cider.location();
const out = await cider.runShortcut("My Shortcut", "input text");
```

Python runs with Pyodide:

```html
<script type="text/python" src="main.py"></script>
```

```python
from js import document, cider
document.querySelector("h1").textContent = "Hello from Python"
cider.haptic("light")
```

- Packages Pyodide builds (numpy, pandas, matplotlib, scipy, …) load automatically from
  your `import` lines and are cached; Settings → Python can download them ahead of time.
- `import helpers` loads `helpers.py` from the project (packages in folders work too),
  and errors point to the right file and line.
- Other pure-Python packages go in `requirements.txt` (one per line) and install from
  PyPI with micropip; list a `.whl` file in the project instead to work offline.

### Templates

New projects can start from: HTML/JS app, Python app, To-do list (offline, installable
as a web app), Canvas game, Python data & charts (pandas + matplotlib), and Shortcuts
tool (a text tool that runs as a Shortcuts action), and Notes (Markdown notes; Run shows
them as pages with tickable checklists).

### From Shortcuts

The **Run Cider Project** action runs a project without showing it. The project reads
the action's input and returns a result like this:

```js
const input = await cider.shortcut.input();
cider.shortcut.output(input.toUpperCase());
```

If it never calls `output`, whatever it logged is returned. **Run JavaScript**
returns the value of `return`, and **Run Python** returns the value of the last line
(the input is in `input_text`).
