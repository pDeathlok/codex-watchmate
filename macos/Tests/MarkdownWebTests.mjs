import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const resources = resolve(here, "../Resources/Markdown");
const require = createRequire(import.meta.url);
const katex = require(resolve(resources, "katex.min.js"));
const markedModule = require(resolve(resources, "marked.umd.js"));
const marked = markedModule.marked ?? markedModule;

const formulas = [
  String.raw`E = mc^2`,
  String.raw`x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}`,
  String.raw`\sum_{i=1}^{n} i = \frac{n(n+1)}{2}`,
  String.raw`\int_a^b f(x)\,dx`,
  String.raw`A = \begin{pmatrix} a & b \\ c & d \end{pmatrix}`,
  String.raw`\lim_{x \to 0} \frac{\sin x}{x} = 1`,
];

for (const formula of formulas) {
  const html = katex.renderToString(formula, {
    displayMode: true,
    throwOnError: true,
    trust: false,
  });
  if (!html.includes("class=\"katex\"") || !html.includes("<math")) {
    throw new Error(`KaTeX did not render: ${formula}`);
  }
}

const markdown = marked.parse("# 标题\n\n- **项目**\n\n```swift\nprint(\"ok\")\n```");
if (!markdown.includes("<h1>标题</h1>")) {
  throw new Error("Marked heading rendering failed");
}
if (!markdown.includes("<strong>项目</strong>")) {
  throw new Error("Marked emphasis rendering failed");
}
if (!markdown.includes("<code class=\"language-swift\">")) {
  throw new Error("Marked fenced code rendering failed");
}

const pageScript = readFileSync(resolve(resources, "chat.js"), "utf8");
new Function(pageScript);
for (const requiredCall of [
  "DOMPurify.sanitize",
  "katex.render",
  "window.codexWatchmateRender",
  "window.codexWatchmateUpdateLastAssistant",
]) {
  if (!pageScript.includes(requiredCall)) {
    throw new Error(`Renderer is missing ${requiredCall}`);
  }
}
if (pageScript.includes("在下方输入问题")) {
  throw new Error("The empty transcript must not show instructional placeholder text");
}

const streamingBody = {
  className: "",
  innerHTML: "",
  textContent: "",
  querySelectorAll() {
    return [];
  },
};
let streamingClassState = null;
const streamingArticle = {
  lastElementChild: streamingBody,
  classList: {
    toggle(_name, enabled) {
      streamingClassState = enabled;
    },
  },
};
const browserContext = {
  window: { scrollTo() {} },
  marked: {
    use() {},
    parse(source) {
      return `<p>${source}</p>`;
    },
  },
  DOMPurify: {
    sanitize(source) {
      return source;
    },
  },
  katex: { render() {} },
  document: {
    documentElement: { scrollHeight: 100 },
    querySelectorAll() {
      return [streamingArticle];
    },
  },
  requestAnimationFrame(callback) {
    callback();
  },
};
vm.runInNewContext(pageScript, browserContext);
const normalize = browserContext.window.codexWatchmateNormalizeMarkdown;
if (typeof normalize !== "function") {
  throw new Error("Markdown fence normalizer is unavailable");
}
const updateLastAssistant = browserContext.window.codexWatchmateUpdateLastAssistant;
if (updateLastAssistant("流式 **内容**", true) !== true) {
  throw new Error("Streaming assistant update did not find the active message");
}
if (!streamingBody.innerHTML.includes("流式 **内容**") || streamingClassState !== true) {
  throw new Error("Streaming assistant update did not refresh content and state");
}

const fencedMarkdown = String.raw`说明：

\`\`\`markdown
行内公式：$E = mc^2$

求根公式：
$$
x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}
$$
\`\`\``.replaceAll("\\`", "`");
const normalizedMarkdown = normalize(fencedMarkdown);
if (normalizedMarkdown.includes("```markdown")) {
  throw new Error("Markdown fences must be expanded before rendering");
}
if (!normalizedMarkdown.includes(String.raw`\frac{-b \pm \sqrt{b^2 - 4ac}}{2a}`)) {
  throw new Error("Expanding a Markdown fence must preserve LaTeX source");
}

const fencedLatex = "```latex\n\\int_a^b f(x)\\,dx\n```";
const normalizedLatex = normalize(fencedLatex);
if (!normalizedLatex.includes("$$") || !normalizedLatex.includes(String.raw`\int_a^b`)) {
  throw new Error("LaTeX fences must become display math");
}

const swiftFence = "```swift\nprint(\"$HOME\")\n```";
if (normalize(swiftFence) !== swiftFence) {
  throw new Error("Ordinary programming code fences must remain unchanged");
}

console.log("MarkdownWebTests passed");
