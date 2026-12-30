@tool
class_name AgyAccountAuthPanel
extends ScrollContainer

# Dual authentication panel:
# Card 1: Official Antigravity unified Google Account sign-in via `agy acp`.
# Card 2: Direct Google Account OAuth 2.0 PKCE login for 30 TB Google One Drive Vault.

signal request_dock_mode_change(slot_mode: String)

const CLOUD_CREDENTIALS_URL := "https://console.cloud.google.com/apis/credentials?utm_source=antigravity"

var _acp: AgyAcpClient = null
var _oauth: AgyGoogleOAuth = null
var _vault: AgyGDriveVault = null
var _mcp: AgyGodotMcpServer = null
var _settings: AgySettings = null

var _acp_status_label: Label = null
var _acp_exe_edit: LineEdit = null
var _api_key_edit: LineEdit = null
var _sandbox_check: CheckBox = null
var _mcp_info_label: Label = null

var _oauth_status_label: Label = null
var _oauth_tier_label: Label = null
var _client_id_edit: LineEdit = null
var _client_secret_edit: LineEdit = null
var _full_scope_check: CheckBox = null
var _exe_dialog: EditorFileDialog = null
var _auth_message_label: Label = null


func setup(
	acp: AgyAcpClient,
	oauth: AgyGoogleOAuth,
	vault: AgyGDriveVault,
	mcp: AgyGodotMcpServer,
	settings: AgySettings
) -> void:
	_acp = acp
	_oauth = oauth
	_vault = vault
	_mcp = mcp
	_settings = settings
	_build_ui()
	_wire_signals()
	_refresh_all_labels()


func _make_card_style(border_col: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.11, 0.13, 0.17, 0.96)
	sb.border_color = border_col
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(8)
	sb.set_content_margin_all(10)
	return sb


func _build_ui() -> void:
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 10)
	add_child(root_vbox)

	# Card 1: Antigravity Unified Google Login (agy acp)
	var card1 := PanelContainer.new()
	card1.add_theme_stylebox_override("panel", _make_card_style(Color(0.26, 0.52, 0.96, 0.85)))
	root_vbox.add_child(card1)

	var c1 := VBoxContainer.new()
	c1.add_theme_constant_override("separation", 6)
	card1.add_child(c1)

	var c1_title := Label.new()
	c1_title.text = "1. Antigravity Agents — Unified Google Account Login (agy acp)"
	c1_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	c1_title.add_theme_color_override("font_color", Color(0.54, 0.71, 0.97))
	c1.add_child(c1_title)

	var c1_desc := Label.new()
	c1_desc.text = "Drives the unmodified official `agy acp` runtime over JSON-RPC stdio. Sign in with your Google Account to unlock Google AI Ultra models (Gemini Neon, Carbon, Helium, Orchestrator) and your 20x Ultra quota + Google One AI Credits."
	c1_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	c1_desc.add_theme_font_size_override("font_size", 11)
	c1.add_child(c1_desc)

	_acp_status_label = Label.new()
	_acp_status_label.text = "Status: Disconnected"
	_acp_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	c1.add_child(_acp_status_label)

	var exe_row := HBoxContainer.new()
	exe_row.add_theme_constant_override("separation", 4)
	c1.add_child(exe_row)

	_acp_exe_edit = LineEdit.new()
	_acp_exe_edit.placeholder_text = "Auto-discover `agy` (or pick path)"
	_acp_exe_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acp_exe_edit.text = str(_settings.get_value(AgySettings.KEY_AGY_EXECUTABLE, ""))
	_acp_exe_edit.text_submitted.connect(func(val: String) -> void:
		_settings.set_value(AgySettings.KEY_AGY_EXECUTABLE, val.strip_edges())
	)
	exe_row.add_child(_acp_exe_edit)

	var btn_browse := Button.new()
	btn_browse.text = "Browse"
	btn_browse.pressed.connect(func() -> void:
		if _exe_dialog != null:
			_exe_dialog.popup_centered_ratio(0.6)
	)
	exe_row.add_child(btn_browse)

	var btn_autodetect := Button.new()
	btn_autodetect.text = "Detect"
	btn_autodetect.pressed.connect(func() -> void:
		var found: String = AgySettings.discover_agy_executable()
		_acp_exe_edit.text = found
		_settings.set_value(AgySettings.KEY_AGY_EXECUTABLE, found)
		_set_msg("Detected agy: %s" % (found if not found.is_empty() else "Not found on PATH."))
	)
	exe_row.add_child(btn_autodetect)

	_sandbox_check = CheckBox.new()
	_sandbox_check.text = "Enable OS terminal sandbox (--sandbox)"
	_sandbox_check.button_pressed = bool(_settings.get_value(AgySettings.KEY_SANDBOX_ENABLED, false))
	_sandbox_check.toggled.connect(func(on: bool) -> void:
		_settings.set_value(AgySettings.KEY_SANDBOX_ENABLED, on)
	)
	c1.add_child(_sandbox_check)

	var acp_btns := HFlowContainer.new()
	acp_btns.add_theme_constant_override("h_separation", 6)
	acp_btns.add_theme_constant_override("v_separation", 4)
	c1.add_child(acp_btns)

	var btn_google := Button.new()
	btn_google.text = "Continue with Google (Browser)"
	btn_google.pressed.connect(_on_acp_google_login_pressed)
	acp_btns.add_child(btn_google)

	var btn_term := Button.new()
	btn_term.text = "Terminal Code Login"
	btn_term.pressed.connect(func() -> void:
		if _acp != null:
			_acp.launch_terminal_login()
			_set_msg("Opened terminal login (`agy acp --login`). Complete sign-in, then click Continue with Google or Connect.")
	)
	acp_btns.add_child(btn_term)

	var btn_acp_out := Button.new()
	btn_acp_out.text = "Sign Out"
	btn_acp_out.pressed.connect(func() -> void:
		if _acp != null:
			_acp.logout()
			_set_msg("Sent logout request to Antigravity ACP.")
	)
	acp_btns.add_child(btn_acp_out)

	var key_row := HBoxContainer.new()
	key_row.add_theme_constant_override("separation", 4)
	c1.add_child(key_row)

	_api_key_edit = LineEdit.new()
	_api_key_edit.placeholder_text = "Optional Gemini API Key (Ultra $100/mo API credits / BYOK)"
	_api_key_edit.secret = true
	_api_key_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	key_row.add_child(_api_key_edit)

	var btn_key_auth := Button.new()
	btn_key_auth.text = "Use API Key"
	btn_key_auth.pressed.connect(_on_acp_api_key_pressed)
	key_row.add_child(btn_key_auth)

	_mcp_info_label = Label.new()
	_mcp_info_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_mcp_info_label.add_theme_font_size_override("font_size", 11)
	_mcp_info_label.add_theme_color_override("font_color", Color(0.55, 0.90, 0.72))
	c1.add_child(_mcp_info_label)

	# Card 2: 30 TB Google One Cloud Vault Login (OAuth 2.0 PKCE)
	var card2 := PanelContainer.new()
	card2.add_theme_stylebox_override("panel", _make_card_style(Color(0.20, 0.66, 0.33, 0.85)))
	root_vbox.add_child(card2)

	var c2 := VBoxContainer.new()
	c2.add_theme_constant_override("separation", 6)
	card2.add_child(c2)

	var c2_title := Label.new()
	c2_title.text = "2. 30 TB Google One Cloud Vault — Direct OAuth 2.0 PKCE Login"
	c2_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	c2_title.add_theme_color_override("font_color", Color(0.51, 0.79, 0.58))
	c2.add_child(c2_title)

	_oauth_status_label = Label.new()
	_oauth_status_label.text = "Status: Not signed in"
	_oauth_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	c2.add_child(_oauth_status_label)

	_oauth_tier_label = Label.new()
	_oauth_tier_label.text = "Detected Tier: —"
	_oauth_tier_label.add_theme_font_size_override("font_size", 11)
	c2.add_child(_oauth_tier_label)

	_client_id_edit = LineEdit.new()
	_client_id_edit.placeholder_text = "Google OAuth Desktop Client ID (*.apps.googleusercontent.com)"
	_client_id_edit.text = str(_settings.get_value(AgySettings.KEY_OAUTH_CLIENT_ID, ""))
	_client_id_edit.text_changed.connect(func(v: String) -> void:
		_settings.set_value(AgySettings.KEY_OAUTH_CLIENT_ID, v.strip_edges())
	)
	c2.add_child(_client_id_edit)

	_client_secret_edit = LineEdit.new()
	_client_secret_edit.placeholder_text = "Optional Client Secret (required by some Google Desktop OAuth clients)"
	_client_secret_edit.secret = true
	_client_secret_edit.text = str(_settings.get_value(AgySettings.KEY_OAUTH_CLIENT_SECRET, ""))
	_client_secret_edit.text_changed.connect(func(v: String) -> void:
		_settings.set_value(AgySettings.KEY_OAUTH_CLIENT_SECRET, v.strip_edges())
	)
	c2.add_child(_client_secret_edit)

	_full_scope_check = CheckBox.new()
	_full_scope_check.text = "Full Google Drive access (uncheck for drive.file + metadata only)"
	_full_scope_check.button_pressed = bool(_settings.get_value(AgySettings.KEY_FULL_DRIVE_SCOPE, true))
	_full_scope_check.toggled.connect(func(on: bool) -> void:
		_settings.set_value(AgySettings.KEY_FULL_DRIVE_SCOPE, on)
	)
	c2.add_child(_full_scope_check)

	var oauth_btns := HFlowContainer.new()
	oauth_btns.add_theme_constant_override("h_separation", 6)
	oauth_btns.add_theme_constant_override("v_separation", 4)
	c2.add_child(oauth_btns)

	var btn_oauth_in := Button.new()
	btn_oauth_in.text = "Sign in with Google (30 TB Drive)"
	btn_oauth_in.pressed.connect(_on_google_oauth_login_pressed)
	oauth_btns.add_child(btn_oauth_in)

	var btn_oauth_out := Button.new()
	btn_oauth_out.text = "Sign Out & Revoke"
	btn_oauth_out.pressed.connect(func() -> void:
		if _oauth != null:
			_oauth.sign_out(true)
			_set_msg("Signed out from Google One Drive Vault and removed encrypted local tokens.")
	)
	oauth_btns.add_child(btn_oauth_out)

	var btn_open_console := Button.new()
	btn_open_console.text = "Open Cloud Console Credentials"
	btn_open_console.pressed.connect(func() -> void:
		OS.shell_open(CLOUD_CREDENTIALS_URL)
	)
	oauth_btns.add_child(btn_open_console)

	var setup_note := RichTextLabel.new()
	setup_note.bbcode_enabled = true
	setup_note.fit_content = true
	setup_note.meta_clicked.connect(func(meta: Variant) -> void:
		OS.shell_open(str(meta))
	)
	setup_note.text = (
		"[color=#9aa0a6]1-Minute Desktop OAuth Setup:\n"
		+ "1. Enable Google Drive API in your Google Cloud project.\n"
		+ "2. Open [url=%s]Google Cloud Credentials[/url] and create an OAuth client ID (Application type: Desktop app).\n" % CLOUD_CREDENTIALS_URL
		+ "3. Paste the Client ID (and optional secret) above. Tokens are encrypted in user://antigravity_google_oauth.enc (never saved inside res://).[/color]"
	)
	c2.add_child(setup_note)

	_auth_message_label = Label.new()
	_auth_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auth_message_label.add_theme_color_override("font_color", Color(0.99, 0.84, 0.39))
	root_vbox.add_child(_auth_message_label)

	if Engine.is_editor_hint():
		_exe_dialog = EditorFileDialog.new()
		_exe_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
		_exe_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
		_exe_dialog.file_selected.connect(func(path: String) -> void:
			_acp_exe_edit.text = path
			_settings.set_value(AgySettings.KEY_AGY_EXECUTABLE, path)
		)
		add_child(_exe_dialog)


func _wire_signals() -> void:
	if _acp != null:
		_acp.connected.connect(func(_info: Dictionary, _caps: Dictionary, _methods: Array) -> void:
			_refresh_all_labels()
		)
		_acp.disconnected.connect(func(_reason: String) -> void:
			_refresh_all_labels()
		)
		_acp.auth_status_changed.connect(func(_st: String, _accts: Array) -> void:
			_refresh_all_labels()
		)
		_acp.auth_completed.connect(func(method_id: String) -> void:
			_set_msg("Authenticated with Antigravity via %s. Starting session..." % method_id)
			_acp.new_session()
			_refresh_all_labels()
		)
		_acp.logged_out.connect(func() -> void:
			_refresh_all_labels()
		)

	if _oauth != null:
		_oauth.login_url_opened.connect(func(_url: String) -> void:
			_set_msg("Opened Google sign-in in your browser. Waiting for loopback callback...")
		)
		_oauth.login_succeeded.connect(func(info: Dictionary) -> void:
			_set_msg("Google One Vault connected as %s." % str(info.get("email", "Google Account")))
			_refresh_all_labels()
		)
		_oauth.login_failed.connect(func(msg: String) -> void:
			_set_msg("OAuth error: " + msg)
			_refresh_all_labels()
		)
		_oauth.signed_out.connect(func() -> void:
			_refresh_all_labels()
		)

	if _vault != null:
		_vault.quota_updated.connect(func(_q: Dictionary) -> void:
			_refresh_all_labels()
		)

	if _mcp != null:
		_mcp.server_started.connect(func(_url: String, _port: int) -> void:
			_refresh_all_labels()
		)
		_mcp.server_stopped.connect(func() -> void:
			_refresh_all_labels()
		)


func _on_acp_google_login_pressed() -> void:
	if _acp == null or _settings == null:
		return
	var exe_override: String = _acp_exe_edit.text.strip_edges()
	_settings.set_value(AgySettings.KEY_AGY_EXECUTABLE, exe_override)
	if not _acp.is_running():
		var err: Error = _acp.start(_settings)
		if err != OK:
			_set_msg("Failed to start `agy acp` (error %d). Verify `agy` is installed and on PATH." % err)
			return
		# Authenticate automatically once initialized.
		_acp.connected.connect(func(_info: Dictionary, _caps: Dictionary, _methods: Array) -> void:
			_acp.authenticate("oauth-personal")
		, CONNECT_ONE_SHOT)
		_set_msg("Starting `agy acp` and launching Continue with Google...")
		return
	_acp.authenticate("oauth-personal")
	_set_msg("Opening unified Google Account sign-in via `agy acp`...")


func _on_acp_api_key_pressed() -> void:
	if _acp == null or _settings == null:
		return
	var key: String = _api_key_edit.text.strip_edges()
	if key.is_empty():
		_set_msg("Enter a Gemini API key first.")
		return
	if not _acp.is_running():
		if _acp.start(_settings) != OK:
			_set_msg("Failed to start `agy acp`.")
			return
		_acp.connected.connect(func(_info: Dictionary, _caps: Dictionary, _methods: Array) -> void:
			_acp.authenticate("gemini-api-key", {"api-key": key})
		, CONNECT_ONE_SHOT)
		return
	_acp.authenticate("gemini-api-key", {"api-key": key})


func _on_google_oauth_login_pressed() -> void:
	if _oauth == null:
		return
	var cid: String = _client_id_edit.text.strip_edges()
	var csec: String = _client_secret_edit.text.strip_edges()
	_settings.set_value(AgySettings.KEY_OAUTH_CLIENT_ID, cid)
	_settings.set_value(AgySettings.KEY_OAUTH_CLIENT_SECRET, csec)
	_oauth.start_browser_login(cid, csec, _full_scope_check.button_pressed)


func _set_msg(text: String) -> void:
	if _auth_message_label != null:
		_auth_message_label.text = text


func _refresh_all_labels() -> void:
	if _acp_status_label != null and _acp != null:
		if not _acp.is_running():
			_acp_status_label.text = "Status: Disconnected"
		else:
			var st: String = _acp.get_auth_state()
			var accts: Array = _acp.get_auth_accounts()
			var acct_text: String = ""
			for a in accts:
				if a is Dictionary and bool((a as Dictionary).get("active", false)):
					acct_text = " (%s)" % str((a as Dictionary).get("email", (a as Dictionary).get("label", "")))
					break
			_acp_status_label.text = "Status: Connected — Auth: %s%s" % [st, acct_text]

	if _mcp_info_label != null and _mcp != null:
		if _mcp.is_running():
			_mcp_info_label.text = "Embedded Godot 4.8 MCP Server: %s  (%d live tools, bearer-auth loopback)" % [_mcp.get_url(), _mcp.get_tool_count()]
		else:
			_mcp_info_label.text = "Embedded Godot 4.8 MCP Server: Stopped"

	if _oauth_status_label != null and _oauth != null:
		if _oauth.is_signed_in():
			var u: Dictionary = _oauth.get_user_info()
			var name_str: String = str(u.get("name", ""))
			var email_str: String = str(u.get("email", "Connected"))
			_oauth_status_label.text = "Status: Signed in as %s%s" % [
				email_str,
				(" (%s)" % name_str) if not name_str.is_empty() else "",
			]
		else:
			_oauth_status_label.text = "Status: Not signed in"

	if _oauth_tier_label != null and _vault != null:
		var q: Dictionary = _vault.get_last_quota()
		if q.is_empty():
			_oauth_tier_label.text = "Detected Tier: —"
		else:
			_oauth_tier_label.text = "Detected Tier: %s (%s / %s)" % [
				str(q.get("tier_label", "")),
				str(q.get("usage_text", "0 B")),
				str(q.get("limit_text", "")),
			]
