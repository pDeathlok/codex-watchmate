(function () {
  "use strict";

  function escapeAttribute(value) {
    return String(value)
      .replaceAll("&", "&amp;")
      .replaceAll('"', "&quot;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;");
  }

  function normalizeMarkdownFences(source) {
    return String(source || "").replace(
      /```([^\r\n`]*)\r?\n([\s\S]*?)\r?\n```/g,
      (wholeFence, infoString, body) => {
        const language = infoString.trim().split(/\s+/)[0].toLowerCase();
        if (["markdown", "md", "mdown", "mkd"].includes(language)) {
          return `\n${body}\n`;
        }
        if (["latex", "tex", "math"].includes(language)) {
          return `\n$$\n${body.trim()}\n$$\n`;
        }
        const hasDisplayDelimiter = body.includes("$$");
        const hasLatexCommand =
          /\\(?:frac|sqrt|sum|int|begin|lim|pm|to|sin|cos|tan)\b/.test(body);
        if (!language && hasDisplayDelimiter && hasLatexCommand) {
          return `\n${body}\n`;
        }
        return wholeFence;
      }
    );
  }

  function displayMathToken(src) {
    const dollar = /^\$\$[ \t]*\n?([\s\S]*?)\n?[ \t]*\$\$(?:[ \t]*(?:\n|$))/.exec(src);
    if (dollar) {
      return {
        type: "displayMath",
        raw: dollar[0],
        tex: dollar[1].trim(),
        display: true,
      };
    }
    const bracket = /^\\\[[ \t]*\n?([\s\S]*?)\n?[ \t]*\\\](?:[ \t]*(?:\n|$))/.exec(src);
    if (bracket) {
      return {
        type: "displayMath",
        raw: bracket[0],
        tex: bracket[1].trim(),
        display: true,
      };
    }
  }

  function inlineMathToken(src) {
    const dollar = /^\$(?!\$)((?:\\[\s\S]|[^$\n])+?)\$(?!\$)/.exec(src);
    if (dollar) {
      return {
        type: "inlineMath",
        raw: dollar[0],
        tex: dollar[1].trim(),
        display: false,
      };
    }
    const paren = /^\\\(((?:\\[\s\S]|[^\\\n])+?)\\\)/.exec(src);
    if (paren) {
      return {
        type: "inlineMath",
        raw: paren[0],
        tex: paren[1].trim(),
        display: false,
      };
    }
  }

  marked.use({
    gfm: true,
    breaks: true,
    extensions: [
      {
        name: "displayMath",
        level: "block",
        start(src) {
          const dollar = src.indexOf("$$");
          const bracket = src.indexOf("\\[");
          if (dollar < 0) return bracket < 0 ? undefined : bracket;
          if (bracket < 0) return dollar;
          return Math.min(dollar, bracket);
        },
        tokenizer: displayMathToken,
        renderer(token) {
          return `<div class="math-display" data-tex="${escapeAttribute(token.tex)}" data-display="true"></div>\n`;
        },
      },
      {
        name: "inlineMath",
        level: "inline",
        start(src) {
          const dollar = src.indexOf("$");
          const paren = src.indexOf("\\(");
          if (dollar < 0) return paren < 0 ? undefined : paren;
          if (paren < 0) return dollar;
          return Math.min(dollar, paren);
        },
        tokenizer: inlineMathToken,
        renderer(token) {
          return `<span class="math-inline" data-tex="${escapeAttribute(token.tex)}" data-display="false"></span>`;
        },
      },
    ],
  });

  function sanitizeMarkdown(markdown) {
    const unsafe = marked.parse(normalizeMarkdownFences(markdown));
    return DOMPurify.sanitize(unsafe, {
      USE_PROFILES: { html: true },
      ADD_ATTR: ["data-tex", "data-display"],
      FORBID_TAGS: [
        "script",
        "style",
        "iframe",
        "frame",
        "object",
        "embed",
        "form",
        "input",
        "button",
        "textarea",
        "select",
        "option",
        "img",
        "video",
        "audio",
        "source",
      ],
      FORBID_ATTR: ["style", "src", "srcset", "onerror", "onload"],
    });
  }

  function renderMath(root) {
    root.querySelectorAll("[data-tex]").forEach((element) => {
      const tex = element.getAttribute("data-tex") || "";
      const displayMode = element.getAttribute("data-display") === "true";
      try {
        katex.render(tex, element, {
          displayMode,
          throwOnError: false,
          strict: "warn",
          trust: false,
          output: "htmlAndMathml",
        });
      } catch (error) {
        element.classList.add("math-error");
        element.textContent = displayMode ? `$$\n${tex}\n$$` : `$${tex}$`;
      }
    });
  }

  function secureLinks(root) {
    root.querySelectorAll("a").forEach((link) => {
      link.setAttribute("target", "_blank");
      link.setAttribute("rel", "noopener noreferrer");
    });
  }

  function renderAssistantBody(body, content) {
    if (content) {
      body.className = "markdown";
      body.innerHTML = sanitizeMarkdown(content);
      renderMath(body);
      secureLinks(body);
    } else {
      body.className = "plain";
      body.textContent = "…";
    }
  }

  function scrollToLatest() {
    requestAnimationFrame(() => {
      window.scrollTo({ top: document.documentElement.scrollHeight, behavior: "instant" });
    });
  }

  function makeMessage(message) {
    const role = ["user", "assistant", "system"].includes(message.role)
      ? message.role
      : "system";
    const article = document.createElement("article");
    article.className = `message ${role}`;
    article.dataset.role = role;

    const label = document.createElement("div");
    label.className = "role";
    label.textContent =
      role === "user" ? "你" : role === "assistant" ? "Codex" : "提示";
    article.appendChild(label);

    const body = document.createElement("div");
    if (role === "assistant") {
      renderAssistantBody(body, message.content || "");
    } else {
      body.className = "plain";
      body.textContent = message.content || "";
    }
    article.appendChild(body);
    return article;
  }

  window.codexWatchmateRender = function (messages) {
    const transcript = document.getElementById("transcript");
    transcript.replaceChildren();

    if (Array.isArray(messages)) {
      messages.forEach((message) => transcript.appendChild(makeMessage(message)));
    }

    scrollToLatest();
    return true;
  };

  window.codexWatchmateUpdateLastAssistant = function (content, isStreaming) {
    const messages = Array.from(
      document.querySelectorAll('#transcript > .message[data-role="assistant"]')
    );
    const article = messages.at(-1);
    if (!article) return false;

    const body = article.lastElementChild;
    if (!body) return false;
    renderAssistantBody(body, String(content || ""));
    article.classList.toggle("streaming", Boolean(isStreaming));
    scrollToLatest();
    return true;
  };

  window.codexWatchmateNormalizeMarkdown = normalizeMarkdownFences;
})();
