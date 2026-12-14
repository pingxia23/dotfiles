import { execFile } from "node:child_process";
import { appendFile, mkdir } from "node:fs/promises";
import { homedir, hostname } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);
const MAX_ATTEMPTS = 3;
const MAX_SECTION_BLOCKS = 48;
const MAX_SECTION_TEXT_LENGTH = 3_000;
const REQUEST_TIMEOUT_MS = 10_000;
const RETRY_DELAY_MS = 1_000;
const TRUNCATION_NOTICE = "\n\n_Output truncated to fit Slack._";

async function getGitBranch(cwd) {
  try {
    const { stdout } = await execFileAsync(
      "git",
      ["-C", cwd, "rev-parse", "--abbrev-ref", "HEAD"],
      { timeout: 2_000 },
    );
    return stdout.trim() || "N/A";
  } catch {
    return "N/A";
  }
}

async function writeLog(message) {
  const logDir = join(homedir(), ".pi", "agent");
  await mkdir(logDir, { recursive: true });
  await appendFile(
    join(logDir, "notify-hooks.log"),
    `${new Date().toISOString()} ${message}\n`,
  );
}

async function safeWriteLog(log, message) {
  try {
    await log(message);
  } catch {
    // Notification logging must not affect Pi.
  }
}

export function splitSectionText(message) {
  const characters = Array.from(message);
  const sections = [];

  for (
    let offset = 0;
    offset < characters.length && sections.length < MAX_SECTION_BLOCKS;
    offset += MAX_SECTION_TEXT_LENGTH
  ) {
    const isLastSection = sections.length === MAX_SECTION_BLOCKS - 1;
    const hasMoreText =
      characters.length - offset > MAX_SECTION_TEXT_LENGTH;

    if (isLastSection && hasMoreText) {
      const contentLength =
        MAX_SECTION_TEXT_LENGTH - Array.from(TRUNCATION_NOTICE).length;
      sections.push(
        `${characters.slice(offset, offset + contentLength).join("")}${TRUNCATION_NOTICE}`,
      );
      break;
    }

    sections.push(
      characters.slice(offset, offset + MAX_SECTION_TEXT_LENGTH).join(""),
    );
  }

  return sections;
}

const KIND_LABELS = Object.freeze({
  done: ":white_check_mark: Done",
  blocked: ":octagonal_sign: Blocked",
  question: ":question: Question",
});

const PARAMETERS = Object.freeze({
  type: "object",
  properties: {
    kind: {
      type: "string",
      enum: Object.keys(KIND_LABELS),
      description:
        "done: a long task the user is waiting on finished. blocked: you cannot continue without the user. question: you need the user's decision.",
    },
    message: {
      type: "string",
      description:
        "1-3 short sentences: what the user needs to know or do first.",
    },
  },
  required: ["kind", "message"],
  additionalProperties: false,
});

function buildPayload({ kind, message, branch, cwd, host, sessionId, model }) {
  const sections = splitSectionText(message).map((text) => ({
    type: "section",
    text: { type: "mrkdwn", text },
  }));

  return {
    blocks: [
      {
        type: "header",
        text: {
          type: "plain_text",
          text: `${KIND_LABELS[kind]} · ${host} · ${branch}`,
          emoji: true,
        },
      },
      ...sections,
      {
        type: "context",
        elements: [
          { type: "mrkdwn", text: `*Dir:* ${cwd}` },
          { type: "mrkdwn", text: `*Session:* ${sessionId}` },
          { type: "mrkdwn", text: `*Model:* ${model}` },
        ],
      },
    ],
  };
}

async function postPayload({ fetchImpl, sleep, webhookUrl, payload }) {
  let lastError;

  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt += 1) {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);

    try {
      const response = await fetchImpl(webhookUrl, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(payload),
        signal: controller.signal,
      });

      if (!response.ok) {
        throw new Error(`Slack returned HTTP ${response.status}`);
      }

      return;
    } catch (error) {
      lastError = error;
    } finally {
      clearTimeout(timeout);
    }

    if (attempt < MAX_ATTEMPTS) {
      await sleep(RETRY_DELAY_MS);
    }
  }

  throw lastError;
}

export function createSlackNotifyExtension({
  webhookUrl = process.env.AI_SLACK_WEBHOOK_URL,
  fetchImpl = globalThis.fetch,
  branchResolver = getGitBranch,
  host = hostname(),
  log = writeLog,
  sleep = (duration) => new Promise((resolve) => setTimeout(resolve, duration)),
} = {}) {
  return (pi) => {
    if (!webhookUrl) {
      return;
    }

    pi.registerTool({
      name: "notify_user",
      label: "Notify user",
      description:
        "Send the user a Slack message when they must know: a long task they are waiting on finished, or you are blocked or need their decision. Never for routine turns, progress updates, or quick answers.",
      parameters: PARAMETERS,
      async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
        const kind = KIND_LABELS[params?.kind] ? params.kind : "done";
        const message =
          typeof params?.message === "string" ? params.message.trim() : "";
        if (!message) {
          return {
            content: [{ type: "text", text: "Not sent: message is empty." }],
            details: { sent: false },
          };
        }

        try {
          const cwd = ctx?.cwd || process.cwd();
          const branch = await branchResolver(cwd);
          const payload = buildPayload({
            kind,
            message,
            branch,
            cwd,
            host,
            sessionId: ctx?.sessionManager?.getSessionId() || "N/A",
            model: ctx?.model?.id || "N/A",
          });

          await postPayload({ fetchImpl, sleep, webhookUrl, payload });
          await safeWriteLog(log, `notify_user ${kind} sent`);
          return {
            content: [{ type: "text", text: "Sent to Slack." }],
            details: { sent: true },
          };
        } catch (error) {
          await safeWriteLog(log, `notify_user ${kind} failed: ${error.message}`);
          return {
            content: [
              { type: "text", text: `Not sent: ${error.message}` },
            ],
            details: { sent: false },
          };
        }
      },
    });
  };
}

export default createSlackNotifyExtension();
