@tool
extends EditorContextMenuPlugin

# Godot 4.8 native context menu plugin (uses _get_menu_options instead of
# deprecated _popup_menu). Instantiate once per ContextMenuSlot.

signal send_to_agent_requested(label: String, text_snippet: String, res_path: String)
signal push_to_vault_requested(res_path: String)

var _slot: int = CONTEXT_SLOT_SCENE_TREE
var _icon: Texture2D = null


func configure(slot: int, icon: Texture2D = null) -> void:
	_slot = slot
	_icon = icon


func _get_menu_options(data: Dictionary[StringName, Variant]) -> void:
	match _slot:
		CONTEXT_SLOT_SCENE_TREE:
			add_context_menu_item("Send Node(s) to Antigravity", _on_scene_nodes_action, _icon)
		CONTEXT_SLOT_FILESYSTEM:
			add_context_menu_item("Attach File(s) to Antigravity", _on_files_attach_action, _icon)
			add_context_menu_item("Push to 30 TB Ultra Vault", _on_files_push_vault_action, _icon)
		CONTEXT_SLOT_SCRIPT_EDITOR_CODE:
			add_context_menu_item("Ask Antigravity about Selection", _on_script_code_action, _icon)


func _on_scene_nodes_action(data: Dictionary) -> void:
	var nodes_val: Variant = data.get(&"selected_nodes", [])
	if not (nodes_val is Array) or (nodes_val as Array).is_empty():
		return
	var root: Node = EditorInterface.get_edited_scene_root() if Engine.is_editor_hint() else null
	var lines := PackedStringArray(["Scene Tree selection:"])
	for n in (nodes_val as Array):
		if n is Node:
			var p: String = str(root.get_path_to(n)) if root != null else str(n.name)
			lines.append("- %s (%s)" % [p, n.get_class()])
	send_to_agent_requested.emit("Selected node(s)", "\n".join(lines) + "\n", "")


func _on_files_attach_action(data: Dictionary) -> void:
	var files_val: Variant = data.get(&"selected_files", PackedStringArray())
	if not (files_val is PackedStringArray) or (files_val as PackedStringArray).is_empty():
		return
	var files: PackedStringArray = files_val
	for p in files:
		send_to_agent_requested.emit(p.get_file(), "Context file: %s\n" % p, p)


func _on_files_push_vault_action(data: Dictionary) -> void:
	var files_val: Variant = data.get(&"selected_files", PackedStringArray())
	if not (files_val is PackedStringArray) or (files_val as PackedStringArray).is_empty():
		return
	var files: PackedStringArray = files_val
	if not files.is_empty():
		push_to_vault_requested.emit(files[0])


func _on_script_code_action(data: Dictionary) -> void:
	var code_edit: CodeEdit = data.get(&"code_edit", null) as CodeEdit
	var file_path: String = str(data.get(&"file_path", ""))
	var selected: String = ""
	if code_edit != null:
		selected = code_edit.get_selected_text()
	var snippet: String = ""
	if not selected.is_empty():
		snippet = "Code from %s:\n```gdscript\n%s\n```\n" % [file_path, selected]
	elif not file_path.is_empty():
		snippet = "Script context: %s\n" % file_path
	send_to_agent_requested.emit(file_path.get_file() if not file_path.is_empty() else "Script selection", snippet, file_path)
