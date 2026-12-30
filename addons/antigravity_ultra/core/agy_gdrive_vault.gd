@tool
class_name AgyGDriveVault
extends Node

# Google Drive API v3 client tailored for 30 TB Google AI Ultra (Google One)
# storage: quota telemetry, streaming downloads, chunked 4 MiB resumable uploads,
# ZIPPacker full-project snapshots, and res://antigravity_vault_manifest.json sync.

signal quota_updated(quota_info: Dictionary)
signal vault_folders_ready(folders: Dictionary)
signal files_listed(files: Array, next_page_token: String, folder_id: String)
signal transfer_progress(label: String, bytes_done: int, total_bytes: int)
signal download_completed(file_id: String, dest_res_path: String, ok: bool, message: String)
signal upload_completed(local_path: String, remote_file: Dictionary, ok: bool, message: String)
signal snapshot_completed(result: Dictionary)
signal manifest_synced(summary: Dictionary)
signal vault_error(message: String)

const DRIVE_API_BASE := "https://www.googleapis.com/drive/v3"
const DRIVE_UPLOAD_BASE := "https://www.googleapis.com/upload/drive/v3"
const FOLDER_MIME := "application/vnd.google-apps.folder"
const MANIFEST_PATH := "res://antigravity_vault_manifest.json"
const CHUNK_SIZE_BYTES := 4194304 # 4 MiB

var _oauth: AgyGoogleOAuth = null
var _settings: AgySettings = null
var _last_quota: Dictionary = {}
var _cached_folders: Dictionary = {}

# Active streaming download tracking
var _active_dl_req: HTTPRequest = null
var _active_dl_id: String = ""
var _active_dl_dest: String = ""

# Active chunked resumable upload state machine
var _ul_active: bool = false
var _ul_local_path: String = ""
var _ul_remote_name: String = ""
var _ul_file: FileAccess = null
var _ul_total_bytes: int = 0
var _ul_offset: int = 0
var _ul_chunk_len: int = 0
var _ul_host: String = ""
var _ul_port: int = 443
var _ul_use_tls: bool = true
var _ul_path_query: String = ""
var _ul_http: HTTPClient = null
var _ul_stage: int = 0 # 0=idle, 1=connecting, 2=sending_chunk, 3=reading_headers, 4=reading_body
var _ul_resp_code: int = 0
var _ul_resp_body: PackedByteArray = PackedByteArray()


func setup(oauth: AgyGoogleOAuth, settings: AgySettings) -> void:
	_oauth = oauth
	_settings = settings


func _ready() -> void:
	set_process(true)


func _exit_tree() -> void:
	_cleanup_upload_state()


func get_last_quota() -> Dictionary:
	return _last_quota.duplicate(true)


func get_cached_folders() -> Dictionary:
	return _cached_folders.duplicate(true)


static func detect_plan_tier(limit_bytes: int) -> String:
	if limit_bytes <= 0:
		return "Unknown / Unlimited"
	if limit_bytes >= 25000000000000:
		return "Google AI Ultra (30 TB)"
	if limit_bytes >= 18000000000000:
		return "Google AI Ultra (20 TB)"
	if limit_bytes >= 4500000000000:
		return "Google One (5 TB+)"
	if limit_bytes >= 1800000000000:
		return "Google AI Pro (2 TB)"
	if limit_bytes >= 90000000000:
		return "Google One (100 GB+)"
	return "Google Free (15 GB)"


static func format_bytes(bytes_val: int) -> String:
	if bytes_val < 0:
		return "0 B"
	var units: PackedStringArray = PackedStringArray(["B", "KB", "MB", "GB", "TB", "PB"])
	var val: float = float(bytes_val)
	var idx: int = 0
	while val >= 1024.0 and idx < units.size() - 1:
		val /= 1024.0
		idx += 1
	if idx == 0:
		return "%d B" % bytes_val
	return "%.2f %s" % [val, units[idx]]


static func _guess_mime_type(path: String) -> String:
	var ext: String = path.get_extension().to_lower()
	match ext:
		"zip":
			return "application/zip"
		"json":
			return "application/json"
		"png":
			return "image/png"
		"jpg", "jpeg":
			return "image/jpeg"
		"webp":
			return "image/webp"
		"exr", "hdr":
			return "application/octet-stream"
		"glb":
			return "model/gltf-binary"
		"gltf":
			return "model/gltf+json"
		"wav":
			return "audio/wav"
		"ogg":
			return "audio/ogg"
		"mp3":
			return "audio/mpeg"
		"txt", "md", "gd", "gdshader", "tscn", "tres":
			return "text/plain"
		_:
			return "application/octet-stream"


func _with_token(callback: Callable) -> void:
	if _oauth == null or not _oauth.is_signed_in():
		vault_error.emit("Sign in with Google (30 TB Drive) in the Account & Setup tab first.")
		callback.call("")
		return
	_oauth.ensure_fresh_token(func(ok: bool, token: String) -> void:
		if not ok or token.is_empty():
			vault_error.emit("Google OAuth token unavailable or expired. Please sign in again.")
			callback.call("")
			return
		callback.call(token)
	)


func _drive_json_request(
	url: String,
	method: int,
	token: String,
	body_dict: Dictionary,
	on_done: Callable
) -> void:
	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
		req.queue_free()
		var text: String = body.get_string_from_utf8()
		if result != HTTPRequest.RESULT_SUCCESS or code < 200 or code >= 300:
			on_done.call(false, code, {"raw": text})
			return
		var parsed: Variant = JSON.parse_string(text) if not text.is_empty() else {}
		on_done.call(true, code, parsed if parsed is Dictionary else {})
	)
	var headers := PackedStringArray(["Authorization: Bearer " + token])
	var payload: String = ""
	if method == HTTPClient.METHOD_POST or method == HTTPClient.METHOD_PATCH or method == HTTPClient.METHOD_PUT:
		headers.append("Content-Type: application/json; charset=utf-8")
		payload = JSON.stringify(body_dict)
	var err: Error = req.request(url, headers, method, payload)
	if err != OK:
		req.queue_free()
		on_done.call(false, 0, {"raw": "HTTPRequest failed: %d" % err})


func refresh_quota(on_done: Callable = Callable()) -> void:
	_with_token(func(token: String) -> void:
		if token.is_empty():
			if on_done.is_valid():
				on_done.call({})
			return
		var url: String = DRIVE_API_BASE + "/about?fields=user,storageQuota"
		_drive_json_request(url, HTTPClient.METHOD_GET, token, {}, func(ok: bool, code: int, data: Dictionary) -> void:
			if not ok:
				vault_error.emit("Failed to fetch Drive quota (HTTP %d)." % code)
				if on_done.is_valid():
					on_done.call({})
				return
			var sq: Dictionary = data.get("storageQuota", {}) if data.get("storageQuota", null) is Dictionary else {}
			var user_dict: Dictionary = data.get("user", {}) if data.get("user", null) is Dictionary else {}
			var limit_bytes: int = int(str(sq.get("limit", "0")))
			var usage_bytes: int = int(str(sq.get("usage", "0")))
			var drive_bytes: int = int(str(sq.get("usageInDrive", "0")))
			var trash_bytes: int = int(str(sq.get("usageInDriveTrash", "0")))
			var free_bytes: int = max(0, limit_bytes - usage_bytes) if limit_bytes > 0 else -1
			var pct: float = (float(usage_bytes) / float(limit_bytes) * 100.0) if limit_bytes > 0 else 0.0
			_last_quota = {
				"limit_bytes": limit_bytes,
				"usage_bytes": usage_bytes,
				"drive_bytes": drive_bytes,
				"trash_bytes": trash_bytes,
				"free_bytes": free_bytes,
				"used_percent": pct,
				"tier_label": detect_plan_tier(limit_bytes),
				"limit_text": format_bytes(limit_bytes) if limit_bytes > 0 else "Unlimited",
				"usage_text": format_bytes(usage_bytes),
				"drive_text": format_bytes(drive_bytes),
				"trash_text": format_bytes(trash_bytes),
				"free_text": format_bytes(free_bytes) if free_bytes >= 0 else "Unlimited",
				"user_email": str(user_dict.get("emailAddress", "")),
				"user_name": str(user_dict.get("displayName", "")),
			}
			quota_updated.emit(_last_quota)
			if on_done.is_valid():
				on_done.call(_last_quota)
		)
	)


func ensure_project_vault_folders(project_name: String = "", on_done: Callable = Callable()) -> void:
	var clean_project: String = project_name.strip_edges()
	if clean_project.is_empty():
		clean_project = str(ProjectSettings.get_setting("application/config/name", "GodotProject")).strip_edges()
	if clean_project.is_empty():
		clean_project = "GodotProject"

	var root_name: String = "Godot Antigravity Vault"
	if _settings != null:
		root_name = str(_settings.get_value(AgySettings.KEY_VAULT_ROOT_NAME, root_name))

	_with_token(func(token: String) -> void:
		if token.is_empty():
			if on_done.is_valid():
				on_done.call({})
			return
		_find_or_create_folder(token, root_name, "root", func(root_id: String) -> void:
			if root_id.is_empty():
				if on_done.is_valid():
					on_done.call({})
				return
			_find_or_create_folder(token, clean_project, root_id, func(proj_id: String) -> void:
				if proj_id.is_empty():
					if on_done.is_valid():
						on_done.call({})
					return
				_find_or_create_folder(token, "Snapshots", proj_id, func(snap_id: String) -> void:
					_find_or_create_folder(token, "Assets", proj_id, func(assets_id: String) -> void:
						_cached_folders = {
							"root_id": root_id,
							"root_name": root_name,
							"project_id": proj_id,
							"project_name": clean_project,
							"snapshots_id": snap_id,
							"assets_id": assets_id,
						}
						vault_folders_ready.emit(_cached_folders)
						if on_done.is_valid():
							on_done.call(_cached_folders)
					)
				)
			)
		)
	)


func _find_or_create_folder(token: String, folder_name: String, parent_id: String, on_done: Callable) -> void:
	var escaped_name: String = folder_name.replace("'", "\\'")
	var q: String = "name='%s' and mimeType='%s' and '%s' in parents and trashed=false" % [
		escaped_name,
		FOLDER_MIME,
		parent_id,
	]
	var url: String = (
		DRIVE_API_BASE
		+ "/files?q=" + q.uri_encode()
		+ "&fields=" + "files(id,name)".uri_encode()
		+ "&pageSize=5"
	)
	_drive_json_request(url, HTTPClient.METHOD_GET, token, {}, func(ok: bool, code: int, data: Dictionary) -> void:
		if not ok:
			vault_error.emit("Folder lookup failed for '%s' (HTTP %d)." % [folder_name, code])
			on_done.call("")
			return
		var files: Array = data.get("files", []) if data.get("files", null) is Array else []
		if not files.is_empty() and files[0] is Dictionary:
			on_done.call(str((files[0] as Dictionary).get("id", "")))
			return
		var create_body := {
			"name": folder_name,
			"mimeType": FOLDER_MIME,
			"parents": [parent_id],
		}
		_drive_json_request(
			DRIVE_API_BASE + "/files?fields=id,name",
			HTTPClient.METHOD_POST,
			token,
			create_body,
			func(c_ok: bool, c_code: int, c_data: Dictionary) -> void:
				if not c_ok:
					vault_error.emit("Folder creation failed for '%s' (HTTP %d)." % [folder_name, c_code])
					on_done.call("")
					return
				on_done.call(str(c_data.get("id", "")))
		)
	)


func list_vault_files(
	folder_id: String = "",
	search_text: String = "",
	filter_kind: String = "all",
	page_token: String = "",
	on_done: Callable = Callable()
) -> void:
	_with_token(func(token: String) -> void:
		if token.is_empty():
			if on_done.is_valid():
				on_done.call([], "")
			return
		var clauses: PackedStringArray = PackedStringArray(["trashed=false"])
		if not folder_id.is_empty():
			clauses.append("'%s' in parents" % folder_id.replace("'", "\\'"))
		if not search_text.strip_edges().is_empty():
			var safe_term: String = search_text.strip_edges().replace("'", "\\'")
			clauses.append("name contains '%s'" % safe_term)
		match filter_kind:
			"3d":
				clauses.append("(name contains '.glb' or name contains '.gltf' or name contains '.fbx' or name contains '.blend' or mimeType='%s')" % FOLDER_MIME)
			"textures":
				clauses.append("(name contains '.png' or name contains '.jpg' or name contains '.webp' or name contains '.exr' or name contains '.hdr' or mimeType='%s')" % FOLDER_MIME)
			"audio":
				clauses.append("(name contains '.wav' or name contains '.ogg' or name contains '.mp3' or mimeType='%s')" % FOLDER_MIME)
			"archives":
				clauses.append("(name contains '.zip' or name contains '.pck' or mimeType='%s')" % FOLDER_MIME)

		var q_str: String = " and ".join(clauses)
		var fields: String = "nextPageToken,files(id,name,mimeType,size,modifiedTime,md5Checksum,webViewLink)"
		var url: String = (
			DRIVE_API_BASE
			+ "/files?q=" + q_str.uri_encode()
			+ "&fields=" + fields.uri_encode()
			+ "&orderBy=" + "folder,modifiedTime desc".uri_encode()
			+ "&pageSize=100"
		)
		if not page_token.is_empty():
			url += "&pageToken=" + page_token.uri_encode()

		_drive_json_request(url, HTTPClient.METHOD_GET, token, {}, func(ok: bool, code: int, data: Dictionary) -> void:
			if not ok:
				vault_error.emit("Drive listing failed (HTTP %d)." % code)
				if on_done.is_valid():
					on_done.call([], "")
				return
			var files: Array = data.get("files", []) if data.get("files", null) is Array else []
			var next_tok: String = str(data.get("nextPageToken", ""))
			files_listed.emit(files, next_tok, folder_id)
			if on_done.is_valid():
				on_done.call(files, next_tok)
		)
	)


func download_to_res(file_id: String, dest_res_path: String, on_done: Callable = Callable()) -> void:
	if _active_dl_req != null:
		vault_error.emit("Another download is already in progress.")
		if on_done.is_valid():
			on_done.call(false, "Download busy")
		return

	var clean_dest: String = dest_res_path.replace("\\", "/")
	if not clean_dest.begins_with("res://") and not clean_dest.begins_with("user://"):
		clean_dest = "res://" + clean_dest.trim_prefix("/")
	var abs_dest: String = ProjectSettings.globalize_path(clean_dest)
	DirAccess.make_dir_recursive_absolute(abs_dest.get_base_dir())

	_with_token(func(token: String) -> void:
		if token.is_empty():
			if on_done.is_valid():
				on_done.call(false, "Not signed in")
			return
		var req := HTTPRequest.new()
		req.download_file = abs_dest
		add_child(req)
		_active_dl_req = req
		_active_dl_id = file_id
		_active_dl_dest = clean_dest

		req.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
			_active_dl_req = null
			_active_dl_id = ""
			_active_dl_dest = ""
			req.queue_free()
			var ok: bool = result == HTTPRequest.RESULT_SUCCESS and code >= 200 and code < 300
			if ok and Engine.is_editor_hint() and clean_dest.begins_with("res://"):
				var fs: EditorFileSystem = EditorInterface.get_resource_filesystem()
				if fs != null:
					fs.scan()
			var msg: String = "Downloaded to %s" % clean_dest if ok else "Download failed (HTTP %d)" % code
			download_completed.emit(file_id, clean_dest, ok, msg)
			if on_done.is_valid():
				on_done.call(ok, msg)
		)

		var url: String = DRIVE_API_BASE + "/files/%s?alt=media" % file_id.uri_encode()
		var headers := PackedStringArray(["Authorization: Bearer " + token])
		var err: Error = req.request(url, headers, HTTPClient.METHOD_GET)
		if err != OK:
			_active_dl_req = null
			_active_dl_id = ""
			_active_dl_dest = ""
			req.queue_free()
			var err_msg: String = "Failed to start download (code %d)" % err
			download_completed.emit(file_id, clean_dest, false, err_msg)
			if on_done.is_valid():
				on_done.call(false, err_msg)
	)


func upload_resumable(local_res_or_abs_path: String, folder_id: String, remote_filename: String = "") -> void:
	if _ul_active:
		vault_error.emit("Another resumable upload is already in progress.")
		return

	var abs_path: String = local_res_or_abs_path
	if local_res_or_abs_path.begins_with("res://") or local_res_or_abs_path.begins_with("user://"):
		abs_path = ProjectSettings.globalize_path(local_res_or_abs_path)
	if not FileAccess.file_exists(abs_path):
		vault_error.emit("Local file not found: %s" % abs_path)
		upload_completed.emit(local_res_or_abs_path, {}, false, "File not found")
		return

	var f: FileAccess = FileAccess.open(abs_path, FileAccess.READ)
	if f == null:
		vault_error.emit("Cannot open file for reading: %s" % abs_path)
		upload_completed.emit(local_res_or_abs_path, {}, false, "Cannot open file")
		return
	var total_bytes: int = f.get_length()
	var fname: String = remote_filename.strip_edges() if not remote_filename.strip_edges().is_empty() else abs_path.get_file()
	var mime_type: String = _guess_mime_type(fname)

	_with_token(func(token: String) -> void:
		if token.is_empty():
			f.close()
			upload_completed.emit(local_res_or_abs_path, {}, false, "Not signed in")
			return
		var meta: Dictionary = {"name": fname}
		if not folder_id.is_empty():
			meta["parents"] = [folder_id]

		var req := HTTPRequest.new()
		add_child(req)
		req.request_completed.connect(func(result: int, code: int, headers: PackedStringArray, body: PackedByteArray) -> void:
			req.queue_free()
			if result != HTTPRequest.RESULT_SUCCESS or code < 200 or code >= 300:
				f.close()
				var err_txt: String = body.get_string_from_utf8().left(240)
				vault_error.emit("Resumable upload init failed (HTTP %d): %s" % [code, err_txt])
				upload_completed.emit(local_res_or_abs_path, {}, false, "Init HTTP %d" % code)
				return
			var upload_uri: String = _extract_header_value(headers, "Location")
			if upload_uri.is_empty():
				f.close()
				vault_error.emit("Google Drive did not return a resumable Location URI.")
				upload_completed.emit(local_res_or_abs_path, {}, false, "Missing Location URI")
				return
			_begin_chunked_upload(local_res_or_abs_path, fname, f, total_bytes, upload_uri)
		)

		var init_url: String = DRIVE_UPLOAD_BASE + "/files?uploadType=resumable&fields=id,name,size,md5Checksum,webViewLink"
		var init_headers := PackedStringArray([
			"Authorization: Bearer " + token,
			"Content-Type: application/json; charset=utf-8",
			"X-Upload-Content-Type: " + mime_type,
			"X-Upload-Content-Length: %d" % total_bytes,
		])
		var err: Error = req.request(init_url, init_headers, HTTPClient.METHOD_POST, JSON.stringify(meta))
		if err != OK:
			req.queue_free()
			f.close()
			vault_error.emit("Failed to initiate resumable upload (code %d)." % err)
			upload_completed.emit(local_res_or_abs_path, {}, false, "Init error %d" % err)
	)


static func _extract_header_value(headers: PackedStringArray, header_name: String) -> String:
	var prefix: String = header_name.to_lower() + ":"
	for line in headers:
		if line.to_lower().begins_with(prefix):
			return line.substr(prefix.length()).strip_edges()
	return ""


static func _parse_url_parts(url: String) -> Dictionary:
	var use_tls: bool = url.begins_with("https://")
	var rest: String = url.trim_prefix("https://").trim_prefix("http://")
	var slash_idx: int = rest.find("/")
	var host_port: String = rest.substr(0, slash_idx) if slash_idx != -1 else rest
	var path_q: String = rest.substr(slash_idx) if slash_idx != -1 else "/"
	var port: int = 443 if use_tls else 80
	var host: String = host_port
	var colon_idx: int = host_port.find(":")
	if colon_idx != -1:
		host = host_port.substr(0, colon_idx)
		port = int(host_port.substr(colon_idx + 1))
	return {"host": host, "port": port, "use_tls": use_tls, "path_query": path_q}


func _begin_chunked_upload(
	local_path: String,
	remote_name: String,
	file_handle: FileAccess,
	total_bytes: int,
	upload_uri: String
) -> void:
	var parts: Dictionary = _parse_url_parts(upload_uri)
	_ul_active = true
	_ul_local_path = local_path
	_ul_remote_name = remote_name
	_ul_file = file_handle
	_ul_total_bytes = total_bytes
	_ul_offset = 0
	_ul_chunk_len = 0
	_ul_host = str(parts["host"])
	_ul_port = int(parts["port"])
	_ul_use_tls = bool(parts["use_tls"])
	_ul_path_query = str(parts["path_query"])
	_ul_resp_code = 0
	_ul_resp_body = PackedByteArray()
	_ul_http = HTTPClient.new()
	var tls_opts: TLSOptions = TLSOptions.client() if _ul_use_tls else null
	var err: Error = _ul_http.connect_to_host(_ul_host, _ul_port, tls_opts)
	if err != OK:
		var msg: String = "Upload connect failed (code %d)" % err
		_cleanup_upload_state()
		upload_completed.emit(local_path, {}, false, msg)
		return
	_ul_stage = 1


func _process(_delta: float) -> void:
	if _active_dl_req != null:
		var done_b: int = _active_dl_req.get_downloaded_bytes()
		var total_b: int = _active_dl_req.get_body_size()
		transfer_progress.emit("Downloading %s" % _active_dl_dest.get_file(), done_b, total_b)

	if _ul_active and _ul_http != null:
		_tick_resumable_upload()


func _tick_resumable_upload() -> void:
	_ul_http.poll()
	var st: int = _ul_http.get_status()

	if st == HTTPClient.STATUS_CANT_CONNECT or st == HTTPClient.STATUS_CANT_RESOLVE or st == HTTPClient.STATUS_CONNECTION_ERROR or st == HTTPClient.STATUS_TLS_HANDSHAKE_ERROR:
		var lpath: String = _ul_local_path
		_cleanup_upload_state()
		vault_error.emit("Resumable upload connection error (status %d)." % st)
		upload_completed.emit(lpath, {}, false, "Connection error %d" % st)
		return

	if _ul_stage == 1:
		if st == HTTPClient.STATUS_CONNECTED:
			_send_next_upload_chunk()
	elif _ul_stage == 2:
		if st == HTTPClient.STATUS_BODY or st == HTTPClient.STATUS_CONNECTED:
			_ul_resp_code = _ul_http.get_response_code()
			_ul_resp_body = PackedByteArray()
			_ul_stage = 3
	elif _ul_stage == 3:
		if st == HTTPClient.STATUS_BODY:
			var chunk: PackedByteArray = _ul_http.read_response_body_chunk()
			if not chunk.is_empty():
				_ul_resp_body.append_array(chunk)
		elif st == HTTPClient.STATUS_CONNECTED:
			_handle_chunk_response()


func _send_next_upload_chunk() -> void:
	var remaining: int = _ul_total_bytes - _ul_offset
	var chunk: PackedByteArray = PackedByteArray()
	var content_range: String
	if _ul_total_bytes == 0:
		_ul_chunk_len = 0
		content_range = "bytes */0"
	else:
		var read_size: int = min(CHUNK_SIZE_BYTES, remaining)
		_ul_file.seek(_ul_offset)
		chunk = _ul_file.get_buffer(read_size)
		_ul_chunk_len = chunk.size()
		var end_idx: int = _ul_offset + _ul_chunk_len - 1
		content_range = "bytes %d-%d/%d" % [_ul_offset, end_idx, _ul_total_bytes]

	var headers := PackedStringArray([
		"Content-Length: %d" % _ul_chunk_len,
		"Content-Range: " + content_range,
	])
	var err: Error = _ul_http.request_raw(HTTPClient.METHOD_PUT, _ul_path_query, headers, chunk)
	if err != OK:
		var lpath: String = _ul_local_path
		_cleanup_upload_state()
		upload_completed.emit(lpath, {}, false, "PUT chunk failed: %d" % err)
		return
	transfer_progress.emit("Uploading %s" % _ul_remote_name, _ul_offset + _ul_chunk_len, _ul_total_bytes)
	_ul_stage = 2


func _handle_chunk_response() -> void:
	if _ul_resp_code == 308:
		_ul_offset += _ul_chunk_len
		transfer_progress.emit("Uploading %s" % _ul_remote_name, _ul_offset, _ul_total_bytes)
		if _ul_offset < _ul_total_bytes:
			_send_next_upload_chunk()
		else:
			var lpath: String = _ul_local_path
			_cleanup_upload_state()
			upload_completed.emit(lpath, {}, true, "Upload completed")
		return

	if _ul_resp_code >= 200 and _ul_resp_code < 300:
		var text: String = _ul_resp_body.get_string_from_utf8()
		var parsed: Variant = JSON.parse_string(text) if not text.is_empty() else {}
		var remote_file: Dictionary = parsed if parsed is Dictionary else {}
		var lpath: String = _ul_local_path
		var total: int = _ul_total_bytes
		var rname: String = _ul_remote_name
		_cleanup_upload_state()
		transfer_progress.emit("Uploaded %s" % rname, total, total)
		upload_completed.emit(lpath, remote_file, true, "Uploaded to 30 TB Vault")
		return

	var err_text: String = _ul_resp_body.get_string_from_utf8().left(240)
	var fail_path: String = _ul_local_path
	var code_copy: int = _ul_resp_code
	_cleanup_upload_state()
	vault_error.emit("Upload chunk failed (HTTP %d): %s" % [code_copy, err_text])
	upload_completed.emit(fail_path, {}, false, "HTTP %d" % code_copy)


func _cleanup_upload_state() -> void:
	_ul_active = false
	_ul_stage = 0
	if _ul_file != null:
		_ul_file.close()
		_ul_file = null
	if _ul_http != null:
		_ul_http.close()
		_ul_http = null
	_ul_resp_body = PackedByteArray()


static func create_project_snapshot_zip(output_zip_path: String = "") -> Dictionary:
	var zip_path: String = output_zip_path
	if zip_path.is_empty():
		var ts: String = Time.get_datetime_string_from_system(true).replace(":", "-").replace("T", "_")
		var raw_name: String = str(ProjectSettings.get_setting("application/config/name", "godot_project"))
		var safe_name: String = raw_name.to_lower().replace(" ", "_").replace("/", "_").replace("\\", "_")
		zip_path = "user://%s_snapshot_%s.zip" % [safe_name, ts]

	var abs_zip: String = ProjectSettings.globalize_path(zip_path) if (zip_path.begins_with("res://") or zip_path.begins_with("user://")) else zip_path
	DirAccess.make_dir_recursive_absolute(abs_zip.get_base_dir())

	var packer := ZIPPacker.new()
	var open_err: Error = packer.open(abs_zip)
	if open_err != OK:
		return {"ok": false, "error": "ZIPPacker open failed: %d" % open_err, "zip_path": abs_zip}

	var res_root: String = AgySettings.get_project_cwd()
	var counts := {"file_count": 0, "total_bytes": 0}
	_zip_dir_recursive(packer, res_root, "", abs_zip, counts)
	var close_err: Error = packer.close()
	if close_err != OK:
		return {"ok": false, "error": "ZIPPacker close failed: %d" % close_err, "zip_path": abs_zip}

	return {
		"ok": true,
		"zip_path": abs_zip,
		"file_count": counts["file_count"],
		"total_bytes": counts["total_bytes"],
	}


static func _zip_dir_recursive(
	packer: ZIPPacker,
	abs_root: String,
	rel_dir: String,
	skip_zip_abs: String,
	counts: Dictionary
) -> void:
	var current_abs: String = abs_root if rel_dir.is_empty() else abs_root.path_join(rel_dir)
	var dir: DirAccess = DirAccess.open(current_abs)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry: String = dir.get_next()
	while not entry.is_empty():
		if entry == "." or entry == "..":
			entry = dir.get_next()
			continue
		var entry_rel: String = entry if rel_dir.is_empty() else rel_dir + "/" + entry
		var entry_abs: String = current_abs.path_join(entry)
		if dir.current_is_dir():
			if entry == ".godot" or entry == ".git" or entry == ".import" or entry == "__pycache__":
				entry = dir.get_next()
				continue
			_zip_dir_recursive(packer, abs_root, entry_rel, skip_zip_abs, counts)
		else:
			if entry.ends_with(".enc") or entry_abs == skip_zip_abs:
				entry = dir.get_next()
				continue
			var f: FileAccess = FileAccess.open(entry_abs, FileAccess.READ)
			if f != null:
				var bytes: PackedByteArray = f.get_buffer(f.get_length())
				f.close()
				if packer.start_file(entry_rel) == OK:
					packer.write_file(bytes)
					packer.close_file()
					counts["file_count"] = int(counts["file_count"]) + 1
					counts["total_bytes"] = int(counts["total_bytes"]) + bytes.size()
		entry = dir.get_next()
	dir.list_dir_end()


func backup_project_snapshot_to_vault(project_name: String = "") -> void:
	var snap: Dictionary = create_project_snapshot_zip()
	snapshot_completed.emit(snap)
	if not bool(snap.get("ok", false)):
		vault_error.emit(str(snap.get("error", "Snapshot creation failed.")))
		return
	var zip_path: String = str(snap["zip_path"])
	ensure_project_vault_folders(project_name, func(folders: Dictionary) -> void:
		var snap_folder: String = str(folders.get("snapshots_id", ""))
		if snap_folder.is_empty():
			return
		upload_resumable(zip_path, snap_folder, zip_path.get_file())
	)


static func load_vault_manifest() -> Dictionary:
	if not FileAccess.file_exists(MANIFEST_PATH):
		return {"version": 1, "entries": []}
	var f: FileAccess = FileAccess.open(MANIFEST_PATH, FileAccess.READ)
	if f == null:
		return {"version": 1, "entries": []}
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if parsed is Dictionary:
		if not (parsed as Dictionary).has("entries") or not ((parsed as Dictionary)["entries"] is Array):
			(parsed as Dictionary)["entries"] = []
		return parsed
	return {"version": 1, "entries": []}


static func save_vault_manifest(manifest: Dictionary) -> Error:
	var f: FileAccess = FileAccess.open(MANIFEST_PATH, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(manifest, "\t"))
	f.close()
	return OK


static func register_manifest_entry(res_path: String, drive_file_id: String, size_bytes: int, md5: String = "") -> Error:
	var manifest: Dictionary = load_vault_manifest()
	var entries: Array = manifest.get("entries", [])
	var updated := false
	for i in range(entries.size()):
		if entries[i] is Dictionary and str((entries[i] as Dictionary).get("res_path", "")) == res_path:
			entries[i] = {
				"res_path": res_path,
				"drive_file_id": drive_file_id,
				"size_bytes": size_bytes,
				"md5": md5,
				"updated_at": Time.get_datetime_string_from_system(true),
			}
			updated = true
			break
	if not updated:
		entries.append({
			"res_path": res_path,
			"drive_file_id": drive_file_id,
			"size_bytes": size_bytes,
			"md5": md5,
			"updated_at": Time.get_datetime_string_from_system(true),
		})
	manifest["entries"] = entries
	return save_vault_manifest(manifest)


func sync_vault_manifest() -> void:
	var manifest: Dictionary = load_vault_manifest()
	var entries: Array = manifest.get("entries", [])
	var missing: Array = []
	for item in entries:
		if not (item is Dictionary):
			continue
		var entry: Dictionary = item
		var res_p: String = str(entry.get("res_path", ""))
		var fid: String = str(entry.get("drive_file_id", ""))
		if res_p.is_empty() or fid.is_empty():
			continue
		if not FileAccess.file_exists(ProjectSettings.globalize_path(res_p)):
			missing.append(entry)

	if missing.is_empty():
		var ok_summary := {"total": entries.size(), "downloaded": 0, "failed": 0}
		manifest_synced.emit(ok_summary)
		return

	_sync_missing_queue(missing, 0, entries.size(), 0, 0)


func _sync_missing_queue(missing: Array, idx: int, total: int, downloaded: int, failed: int) -> void:
	if idx >= missing.size():
		manifest_synced.emit({"total": total, "downloaded": downloaded, "failed": failed})
		return
	var entry: Dictionary = missing[idx]
	download_to_res(str(entry["drive_file_id"]), str(entry["res_path"]), func(ok: bool, _msg: String) -> void:
		var next_dl: int = downloaded + (1 if ok else 0)
		var next_fail: int = failed + (0 if ok else 1)
		_sync_missing_queue(missing, idx + 1, total, next_dl, next_fail)
	)
