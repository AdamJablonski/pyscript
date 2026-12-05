# Cider

Cider is an AI-assisted app maker that runs on iPhone and iPad. You write small
HTML/JS (and later Python) apps, run them in the app, and get help from an on-device
language model. Git support is planned. Everything works offline.

- Design: [docs/DESIGN.md](docs/DESIGN.md)
- Roadmap and tasks: [docs/TASKS.md](docs/TASKS.md)
- License: MIT ([LICENSE](LICENSE)); third-party components are listed in
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

## Build

You need a Mac with Xcode 16 or newer, once, to build and sign the app. After that,
all the work happens on the device.

```sh
brew install xcodegen
xcodegen generate          # creates Cider.xcodeproj from project.yml
open Cider.xcodeproj       # set your team under Signing, then run
```

Run the tests from the command line:

```sh
xcodebuild test -project Cider.xcodeproj -scheme Cider \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

CI (`.github/workflows/ios.yml`) does the same on every push.

## Layout

```
App/          SwiftUI app: models, views, runtime (WKWebView runner)
WebRuntime/   JS injected into running apps (cider-bridge.js), editor bundle later
Templates/    Starter projects copied when you create a project
Tests/        Unit tests
docs/         Design and tasks
```

## Writing apps in Cider

Every project is a folder. `index.html` is the entry point, and it is served from
`cider://app/`, so relative paths, ES modules and `fetch()` of project files all work.
Inside a running app:

```js
console.log("shown in Cider's console");
cider.haptic("medium");   // light | medium | heavy | success | warning | error
```
