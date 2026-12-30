@tool
class_name AgyAgentChatPanel
extends VBoxContainer

# Native Godot 4.8 Antigravity Agent chat panel backed by AgyAcpClient.
# Renders streaming thoughts, Markdown-to-BBCode replies, tool calls,
# inline diffs, plan checklists, model/effort/mode pickers, slash commands,
# context attachments, and permission banners.

signal request_open_account_tab()

const DEFAULT_MODELS := [
	{"value": "gemini-neon", "name": "Gemini Neon (Ultra Flagship)"},
	{"value": "gemini-carbon", "name": "Gemini Carbon (Ultra Coding)"},
	{"value": "gemini-helium", "name": "Gemini Helium (Fast)"},
	{"value": "gemini-hydrogen", "name": "Gemini Hydrogen"},
	{"value": "orchestrator", "name": "Orchestrator (Planner + Executor)"},
]

const DEFAULT_THOUGHT_LEVELS := [
	{"value": "low", "name": "Low"},
	{"value": "medium", "name": "Medium"},
	{"value": "high", "name": "High"},
	{"value": "extra", "name": "Extra"},
	{"value": "max", "name": "Max"},
]

const DEFAULT_MODES := [
	{"value": "default", "name": "Default"},
	{"value": "accept-edits", "name": "Accept edits"},
	{"value": "auto", "name": "Auto"},
	{"value": "plan", "name": "Plan"},
]

const QUICK_SLASH_COMMANDS := ["/plan", "/goal", "/swarm", "/grill-me", "/usage", "/credits"]

var _acp: AgyAcpClient = null
var _settings: AgySettings = null
var _vault: AgyGDriveVault = null

var _status_label: Label = null
var _usage_label: Label = null
var _model_option: OptionButton = null
var _thought_option: OptionButton = null
var _mode_option: OptionButton = null

var _plan_toggle_btn: Button = null
var _plan_box: RichTextLabel = null
var _transcript: RichTextLabel = null
var _permission_banner: AgyPermissionBanner = null
var _attachment_label: Label = null
var _prompt_edit: TextEdit = null
var _send_btn: Button = null
var _stop_btn: Button = null

var _pending_attachments: Array = []
var _streaming_assistant: bool = false
var _streaming_thought: bool = false
var _stream_buffer: String = ""
var _thought_buffer: String = ""
var _rendered_history: String = ""
var _suppress_config_signals: bool = false


func setup(acp: AgyAcpClient, settings: AgySettings, vault: AgyGDriveVault) -> void:
	_acp = acp
	_settings = settings
	_vault = vault
	_build_ui()
	_wire_signals()
	_populate_option_button(_model_option, DEFAULT_MODELS, str(_settings.get_value(AgySettings.KEY_DEFAULT_MODEL, "gemini-neon")))
	_populate_option_button(_thought_option, DEFAULT_THOUGHT_LEVELS, "high")
	_populate_option_button(_mode_option, DEFAULT_MODES, str(_settings.get_value(AgySettings.KEY_DEFAULT_MODE, "auto")))
	_refresh_status_header()


func _build_ui() -> void:
	add_theme_constant_override("separation", 6)

	# Session & Account Header
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	add_child(hdr)

	_status_label = Label.new()
	_status_label.text = "Disconnected — sign in or connect agy"
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_label.clip_text = true
	hdr.add_child(_status_label)

	var new_btn := Button.new()
	new_btn.text = "New"
	new_btn.tooltip_text = "Start a new ACP session"
	new_btn.pressed.connect(_on_new_session_pressed)
	hdr.add_child(new_btn)

	var resume_btn := Button.new()
	resume_btn.text = "Resume"
	resume_btn.tooltip_text = "Resume the last saved session"
	resume_btn.pressed.connect(_on_resume_session_pressed)
	hdr.add_child(resume_btn)

	var fork_btn := Button.new()
	fork_btn.text = "Fork"
	fork_btn.tooltip_text = "Fork the active session"
	fork_btn.pressed.connect(_on_fork_session_pressed)
	hdr.add_child(fork_btn)

	# Model / Thinking / Mode Pickers
	var pickers := HFlowContainer.new()
	pickers.add_theme_constant_override("h_separation", 6)
	pickers.add_theme_constant_override("v_separation", 4)
	add_child(pickers)

	_model_option = OptionButton.new()
	_model_option.tooltip_text = "Model (synced with ACP configOptions)"
	_model_option.fit_to_longest_item = false
	_model_option.custom_minimum_size = Vector2(160, 0)
	_model_option.item_selected.connect(_on_model_selected)
	pickers.add_child(_model_option)

	_thought_option = OptionButton.new()
	_thought_option.tooltip_text = "Thinking / Reasoning effort"
	_thought_option.item_selected.connect(_on_thought_selected)
	pickers.add_child(_thought_option)

	_mode_option = OptionButton.new()
	_mode_option.tooltip_text = "Execution / Permission Mode"
	_mode_option.item_selected.connect(_on_mode_selected)
	pickers.add_child(_mode_option)

	_usage_label = Label.new()
	_usage_label.text = ""
	_usage_label.add_theme_font_size_override("font_size", 11)
	_usage_label.add_theme_color_override("font_color", Color(0.65, 0.78, 0.95))
	add_child(_usage_label)

	# Quick Slash Commands
	var slash_row := HFlowContainer.new()
	slash_row.add_theme_constant_override("h_separation", 4)
	slash_row.add_theme_constant_override("v_separation", 4)
	add_child(slash_row)
	for cmd in QUICK_SLASH_COMMANDS:
		var chip := Button.new()
		chip.text = cmd
		chip.flat = false
		chip.add_theme_font_size_override("font_size", 11)
		chip.pressed.connect(_on_slash_chip_pressed.bind(cmd))
		slash_row.add_child(chip)

	# Collapsible Plan Checklist
	_plan_toggle_btn = Button.new()
	_plan_toggle_btn.text = "Agent Plan (0 steps)"
	_plan_toggle_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_plan_toggle_btn.visible = false
	_plan_toggle_btn.pressed.connect(func() -> void:
		_plan_box.visible = not _plan_box.visible
	)
	add_child(_plan_toggle_btn)

	_plan_box = RichTextLabel.new()
	_plan_box.bbcode_enabled = true
	_plan_box.fit_content = true
	_plan_box.custom_minimum_size = Vector2(0, 48)
	_plan_box.visible = false
	add_child(_plan_box)

	# Main Transcript
	_transcript = RichTextLabel.new()
	_transcript.bbcode_enabled = true
	_transcript.selection_enabled = true
	_transcript.scroll_following = true
	_transcript.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_transcript.custom_minimum_size = Vector2(0, 180)
	_transcript.meta_clicked.connect(_on_meta_clicked)
	add_child(_transcript)

	_append_system_note("Ready. Sign in via [b]Account & Setup[/b] to connect your Google Account and Google AI Ultra models (Gemini Neon, Carbon, Helium, Orchestrator).")

	# Permission Request Banner
	_permission_banner = AgyPermissionBanner.new()
	_permission_banner.decision_made.connect(func(req_id: Variant, opt_id: String, cancelled: bool) -> void:
		if _acp != null:
			_acp.respond_to_permission(req_id, opt_id, cancelled)
	)
	add_child(_permission_banner)

	# Context Attachment Bar
	var ctx_row := HFlowContainer.new()
	ctx_row.add_theme_constant_override("h_separation", 4)
	ctx_row.add_theme_constant_override("v_separation", 4)
	add_child(ctx_row)

	var btn_scene := Button.new()
	btn_scene.text = "+ Scene"
	btn_scene.pressed.connect(_attach_active_scene)
	ctx_row.add_child(btn_scene)

	var btn_sel := Button.new()
	btn_sel.text = "+ Selected Nodes"
	btn_sel.pressed.connect(_attach_selected_nodes)
	ctx_row.add_child(btn_sel)

	var btn_script := Button.new()
	btn_script.text = "+ Active Script"
	btn_script.pressed.connect(_attach_active_script)
	ctx_row.add_child(btn_script)

	var btn_vp3d := Button.new()
	btn_vp3d.text = "+ 3D Viewport"
	btn_vp3d.pressed.connect(_attach_viewport_image.bind("3d"))
	ctx_row.add_child(btn_vp3d)

	var btn_vp2d := Button.new()
	btn_vp2d.text = "+ 2D Viewport"
	btn_vp2d.pressed.connect(_attach_viewport_image.bind("2d"))
	ctx_row.add_child(btn_vp2d)

	var btn_clear_att := Button.new()
	btn_clear_att.text = "Clear Att."
	btn_clear_att.pressed.connect(func() -> void:
		_pending_attachments.clear()
		_update_attachment_label()
	)
	ctx_row.add_child(btn_clear_att)

	_attachment_label = Label.new()
	_attachment_label.visible = false
	_attachment_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_attachment_label.add_theme_font_size_override("font_size", 11)
	_attachment_label.add_theme_color_override("font_color", Color(0.55, 0.90, 0.72))
	add_child(_attachment_label)

	# Prompt Input & Action Buttons
	var input_row := HBoxContainer.new()
	input_row.add_theme_constant_override("separation", 6)
	add_child(input_row)

	_prompt_edit = TextEdit.new()
	_prompt_edit.placeholder_text = "Ask Antigravity (Ctrl+Enter to send or steer)..."
	_prompt_edit.custom_minimum_size = Vector2(0, 68)
	_prompt_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_prompt_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_prompt_edit.gui_input.connect(_on_prompt_gui_input)
	input_row.add_child(_prompt_edit)

	var btn_col := VBoxContainer.new()
	btn_col.add_theme_constant_override("separation", 4)
	input_row.add_child(btn_col)

	_send_btn = Button.new()
	_send_btn.text = "Send"
	_send_btn.custom_minimum_size = Vector2(68, 0)
	_send_btn.pressed.connect(_on_send_pressed)
	btn_col.add_child(_send_btn)

	_stop_btn = Button.new()
	_stop_btn.text = "Stop"
	_stop_btn.disabled = true
	_stop_btn.pressed.connect(_on_stop_pressed)
	btn_col.add_child(_stop_btn)


func _wire_signals() -> void:
	if _acp == null:
		return
	_acp.connected.connect(func(info: Dictionary, _caps: Dictionary, _auth_methods: Array) -> void:
		var title: String = str(info.get("title", info.get("name", "Antigravity")))
		_append_system_note("Connected to [b]%s[/b]." % _esc(title))
		_refresh_status_header()
	)
	_acp.disconnected.connect(func(reason: String) -> void:
		_permission_banner.clear_request()
		_stop_btn.disabled = true
		_append_system_note("ACP disconnected (%s)." % _esc(reason))
		_refresh_status_header()
	)
	_acp.auth_required.connect(func(_methods: Array) -> void:
		_append_system_note("[color=#fbbc04]Google Account sign-in required. Open Account & Setup and click Continue with Google.[/color]")
		request_open_account_tab.emit()
		_refresh_status_header()
	)
	_acp.auth_status_changed.connect(func(_state: String, _accounts: Array) -> void:
		_refresh_status_header()
	)
	_acp.protocol_error.connect(func(code: int, message: String, method: String) -> void:
		_append_system_note("[color=#ff8a80]ACP Error (%d in %s): %s[/color]" % [code, _esc(method), _esc(message)])
	)
	_acp.session_created.connect(_on_session_ready)
	_acp.session_loaded.connect(_on_session_ready)
	_acp.session_resumed.connect(_on_session_ready)
	_acp.session_forked.connect(_on_session_ready)
	_acp.turn_started.connect(func(_sid: String) -> void:
		_streaming_assistant = false
		_streaming_thought = false
		_stream_buffer = ""
		_thought_buffer = ""
		_stop_btn.disabled = false
	)
	_acp.turn_finished.connect(func(_sid: String, stop_reason: String) -> void:
		_flush_streaming_blocks()
		_permission_banner.clear_request()
		_stop_btn.disabled = true
		if stop_reason != "end_turn":
			_append_system_note("Turn ended: %s" % _esc(stop_reason))
	)
	_acp.thought_chunk.connect(func(_sid: String, text: String) -> void:
		_streaming_thought = true
		_thought_buffer += text
		_rerender_live_stream()
	)
	_acp.message_chunk.connect(func(_sid: String, text: String) -> void:
		if _streaming_thought and not _thought_buffer.is_empty():
			_rendered_history += "[color=#9aa0a6][i]Thought:[/i] %s[/color]\n" % _esc(_thought_buffer.strip_edges())
			_thought_buffer = ""
			_streaming_thought = false
		_streaming_assistant = true
		_stream_buffer += text
		_rerender_live_stream()
	)
	_acp.tool_call_received.connect(_on_tool_call_event)
	_acp.tool_call_updated.connect(_on_tool_call_event)
	_acp.plan_updated.connect(_on_plan_updated)
	_acp.config_options_updated.connect(func(_sid: String, opts: Array) -> void:
		_apply_acp_config_options(opts)
	)
	_acp.usage_updated.connect(func(_sid: String, usage: Dictionary) -> void:
		var used: int = int(usage.get("used", usage.get("totalTokens", 0)))
		var limit: int = int(usage.get("size", 0))
		if limit > 0:
			_usage_label.text = "Context: %d / %d tokens" % [used, limit]
		elif used > 0:
			_usage_label.text = "Tokens used: %d" % used
	)
	_acp.permission_requested.connect(func(req_id: Variant, _sid: String, tool_call: Dictionary, options: Array) -> void:
		_permission_banner.show_request(req_id, tool_call, options)
	)


func _on_session_ready(sid: String, config_options: Array, modes: Dictionary) -> void:
	if _settings != null:
		_settings.set_value(AgySettings.KEY_LAST_SESSION_ID, sid)
	_apply_acp_config_options(config_options)
	if config_options.is_empty() and modes.has("availableModes"):
		var mode_items: Array = []
		for m in modes["availableModes"]:
			if m is Dictionary:
				mode_items.append({"value": str(m.get("id", "")), "name": str(m.get("name", ""))})
		_populate_option_button(_mode_option, mode_items, str(modes.get("currentModeId", "auto")))
	_append_system_note("Session active: [code]%s[/code]" % _esc(sid))
	_refresh_status_header()


func _apply_acp_config_options(opts: Array) -> void:
	_suppress_config_signals = true
	for opt in opts:
		if not (opt is Dictionary):
			continue
		var d: Dictionary = opt
		var opt_id: String = str(d.get("id", ""))
		var cat: String = str(d.get("category", ""))
		var cur_val: String = str(d.get("currentValue", ""))
		var raw_choices: Array = _flatten_select_options(d.get("options", []))
		if raw_choices.is_empty():
			continue
		if cat == "model" or opt_id == "model":
			_populate_option_button(_model_option, raw_choices, cur_val)
		elif cat == "thought_level" or opt_id == "thought_level":
			_populate_option_button(_thought_option, raw_choices, cur_val)
		elif cat == "mode" or opt_id == "mode":
			_populate_option_button(_mode_option, raw_choices, cur_val)
	_suppress_config_signals = false


func _flatten_select_options(raw: Variant) -> Array:
	var out: Array = []
	if not (raw is Array):
		return out
	for item in raw:
		if not (item is Dictionary):
			continue
		var d: Dictionary = item
		if d.has("options") and d["options"] is Array:
			for sub in d["options"]:
				if sub is Dictionary:
					out.append({
						"value": str((sub as Dictionary).get("value", "")),
						"name": str((sub as Dictionary).get("name", "")),
					})
		elif d.has("value"):
			out.append({
				"value": str(d.get("value", "")),
				"name": str(d.get("name", d.get("value", ""))),
			})
	return out


func _populate_option_button(btn: OptionButton, items: Array, selected_value: String) -> void:
	btn.clear()
	var sel_idx: int = 0
	for i in range(items.size()):
		var d: Dictionary = items[i]
		var val: String = str(d.get("value", ""))
		var label: String = str(d.get("name", val))
		btn.add_item(label, i)
		btn.set_item_metadata(i, val)
		if val == selected_value:
			sel_idx = i
	if btn.item_count > 0:
		btn.select(sel_idx)


func _refresh_status_header() -> void:
	if _acp == null:
		return
	if not _acp.is_running():
		_status_label.text = "Disconnected — open Account & Setup"
		return
	var auth_st: String = _acp.get_auth_state()
	var sid: String = _acp.get_active_session_id()
	var badge: String = ""
	if _vault != null:
		var q: Dictionary = _vault.get_last_quota()
		if not q.is_empty():
			badge = " | " + str(q.get("tier_label", ""))
	if auth_st == "authenticated" or auth_st == "not_required":
		var acct_label: String = "Google Account"
		var accts: Array = _acp.get_auth_accounts()
		for a in accts:
			if a is Dictionary and bool((a as Dictionary).get("active", false)):
				acct_label = str((a as Dictionary).get("email", (a as Dictionary).get("label", acct_label)))
				break
		if sid.is_empty():
			_status_label.text = "Signed in: %s%s" % [acct_label, badge]
		else:
			_status_label.text = "%s (%s)%s" % [acct_label, sid.left(8), badge]
	else:
		_status_label.text = "Auth: %s — click Account & Setup%s" % [auth_st, badge]


func inject_context_snippet(label: String, text_snippet: String, file_res_path: String = "") -> void:
	if not file_res_path.is_empty():
		var abs_path: String = ProjectSettings.globalize_path(file_res_path)
		_pending_attachments.append({
			"type": "resource_link",
			"name": file_res_path,
			"uri": "file://" + abs_path.replace("\\", "/"),
		})
		_update_attachment_label()
	if not text_snippet.is_empty():
		var cur: String = _prompt_edit.text
		if not cur.is_empty() and not cur.ends_with("\n"):
			cur += "\n"
		_prompt_edit.text = cur + text_snippet
	_append_system_note("Attached context: %s" % _esc(label))


func _on_model_selected(index: int) -> void:
	if _suppress_config_signals or _acp == null:
		return
	var val: String = str(_model_option.get_item_metadata(index))
	if _settings != null:
		_settings.set_value(AgySettings.KEY_DEFAULT_MODEL, val)
	if not _acp.get_active_session_id().is_empty():
		_acp.set_config_option("model", val)


func _on_thought_selected(index: int) -> void:
	if _suppress_config_signals or _acp == null:
		return
	var val: String = str(_thought_option.get_item_metadata(index))
	if not _acp.get_active_session_id().is_empty():
		_acp.set_config_option("thought_level", val)


func _on_mode_selected(index: int) -> void:
	if _suppress_config_signals or _acp == null:
		return
	var val: String = str(_mode_option.get_item_metadata(index))
	if _settings != null:
		_settings.set_value(AgySettings.KEY_DEFAULT_MODE, val)
	if not _acp.get_active_session_id().is_empty():
		_acp.set_config_option("mode", val)


func _on_new_session_pressed() -> void:
	if _acp == null or not _acp.is_running():
		if _acp != null and _settings != null:
			var err: Error = _acp.start(_settings)
			if err != OK:
				_append_system_note("[color=#ff8a80]Could not start `agy acp`. Check executable path in Account & Setup.[/color]")
				request_open_account_tab.emit()
		return
	_acp.new_session()


func _on_resume_session_pressed() -> void:
	if _acp == null or not _acp.is_running() or _settings == null:
		return
	var last_sid: String = str(_settings.get_value(AgySettings.KEY_LAST_SESSION_ID, ""))
	if last_sid.is_empty():
		_append_system_note("No saved session ID found yet. Starting a new session.")
		_acp.new_session()
		return
	_acp.resume_session(last_sid)


func _on_fork_session_pressed() -> void:
	if _acp != null and _acp.is_running():
		_acp.fork_session()


func _on_slash_chip_pressed(cmd: String) -> void:
	if cmd == "/usage" or cmd == "/credits":
		_prompt_edit.text = cmd
		_on_send_pressed()
		return
	var cur: String = _prompt_edit.text.strip_edges()
	_prompt_edit.text = cmd + (" " + cur if not cur.is_empty() else " ")
	_prompt_edit.grab_focus()
	_prompt_edit.set_caret_column(_prompt_edit.get_line(0).length())


func _on_prompt_gui_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var kev: InputEventKey = event
		if kev.pressed and not kev.echo and kev.keycode == KEY_ENTER and kev.ctrl_pressed:
			get_viewport().set_input_as_handled()
			_on_send_pressed()


func _on_send_pressed() -> void:
	var text: String = _prompt_edit.text.strip_edges()
	if text.is_empty() and _pending_attachments.is_empty():
		return
	if _acp == null or not _acp.is_running():
		_append_system_note("[color=#fbbc04]Connect Antigravity (`agy acp`) in Account & Setup first.[/color]")
		request_open_account_tab.emit()
		return
	if _acp.get_active_session_id().is_empty():
		_append_system_note("[color=#fbbc04]No active session yet. Click New to start a session.[/color]")
		_acp.new_session()
		return

	_flush_streaming_blocks()
	_rendered_history += "\n[color=#8ab4f8][b]You[/b][/color]\n%s\n" % _esc(text)
	if not _pending_attachments.is_empty():
		_rendered_history += "[color=#7ecfa0][i](%d attachment(s))[/i][/color]\n" % _pending_attachments.size()
	_transcript.text = _rendered_history

	var atts_to_send: Array = _pending_attachments.duplicate()
	_pending_attachments.clear()
	_update_attachment_label()
	_prompt_edit.text = ""
	_acp.send_prompt(text, atts_to_send)


func _on_stop_pressed() -> void:
	if _acp != null:
		_acp.cancel_turn()
	_permission_banner.clear_request()
	_stop_btn.disabled = true


func _on_tool_call_event(_sid: String, payload: Dictionary) -> void:
	_flush_streaming_blocks()
	var title: String = str(payload.get("title", payload.get("toolCallId", "tool")))
	var status: String = str(payload.get("status", "in_progress"))
	var kind: String = str(payload.get("kind", "other"))
	_rendered_history += "[color=#fdd663]Tool [%s / %s]:[/color] %s\n" % [_esc(kind), _esc(status), _esc(title)]

	var content_arr: Variant = payload.get("content", [])
	if content_arr is Array:
		for item in content_arr:
			if item is Dictionary and str((item as Dictionary).get("type", "")) == "diff":
				var diff_d: Dictionary = item
				var d_path: String = str(diff_d.get("path", ""))
				_rendered_history += "[color=#81c995]Diff:[/color] [url=%s]%s[/url]\n" % [_esc(d_path), _esc(d_path)]
				var old_txt: String = str(diff_d.get("oldText", ""))
				var new_txt: String = str(diff_d.get("newText", ""))
				_rendered_history += _format_simple_diff_bbcode(old_txt, new_txt)
	_transcript.text = _rendered_history


func _on_plan_updated(_sid: String, entries: Array) -> void:
	if entries.is_empty():
		_plan_toggle_btn.visible = false
		_plan_box.visible = false
		return
	_plan_toggle_btn.visible = true
	_plan_toggle_btn.text = "Agent Plan (%d steps)" % entries.size()
	var lines: PackedStringArray = PackedStringArray()
	for entry in entries:
		if not (entry is Dictionary):
			continue
		var d: Dictionary = entry
		var st: String = str(d.get("status", "pending"))
		var marker: String = "[ ]"
		if st == "completed":
			marker = "[color=#81c995][x][/color]"
		elif st == "in_progress":
			marker = "[color=#fdd663][>][/color]"
		lines.append("%s %s" % [marker, _esc(str(d.get("content", "")))])
	_plan_box.text = "\n".join(lines)


func _format_simple_diff_bbcode(old_text: String, new_text: String) -> String:
	var old_lines: PackedStringArray = old_text.split("\n")
	var new_lines: PackedStringArray = new_text.split("\n")
	var out: PackedStringArray = PackedStringArray()
	var shown: int = 0
	for l in old_lines:
		if not new_lines.has(l) and shown < 10:
			out.append("[color=#f28b82]- %s[/color]" % _esc(l))
			shown += 1
	for l in new_lines:
		if not old_lines.has(l) and shown < 20:
			out.append("[color=#81c995]+ %s[/color]" % _esc(l))
			shown += 1
	if out.is_empty():
		return ""
	return "[code]%s[/code]\n" % "\n".join(out)


func _attach_active_scene() -> void:
	if not Engine.is_editor_hint():
		return
	var root: Node = EditorInterface.get_edited_scene_root()
	if root == null:
		_append_system_note("No active scene open to attach.")
		return
	var scene_path: String = root.scene_file_path
	if not scene_path.is_empty():
		inject_context_snippet(scene_path, "Active scene: %s\n" % scene_path, scene_path)
	else:
		inject_context_snippet(root.name, "Active unsaved scene root: %s (%s)\n" % [root.name, root.get_class()])


func _attach_selected_nodes() -> void:
	if not Engine.is_editor_hint():
		return
	var sel: EditorSelection = EditorInterface.get_selection()
	var root: Node = EditorInterface.get_edited_scene_root()
	if sel == null or sel.get_selected_nodes().is_empty():
		_append_system_note("No nodes selected in the Scene dock.")
		return
	var summary: PackedStringArray = PackedStringArray(["Selected Godot nodes:"])
	for n in sel.get_selected_nodes():
		if n is Node:
			var p: String = str(root.get_path_to(n)) if root != null else str(n.name)
			summary.append("- %s (%s)" % [p, n.get_class()])
	inject_context_snippet("Selected nodes", "\n".join(summary) + "\n")


func _attach_active_script() -> void:
	if not Engine.is_editor_hint():
		return
	var se: ScriptEditor = EditorInterface.get_script_editor()
	if se == null or se.get_current_script() == null:
		_append_system_note("No active script open in the Script editor.")
		return
	var scr: Script = se.get_current_script()
	if not scr.resource_path.is_empty():
		inject_context_snippet(scr.resource_path, "Active script: %s\n" % scr.resource_path, scr.resource_path)


func _attach_viewport_image(dimension: String) -> void:
	if not Engine.is_editor_hint():
		return
	var vp: SubViewport = (
		EditorInterface.get_editor_viewport_2d()
		if dimension == "2d"
		else EditorInterface.get_editor_viewport_3d(0)
	)
	if vp == null or vp.get_texture() == null:
		_append_system_note("Viewport %s texture unavailable." % dimension.to_upper())
		return
	var img: Image = vp.get_texture().get_image()
	if img == null or img.is_empty():
		_append_system_note("Failed to capture %s viewport image." % dimension.to_upper())
		return
	if img.get_width() > 1024:
		var ratio: float = 1024.0 / float(img.get_width())
		img.resize(1024, max(1, int(img.get_height() * ratio)), Image.INTERPOLATE_BILINEAR)
	var b64: String = Marshalls.raw_to_base64(img.save_png_to_buffer())
	_pending_attachments.append({
		"type": "image",
		"mimeType": "image/png",
		"data": b64,
		"label": "%s Viewport (%dx%d)" % [dimension.to_upper(), img.get_width(), img.get_height()],
	})
	_update_attachment_label()


func _update_attachment_label() -> void:
	if _pending_attachments.is_empty():
		_attachment_label.visible = false
		_attachment_label.text = ""
		return
	var labels: PackedStringArray = PackedStringArray()
	for att in _pending_attachments:
		if att is Dictionary:
			labels.append(str((att as Dictionary).get("label", (att as Dictionary).get("name", "attachment"))))
	_attachment_label.text = "Attachments: " + ", ".join(labels)
	_attachment_label.visible = true


func _flush_streaming_blocks() -> void:
	if not _thought_buffer.is_empty():
		_rendered_history += "[color=#9aa0a6][i]Thought:[/i] %s[/color]\n" % _esc(_thought_buffer.strip_edges())
		_thought_buffer = ""
	if not _stream_buffer.is_empty():
		_rendered_history += "[color=#81c995][b]Antigravity[/b][/color]\n%s\n" % _markdown_to_bbcode(_stream_buffer)
		_stream_buffer = ""
	_streaming_thought = false
	_streaming_assistant = false
	_transcript.text = _rendered_history


func _rerender_live_stream() -> void:
	var live: String = _rendered_history
	if not _thought_buffer.is_empty():
		live += "[color=#9aa0a6][i]Thinking... %s[/i][/color]\n" % _esc(_thought_buffer)
	if not _stream_buffer.is_empty():
		live += "[color=#81c995][b]Antigravity[/b][/color]\n%s" % _markdown_to_bbcode(_stream_buffer)
	_transcript.text = live


func _append_system_note(bbcode_msg: String) -> void:
	_rendered_history += "[color=#9aa0a6]%s[/color]\n" % bbcode_msg
	if _transcript != null:
		_transcript.text = _rendered_history


func _on_meta_clicked(meta: Variant) -> void:
	var target: String = str(meta)
	if target.begins_with("https://") or target.begins_with("http://"):
		OS.shell_open(target)
		return
	if not Engine.is_editor_hint():
		return
	var res_target: String = target
	if not res_target.begins_with("res://"):
		var cwd: String = AgySettings.get_project_cwd()
		var norm: String = target.replace("\\", "/")
		if norm.begins_with(cwd):
			res_target = "res://" + norm.substr(cwd.length()).trim_prefix("/")
	if res_target.ends_with(".tscn") or res_target.ends_with(".scn"):
		EditorInterface.open_scene_from_path(res_target)
	elif res_target.begins_with("res://") and ResourceLoader.exists(res_target):
		var res_obj: Resource = ResourceLoader.load(res_target)
		if res_obj is Script:
			EditorInterface.edit_script(res_obj)
		else:
			EditorInterface.edit_resource(res_obj)


static func _esc(text: String) -> String:
	return text.replace("[", "[lb]")


static func _markdown_to_bbcode(md: String) -> String:
	var lines: PackedStringArray = md.split("\n")
	var out: PackedStringArray = PackedStringArray()
	var in_code := false
	for line in lines:
		if line.begins_with("```"):
			in_code = not in_code
			out.append("[code]" if in_code else "[/code]")
			continue
		if in_code:
			out.append(_esc(line))
			continue
		var s: String = _esc(line)
		if s.begins_with("### "):
			s = "[b]%s[/b]" % s.substr(4)
		elif s.begins_with("## "):
			s = "[b]%s[/b]" % s.substr(3)
		elif s.begins_with("# "):
			s = "[b]%s[/b]" % s.substr(2)
		# Highlight res:// paths as clickable links
		var regex := RegEx.new()
		regex.compile("(res://[A-Za-z0-9_./\\-]+)")
		s = regex.sub(s, "[url=$1]$1[/url]", true)
		out.append(s)
	return "\n".join(out)
