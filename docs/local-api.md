# Local API

Shell scripts and other programs on this Mac can read and edit Rota's settings with the same tools that [MCP agents](mcp.md) use. The command line, MCP and the raw socket all go through the running app, so changes save and sync like edits made in Settings.

The API is **off by default**, answers only the macOS user running Rota, and never opens a network port.

## Set up

1. Open Settings → General → **Agents (MCP)** and turn on **Allow local agents (MCP)**.
2. Use the helper inside the app. A symlink makes it shorter to type:

```sh
mkdir -p ~/.local/bin
ln -s /Applications/Rota.app/Contents/MacOS/rota-mcp ~/.local/bin/rota-mcp
```

The examples below assume `~/.local/bin` is on your `PATH`. The card shows when Rota last received a request and which MCP client connected most recently.

## Commands

| Command | Result |
| --- | --- |
| `rota-mcp tools` | Every tool, with `<required>` and `[optional]` arguments. |
| `rota-mcp tools <tool>` | One tool's JSON schema. |
| `rota-mcp tools --json` | Every tool as a JSON array. |
| `rota-mcp call <tool> '<json>'` | Calls a tool and prints its result, which is JSON. |
| `rota-mcp call <tool>` | The same, with the arguments piped in on stdin (`-` reads stdin explicitly). |
| `rota-mcp` | The MCP stdio server. This is what agents launch. |

`tools` works while Rota is closed; `call` needs the app running. The list comes from the installed version, so use it rather than a copied list of names.

Results go to stdout and errors to stderr, with these exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Done. |
| 1 | Rota refused the call. The message says why. |
| 2 | Unknown command or tool, or invalid JSON. Nothing was sent. |
| 3 | Rota is closed, the setting is off, or the app did not answer. |

If the message for code 3 is "Rota did not answer", a write may still have been applied. Read the setting before you retry.

## From a script

```sh
#!/bin/zsh
set -euo pipefail

# Read, then pick out fields with jq.
rota-mcp call list_bookmarks | jq -r '.bookmarks[].url'

# Let jq build the arguments so quoting is always right.
jq -n --arg url "https://example.com" --arg name "Example" \
  '{bookmarks: [{url: $url, name: $name}]}' | rota-mcp call add_bookmarks

# Tell "Rota is unavailable" apart from a refused call.
code=0
rota-mcp call list_huds > huds.json || code=$?
if [[ $code -eq 3 ]]; then
  echo "Rota is not available; skipping." >&2
fi
```

When a tool accepts arguments and you pass none, `call` reads stdin until it closes. Inside a `while read` loop, or under a process that keeps stdin open, pass `'{}'`.

## Without the helper

The socket is `~/Library/Application Support/Rota/MCP/bridge.sock`. Each connection carries one request line and one response line, both JSON and ending in a newline:

```sh
printf '%s\n' '{"tool":"tools/list"}' \
  | nc -U "$HOME/Library/Application Support/Rota/MCP/bridge.sock"
```

- Request: `{"tool": "<name>", "arguments": {…}}`. `arguments` is optional.
- Response: `{"ok": true, "text": "…"}`. `text` holds the result as a JSON string, or the error message when `ok` is false.
- `tools/list` returns the tool schemas. `hello`, with an optional `client` name, returns the app version and shows that name in Settings.
- Requests are limited to 1 MB and responses to 8 MB. Rota drops a connection that sends nothing for 10 seconds.

## Security

- The socket exists only while the setting is on. It is mode `0600` in a `0700` directory, and Rota checks each caller's user ID.
- There is no password: any program you run as this macOS user can use the API while it is on.
- The tools cannot run actions, send keystrokes, or read credentials.

`ROTA_SOCKET=/path/to/bridge.sock` points the helper at another socket, for tests and development builds.

Tests: `Rota/Tests/LocalAPITests.swift` runs the compiled helper against a private socket.
