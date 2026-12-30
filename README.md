# Antigravity Ultra for Godot 4.8

Native **Godot 4.8** editor addon (`res://addons/antigravity_ultra/`) providing:

1. **Direct In-Editor Antigravity Agents (`agy acp` / ACP v1)**: Drives the unmodified official Antigravity CLI ACP server over non-blocking JSON-RPC 2.0 pipes (`OS.execute_with_pipe`).
2. **Direct Google Account Login & Google AI Ultra Access**:
   - **Unified Antigravity Sign-In** (`oauth-personal` / **Continue with Google**) unlocks your Google AI Ultra plan models (**Gemini Neon**, **Gemini Carbon**, **Gemini Helium**, **Gemini Hydrogen**, **Orchestrator**), `Low`–`Max` thinking levels, 20x Ultra quotas, `/usage`, and `/credits`, plus `terminal-login` (`agy acp --login`), `gemini-api-key` (Ultra API credits / BYOK), and `agent-platform` (Vertex AI).
   - **Direct 30 TB Google One Cloud Storage (OAuth 2.0 PKCE `S256`)** connects straight to your Google Drive API v3 storage with encrypted local token storage (`user://antigravity_google_oauth.enc`, never inside `res://`).
3. **30 TB Google One Cloud Vault**:
   - Live storage meter (`Used / 30.00 TB`, Drive, Trash, Free space, automatic tier badge).
   - Streaming large-asset downloads straight into `res://` with automatic `EditorFileSystem.scan()`.
   - Chunked **4 MiB Google Drive v3 Resumable Uploads** (`uploadType=resumable` over `HTTPClient`) so multi-GB `.blend`, `.glb`, `.exr`, and `.pck` assets never spike RAM.
   - One-click **`ZIPPacker` Full Project Snapshot Backups** to `Godot Antigravity Vault/<ProjectName>/Snapshots/`.
   - Team/multi-machine asset offload sync via `res://antigravity_vault_manifest.json`.
4. **Embedded Live Godot 4.8 MCP Server (`127.0.0.1:<port>/mcp`)**:
   - Loopback-only Streamable HTTP server protected by `Host` check and per-session CSPRNG `Authorization: Bearer <token>`.
   - Automatically attached to `agy acp` sessions via the ACP v1 `McpServerHttp` schema.
   - Exposes **16 live tools**:
     - `godot_get_project_info`
     - `godot_get_scene_tree`
     - `godot_inspect_node`
     - `godot_create_node` (supports Godot 4.8's `Trail3D` and all `ClassDB` nodes with Undo/Redo)
     - `godot_modify_node_properties` (Undo/Redo, Vector2/Vector3/Color dicts)
     - `godot_delete_node` (Undo/Redo)
     - `godot_attach_or_create_script` (writes `.gd` and attaches with Undo/Redo)
     - `godot_open_or_create_scene`
     - `godot_save_active_scene`
     - `godot_get_selection`
     - `godot_capture_viewport_screenshot` (multimodal PNG for Gemini Neon/Carbon vision)
     - `godot_control_play_mode`
     - `godot_filesystem_rescan`
     - `godot_ultra_vault_status`
     - `godot_ultra_vault_search`
     - `godot_ultra_vault_pull_asset`
5. **100% Native Godot 4.8 UI (Zero Deprecations)**:
   - Dockable `EditorDock` (`Right Dock`, `Main Screen` tab next to 2D/3D/Script, `Bottom Panel`, or `Floating Window`).
   - `EditorContextMenuPlugin._get_menu_options()` integration in Scene Tree, FileSystem, and Script Editor Code menus.

---

## Installation into Any Godot 4.8 Project

1. Copy `addons/antigravity_ultra/` into your project's `res://addons/antigravity_ultra/`.
2. Open **Project > Project Settings > Plugins** and enable **Antigravity Ultra**.
3. The **Antigravity** dock appears on the right sidebar (use the header dropdown to move it to Godot 4.8's dockable **Main Screen**, **Bottom Panel**, or **Floating** window).

---

## Setup & Sign-In

### 1. Antigravity Agents (Google AI Ultra Models & Quota)
- Install Antigravity CLI (`agy`) so it is on your `PATH` (or pick the binary manually in **Account & Setup**).
- Open **Account & Setup** and click **Continue with Google (Browser)** (or **Terminal Code Login** over SSH / headless setups).
- Your cached Google credentials remain strictly managed by the official unmodified `agy` binary — this addon never extracts or proxies Antigravity OAuth tokens.

### 2. 30 TB Google One Cloud Vault (Google Drive API v3)
1. In a Google Cloud project, enable the **Google Drive API**.
2. Open [Google Cloud Credentials](https://console.cloud.google.com/apis/credentials?utm_source=antigravity) and create an **OAuth client ID** of type **Desktop app**.
3. Paste the **Client ID** (and optional Client Secret if your OAuth client requires it) into Card 2 of **Account & Setup**.
4. Click **Sign in with Google (30 TB Drive)**.
5. Tokens are stored encrypted via `FileAccess.open_encrypted_with_pass()` at `user://antigravity_google_oauth.enc`.

---

## Verification

This repository includes an automated Godot 4.8 test suite (`tests/run_tests.gd`) and strict ACP v1 mock server (`tests/mock_agy_acp.py`):

```bash
# 1. Verify clean Godot 4.8 editor plugin boot and tear-down
godot --headless --editor --quit --path .

# 2. Run end-to-end ACP v1, MCP (16 tools), PKCE S256, 30 TB Vault & ZIPPacker tests
godot --headless --path . -s res://tests/run_tests.gd
```

## Notes
- Requires **Godot 4.8+**. Uses `EditorDock` (`add_dock` / `remove_dock`) and `EditorContextMenuPlugin._get_menu_options()`.
- Context menu actions:
  - **Scene Tree**: *Send Node(s) to Antigravity*
  - **FileSystem**: *Attach File(s) to Antigravity*, *Push to 30 TB Ultra Vault*
  - **Script Editor Code**: *Ask Antigravity about Selection*
  - **Project > Tools**: *Antigravity: Backup Snapshot to 30 TB Vault*
