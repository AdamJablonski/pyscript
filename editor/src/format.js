// Code formatting for Cider's editor, loaded only when first used (it is large).
// window.ciderFormat(text, fileName) → Promise<string>

import * as prettier from "prettier/standalone";
import * as babel from "prettier/plugins/babel";
import * as estree from "prettier/plugins/estree";
import * as htmlPlugin from "prettier/plugins/html";
import * as postcss from "prettier/plugins/postcss";
import * as markdownPlugin from "prettier/plugins/markdown";

const PARSERS = {
  js: "babel", mjs: "babel", cjs: "babel", jsx: "babel",
  ts: "babel-ts", tsx: "babel-ts",
  json: "json", webmanifest: "json",
  html: "html", htm: "html", svg: "html", xml: "html",
  css: "css", scss: "scss", less: "less",
  md: "markdown", markdown: "markdown",
};

export function parserFor(fileName = "") {
  return PARSERS[fileName.split(".").pop().toLowerCase()] || null;
}

/** Python has no formatter here: trim trailing spaces, tabs to 4 spaces, one final newline. */
export function tidyPython(text) {
  const lines = text.split("\n").map((line) => line.replace(/^\t+/, (tabs) => "    ".repeat(tabs.length)).replace(/[ \t]+$/, ""));
  while (lines.length > 1 && lines[lines.length - 1] === "") lines.pop();
  return lines.join("\n") + "\n";
}

window.ciderFormat = async (text, fileName) => {
  if (/\.py$/i.test(fileName)) return tidyPython(text);
  const parser = parserFor(fileName);
  if (!parser) throw new Error(`Formatting isn't available for ${fileName.split("/").pop()}.`);
  return prettier.format(text, {
    parser,
    plugins: [babel, estree, htmlPlugin, postcss, markdownPlugin],
    printWidth: 100,
    tabWidth: 2,
  });
};
