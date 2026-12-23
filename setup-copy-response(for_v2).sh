#!/usr/bin/env bash
# Install and configure OpenCode copy-response prompt button.
# Self-contained installer: writes plugin files, installs dependencies, and
# registers the plugin in the global OpenCode V2 cli.json.
set -euo pipefail

CONFIG_DIR="${OPENCODE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
PLUGIN_DIR="$CONFIG_DIR/plugins/copy-response"
CLI_JSON="$CONFIG_DIR/cli.json"
INSTALL_DEPS=1

for arg in "$@"; do
  case "$arg" in
    --no-deps) INSTALL_DEPS=0 ;;
    -h|--help)
      echo "Usage: $0 [--no-deps]"
      echo "  --no-deps  skip npm install"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

command -v python3 >/dev/null 2>&1 || {
  echo "python3 is required" >&2
  exit 1
}
if [ "$INSTALL_DEPS" -eq 1 ]; then
  command -v npm >/dev/null 2>&1 || {
    echo "npm is required (or pass --no-deps)" >&2
    exit 1
  }
fi

mkdir -p "$PLUGIN_DIR"

cat >"$PLUGIN_DIR/package.json" <<'JSON'
{
  "name": "opencode-copy-response",
  "version": "0.1.0",
  "private": true,
  "type": "module",
  "exports": {
    "./tui": "./tui.tsx"
  },
  "dependencies": {
    "@opencode/plugin": "2.6.7",
    "@opentui/core": "0.9.18",
    "@opentui/solid": "0.9.18",
    "solid-js": "1.9.17"
  }
}
JSON

cat >"$PLUGIN_DIR/tui.tsx" <<'TSX'
/** @jsxImportSource @opentui/solid */
import { Show, createSignal } from "solid-js"
import { Plugin } from "@opencode/plugin/tui"

type MessageLike = {
  type?: string
  content?: ReadonlyArray<{ type?: string; text?: string }>
}

function lastAssistantText(context: { data: { session: { message: { list(sessionID: string): readonly unknown[] } } } }, sessionID: string): string | undefined {
  const messages = context.data.session.message.list(sessionID) as readonly MessageLike[]
  let message: MessageLike | undefined
  for (let i = messages.length - 1; i >= 0; i--) {
    if (messages[i]?.type === "assistant") {
      message = messages[i]
      break
    }
  }
  if (!message) return undefined

  const text = (message.content ?? [])
    .filter((part) => part.type === "text" && typeof part.text === "string")
    .map((part) => part.text as string)
    .join("\n")
    .trim()
  return text || undefined
}

function nativeCopy(text: string): boolean {
  const stdin = new TextEncoder().encode(text)
  const commands = [
    ["wl-copy"],
    ["xclip", "-selection", "clipboard"],
    ["xsel", "--clipboard", "--input"],
    ["pbcopy"],
  ]
  const bun = (globalThis as any).Bun
  if (!bun?.spawnSync) return false
  for (const cmd of commands) {
    try {
      const result = bun.spawnSync({ cmd, stdin, stdout: "ignore", stderr: "ignore" })
      if (result?.exitCode === 0) return true
    } catch {}
  }
  return false
}

export default Plugin.define({
  id: "copy-response",
  setup(context) {
    const [copied, setCopied] = createSignal(false)
    let timer: ReturnType<typeof setTimeout> | undefined

    const copy = (sessionID: string | undefined) => {
      if (!sessionID) return
      const text = lastAssistantText(context, sessionID)
      if (!text) {
        context.ui.toast.show({ variant: "error", message: "No assistant response to copy" })
        return
      }
      const ok = nativeCopy(text) || context.renderer.copyToClipboardOSC52(text)
      context.ui.toast.show({
        variant: ok ? "success" : "error",
        message: ok ? "Response copied to clipboard" : "Failed to copy response",
      })
      if (!ok) return
      setCopied(true)
      if (timer) clearTimeout(timer)
      timer = setTimeout(() => setCopied(false), 1500)
    }

    context.ui.slot({
      append: "prompt.footer.status",
      render: (props) => (
        <Show when={props.sessionID}>
          <box
            flexDirection="row"
            gap={1}
            flexShrink={0}
            onMouseUp={(event: any) => {
              if (context.renderer.getSelection()?.getSelectedText()) return
              event?.preventDefault?.()
              event?.stopPropagation?.()
              copy(props.sessionID)
            }}
          >
            <text fg={copied() ? context.theme.text.feedback.success.base : context.theme.text.muted.base}>
              {copied() ? "✓ Copied" : "⧉ Copy"}
            </text>
          </box>
        </Show>
      ),
    })

    return () => {
      if (timer) clearTimeout(timer)
    }
  },
})
TSX

if [ "$INSTALL_DEPS" -eq 1 ]; then
  echo "Installing plugin dependencies..."
  (cd "$PLUGIN_DIR" && npm install --no-audit --no-fund --loglevel=error)
fi

if [ -f "$CLI_JSON" ]; then
  cp "$CLI_JSON" "$CLI_JSON.bak-setup-copy-response"
fi

CLI_JSON="$CLI_JSON" PLUGIN_DIR="$PLUGIN_DIR" python3 - <<'PY'
import json
import os

path = os.environ["CLI_JSON"]
plugin = os.environ["PLUGIN_DIR"]
os.makedirs(os.path.dirname(path), exist_ok=True)

data = {}
if os.path.exists(path):
    with open(path, "r", encoding="utf-8") as handle:
        try:
            data = json.load(handle)
        except json.JSONDecodeError:
            raise SystemExit(f"Cannot parse {path}: fix or remove it first")

if not isinstance(data, dict):
    raise SystemExit(f"{path} must contain a JSON object")

data.setdefault("$schema", "https://opencode.ai/v2/cli.json")

plugins = data.get("plugins") or []
if isinstance(plugins, str):
    plugins = [plugins]
elif not isinstance(plugins, list):
    plugins = []
if plugin not in plugins:
    plugins.append(plugin)
data["plugins"] = plugins

keybinds = data.get("keybinds")
if not isinstance(keybinds, dict):
    keybinds = {}
if "messages.copy" not in keybinds:
    keybinds["messages.copy"] = ["<leader>y", "ctrl+alt+c"]
data["keybinds"] = keybinds

tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as handle:
    json.dump(data, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
os.replace(tmp, path)
PY

echo "Done."
echo "Plugin: $PLUGIN_DIR"
echo "Config: $CLI_JSON"
