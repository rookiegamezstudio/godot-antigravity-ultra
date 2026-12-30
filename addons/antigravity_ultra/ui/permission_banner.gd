@tool
class_name AgyPermissionBanner
extends PanelContainer

# Inline human-in-the-loop approval banner for ACP session/request_permission requests.

signal decision_made(request_id: Variant, option_id: String, cancelled: bool)

var _active_request_id: Variant = null
var _title_label: Label = null
var _detail_label: Label = null
var _buttons_row: HFlowContainer = null


func _init() -> void:
	visible = false
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.22, 0.17, 0.08, 0.96)
	sb.border_color = Color(0.95, 0.72, 0.20, 0.9)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(8)
	add_theme_stylebox_override("panel", sb)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	add_child(vbox)

	_title_label = Label.new()
	_title_label.text = "Permission Required"
	_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title_label.add_theme_color_override("font_color", Color(1.0, 0.87, 0.45))
	vbox.add_child(_title_label)

	_detail_label = Label.new()
	_detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_detail_label.add_theme_font_size_override("font_size", 12)
	vbox.add_child(_detail_label)

	_buttons_row = HFlowContainer.new()
	_buttons_row.add_theme_constant_override("h_separation", 6)
	_buttons_row.add_theme_constant_override("v_separation", 4)
	vbox.add_child(_buttons_row)


func show_request(request_id: Variant, tool_call: Dictionary, options: Array) -> void:
	_active_request_id = request_id
	var kind: String = str(tool_call.get("kind", "other")).to_upper()
	var title: String = str(tool_call.get("title", "Tool call"))
	_title_label.text = "[%s] %s" % [kind, title]

	var detail_parts: PackedStringArray = PackedStringArray()
	var locs: Variant = tool_call.get("locations", [])
	if locs is Array:
		for loc in locs:
			if loc is Dictionary and loc.has("path"):
				detail_parts.append(str(loc["path"]))
	var raw_input: Variant = tool_call.get("rawInput", null)
	if raw_input != null:
		var raw_str: String = JSON.stringify(raw_input)
		if raw_str.length() > 260:
			raw_str = raw_str.left(260) + "..."
		detail_parts.append(raw_str)
	_detail_label.text = "\n".join(detail_parts)
	_detail_label.visible = not detail_parts.is_empty()

	for child in _buttons_row.get_children():
		child.queue_free()

	for opt in options:
		if not (opt is Dictionary):
			continue
		var opt_dict: Dictionary = opt
		var opt_id: String = str(opt_dict.get("optionId", ""))
		var opt_name: String = str(opt_dict.get("name", opt_id))
		var opt_kind: String = str(opt_dict.get("kind", ""))
		var btn := Button.new()
		btn.text = opt_name
		if opt_kind.begins_with("allow"):
			btn.add_theme_color_override("font_color", Color(0.55, 0.95, 0.65))
		elif opt_kind.begins_with("reject"):
			btn.add_theme_color_override("font_color", Color(1.0, 0.55, 0.55))
		btn.pressed.connect(func() -> void:
			var rid: Variant = _active_request_id
			clear_request()
			decision_made.emit(rid, opt_id, false)
		)
		_buttons_row.add_child(btn)

	var cancel_btn := Button.new()
	cancel_btn.text = "Cancel Turn"
	cancel_btn.pressed.connect(func() -> void:
		var rid: Variant = _active_request_id
		clear_request()
		decision_made.emit(rid, "", true)
	)
	_buttons_row.add_child(cancel_btn)
	visible = true


func clear_request() -> void:
	_active_request_id = null
	visible = false
	for child in _buttons_row.get_children():
		child.queue_free()
