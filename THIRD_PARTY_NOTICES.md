# Third-party notices

Cider is MIT-licensed. This file lists third-party components and their licenses.
Add the full license text of each component when it is added to the app.

## Shipped in the app

_None yet (phase 1 uses only Apple system frameworks)._

## Planned

| Component | Phase | License | Notes |
|---|---|---|---|
| CodeMirror 6 | 2 | MIT | Bundled with esbuild |
| MLX Swift, mlx-swift-examples (MLXLLM) | 3 | MIT | |
| swift-transformers | 3 | Apache-2.0 | Keep the NOTICE text |
| isomorphic-git | 4 | MIT | |
| Pyodide | 5 | MPL-2.0 | Shipped unmodified, downloaded at runtime |

## Not bundled: model weights

Model weights are downloaded by the user at runtime, under each model's own license.
The model picker shows that license, for example Qwen3 (Apache-2.0) and Phi-4-mini
(MIT).

## Build tools only (not shipped)

XcodeGen (MIT), esbuild (MIT).
