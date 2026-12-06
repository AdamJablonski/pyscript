# Cider — tasks

The work is split into phases of about one interaction each; a large phase can take
more than one. Each phase ends with a green CI run and a push to the `cider` branch.

## Phase 1 — Foundation ✅
- [x] Design doc and task list
- [x] MIT LICENSE, THIRD_PARTY_NOTICES, README
- [x] XcodeGen `project.yml` (app + unit tests), `.gitignore`
- [x] `ProjectPaths`: sandboxed relative-path resolution
- [x] `ProjectStore`: list, create from template, delete (Documents/Projects)
- [x] `ProjectWorkspace`: file list, open, edit, save, new file
- [x] Runner: `WKWebView` + `cider://` scheme handler + `MIME`
- [x] `cider-bridge.js`: console, errors, unhandled rejections, `cider.haptic()`
- [x] UI: project list, workspace (Code / Run), console panel
- [x] `html-app` template
- [x] Unit tests
- [x] GitHub Actions: XcodeGen → build + test on the iOS simulator

## Phase 2 — Editor ✅
- [x] CodeMirror 6 bundle (HTML/CSS/JS/Python modes, search, bracket matching,
      touch-friendly)
- [x] `CodeEditorView`: WebView host with a Swift ↔ JS bridge (load, change, save)
- [x] Extra key row above the keyboard (tab, brackets, quotes, undo/redo, arrows)
- [x] File tree: folders, rename, delete, move
- [x] Autosave with debounce; save before run
- [x] Split view on iPad (code and preview side by side, live preview after autosave)
- [x] Tap an error location in the console to jump to the line

## Phase 3 — On-device AI ✅
- [x] `LLMProvider` protocol, with MLX, Foundation Models, remote and mock
      implementations
- [x] Model manager: catalogue with license info, download with progress and resume,
      delete, memory check
- [x] Chat panel with streaming output
- [x] SEARCH/REPLACE edit parser with tests, diff review, apply and undo
- [x] Context builder (outline, open file, errors, token budget)
- [x] "Fix" chip on runtime errors (auto-fix loop)
- [x] Increased-memory-limit entitlement; device-only guards

## Phase 4 — Git
- [x] Bundle isomorphic-git; headless Git WebView
- [x] `fs` bridge (promises API) scoped by `ProjectPaths`
- [x] `http` bridge via `URLSession`
- [x] Keychain token storage; clone, status, diff, commit, push, pull, branches
- [x] Git tab UI; AI-written commit messages

## Phase 5 — Python, native APIs, export
- [x] Pyodide download and cache; `py-app` template
- [x] `window.cider` APIs: storage (`localStorage`/IndexedDB in a per-project
      persistent data store), files, share sheet, notifications,
      location, clipboard
- [x] Export: zip share, PWA bundle (manifest + service worker)
- [x] Home Screen quick actions for recent projects

## Phase 6 — Apple Shortcuts (App Intents)
- [x] `ProjectEntity` (`AppEntity` + `EntityStringQuery`)
- [x] `IndexedEntity` for Spotlight (done in phase 7)
- [x] Headless runner: run a project or a code snippet in an off-screen WKWebView
      (JS) or Pyodide (Python), with a timeout, and return the result
- [x] `cider.shortcut.input` / `cider.shortcut.output(value)` API for apps that run
      inside Shortcuts
- [x] Intents:
  - Run Project (input → output)
  - Run JavaScript
  - Run Python
  - Open Project
  - Create Project
  - Get Projects
  - Read File
  - Write File
  - Ask Local Model (prompt → text)
  - Git Pull, Git Commit and Push
- [x] `AppShortcutsProvider` with Siri phrases; parameter summaries
- [x] Mini-apps can call Shortcuts: `cider.runShortcut(name, input)` through
      `shortcuts://x-callback-url`, with the result returned to the page
- [ ] Control Center controls and widgets for pinned projects (iOS 18+); needs a
      widget extension target, moved to phase 7
- [x] Tests for entity queries and the headless runner

## Phase 7 — Release
- [x] App icon, README, TestFlight workflow (signing through repository secrets)
- [ ] Control Center controls and widgets (widget extension + App Group)
- [x] Spotlight indexing (`IndexedEntity`, iOS 18+); results open through `OpenIntent`
- [ ] On-device testing of MLX models on iPhone 15 Pro / 16

## Phase 8 — Without a Mac
- [x] Python packages: `requirements.txt` (PyPI or bundled `.whl`) via micropip,
      `cider.pip()`, imports of project modules (`import helpers`), loading progress,
      SHA-256 verification, offline download of numpy / pandas / matplotlib
- [x] Templates: To-do list (PWA), Canvas game, Python data & charts, Shortcuts tool
- [x] UI screenshot tests in CI (`UITests/`, `-uiTesting` demo mode), published to the
      `cider-screenshots` branch
- [x] Editor: completions for `cider.*` (JS and Python) and project file paths, Python and
  HTML snippets, Prettier formatting (loaded on first use), per-language key row whose
  pairs wrap the selection
- [x] Distraction-free focus mode (no toolbars, gutters or status bar; prose styling for
  Markdown; word count) and a Notes template
- [x] Assistant tools: list_files, read_file, grep, edit_file, write_file (staged for
  review), run_project, run_js, run_python, in a loop (Settings → AI → Assistant tools)
- [x] GitHub sign-in with the device flow (needs an OAuth app client ID; the token
  is only sent to github.com); pasting a token still works
