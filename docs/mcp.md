# Local agents (MCP)

Rota can act as a local [Model Context Protocol](https://modelcontextprotocol.io) server so an AI agent running on this Mac (Claude Code, Claude Desktop, or any MCP client) can customize nearly all of Rota: HUD layers and tiles, macros, hotkeys, taps and swipes, bookmarks, voice keywords, profiles, and the general, cursor, scroll and gesture settings.

It is **off by default** and **device-only**. Nothing about it syncs.

## Turning it on

Settings → General → **Agents (MCP)** → *Allow local agents (MCP)*.

While it is on, the app listens on a Unix socket at
`~/Library/Application Support/Rota/MCP/bridge.sock` (directory `0700`, socket `0600`). Every connection is checked with `getpeereid`, so only processes running as the same macOS user are answered. Turning the toggle off removes the socket.

## Connecting a client

The MCP server itself is a small stdio helper inside the app bundle. It holds no settings; every tool call is forwarded to the running app over the socket, and the app validates and applies it on the main thread through the normal settings store, so changes persist, encrypt and sync exactly like edits made in Settings.

Claude Code:

```sh
claude mcp add --scope user rota -- /Applications/Rota.app/Contents/MacOS/rota-mcp
```

Claude Desktop and other JSON-configured clients:

```json
{
  "mcpServers": {
    "rota": {
      "command": "/Applications/Rota.app/Contents/MacOS/rota-mcp"
    }
  }
}
```

Both snippets are available with a Copy button in the Agents (MCP) card. `tools/list` works even when the app is closed; `tools/call` needs the app running with the toggle on and otherwise returns a clear message.

## Tools

| Tool | Writes | What it does |
| --- | --- | --- |
| `get_settings_summary` | no | Counts of bookmarks, HUDs, macros, actions and keyword sets. |
| `list_bookmarks` | no | Website bookmarks with URL, browser and `action_id`. |
| `add_bookmarks` | yes | Add up to 200 http(s) bookmarks per call (`url`, optional `name`, `browser`: chrome/safari/default). Duplicates and invalid URLs are reported, not added. |
| `remove_bookmark` | yes | Remove the bookmark with a given URL. |
| `list_actions` | no | Actions from the Actions list with ids, groups, details and keyword sets; filter by `query`, `group`, page with `limit`/`offset`. |
| `set_action_keywords` | yes | Replace the voice keyword sets of one action (`keyword_sets`: up to 20 sets of up to 12 phrases). An empty list clears them. |
| `list_huds` | no | Main HUD and each layer: id, name, map position, slot directions and tiles. |
| `set_hud_tile` | yes | Put a destination or an empty `group` in a slot. `topLeft/up` reaches inside a group. Replacing a group needs `replace_group: true`. |
| `clear_hud_tile` | yes | Empty one slot. Removing a group needs `remove_group: true`. |
| `move_hud_tile` | yes | Move a tile; an occupied target slot swaps. |
| `create_hud` | yes | Add a HUD layer: empty, from a template or built-in. |
| `update_hud` | yes | Rename, reposition (`swap: true` trades places), resize, or limit a HUD to named computers. |
| `delete_hud` | yes | Needs `confirm: true`. Lists the hotkeys, gestures and tiles that stop working. |
| `list_macros` | no | Macros with their steps, delay, scope and hotkey. |
| `create_macro`, `update_macro` | yes | Steps are `keys`, `open_app` or `text`, up to 32. |
| `delete_macro` | yes | Needs `confirm: true`. Lists what stops working. |
| `list_hotkeys` | no | Global hotkeys and those active while a HUD is open. |
| `set_hotkey`, `remove_hotkey` | yes | Global, or inside one HUD with `in_hud`. Taking a used key needs `replace: true`. |
| `list_gestures` | no | Taps and swipes by default, per app and per HUD. |
| `set_gesture`, `clear_gesture` | yes | Everywhere, or with `in_app` or `in_hud`. Changing an assigned gesture needs `replace: true`. |
| `get_settings` | no | General, HUD, cursor, scroll, dragging and gesture settings. |
| `update_settings` | yes | Change any of them. `tools/list` gives each range. |
| `list_profiles` | no | Profiles, and which is active. |
| `create_profile`, `switch_profile` | yes | A new profile copies the current one or starts from defaults, and becomes active. |
| `export_settings` | no | Every setting as one YAML document, without API keys. |
| `import_settings` | yes | Replace all settings with an edited copy of that document. Lists what changes; `dry_run: true` saves nothing. The old settings stay under Settings → Sync & backup → Restore. |
| `sync_status`, `sync_now` | no | Where settings sync and the last result; start a sync. |
| `batch_edit` | yes | Up to 100 edits, applied all together or not at all. `dry_run: true` checks them and changes nothing. |

A destination is exactly one of `action_id`, `url`, `app_bundle_id`, `macro`, `open_hud` or `send_keys`. Keys are written like `cmd+shift+k`.

Batch edits run in order, so a later edit can use a HUD or macro created by an earlier one. If any fail, the error lists every failure by position. Profile tools can't be part of a batch.

Generated built-in HUDs (Chrome tabs, recent apps, Slack channels, window manager and so on) are listed but not editable.

## What agents can never do

- Run actions, macros, shortcuts or send keystrokes.
- Read or change API keys, sync credentials, the vault, or where settings sync.
- Change launch at login or pause Rota through an import, or grant Chrome history access.
- Reach the app from another user account or over the network.

Requests and responses are capped at 1 MB and 8 MB, sockets time out after 10–15 seconds, and the helper exits cleanly when its client closes stdin.

## Troubleshooting

- *"Rota is not accepting agent connections"*: open the app and turn on the toggle in General → Agents (MCP).
- *"Another Rota is already serving local agents"*: a second copy of the app is running; quit it.
- The helper path is fixed to `/Applications/Rota.app`. If the app lives elsewhere, point the client at that bundle's `Contents/MacOS/rota-mcp`.

Tests: `Rota/Tests/MCPTests.swift` (tool validation, socket framing, peer checks and the JSON-RPC state machine), run by `Rota/test.sh`.
