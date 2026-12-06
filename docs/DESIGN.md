# Cider — design

Cider lets you write ("vibecode") small apps on an iPhone or iPad, with no Xcode
and no Mac. Each app is a project of HTML, CSS, JavaScript or Python. Cider
runs the project inside itself. An on-device language model helps you write and fix
the code, and Git keeps your projects in sync with GitHub.

## Goals

- Build and run small apps fully offline, for example on a train.
- Get AI help from a local 3–4B coding model. A cloud model is optional and off by
  default.
- Clone, commit, push and pull with Git over HTTPS.
- Keep a permissive license stack: the app is MIT-licensed, and every dependency must
  be MIT, BSD, Apache-2.0, MPL-2.0 or PSF.

## Non-goals

- Producing native iOS apps (.ipa files). Apps made in Cider run inside Cider, or are
  exported as PWAs.
- A store or catalogue of downloadable mini-apps. App Store guideline 2.5.2 rules this
  out.

## App Store position

Guideline 2.5.2 allows apps like Cider (Pythonista, Scriptable and a-Shell are
examples) under these conditions:

- the user writes or imports the code, and can always see and edit it;
- the code runs in a sandbox inside the app;
- the app does not download executable feature code of its own. Runtimes such as
  Pyodide are interpreters for the user's own code, and model weights are data.

## Architecture

```
┌─────────────────────────── SwiftUI shell ───────────────────────────┐
│ ProjectListView → ProjectWorkspaceView (Code │ Run │ AI │ Git)      │
├─────────────────────────────────────────────────────────────────────┤
│ Model layer: ProjectStore (Documents/Projects), ProjectWorkspace,   │
│ ProjectPaths (sandboxed path resolution)                            │
├──────────────────────────┬──────────────────────────────────────────┤
│ Runtime (WKWebView)      │ Services                                 │
│ • cider:// scheme handler│ • LLM: MLX Swift (on device)             │
│   serves project files   │   + Apple Foundation Models (iOS 26+)    │
│ • cider-bridge.js:       │   + optional bring-your-own-key provider │
│   console, errors,       │ • Git: isomorphic-git in a hidden        │
│   window.cider API       │   WebView; fs and http go to Swift       │
│ • Pyodide (phase 5)      │ • Keychain for tokens                    │
└──────────────────────────┴──────────────────────────────────────────┘
```

### Projects
- Each project is a folder in `Documents/Projects/<name>/`. The app sets
  `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`, so projects also show
  up in the Files app and can be opened in Working Copy or Textastic.
- New projects are copied from bundled templates (`Templates/<id>/`).
- `ProjectPaths.resolve` is the single place that turns a relative path into a file URL.
  It rejects `..`, `.`, absolute paths and empty paths, so nothing can reach outside the
  project folder: not a scheme request, not an LLM edit, not a Git checkout.

### Runtime
- Each run creates a fresh `WKWebView`. `ProjectSchemeHandler` serves the project
  folder at `cider://app/…`:
  - Each project gets a stable origin, so relative URLs, ES modules and `fetch()` of
    project files work.
  - Responses send `Cache-Control: no-store`, so every run sees the latest edits.
- `cider-bridge.js` is injected before any page script runs. It forwards `console.*`,
  `error` and `unhandledrejection` to Swift through the `cider` message handler, and it
  defines `window.cider` (native APIs, extended in phase 5).
- Errors are kept as structured records (message, file, line, column, stack). The AI
  "fix it" loop (phase 3) sends them to the model.
- `isInspectable = true`, so Safari Web Inspector works when the device is plugged into
  a Mac.

### AI (phase 3)
- Engine: **MLX Swift** (MIT) through `MLXLLM` from mlx-swift-lm, on a physical
  device only. mlx-swift-lm 3.31.4 / mlx-swift 0.31.4 are pinned exactly because newer
  releases need Swift tools 6.3 (Xcode 26.4), which CI does not have yet. The simulator gets a mock provider.
- Model weights are downloaded on first use from Hugging Face (`mlx-community/*-4bit`)
  and never bundled. The model picker shows each model's license:
  - Qwen3-4B (Apache-2.0, the default)
  - Phi-4-mini (MIT)
  - Qwen3-1.7B (Apache-2.0)
  - Qwen2.5-Coder-3B (Qwen Research license: personal use only, not commercial)
  - Qwen2.5-Coder-1.5B (Apache-2.0, for older phones)
- The app requests the `com.apple.developer.kernel.increased-memory-limit` entitlement.
- Edit protocol: the model replies with `SEARCH/REPLACE` blocks per file. Cider parses
  them, shows a diff, and applies them only when you accept.
- Context sent to the model, in budget order:
  1. system prompt with the `window.cider` API docs;
  2. a project file outline;
  3. the open file;
  4. the last runtime errors.
- Tools (`AgentLoop`, `AgentToolbox`): with a cloud model (or when turned on in
  Settings → AI → Assistant tools), the model works in several steps. It calls tools
  with `<tool_call>{"name", "arguments"}</tool_call>`, the format Qwen models are trained
  on, so one parser serves every provider:
  - `list_files`, `read_file`, `grep`: reads see the edits made so far in the request;
  - `edit_file` (a unique match) and `write_file`: edits are staged in memory and
    become the usual review at the end; nothing is written before Apply, even after Stop;
  - `run_project` runs a temporary copy of the project with the staged edits for
    5 seconds and returns its console output and errors; `run_js` and `run_python`
    run snippets in an empty page.

  Every path goes through `ProjectPaths`, and `.git` is off limits. The loop runs at
  most 10 rounds (6 on device), at most 6 calls per reply, and shortens old tool
  output to stay within the context budget. Invented `<tool_response>` text is
  dropped and is also a stop sequence for cloud models. Tool steps appear in the chat
  as short lines and are not sent back as history. There is no shell: iOS can't
  start processes.
- Auto-fix: runtime errors appear as a "Fix" chip, which runs a model call with the
  error and the file in context.
- Fallbacks:
  - Apple Foundation Models (`#available(iOS 26)`) for short tasks such as commit
    messages and explanations;
  - an optional OpenAI-compatible or Anthropic endpoint, with the key kept in the
    Keychain.

### Git (phase 4)
- **isomorphic-git** (MIT) runs in a hidden `WKWebView`, which keeps the stack free of
  GPL code:
  - `fs`: a promise-based shim that calls Swift (`FileManager`) through
    `callAsyncJavaScript` and message replies, scoped by `ProjectPaths`;
  - `http`: a shim that calls `URLSession`, so there are no CORS problems and no proxy
    is needed.
- Supported operations: clone with `--depth`, status, add, commit, push, pull and
  branch switching over HTTPS.
- Credentials, stored in the Keychain:
  - **Sign in with GitHub** uses the OAuth device flow (`GitHubDeviceFlow`): the app
    shows a short code, the user approves it at github.com/login/device, and the token
    (scope `repo`) is only ever sent to `github.com`. It needs the client ID of an OAuth
    app with Device Flow enabled: the `GITHUB_CLIENT_ID` build setting, or Settings →
    Git → Advanced. Cider ships without one, so a build without it shows the button
    disabled with an explanation.
  - A pasted personal access token is sent to whichever host asks for credentials.

### Python (phase 5)
- **Pyodide** (MPL-2.0), downloaded once on first use and cached in Application Support.
  The scheme handler serves it same-origin at `cider://app/__cider/runtime/pyodide/…`,
  downloading missing files from the jsDelivr CDN on first request; the bridge
  auto-runs `<script type="text/python">`. PWA exports load it from the CDN.

### Export (phase 5)
- Share a project as a .zip.
- PWA export adds `manifest.webmanifest`, icons and a service worker, ready for
  GitHub Pages.
- Home Screen quick actions open recent projects.

### Apple Shortcuts (phase 6)
Cider is fully scriptable from Shortcuts through the **App Intents** framework.

- `ProjectEntity` makes projects selectable in Shortcuts parameters and, on iOS 18+,
  searchable in Spotlight (`IndexedEntity`; results open through `OpenIntent`).
- `HeadlessRunner` runs JS in an off-screen `WKWebView` and Python through Pyodide in
  the same web view, without showing UI.
  - Input goes in as `cider.shortcut.input`, and the result comes back from
    `cider.shortcut.output(value)` or from the snippet's last value.
  - A timeout (about 25 s) keeps runs inside the background-execution budget for
    intents. Longer work uses `openAppWhenRun`.
- Intents:

  | Intent | Input → output |
  |---|---|
  | Run Project | project + input → text, file or JSON |
  | Run JavaScript, Run Python | code + input → result |
  | Open Project, Create Project, Get Projects | — |
  | Read File, Write File | project + path (sandboxed by `ProjectPaths`) |
  | Ask Local Model | prompt (+ optional project context) → text |
  | Git Pull, Git Commit and Push | project (+ message) |

- `AppShortcutsProvider` exposes the main intents as zero-setup Siri phrases, for
  example "Run *Budget* in Cider".
- The reverse direction also works: `cider.runShortcut(name, input)` opens
  `shortcuts://x-callback-url/run-shortcut`, and the result comes back through a
  `cider://` callback, so mini-apps can use any Shortcuts action (HomeKit, Health,
  Reminders, …).
- Control Center controls and widgets (iOS 18+) launch pinned projects.

## Tech choices

| Area | Choice | License |
|---|---|---|
| UI | SwiftUI, iOS 17+ | — |
| Project generation | XcodeGen (`project.yml`); the `.xcodeproj` is not committed | MIT (build tool only) |
| Editor | CodeMirror 6, bundled with esbuild into `WebRuntime/editor/editor.js` | MIT |
| Runner | WKWebView + `WKURLSchemeHandler` | — |
| LLM | MLX Swift / MLXLLM | MIT (swift-transformers: Apache-2.0) |
| Git | isomorphic-git | MIT |
| Python | Pyodide | MPL-2.0 (unmodified) |
| CI | GitHub Actions, macOS runner, simulator build + tests | — |

## Testing
- Unit tests (`Tests/`) cover path sandboxing, MIME mapping, the project store,
  templates, and in later phases the edit-block parser and Git shims.
- CI builds and tests on an iOS simulator on every push. The LLM is checked by hand on
  a device.
