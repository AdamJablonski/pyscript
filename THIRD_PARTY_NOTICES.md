# Third-party notices

Cider is MIT-licensed. This file lists third-party components and their licenses. The
app shows this file under Settings → Acknowledgements.

## Shipped in the app

| Component | Version | License | Where |
|---|---|---|---|
| CodeMirror 6 (`codemirror`, `@codemirror/*`) | see `editor/package-lock.json` | MIT | `WebRuntime/editor/editor.js` |
| Lezer parsers (`@lezer/*`) | see `editor/package-lock.json` | MIT | `WebRuntime/editor/editor.js` |
| style-mod, crelt, w3c-keyname, @marijn/find-cluster-break | see `editor/package-lock.json` | MIT | `WebRuntime/editor/editor.js` |

## Planned

| Component | Phase | License | Notes |
|---|---|---|---|
| MLX Swift, MLX Swift LM (MLXLLM) | 3 | MIT | |
| swift-transformers, Jinja | 3 | Apache-2.0 / MIT | Keep the NOTICE text |
| isomorphic-git | 4 | MIT | |
| Pyodide | 5 | MPL-2.0 | Shipped unmodified, downloaded at runtime |

## Not bundled: model weights

Model weights are downloaded by the user at runtime, under each model's own license.
The model picker shows that license.

## Build tools only (not shipped)

XcodeGen (MIT), esbuild (MIT).

---

## License texts

### CodeMirror, Lezer, style-mod, crelt, w3c-keyname, find-cluster-break

```
MIT License

Copyright (C) 2018-2021 by Marijn Haverbeke <marijn@haverbeke.berlin> and others

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```
