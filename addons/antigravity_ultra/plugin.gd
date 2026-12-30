@tool
extends EditorPlugin

# Antigravity Ultra Godot 4.8 EditorPlugin entry point.
# Uses native EditorDock (add_dock/remove_dock) and EditorContextMenuPlugin
# with zero deprecated Godot 4.7/4.8 APIs.

const ContextMenuScript := preload("res://addons/antigravity_ultra/ui/agy_context_menus.gd")
const ICON_PATH := "res://addons/antigravity_ultra/icons/antigravity.svg"
const TOOL_BACKUP_LABEL := "Antigravity: Backup Snapshot to 30 TB Vault"

var _settings: AgySettings = null
var _oauth: AgyGoogleOAuth = null
var _vault: AgyGDriveVault = null
var _mcp: AgyGodotMcpServer = null
var _acp: AgyAcpClient = null

var _dock: EditorDock = null
var _dock_view: AgyMainDockView = null
var _icon_texture: Texture2D = null
var _ctx_plugins: Array[EditorContextMenuPlugin] = []


func _load_icon_texture() -> Texture2D:
	if ResourceLoader.exists(ICON_PATH, "Texture2D"):
		var loaded: Resource = ResourceLoader.load(ICON_PATH, "Texture2D")
		if loaded is Texture2D:
			return loaded as Texture2D
	var f: FileAccess = FileAccess.open(ICON_PATH, FileAccess.READ)
	if f != null:
		var svg_bytes: PackedByteArray = f.get_buffer(f.get_length())
		f.close()
		var img := Image.new()
		if img.load_svg_from_buffer(svg_bytes) == OK:
			return ImageTexture.create_from_image(img)
	return null


func _enter_tree() -> void:
	_icon_texture = _load_icon_texture()
	_settings = AgySettings.new()

	_oauth = AgyGoogleOAuth.new()
	_oauth.name = "AgyGoogleOAuth"
	add_child(_oauth)

	_vault = AgyGDriveVault.new()
	_vault.name = "AgyGDriveVault"
	_vault.setup(_oauth, _settings)
	add_child(_vault)

	_mcp = AgyGodotMcpServer.new()
	_mcp.name = "AgyGodotMcpServer"
	_mcp.setup(get_undo_redo(), _vault, _oauth)
	add_child(_mcp)
	if bool(_settings.get_value(AgySettings.KEY_MCP_ENABLED, true)):
		_mcp.start()

	_acp = AgyAcpClient.new()
	_acp.name = "AgyAcpClient"
	_acp.set_cwd(AgySettings.get_project_cwd())
	if _mcp.is_running():
		_acp.set_mcp_server(_mcp.get_url(), _mcp.get_bearer_token(), "godot-4.8-editor")
	add_child(_acp)

	_dock_view = AgyMainDockView.new()
	_dock_view.name = "AntigravityDockContent"
	_dock_view.setup(_acp, _oauth, _vault, _mcp, _settings)
	_dock_view.dock_placement_requested.connect(_on_dock_placement_requested)

	_dock = EditorDock.new()
	_dock.name = "AntigravityUltraDock"
	_dock.title = "Antigravity"
	_dock.layout_key = "antigravity_ultra_dock"
	_dock.default_slot = EditorDock.DOCK_SLOT_RIGHT_UR
	_dock.available_layouts = EditorDock.DOCK_LAYOUT_ALL | EditorDock.DOCK_LAYOUT_MAIN_SCREEN
	if _icon_texture != null:
		_dock.dock_icon = _icon_texture
		_dock.force_show_icon = true
	_dock.add_child(_dock_view)
	add_dock(_dock)

	_register_context_menus()
	add_tool_menu_item(TOOL_BACKUP_LABEL, _on_tool_backup_snapshot)


func _exit_tree() -> void:
	remove_tool_menu_item(TOOL_BACKUP_LABEL)

	for ctx in _ctx_plugins:
		remove_context_menu_plugin(ctx)
	_ctx_plugins.clear()

	if _dock != null:
		remove_dock(_dock)
		_dock.queue_free()
		_dock = null
		_dock_view = null

	if _acp != null:
		_acp.stop()
		_acp.queue_free()
		_acp = null

	if _mcp != null:
		_mcp.stop()
		_mcp.queue_free()
		_mcp = null

	if _vault != null:
		_vault.queue_free()
		_vault = null

	if _oauth != null:
		_oauth.queue_free()
		_oauth = null


func _register_context_menus() -> void:
	var slots: Array[int] = [
		EditorContextMenuPlugin.CONTEXT_SLOT_SCENE_TREE,
		EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM,
		EditorContextMenuPlugin.CONTEXT_SLOT_SCRIPT_EDITOR_CODE,
	]
	for slot in slots:
		var menu_plugin: EditorContextMenuPlugin = ContextMenuScript.new()
		menu_plugin.configure(slot, _icon_texture)
		menu_plugin.send_to_agent_requested.connect(_on_context_send_to_agent)
		menu_plugin.push_to_vault_requested.connect(_on_context_push_to_vault)
		add_context_menu_plugin(slot, menu_plugin)
		_ctx_plugins.append(menu_plugin)


func _on_context_send_to_agent(label: String, snippet: String, res_path: String) -> void:
	if _dock != null:
		_dock.make_visible()
	if _dock_view != null:
		_dock_view.show_agent_tab()
		_dock_view.chat_panel.inject_context_snippet(label, snippet, res_path)


func _on_context_push_to_vault(res_path: String) -> void:
	if _dock != null:
		_dock.make_visible()
	if _dock_view != null:
		_dock_view.show_vault_tab()
		_dock_view.vault_panel.push_res_file(res_path)


func _on_tool_backup_snapshot() -> void:
	if _dock != null:
		_dock.make_visible()
	if _dock_view != null:
		_dock_view.show_vault_tab()
		_dock_view.vault_panel.trigger_project_snapshot()


func _on_dock_placement_requested(slot_name: String) -> void:
	if _dock == null:
		return
	var target_slot: int = EditorDock.DOCK_SLOT_RIGHT_UR
	match slot_name:
		"right":
			target_slot = EditorDock.DOCK_SLOT_RIGHT_UR
		"main_screen":
			target_slot = EditorDock.DOCK_SLOT_MAIN_SCREEN
		"bottom":
			target_slot = EditorDock.DOCK_SLOT_BOTTOM
		"floating":
			target_slot = EditorDock.DOCK_SLOT_NONE
	remove_dock(_dock)
	_dock.default_slot = target_slot
	add_dock(_dock)
	_dock.make_visible()
