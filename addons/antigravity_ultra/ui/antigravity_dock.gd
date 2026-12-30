@tool
class_name AgyMainDockView
extends VBoxContainer

# Root control inside Godot 4.8 EditorDock. Hosts header with dock placement
# switcher (Right Dock, Main Screen, Bottom Panel, Floating) and 3 main tabs.

signal dock_placement_requested(slot_name: String)

var chat_panel: AgyAgentChatPanel = null
var vault_panel: AgyUltraVaultPanel = null
var account_panel: AgyAccountAuthPanel = null

var _tabs: TabContainer = null
var _tier_badge: Label = null
var _placement_option: OptionButton = null


func setup(
	acp: AgyAcpClient,
	oauth: AgyGoogleOAuth,
	vault: AgyGDriveVault,
	mcp: AgyGodotMcpServer,
	settings: AgySettings
) -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 6)

	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 6)
	add_child(header)

	var title_lbl := Label.new()
	title_lbl.text = "Antigravity Ultra"
	title_lbl.add_theme_color_override("font_color", Color(0.54, 0.71, 0.97))
	header.add_child(title_lbl)

	_tier_badge = Label.new()
	_tier_badge.text = "Godot 4.8"
	_tier_badge.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tier_badge.add_theme_font_size_override("font_size", 11)
	_tier_badge.add_theme_color_override("font_color", Color(0.51, 0.79, 0.58))
	header.add_child(_tier_badge)

	_placement_option = OptionButton.new()
	_placement_option.tooltip_text = "Move EditorDock layout slot"
	_placement_option.add_item("Right Dock", 0)
	_placement_option.set_item_metadata(0, "right")
	_placement_option.add_item("Main Screen", 1)
	_placement_option.set_item_metadata(1, "main_screen")
	_placement_option.add_item("Bottom Panel", 2)
	_placement_option.set_item_metadata(2, "bottom")
	_placement_option.add_item("Floating", 3)
	_placement_option.set_item_metadata(3, "floating")
	_placement_option.item_selected.connect(func(idx: int) -> void:
		dock_placement_requested.emit(str(_placement_option.get_item_metadata(idx)))
	)
	header.add_child(_placement_option)

	_tabs = TabContainer.new()
	_tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_tabs)

	chat_panel = AgyAgentChatPanel.new()
	chat_panel.name = "Agent"
	chat_panel.setup(acp, settings, vault)
	chat_panel.request_open_account_tab.connect(func() -> void: _tabs.current_tab = 2)
	_tabs.add_child(chat_panel)

	vault_panel = AgyUltraVaultPanel.new()
	vault_panel.name = "30 TB Ultra Vault"
	vault_panel.setup(vault, oauth)
	vault_panel.request_open_account_tab.connect(func() -> void: _tabs.current_tab = 2)
	vault_panel.request_slash_command.connect(func(cmd: String) -> void:
		_tabs.current_tab = 0
		chat_panel.inject_context_snippet(cmd, cmd)
	)
	_tabs.add_child(vault_panel)

	account_panel = AgyAccountAuthPanel.new()
	account_panel.name = "Account & Setup"
	account_panel.setup(acp, oauth, vault, mcp, settings)
	_tabs.add_child(account_panel)

	if vault != null:
		vault.quota_updated.connect(func(info: Dictionary) -> void:
			_tier_badge.text = str(info.get("tier_label", "Google One"))
		)


func show_agent_tab() -> void:
	if _tabs != null:
		_tabs.current_tab = 0


func show_vault_tab() -> void:
	if _tabs != null:
		_tabs.current_tab = 1


func show_account_tab() -> void:
	if _tabs != null:
		_tabs.current_tab = 2
