#!/usr/bin/env python3
"""Read-only HTTP viewer for workspace HTML and Markdown files.

Intended to be published through `wmux apps register files http://127.0.0.1:8787`
so remote files created by coding agents can be Cmd-clicked inside cmux.
"""

from __future__ import annotations

import argparse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import html
import json
import mimetypes
import os
from pathlib import Path
import re
import signal
import sys
from typing import Any
from urllib.parse import parse_qs, quote, unquote, urlparse

DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 8787
MAX_INDEX_FILES = 100
HTML_EXTENSIONS = frozenset({".html", ".htm"})
MARKDOWN_EXTENSIONS = frozenset({".md", ".markdown"})
VIEWABLE_EXTENSIONS = HTML_EXTENSIONS | MARKDOWN_EXTENSIONS

# Relative paths under $HOME that must never be served.
SENSITIVE_HOME_PREFIXES = (
    ".ssh",
    ".gnupg",
    ".aws",
    ".kube",
    ".docker",
    ".netrc",
    ".npmrc",
    ".pypirc",
    ".git-credentials",
    ".config/gh",
    ".config/gcloud",
    ".config/datadog",
    ".local/share/wmux",
    ".local/state/wmux",
)


def build_allowed_roots() -> list[Path]:
    candidates = [
        Path("/tmp"),
        Path.home(),
        Path("/instance_storage"),
        Path("/workspace"),
    ]
    roots: list[Path] = []
    seen: set[Path] = set()
    for candidate in candidates:
        try:
            resolved = candidate.resolve()
        except OSError:
            continue
        if resolved.exists() and resolved not in seen:
            roots.append(resolved)
            seen.add(resolved)
    return roots


def is_sensitive_path(resolved: Path, home: Path) -> bool:
    name = resolved.name
    if name == ".env" or name.startswith(".env."):
        return True
    try:
        rel = resolved.relative_to(home)
    except ValueError:
        return False
    rel_posix = rel.as_posix()
    for prefix in SENSITIVE_HOME_PREFIXES:
        if rel_posix == prefix or rel_posix.startswith(prefix + "/"):
            return True
    return False


def resolve_allowed_file(
    raw_path: str,
    allowed_roots: list[Path],
    home: Path,
) -> tuple[Path | None, HTTPStatus, str]:
    if not raw_path:
        return None, HTTPStatus.BAD_REQUEST, "Missing file path"
    if "\x00" in raw_path:
        return None, HTTPStatus.BAD_REQUEST, "Invalid path"

    candidate = Path(raw_path if raw_path.startswith("/") else "/" + raw_path)
    try:
        resolved = candidate.resolve(strict=True)
    except FileNotFoundError:
        return None, HTTPStatus.NOT_FOUND, f"File not found: {candidate}"
    except OSError as exc:
        return None, HTTPStatus.BAD_REQUEST, f"Cannot access path: {exc}"

    if not any(resolved == root or root in resolved.parents for root in allowed_roots):
        return None, HTTPStatus.FORBIDDEN, f"Path outside allowed roots: {resolved}"

    if is_sensitive_path(resolved, home):
        return None, HTTPStatus.FORBIDDEN, "Access to sensitive path is denied"

    if not resolved.is_file():
        return None, HTTPStatus.BAD_REQUEST, f"Not a regular file: {resolved}"

    return resolved, HTTPStatus.OK, ""


def sanitize_url(url: str) -> str:
    stripped = url.strip()
    if not stripped:
        return "#"
    if stripped.startswith(("/", "#", "./", "../")):
        return html.escape(stripped, quote=True)
    parsed = urlparse(stripped)
    if parsed.scheme in ("", "http", "https", "mailto"):
        return html.escape(stripped, quote=True)
    return "#"


def render_inline(text: str) -> str:
    code_placeholders: list[str] = []

    def stash_code(match: re.Match[str]) -> str:
        code_placeholders.append(f"<code>{html.escape(match.group(1))}</code>")
        return f"\x00CODE{len(code_placeholders) - 1}\x00"

    # Extract inline code spans first so formatting inside code is untouched.
    working = re.sub(r"`([^`]+)`", stash_code, text)
    working = html.escape(working)

    # Images: ![alt](url)
    working = re.sub(
        r"!\[([^\]]*)\]\(([^)]+)\)",
        lambda m: f'<img src="{sanitize_url(html.unescape(m.group(2)))}" alt="{m.group(1)}">',
        working,
    )
    # Links: [label](url)
    working = re.sub(
        r"\[([^\]]+)\]\(([^)]+)\)",
        lambda m: f'<a href="{sanitize_url(html.unescape(m.group(2)))}">{m.group(1)}</a>',
        working,
    )
    # Autolinks: http(s)://...
    working = re.sub(
        r'(?<!["\'>=])(https?://[^\s<)]+)',
        lambda m: f'<a href="{m.group(1)}">{m.group(1)}</a>',
        working,
    )
    # Bold, italic, strikethrough
    working = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", working)
    working = re.sub(r"__([^_]+)__", r"<strong>\1</strong>", working)
    working = re.sub(r"~~([^~]+)~~", r"<del>\1</del>", working)
    working = re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", r"<em>\1</em>", working)
    working = re.sub(r"(?<!\w)_([^_]+)_(?!\w)", r"<em>\1</em>", working)

    for idx, snippet in enumerate(code_placeholders):
        working = working.replace(f"\x00CODE{idx}\x00", snippet)
    return working


def split_table_row(line: str) -> list[str]:
    stripped = line.strip()
    if stripped.startswith("|"):
        stripped = stripped[1:]
    if stripped.endswith("|"):
        stripped = stripped[:-1]
    return [cell.strip() for cell in stripped.split("|")]


def parse_table_alignments(line: str) -> list[str] | None:
    cells = split_table_row(line)
    if not cells:
        return None
    alignments: list[str] = []
    for cell in cells:
        if not re.fullmatch(r":?-{3,}:?", cell):
            return None
        if cell.startswith(":") and cell.endswith(":"):
            alignments.append("center")
        elif cell.endswith(":"):
            alignments.append("right")
        else:
            alignments.append("left")
    return alignments


def slugify(text: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return slug or "section"


def render_markdown(md_text: str) -> str:
    lines = md_text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    out: list[str] = []
    i = 0
    n = len(lines)

    while i < n:
        line = lines[i]

        # Blank line
        if not line.strip():
            i += 1
            continue

        # Fenced code block (``` or ~~~)
        fence_match = re.match(r"^\s*(`{3,}|~{3,})\s*([^\s`~]*)\s*$", line)
        if fence_match:
            fence_char = fence_match.group(1)[0]
            fence_len = len(fence_match.group(1))
            lang = fence_match.group(2)
            code_lines: list[str] = []
            i += 1
            close_re = re.compile(rf"^\s*{re.escape(fence_char)}{{{fence_len},}}\s*$")
            while i < n and not close_re.match(lines[i]):
                code_lines.append(lines[i])
                i += 1
            if i < n:
                i += 1
            lang_attr = f' class="language-{html.escape(lang, quote=True)}"' if lang else ""
            lang_badge = f'<div class="code-lang">{html.escape(lang)}</div>' if lang else ""
            out.append(
                f'<div class="code-block">{lang_badge}<pre><code{lang_attr}>'
                f"{html.escape(chr(10).join(code_lines))}</code></pre></div>"
            )
            continue

        # Heading
        heading_match = re.match(r"^(#{1,6})\s+(.*)$", line)
        if heading_match:
            level = len(heading_match.group(1))
            raw_heading = re.sub(r"\s+#+\s*$", "", heading_match.group(2).strip())
            anchor = slugify(raw_heading)
            out.append(f'<h{level} id="{anchor}">{render_inline(raw_heading)}</h{level}>')
            i += 1
            continue

        # Horizontal rule
        if re.match(r"^\s*([-*_])(?:\s*\1){2,}\s*$", line):
            out.append("<hr>")
            i += 1
            continue

        # GFM Table
        if "|" in line and i + 1 < n:
            alignments = parse_table_alignments(lines[i + 1])
            if alignments is not None:
                headers = split_table_row(line)
                i += 2
                body_rows: list[list[str]] = []
                while i < n and lines[i].strip() and "|" in lines[i]:
                    body_rows.append(split_table_row(lines[i]))
                    i += 1
                header_cells = []
                for idx, cell in enumerate(headers):
                    align = alignments[idx] if idx < len(alignments) else "left"
                    header_cells.append(f'<th style="text-align:{align}">{render_inline(cell)}</th>')
                rows_html = []
                for row in body_rows:
                    tds = []
                    for idx in range(max(len(headers), len(row))):
                        cell = row[idx] if idx < len(row) else ""
                        align = alignments[idx] if idx < len(alignments) else "left"
                        tds.append(f'<td style="text-align:{align}">{render_inline(cell)}</td>')
                    rows_html.append(f"<tr>{''.join(tds)}</tr>")
                out.append(
                    f'<div class="table-wrap"><table><thead><tr>{"".join(header_cells)}</tr></thead>'
                    f'<tbody>{"".join(rows_html)}</tbody></table></div>'
                )
                continue

        # Blockquote
        if re.match(r"^\s*>\s?", line):
            quote_lines: list[str] = []
            while i < n and (re.match(r"^\s*>\s?", lines[i]) or (lines[i].strip() and quote_lines)):
                if re.match(r"^\s*>\s?", lines[i]):
                    quote_lines.append(re.sub(r"^\s*>\s?", "", lines[i]))
                else:
                    break
                i += 1
            out.append(f"<blockquote>{render_markdown(chr(10).join(quote_lines))}</blockquote>")
            continue

        # Unordered or ordered list
        ul_match = re.match(r"^(\s*)[-*+]\s+(.*)$", line)
        ol_match = re.match(r"^(\s*)\d+\.\s+(.*)$", line)
        if ul_match or ol_match:
            is_ordered = ol_match is not None
            tag = "ol" if is_ordered else "ul"
            item_re = re.compile(r"^\s*\d+\.\s+(.*)$") if is_ordered else re.compile(r"^\s*[-*+]\s+(.*)$")
            items: list[str] = []
            while i < n:
                m = item_re.match(lines[i])
                if not m:
                    break
                item_text = m.group(1)
                i += 1
                # Continuation lines indented beneath the item
                while i < n and lines[i].startswith("  ") and not item_re.match(lines[i]):
                    item_text += " " + lines[i].strip()
                    i += 1
                task_match = re.match(r"^\[([ xX])\]\s+(.*)$", item_text)
                if task_match:
                    checked = " checked" if task_match.group(1).lower() == "x" else ""
                    items.append(
                        f'<li class="task"><input type="checkbox" disabled{checked}> '
                        f"{render_inline(task_match.group(2))}</li>"
                    )
                else:
                    items.append(f"<li>{render_inline(item_text)}</li>")
            out.append(f"<{tag}>{''.join(items)}</{tag}>")
            continue

        # Paragraph
        para_lines: list[str] = [line]
        i += 1
        while i < n and lines[i].strip():
            nxt = lines[i]
            if (
                re.match(r"^\s*(`{3,}|~{3,})", nxt)
                or re.match(r"^#{1,6}\s+", nxt)
                or re.match(r"^\s*>\s?", nxt)
                or re.match(r"^\s*([-*_])(?:\s*\1){2,}\s*$", nxt)
                or re.match(r"^\s*[-*+]\s+", nxt)
                or re.match(r"^\s*\d+\.\s+", nxt)
                or ("|" in nxt and i + 1 < n and parse_table_alignments(lines[i + 1]) is not None)
            ):
                break
            para_lines.append(nxt)
            i += 1
        out.append(f"<p>{render_inline(' '.join(s.strip() for s in para_lines))}</p>")

    return "\n".join(out)


COMMON_CSS = """
:root {
  color-scheme: light dark;
  --bg: #ffffff;
  --surface: #f6f8fa;
  --border: #d0d7de;
  --text: #1f2328;
  --muted: #656d76;
  --accent: #0969da;
  --code-bg: #f6f8fa;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #0d1117;
    --surface: #161b22;
    --border: #30363d;
    --text: #e6edf3;
    --muted: #8b949e;
    --accent: #58a6ff;
    --code-bg: #161b22;
  }
}
* { box-sizing: border-box; }
body {
  margin: 0;
  background: var(--bg);
  color: var(--text);
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif;
  line-height: 1.65;
  font-size: 15px;
}
.topbar {
  position: sticky;
  top: 0;
  z-index: 10;
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 10px 20px;
  background: var(--surface);
  border-bottom: 1px solid var(--border);
  font-size: 13px;
}
.topbar .path {
  font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
  font-weight: 600;
  word-break: break-all;
}
.topbar .actions {
  display: flex;
  align-items: center;
  gap: 12px;
  color: var(--muted);
}
.topbar a { color: var(--accent); text-decoration: none; }
.topbar a:hover { text-decoration: underline; }
main {
  max-width: 960px;
  margin: 0 auto;
  padding: 28px 24px 64px;
}
h1, h2, h3, h4, h5, h6 {
  margin-top: 1.5em;
  margin-bottom: 0.6em;
  line-height: 1.25;
}
h1 { font-size: 2em; padding-bottom: 0.3em; border-bottom: 1px solid var(--border); }
h2 { font-size: 1.5em; padding-bottom: 0.25em; border-bottom: 1px solid var(--border); }
a { color: var(--accent); }
code {
  font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
  font-size: 0.9em;
  background: var(--code-bg);
  padding: 0.15em 0.35em;
  border-radius: 5px;
}
.code-block {
  position: relative;
  margin: 1em 0;
}
.code-lang {
  position: absolute;
  top: 6px;
  right: 10px;
  font-size: 11px;
  color: var(--muted);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  text-transform: lowercase;
}
pre {
  background: var(--code-bg);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 14px 16px;
  overflow-x: auto;
  line-height: 1.5;
}
pre code { background: none; padding: 0; font-size: 13px; }
blockquote {
  margin: 1em 0;
  padding: 0.2em 1em;
  border-left: 4px solid var(--border);
  color: var(--muted);
}
.table-wrap { overflow-x: auto; margin: 1em 0; }
table { border-collapse: collapse; width: 100%; font-size: 14px; }
th, td { border: 1px solid var(--border); padding: 8px 12px; }
th { background: var(--surface); font-weight: 600; }
hr { border: none; border-top: 1px solid var(--border); margin: 2em 0; }
img { max-width: 100%; height: auto; border-radius: 6px; }
li.task { list-style: none; margin-left: -1.2em; }
.file-list { list-style: none; padding: 0; margin: 16px 0 0; }
.file-list li {
  display: flex;
  justify-content: space-between;
  align-items: center;
  gap: 12px;
  padding: 10px 12px;
  border-bottom: 1px solid var(--border);
}
.file-list .meta { color: var(--muted); font-size: 12px; white-space: nowrap; }
.badge {
  display: inline-block;
  font-size: 11px;
  padding: 1px 6px;
  border-radius: 999px;
  border: 1px solid var(--border);
  color: var(--muted);
  margin-right: 8px;
}
.open-form {
  display: flex;
  gap: 8px;
  margin: 16px 0 24px;
}
.open-form input {
  flex: 1;
  padding: 8px 12px;
  border: 1px solid var(--border);
  border-radius: 6px;
  background: var(--surface);
  color: var(--text);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 13px;
}
.open-form button {
  padding: 8px 14px;
  border: 1px solid var(--border);
  border-radius: 6px;
  background: var(--accent);
  color: #fff;
  font-weight: 600;
  cursor: pointer;
}
"""


def encode_view_path(resolved: Path, prefix: str = "/view") -> str:
    return prefix + quote(resolved.as_posix(), safe="/")


def render_markdown_page(resolved: Path, content: str, mtime_ns: int) -> str:
    body_html = render_markdown(content)
    title = html.escape(resolved.name)
    path_display = html.escape(resolved.as_posix())
    raw_href = encode_view_path(resolved, "/raw")
    mtime_url = f"/_mtime?path={quote(resolved.as_posix(), safe='')}"
    return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{title}</title>
  <style>{COMMON_CSS}</style>
</head>
<body>
  <header class="topbar">
    <div class="path">{path_display}</div>
    <div class="actions">
      <a href="/">Index</a>
      <a href="{raw_href}">Raw</a>
      <label><input type="checkbox" id="live" checked> Auto-reload</label>
    </div>
  </header>
  <main>
    {body_html}
  </main>
  <script>
    (function() {{
      let lastMtime = {mtime_ns};
      const checkbox = document.getElementById("live");
      setInterval(async () => {{
        if (!checkbox || !checkbox.checked || document.hidden) return;
        try {{
          const res = await fetch({json.dumps(mtime_url)}, {{ cache: "no-store" }});
          if (!res.ok) return;
          const data = await res.json();
          if (data.mtime_ns && data.mtime_ns !== lastMtime) {{
            lastMtime = data.mtime_ns;
            location.reload();
          }}
        }} catch (_err) {{}}
      }}, 1500);
    }})();
  </script>
</body>
</html>
"""


def render_index_page(workspace_name: str) -> str:
    tmp_dir = Path("/tmp")
    entries: list[tuple[float, Path]] = []
    try:
        for entry in tmp_dir.iterdir():
            if entry.is_file() and entry.suffix.lower() in VIEWABLE_EXTENSIONS:
                try:
                    entries.append((entry.stat().st_mtime, entry.resolve()))
                except OSError:
                    continue
    except OSError:
        pass

    entries.sort(key=lambda item: item[0], reverse=True)
    rows: list[str] = []
    for _mtime, path in entries[:MAX_INDEX_FILES]:
        ext = path.suffix.lower().lstrip(".")
        href = encode_view_path(path, "/view")
        size_kb = path.stat().st_size / 1024
        rows.append(
            f'<li><div><span class="badge">{html.escape(ext)}</span>'
            f'<a href="{href}">{html.escape(path.as_posix())}</a></div>'
            f'<span class="meta">{size_kb:.1f} KB</span></li>'
        )

    list_html = (
        f'<ul class="file-list">{"".join(rows)}</ul>'
        if rows
        else '<p style="color:var(--muted)">No .html or .md files in /tmp yet.</p>'
    )
    ws_label = html.escape(workspace_name or "workspace")
    return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Files · {ws_label}</title>
  <style>{COMMON_CSS}</style>
</head>
<body>
  <header class="topbar">
    <div class="path">Workspace File Viewer · {ws_label}</div>
    <div class="actions"><span>/tmp, $HOME, /instance_storage</span></div>
  </header>
  <main>
    <form class="open-form" action="/view" method="get">
      <input type="text" name="path" placeholder="/tmp/report.html or /instance_storage/.../plan.md" required>
      <button type="submit">Open</button>
    </form>
    <h2>Recent files in /tmp</h2>
    {list_html}
  </main>
</body>
</html>
"""


class FileViewerServer(ThreadingHTTPServer):
    allow_reuse_address = True

    def __init__(self, server_address: tuple[str, int], workspace_name: str) -> None:
        self.workspace_name = workspace_name
        self.allowed_roots = build_allowed_roots()
        self.home = Path.home().resolve()
        super().__init__(server_address, FileViewerHandler)


class FileViewerHandler(BaseHTTPRequestHandler):
    server: FileViewerServer  # type: ignore[assignment]

    def log_message(self, format: str, *args: Any) -> None:
        # Keep logs quiet unless explicitly enabled.
        if os.environ.get("WMUX_FILES_VERBOSE") == "1":
            super().log_message(format, *args)

    def _send_bytes(
        self,
        status: HTTPStatus,
        body: bytes,
        content_type: str,
        head_only: bool = False,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if not head_only:
            self.wfile.write(body)

    def _send_json(self, status: HTTPStatus, payload: dict[str, Any], head_only: bool = False) -> None:
        self._send_bytes(
            status,
            json.dumps(payload).encode("utf-8"),
            "application/json; charset=utf-8",
            head_only=head_only,
        )

    def _handle(self, head_only: bool = False) -> None:
        parsed = urlparse(self.path)
        route = parsed.path

        if route == "/_health":
            self._send_json(
                HTTPStatus.OK,
                {
                    "ok": True,
                    "workspace": self.server.workspace_name,
                    "pid": os.getpid(),
                },
                head_only=head_only,
            )
            return

        if route == "/_mtime":
            qs = parse_qs(parsed.query)
            raw_path = qs.get("path", [""])[0]
            resolved, status, err = resolve_allowed_file(
                raw_path, self.server.allowed_roots, self.server.home
            )
            if resolved is None:
                self._send_json(status, {"error": err}, head_only=head_only)
                return
            self._send_json(
                HTTPStatus.OK,
                {"mtime_ns": resolved.stat().st_mtime_ns},
                head_only=head_only,
            )
            return

        if route in ("", "/"):
            page = render_index_page(self.server.workspace_name).encode("utf-8")
            self._send_bytes(HTTPStatus.OK, page, "text/html; charset=utf-8", head_only=head_only)
            return

        if route == "/view":
            qs = parse_qs(parsed.query)
            raw_path = qs.get("path", [""])[0]
            resolved, status, err = resolve_allowed_file(
                raw_path, self.server.allowed_roots, self.server.home
            )
            if resolved is None:
                self._send_bytes(
                    status, err.encode("utf-8"), "text/plain; charset=utf-8", head_only=head_only
                )
                return
            location = encode_view_path(resolved, "/view")
            self.send_response(HTTPStatus.FOUND)
            self.send_header("Location", location)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if route.startswith("/view/"):
            raw_path = "/" + unquote(route[len("/view/"):])
            self._serve_file(raw_path, render_md=True, head_only=head_only)
            return

        if route.startswith("/raw/"):
            raw_path = "/" + unquote(route[len("/raw/"):])
            self._serve_file(raw_path, render_md=False, head_only=head_only)
            return

        self._send_bytes(
            HTTPStatus.NOT_FOUND,
            b"Not found. Try / or /view/tmp/<file>.html",
            "text/plain; charset=utf-8",
            head_only=head_only,
        )

    def _serve_file(self, raw_path: str, *, render_md: bool, head_only: bool) -> None:
        resolved, status, err = resolve_allowed_file(
            raw_path, self.server.allowed_roots, self.server.home
        )
        if resolved is None:
            self._send_bytes(
                status, err.encode("utf-8"), "text/plain; charset=utf-8", head_only=head_only
            )
            return

        ext = resolved.suffix.lower()
        try:
            if render_md and ext in MARKDOWN_EXTENSIONS:
                text = resolved.read_text(encoding="utf-8", errors="replace")
                page = render_markdown_page(resolved, text, resolved.stat().st_mtime_ns)
                self._send_bytes(
                    HTTPStatus.OK,
                    page.encode("utf-8"),
                    "text/html; charset=utf-8",
                    head_only=head_only,
                )
                return

            data = resolved.read_bytes()
        except OSError as exc:
            self._send_bytes(
                HTTPStatus.INTERNAL_SERVER_ERROR,
                f"Failed to read file: {exc}".encode("utf-8"),
                "text/plain; charset=utf-8",
                head_only=head_only,
            )
            return

        if not render_md and ext in (HTML_EXTENSIONS | MARKDOWN_EXTENSIONS):
            content_type = "text/plain; charset=utf-8"
        elif ext in HTML_EXTENSIONS:
            content_type = "text/html; charset=utf-8"
        else:
            guessed, _ = mimetypes.guess_type(resolved.name)
            content_type = guessed or "application/octet-stream"
            if content_type.startswith("text/") or content_type == "application/json":
                content_type += "; charset=utf-8"

        self._send_bytes(HTTPStatus.OK, data, content_type, head_only=head_only)

    def do_GET(self) -> None:
        self._handle(head_only=False)

    def do_HEAD(self) -> None:
        self._handle(head_only=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Read-only HTML/Markdown viewer for workspaces")
    parser.add_argument("--host", default=os.environ.get("WMUX_FILES_HOST", DEFAULT_HOST))
    parser.add_argument(
        "--port", type=int, default=int(os.environ.get("WMUX_FILES_PORT", str(DEFAULT_PORT)))
    )
    parser.add_argument("--pid-file", default="")
    args = parser.parse_args()

    workspace_name = os.environ.get("WORKSPACE_NAME", "")
    server = FileViewerServer((args.host, args.port), workspace_name=workspace_name)

    pid_path = Path(args.pid_file) if args.pid_file else None
    if pid_path is not None:
        pid_path.parent.mkdir(parents=True, exist_ok=True)
        pid_path.write_text(f"{os.getpid()}\n", encoding="utf-8")

    def shutdown_handler(_signum: int, _frame: Any) -> None:
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, shutdown_handler)
    signal.signal(signal.SIGINT, shutdown_handler)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        if pid_path is not None:
            try:
                if pid_path.read_text(encoding="utf-8").strip() == str(os.getpid()):
                    pid_path.unlink()
            except OSError:
                pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
