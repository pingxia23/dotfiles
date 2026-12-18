import { spawn } from "node:child_process";
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { extname, isAbsolute, join, resolve } from "node:path";

const VIEWABLE_EXTENSIONS = new Set([".html", ".htm", ".md", ".markdown"]);
const WRITE_TOOLS = new Set(["write", "edit"]);

function getAllowedRoots(homeDir) {
  const roots = ["/tmp", homeDir, "/instance_storage", "/workspace"];
  const resolved = new Set();
  for (const root of roots) {
    resolved.add(root);
    try {
      resolved.add(realpathSync(root));
    } catch {
      // Root does not exist on this host.
    }
  }
  return Array.from(resolved);
}

function isUnderAllowedRoot(filePath, allowedRoots) {
  return allowedRoots.some(
    (root) => filePath === root || filePath.startsWith(`${root}/`),
  );
}

function encodeUrlPath(absPath) {
  return absPath
    .split("/")
    .map((segment) => encodeURIComponent(segment))
    .join("/");
}

function resolveBaseUrl({
  stateDir,
  appName,
  workspaceName,
}) {
  const baseUrlFile = join(stateDir, "base_url");
  try {
    const cached = readFileSync(baseUrlFile, "utf8").trim();
    if (cached) {
      return cached.replace(/\/+$/, "");
    }
  } catch {
    // Fall back to workspace name convention.
  }
  if (!workspaceName) {
    return null;
  }
  return `http://${appName}.${workspaceName}.localhost:53100`;
}

function expandPath(rawPath, cwd, homeDir) {
  if (rawPath === "~") {
    return homeDir;
  }
  if (rawPath.startsWith("~/")) {
    return join(homeDir, rawPath.slice(2));
  }
  return isAbsolute(rawPath) ? rawPath : resolve(cwd, rawPath);
}

export function buildWorkspaceFileUrl(
  rawPath,
  {
    cwd = process.cwd(),
    homeDir = homedir(),
    stateDir = join(
      process.env.XDG_STATE_HOME || join(homeDir, ".local", "state"),
      "wmux-files",
    ),
    appName = process.env.WMUX_FILES_APP_NAME || "files",
    workspaceName = process.env.WORKSPACE_NAME || "",
  } = {},
) {
  if (typeof rawPath !== "string" || !rawPath.trim()) {
    return null;
  }
  const expanded = expandPath(rawPath.trim(), cwd, homeDir);
  let targetPath = expanded;
  try {
    targetPath = realpathSync(expanded);
  } catch {
    // Keep expanded path if file is transient.
  }
  if (!VIEWABLE_EXTENSIONS.has(extname(targetPath).toLowerCase())) {
    return null;
  }
  const allowedRoots = getAllowedRoots(homeDir);
  if (!isUnderAllowedRoot(targetPath, allowedRoots)) {
    return null;
  }
  const baseUrl = resolveBaseUrl({ stateDir, appName, workspaceName });
  if (!baseUrl) {
    return null;
  }
  return `${baseUrl}/view${encodeUrlPath(targetPath)}`;
}

function ensureServerInBackground(homeDir) {
  const binPath = join(homeDir, "dotfiles", "bin", "wmux-files");
  if (!existsSync(binPath)) {
    return;
  }
  try {
    const child = spawn(binPath, ["ensure"], {
      detached: true,
      stdio: "ignore",
    });
    child.unref();
  } catch {
    // Never interrupt Pi if the helper cannot launch.
  }
}

export function createWorkspaceFileLinksExtension({
  inWorkspace = process.env.IN_WORKSPACE === "1" ||
    Boolean(process.env.WORKSPACE_NAME),
  homeDir = homedir(),
  stateDir = join(
    process.env.XDG_STATE_HOME || join(homeDir, ".local", "state"),
    "wmux-files",
  ),
  appName = process.env.WMUX_FILES_APP_NAME || "files",
  workspaceName = process.env.WORKSPACE_NAME || "",
  ensureServer = () => ensureServerInBackground(homeDir),
} = {}) {
  return (pi) => {
    if (!inWorkspace) {
      return;
    }

    pi.on("session_start", () => {
      ensureServer();
    });

    pi.on("tool_result", (event, ctx) => {
      if (event.isError || !WRITE_TOOLS.has(event.toolName)) {
        return undefined;
      }
      const rawPath = event.input?.path;
      const url = buildWorkspaceFileUrl(rawPath, {
        cwd: ctx?.cwd || process.cwd(),
        homeDir,
        stateDir,
        appName,
        workspaceName,
      });
      if (!url) {
        return undefined;
      }

      const content = Array.isArray(event.content) ? [...event.content] : [];
      const alreadyIncluded = content.some(
        (item) => item?.type === "text" && item.text?.includes(url),
      );
      if (alreadyIncluded) {
        return undefined;
      }

      content.push({
        type: "text",
        text: `View in cmux: ${url}`,
      });
      return { content };
    });
  };
}

export default createWorkspaceFileLinksExtension();
