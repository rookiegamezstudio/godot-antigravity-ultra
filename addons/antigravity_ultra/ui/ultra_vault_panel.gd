@tool
class_name AgyUltraVaultPanel
extends VBoxContainer

# 30 TB Google AI Ultra (Google One) Cloud Vault browser & backup panel.

signal request_slash_command(cmd: String)
signal request_open_account_tab()

var _vault: AgyGDriveVault = null
var _oauth: AgyGoogleOAuth = null

var _tier_label: Label = null
var _quota_bar: ProgressBar = null
var _quota_detail_label: Label = null
var _search_edit: LineEdit = null
var _filter_option: OptionButton = null
var _tree: Tree = null
var _folder_label: Label = null
var _progress_bar: ProgressBar = null
var _status_label: Label = null
var _file_dialog: EditorFileDialog = null

var _folder_stack: Array[Dictionary] = []
var _current_folder_id: String = ""


func setup(vault: AgyGDriveVault, oauth: AgyGoogleOAuth) -> void:
	_vault = vault
	_oauth = oauth
	_build_ui()
	_wire_signals()
	_refresh_signed_in_state()


func _build_ui() -> void:
	add_theme_constant_override("separation", 6)

	# Quota Card
	var quota_card := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.11, 0.14, 0.19, 0.95)
	sb.border_color = Color(0.25, 0.52, 0.96, 0.7)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(8)
	quota_card.add_theme_stylebox_override("panel", sb)
	add_child(quota_card)

	var qv := VBoxContainer.new()
	qv.add_theme_constant_override("separation", 4)
	quota_card.add_child(qv)

	var top_row := HBoxContainer.new()
	qv.add_child(top_row)

	_tier_label = Label.new()
	_tier_label.text = "Google One Cloud Vault (Not Signed In)"
	_tier_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tier_label.add_theme_color_override("font_color", Color(0.54, 0.71, 0.97))
	top_row.add_child(_tier_label)

	var btn_refresh_q := Button.new()
	btn_refresh_q.text = "Refresh Quota"
	btn_refresh_q.pressed.connect(_on_refresh_quota_pressed)
	top_row.add_child(btn_refresh_q)

	var btn_credits := Button.new()
	btn_credits.text = "Check AI Credits"
	btn_credits.pressed.connect(func() -> void:
		request_slash_command.emit("/credits")
	)
	top_row.add_child(btn_credits)

	_quota_bar = ProgressBar.new()
	_quota_bar.min_value = 0.0
	_quota_bar.max_value = 100.0
	_quota_bar.value = 0.0
	_quota_bar.show_percentage = true
	qv.add_child(_quota_bar)

	_quota_detail_label = Label.new()
	_quota_detail_label.text = "Sign in with Google in Account & Setup to view live 30 TB storage usage."
	_quota_detail_label.add_theme_font_size_override("font_size", 11)
	qv.add_child(_quota_detail_label)

	# Search & Filter Controls
	var filter_row := HBoxContainer.new()
	filter_row.add_theme_constant_override("separation", 4)
	add_child(filter_row)

	var up_btn := Button.new()
	up_btn.text = "Up"
	up_btn.pressed.connect(_on_up_folder_pressed)
	filter_row.add_child(up_btn)

	_search_edit = LineEdit.new()
	_search_edit.placeholder_text = "Search 30 TB Vault..."
	_search_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search_edit.text_submitted.connect(func(_t: String) -> void: _refresh_file_list())
	filter_row.add_child(_search_edit)

	_filter_option = OptionButton.new()
	_filter_option.add_item("All Files", 0)
	_filter_option.set_item_metadata(0, "all")
	_filter_option.add_item("3D Models", 1)
	_filter_option.set_item_metadata(1, "3d")
	_filter_option.add_item("Textures", 2)
	_filter_option.set_item_metadata(2, "textures")
	_filter_option.add_item("Audio", 3)
	_filter_option.set_item_metadata(3, "audio")
	_filter_option.add_item("Archives", 4)
	_filter_option.set_item_metadata(4, "archives")
	_filter_option.item_selected.connect(func(_i: int) -> void: _refresh_file_list())
	filter_row.add_child(_filter_option)

	var list_btn := Button.new()
	list_btn.text = "Refresh"
	list_btn.pressed.connect(_refresh_file_list)
	filter_row.add_child(list_btn)

	_folder_label = Label.new()
	_folder_label.text = "Folder: /"
	_folder_label.add_theme_font_size_override("font_size", 11)
	add_child(_folder_label)

	# Drive Browser Tree
	_tree = Tree.new()
	_tree.columns = 4
	_tree.set_column_titles_visible(true)
	_tree.set_column_title(0, "Name")
	_tree.set_column_title(1, "Type")
	_tree.set_column_title(2, "Size")
	_tree.set_column_title(3, "Modified")
	_tree.set_column_expand(0, true)
	_tree.set_column_expand(1, false)
	_tree.set_column_custom_minimum_width(1, 90)
	_tree.set_column_expand(2, false)
	_tree.set_column_custom_minimum_width(2, 85)
	_tree.set_column_expand(3, false)
	_tree.set_column_custom_minimum_width(3, 130)
	_tree.hide_root = true
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.custom_minimum_size = Vector2(0, 180)
	_tree.item_activated.connect(_on_tree_item_activated)
	add_child(_tree)

	# Action Buttons
	var actions := HFlowContainer.new()
	actions.add_theme_constant_override("h_separation", 6)
	actions.add_theme_constant_override("v_separation", 4)
	add_child(actions)

	var btn_pull := Button.new()
	btn_pull.text = "Pull -> res://"
	btn_pull.pressed.connect(_on_pull_selected_pressed)
	actions.add_child(btn_pull)

	var btn_push := Button.new()
	btn_push.text = "Push File -> 30 TB Vault"
	btn_push.pressed.connect(_on_push_file_pressed)
	actions.add_child(btn_push)

	var btn_snap := Button.new()
	btn_snap.text = "Snapshot Project (.zip) -> 30 TB Vault"
	btn_snap.pressed.connect(_on_snapshot_pressed)
	actions.add_child(btn_snap)

	var btn_sync := Button.new()
	btn_sync.text = "Sync Vault Manifest"
	btn_sync.pressed.connect(func() -> void:
		if _vault != null:
			_status_label.text = "Syncing res://antigravity_vault_manifest.json..."
			_vault.sync_vault_manifest()
	)
	actions.add_child(btn_sync)

	_progress_bar = ProgressBar.new()
	_progress_bar.min_value = 0.0
	_progress_bar.max_value = 100.0
	_progress_bar.visible = false
	add_child(_progress_bar)

	_status_label = Label.new()
	_status_label.text = ""
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.add_theme_font_size_override("font_size", 11)
	add_child(_status_label)

	if Engine.is_editor_hint():
		_file_dialog = EditorFileDialog.new()
		_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
		_file_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
		_file_dialog.file_selected.connect(_on_local_file_selected_for_upload)
		add_child(_file_dialog)


func _wire_signals() -> void:
	if _oauth != null:
		_oauth.login_succeeded.connect(func(_info: Dictionary) -> void:
			_refresh_signed_in_state()
			_on_refresh_quota_pressed()
		)
		_oauth.signed_out.connect(func() -> void:
			_refresh_signed_in_state()
			_tree.clear()
		)
	if _vault == null:
		return
	_vault.quota_updated.connect(_on_quota_updated)
	_vault.vault_folders_ready.connect(func(folders: Dictionary) -> void:
		var proj_id: String = str(folders.get("project_id", ""))
		if not proj_id.is_empty():
			_folder_stack.clear()
			_folder_stack.append({"id": proj_id, "name": str(folders.get("project_name", "Project"))})
			_current_folder_id = proj_id
			_update_folder_breadcrumb()
			_refresh_file_list()
	)
	_vault.files_listed.connect(_on_files_listed)
	_vault.transfer_progress.connect(func(label: String, done_b: int, total_b: int) -> void:
		_progress_bar.visible = true
		if total_b > 0:
			_progress_bar.value = float(done_b) / float(total_b) * 100.0
			_status_label.text = "%s (%s / %s)" % [label, AgyGDriveVault.format_bytes(done_b), AgyGDriveVault.format_bytes(total_b)]
		else:
			_status_label.text = "%s (%s)" % [label, AgyGDriveVault.format_bytes(done_b)]
	)
	_vault.download_completed.connect(func(_fid: String, dest: String, ok: bool, msg: String) -> void:
		_progress_bar.visible = false
		_status_label.text = msg if ok else "Error: " + msg
		if ok:
			_status_label.text += " (%s)" % dest
	)
	_vault.upload_completed.connect(func(local_path: String, remote_file: Dictionary, ok: bool, msg: String) -> void:
		_progress_bar.visible = false
		_status_label.text = msg
		if ok and not remote_file.is_empty() and local_path.begins_with("res://"):
			AgyGDriveVault.register_manifest_entry(
				local_path,
				str(remote_file.get("id", "")),
				int(str(remote_file.get("size", "0"))),
				str(remote_file.get("md5Checksum", ""))
			)
		if ok:
			_refresh_file_list()
	)
	_vault.manifest_synced.connect(func(summary: Dictionary) -> void:
		_status_label.text = "Manifest sync complete: %d total, %d downloaded, %d failed." % [
			int(summary.get("total", 0)),
			int(summary.get("downloaded", 0)),
			int(summary.get("failed", 0)),
		]
	)
	_vault.vault_error.connect(func(msg: String) -> void:
		_progress_bar.visible = false
		_status_label.text = "Vault error: " + msg
	)


func _refresh_signed_in_state() -> void:
	if _oauth == null or not _oauth.is_signed_in():
		_tier_label.text = "Google One Cloud Vault (Not Signed In)"
		_quota_bar.value = 0.0
		_quota_detail_label.text = "Sign in with Google in Account & Setup to connect your 30 TB Google AI Ultra storage."
		return
	var u: Dictionary = _oauth.get_user_info()
	var email: String = str(u.get("email", "Connected"))
	_tier_label.text = "Google One Cloud Vault — %s" % email


func _on_refresh_quota_pressed() -> void:
	if _oauth == null or not _oauth.is_signed_in():
		request_open_account_tab.emit()
		return
	_status_label.text = "Refreshing Google One storage quota..."
	_vault.refresh_quota()
	_vault.ensure_project_vault_folders()


func _on_quota_updated(info: Dictionary) -> void:
	var tier: String = str(info.get("tier_label", "Google One"))
	_tier_label.text = "%s — %s" % [tier, str(info.get("user_email", ""))]
	_quota_bar.value = clampf(float(info.get("used_percent", 0.0)), 0.0, 100.0)
	_quota_detail_label.text = "Used: %s / %s  |  Drive: %s  |  Trash: %s  |  Free: %s" % [
		str(info.get("usage_text", "0 B")),
		str(info.get("limit_text", "30.00 TB")),
		str(info.get("drive_text", "0 B")),
		str(info.get("trash_text", "0 B")),
		str(info.get("free_text", "")),
	]
	_status_label.text = "Storage quota updated."


func _refresh_file_list() -> void:
	if _vault == null or _oauth == null or not _oauth.is_signed_in():
		return
	var kind: String = str(_filter_option.get_item_metadata(_filter_option.selected))
	_vault.list_vault_files(_current_folder_id, _search_edit.text, kind)


func _on_files_listed(files: Array, _next_tok: String, _folder_id: String) -> void:
	_tree.clear()
	var root: TreeItem = _tree.create_item()
	for entry in files:
		if not (entry is Dictionary):
			continue
		var d: Dictionary = entry
		var item: TreeItem = _tree.create_item(root)
		var mime: String = str(d.get("mimeType", ""))
		var is_folder: bool = mime == AgyGDriveVault.FOLDER_MIME
		item.set_text(0, ("[DIR] " if is_folder else "") + str(d.get("name", "")))
		item.set_text(1, "Folder" if is_folder else str(d.get("name", "")).get_extension().to_upper())
		var sz: int = int(str(d.get("size", "0")))
		item.set_text(2, "-" if is_folder else AgyGDriveVault.format_bytes(sz))
		item.set_text(3, str(d.get("modifiedTime", "")).left(16).replace("T", " "))
		item.set_metadata(0, d)


func _on_tree_item_activated() -> void:
	var sel: TreeItem = _tree.get_selected()
	if sel == null:
		return
	var d: Dictionary = sel.get_metadata(0) as Dictionary
	if str(d.get("mimeType", "")) == AgyGDriveVault.FOLDER_MIME:
		var fid: String = str(d.get("id", ""))
		var fname: String = str(d.get("name", "Folder"))
		_folder_stack.append({"id": fid, "name": fname})
		_current_folder_id = fid
		_update_folder_breadcrumb()
		_refresh_file_list()


func _on_up_folder_pressed() -> void:
	if _folder_stack.size() > 1:
		_folder_stack.pop_back()
		var parent: Dictionary = _folder_stack[_folder_stack.size() - 1]
		_current_folder_id = str(parent.get("id", ""))
	else:
		_folder_stack.clear()
		_current_folder_id = ""
	_update_folder_breadcrumb()
	_refresh_file_list()


func _update_folder_breadcrumb() -> void:
	var names: PackedStringArray = PackedStringArray()
	for entry in _folder_stack:
		names.append(str(entry.get("name", "")))
	_folder_label.text = "Folder: /" + "/".join(names)


func _on_pull_selected_pressed() -> void:
	var sel: TreeItem = _tree.get_selected()
	if sel == null or _vault == null:
		_status_label.text = "Select a file from the Drive list first."
		return
	var d: Dictionary = sel.get_metadata(0) as Dictionary
	if str(d.get("mimeType", "")) == AgyGDriveVault.FOLDER_MIME:
		_status_label.text = "Select a file (not a folder) to pull into res://."
		return
	var fname: String = str(d.get("name", "asset.bin"))
	var dest: String = "res://vault_assets/" + fname
	_status_label.text = "Downloading %s -> %s..." % [fname, dest]
	_vault.download_to_res(str(d.get("id", "")), dest)


func _on_push_file_pressed() -> void:
	if _oauth == null or not _oauth.is_signed_in():
		request_open_account_tab.emit()
		return
	if _file_dialog != null:
		_file_dialog.popup_centered_ratio(0.6)


func _on_local_file_selected_for_upload(abs_path: String) -> void:
	if _vault == null:
		return
	if _current_folder_id.is_empty():
		_vault.ensure_project_vault_folders("", func(folders: Dictionary) -> void:
			var assets_id: String = str(folders.get("assets_id", ""))
			_vault.upload_resumable(abs_path, assets_id, abs_path.get_file())
		)
	else:
		_vault.upload_resumable(abs_path, _current_folder_id, abs_path.get_file())


func trigger_project_snapshot() -> void:
	_on_snapshot_pressed()


func push_res_file(res_path: String) -> void:
	if _vault == null or _oauth == null or not _oauth.is_signed_in():
		request_open_account_tab.emit()
		return
	_vault.ensure_project_vault_folders("", func(folders: Dictionary) -> void:
		var assets_id: String = str(folders.get("assets_id", ""))
		_vault.upload_resumable(res_path, assets_id, res_path.get_file())
	)


func _on_snapshot_pressed() -> void:
	if _vault == null or _oauth == null or not _oauth.is_signed_in():
		request_open_account_tab.emit()
		return
	_status_label.text = "Creating ZIPPacker project snapshot..."
	_vault.backup_project_snapshot_to_vault()
