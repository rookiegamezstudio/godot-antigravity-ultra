@tool
class_name AgyGodotMcpServer
extends Node

# Embedded Streamable HTTP MCP server bound strictly to 127.0.0.1 with
# CSPRNG bearer-token auth and Host header validation. Exposes 16 live
# Godot 4.8 editor and 30 TB Google One Vault tools to Antigravity agents.

signal server_started(url: String, port: int)
signal server_stopped()
signal tool_invoked(tool_name: String, arguments: Dictionary, ok: bool)

const MCP_PATH := "/mcp"
const PROTOCOL_VERSION := "2025-03-26"
const FALLBACK_PORT_START := 54100
const FALLBACK_PORT_END := 54150

var _server: TCPServer = null
var _port: int = 0
var _bearer_token: String = ""
var _clients: Array[Dictionary] = []

var _undo_redo: EditorUndoRedoManager = null
var _vault: AgyGDriveVault = null
var _oauth: AgyGoogleOAuth = null
var _test_scene_root: Node = null


func setup(undo_redo: EditorUndoRedoManager, vault: AgyGDriveVault, oauth: AgyGoogleOAuth) -> void:
	_undo_redo = undo_redo
	_vault = vault
	_oauth = oauth


func set_test_scene_root(root: Node) -> void:
	_test_scene_root = root


func _ready() -> void:
	set_process(true)


func _exit_tree() -> void:
	stop()


func start() -> Error:
	if is_running():
		return OK
	var tcp := TCPServer.new()
	var err: Error = tcp.listen(0, "127.0.0.1")
	var bound_port: int = tcp.get_local_port() if err == OK else 0
	if err != OK or bound_port <= 0:
		tcp.stop()
		for p in range(FALLBACK_PORT_START, FALLBACK_PORT_END + 1):
			if tcp.listen(p, "127.0.0.1") == OK:
				bound_port = tcp.get_local_port()
				if bound_port <= 0:
					bound_port = p
				err = OK
				break
	if err != OK or bound_port <= 0:
		return ERR_CANT_CREATE

	var crypto := Crypto.new()
	_bearer_token = crypto.generate_random_bytes(24).hex_encode()
	_server = tcp
	_port = bound_port
	_clients.clear()
	server_started.emit(get_url(), _port)
	return OK


func stop() -> void:
	var was_running: bool = _server != null
	for entry in _clients:
		var peer: StreamPeerTCP = entry.get("peer", null) as StreamPeerTCP
		if peer != null:
			peer.disconnect_from_host()
	_clients.clear()
	if _server != null:
		_server.stop()
		_server = null
	_port = 0
	if was_running:
		server_stopped.emit()


func is_running() -> bool:
	return _server != null and _server.is_listening()


func get_port() -> int:
	return _port


func get_url() -> String:
	if _port <= 0:
		return ""
	return "http://127.0.0.1:%d%s" % [_port, MCP_PATH]


func get_bearer_token() -> String:
	return _bearer_token


func get_tool_count() -> int:
	return _get_tool_definitions().size()


func _process(_delta: float) -> void:
	if _server == null:
		return
	while _server.is_connection_available():
		var peer: StreamPeerTCP = _server.take_connection()
		if peer != null:
			_clients.append({
				"peer": peer,
				"buf": PackedByteArray(),
				"created_at": Time.get_unix_time_from_system(),
			})

	var idx: int = _clients.size() - 1
	while idx >= 0:
		var entry: Dictionary = _clients[idx]
		var peer: StreamPeerTCP = entry["peer"] as StreamPeerTCP
		peer.poll()
		var status: int = peer.get_status()
		if status == StreamPeerTCP.STATUS_ERROR or status == StreamPeerTCP.STATUS_NONE:
			_clients.remove_at(idx)
			idx -= 1
			continue
		if Time.get_unix_time_from_system() - float(entry["created_at"]) > 30.0:
			peer.disconnect_from_host()
			_clients.remove_at(idx)
			idx -= 1
			continue

		if status == StreamPeerTCP.STATUS_CONNECTED:
			var avail: int = peer.get_available_bytes()
			if avail > 0:
				var res: Array = peer.get_data(avail)
				if res.size() == 2 and int(res[0]) == OK:
					var buf: PackedByteArray = entry["buf"]
					buf.append_array(res[1] as PackedByteArray)
					entry["buf"] = buf

		var parsed_req: Dictionary = _try_parse_http_request(entry["buf"] as PackedByteArray)
		if bool(parsed_req.get("complete", false)):
			_clients.remove_at(idx)
			_handle_http_request(peer, parsed_req)
		idx -= 1


func _try_parse_http_request(buf: PackedByteArray) -> Dictionary:
	if buf.is_empty():
		return {"complete": false}
	var raw_text: String = buf.get_string_from_utf8()
	var sep_idx: int = raw_text.find("\r\n\r\n")
	var sep_len: int = 4
	if sep_idx == -1:
		sep_idx = raw_text.find("\n\n")
		sep_len = 2
	if sep_idx == -1:
		return {"complete": false}

	var head_str: String = raw_text.substr(0, sep_idx)
	var head_bytes_len: int = raw_text.substr(0, sep_idx + sep_len).to_utf8_buffer().size()
	var lines: PackedStringArray = head_str.replace("\r\n", "\n").split("\n")
	if lines.is_empty():
		return {"complete": true, "valid": false}
	var req_parts: PackedStringArray = lines[0].split(" ", false)
	if req_parts.size() < 2:
		return {"complete": true, "valid": false}

	var headers: Dictionary = {}
	for i in range(1, lines.size()):
		var colon: int = lines[i].find(":")
		if colon != -1:
			var k: String = lines[i].substr(0, colon).strip_edges().to_lower()
			var v: String = lines[i].substr(colon + 1).strip_edges()
			headers[k] = v

	var content_length: int = int(headers.get("content-length", "0"))
	var body_bytes_available: int = buf.size() - head_bytes_len
	if body_bytes_available < content_length:
		return {"complete": false}

	var body_text: String = ""
	if content_length > 0:
		body_text = buf.slice(head_bytes_len, head_bytes_len + content_length).get_string_from_utf8()

	return {
		"complete": true,
		"valid": true,
		"method": req_parts[0].to_upper(),
		"path": req_parts[1].split("?")[0],
		"headers": headers,
		"body": body_text,
	}


func _send_http(peer: StreamPeerTCP, status_code: int, reason: String, body: String, content_type: String = "application/json") -> void:
	if peer == null:
		return
	var body_bytes: PackedByteArray = body.to_utf8_buffer()
	var head: String = (
		"HTTP/1.1 %d %s\r\n" % [status_code, reason]
		+ "Content-Type: %s\r\n" % content_type
		+ "Content-Length: %d\r\n" % body_bytes.size()
		+ "Connection: close\r\n\r\n"
	)
	peer.put_data(head.to_utf8_buffer())
	if not body_bytes.is_empty():
		peer.put_data(body_bytes)
	peer.disconnect_from_host()


func _handle_http_request(peer: StreamPeerTCP, req: Dictionary) -> void:
	if not bool(req.get("valid", false)):
		_send_http(peer, 400, "Bad Request", JSON.stringify({"error": "Malformed HTTP request"}))
		return

	var headers: Dictionary = req["headers"]
	var host: String = str(headers.get("host", "")).to_lower()
	var valid_host: bool = (
		host == "127.0.0.1"
		or host.begins_with("127.0.0.1:")
		or host == "localhost"
		or host.begins_with("localhost:")
	)
	if not valid_host:
		_send_http(peer, 403, "Forbidden", JSON.stringify({"error": "Loopback Host header required"}))
		return

	var path: String = str(req.get("path", ""))
	if path != MCP_PATH:
		_send_http(peer, 404, "Not Found", JSON.stringify({"error": "Not found"}))
		return

	var auth_header: String = str(headers.get("authorization", ""))
	if auth_header != "Bearer " + _bearer_token:
		_send_http(peer, 401, "Unauthorized", JSON.stringify({"error": "Invalid or missing bearer token"}))
		return

	var http_method: String = str(req.get("method", ""))
	if http_method == "OPTIONS":
		_send_http(peer, 204, "No Content", "")
		return
	if http_method == "DELETE":
		_send_http(peer, 200, "OK", JSON.stringify({"ok": true}))
		return
	if http_method != "POST":
		_send_http(peer, 405, "Method Not Allowed", JSON.stringify({"error": "Use POST /mcp"}))
		return

	var body_text: String = str(req.get("body", ""))
	var json := JSON.new()
	if json.parse(body_text) != OK or not (json.data is Dictionary):
		_send_http(peer, 400, "Bad Request", JSON.stringify({
			"jsonrpc": "2.0",
			"id": null,
			"error": {"code": -32700, "message": "Parse error"},
		}))
		return

	var msg: Dictionary = json.data
	var has_id: bool = msg.has("id") and msg["id"] != null
	if not has_id:
		# JSON-RPC 2.0 notification (e.g. notifications/initialized)
		_send_http(peer, 202, "Accepted", "")
		return

	var req_id: Variant = msg["id"]
	var rpc_method: String = str(msg.get("method", ""))
	var params: Dictionary = msg.get("params", {}) if msg.get("params", null) is Dictionary else {}

	match rpc_method:
		"initialize":
			var client_proto: String = str(params.get("protocolVersion", PROTOCOL_VERSION))
			_send_http(peer, 200, "OK", JSON.stringify({
				"jsonrpc": "2.0",
				"id": req_id,
				"result": {
					"protocolVersion": client_proto if not client_proto.is_empty() else PROTOCOL_VERSION,
					"capabilities": {
						"tools": {"listChanged": false},
					},
					"serverInfo": {
						"name": "godot-4.8-editor",
						"version": "1.0.0",
					},
				},
			}))
		"ping":
			_send_http(peer, 200, "OK", JSON.stringify({"jsonrpc": "2.0", "id": req_id, "result": {}}))
		"tools/list":
			_send_http(peer, 200, "OK", JSON.stringify({
				"jsonrpc": "2.0",
				"id": req_id,
				"result": {"tools": _get_tool_definitions()},
			}))
		"tools/call":
			var tool_name: String = str(params.get("name", ""))
			var args: Dictionary = params.get("arguments", {}) if params.get("arguments", null) is Dictionary else {}
			_dispatch_tool_call(peer, req_id, tool_name, args)
		_:
			_send_http(peer, 200, "OK", JSON.stringify({
				"jsonrpc": "2.0",
				"id": req_id,
				"error": {"code": -32601, "message": "Method not found: %s" % rpc_method},
			}))


func _get_active_scene_root() -> Node:
	if Engine.is_editor_hint():
		return EditorInterface.get_edited_scene_root()
	return _test_scene_root


func _resolve_node_by_path(node_path_str: String) -> Node:
	var root: Node = _get_active_scene_root()
	if root == null:
		return null
	var clean: String = node_path_str.strip_edges()
	if clean.is_empty() or clean == "." or clean == root.name or clean == "/" + root.name:
		return root
	if clean.begins_with(root.name + "/"):
		clean = clean.substr(root.name.length() + 1)
	elif clean.begins_with("/" + root.name + "/"):
		clean = clean.substr(root.name.length() + 2)
	return root.get_node_or_null(NodePath(clean))


func _send_tool_result(peer: StreamPeerTCP, req_id: Variant, tool_name: String, args: Dictionary, result_dict: Dictionary, is_error: bool = false, extra_content: Array = []) -> void:
	tool_invoked.emit(tool_name, args, not is_error)
	var content: Array = [{
		"type": "text",
		"text": JSON.stringify(result_dict),
	}]
	for block in extra_content:
		content.append(block)
	_send_http(peer, 200, "OK", JSON.stringify({
		"jsonrpc": "2.0",
		"id": req_id,
		"result": {
			"content": content,
			"isError": is_error,
		},
	}))


func _dispatch_tool_call(peer: StreamPeerTCP, req_id: Variant, tool_name: String, args: Dictionary) -> void:
	# Async Google Drive Vault tools respond in their callbacks without blocking Godot.
	if tool_name == "godot_ultra_vault_search":
		if _vault == null or _oauth == null or not _oauth.is_signed_in():
			_send_tool_result(peer, req_id, tool_name, args, {"error": "30 TB Google One Vault is not signed in."}, true)
			return
		var q_text: String = str(args.get("query", ""))
		var f_kind: String = str(args.get("filter_kind", "all"))
		var folder_id: String = str(args.get("folder_id", ""))
		_vault.list_vault_files(folder_id, q_text, f_kind, "", func(files: Array, next_tok: String) -> void:
			_send_tool_result(peer, req_id, tool_name, args, {
				"files": files,
				"next_page_token": next_tok,
			}, false)
		)
		return

	if tool_name == "godot_ultra_vault_pull_asset":
		if _vault == null or _oauth == null or not _oauth.is_signed_in():
			_send_tool_result(peer, req_id, tool_name, args, {"error": "30 TB Google One Vault is not signed in."}, true)
			return
		var file_id: String = str(args.get("file_id", ""))
		var dest_path: String = str(args.get("dest_res_path", ""))
		if file_id.is_empty() or dest_path.is_empty():
			_send_tool_result(peer, req_id, tool_name, args, {"error": "file_id and dest_res_path are required."}, true)
			return
		_vault.download_to_res(file_id, dest_path, func(ok: bool, msg: String) -> void:
			_send_tool_result(peer, req_id, tool_name, args, {"ok": ok, "message": msg, "dest_res_path": dest_path}, not ok)
		)
		return

	var extra_blocks: Array = []
	var outcome: Dictionary = _execute_sync_tool(tool_name, args, extra_blocks)
	var is_err: bool = outcome.has("error")
	_send_tool_result(peer, req_id, tool_name, args, outcome, is_err, extra_blocks)


func _execute_sync_tool(tool_name: String, args: Dictionary, extra_blocks: Array) -> Dictionary:
	match tool_name:
		"godot_get_project_info":
			var root: Node = _get_active_scene_root()
			return {
				"project_name": str(ProjectSettings.get_setting("application/config/name", "")),
				"project_dir": AgySettings.get_project_cwd(),
				"godot_version": Engine.get_version_info(),
				"renderer": str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "")),
				"active_scene": root.scene_file_path if root != null else "",
				"is_editor": Engine.is_editor_hint(),
				"mcp_tool_count": get_tool_count(),
			}
		"godot_get_scene_tree":
			var root: Node = _get_active_scene_root()
			if root == null:
				return {"error": "No active scene is currently open."}
			var max_depth: int = int(args.get("max_depth", 8))
			return {"scene_file": root.scene_file_path, "tree": _serialize_node_tree(root, root, 0, max_depth)}
		"godot_inspect_node":
			var node_path: String = str(args.get("node_path", "."))
			var node: Node = _resolve_node_by_path(node_path)
			if node == null:
				return {"error": "Node not found: %s" % node_path}
			return _inspect_node_properties(node)
		"godot_create_node":
			return _tool_create_node(args)
		"godot_modify_node_properties":
			return _tool_modify_node_properties(args)
		"godot_delete_node":
			return _tool_delete_node(args)
		"godot_attach_or_create_script":
			return _tool_attach_or_create_script(args)
		"godot_open_or_create_scene":
			return _tool_open_or_create_scene(args)
		"godot_save_active_scene":
			if not Engine.is_editor_hint():
				return {"error": "Saving the active editor scene requires running inside the Godot editor."}
			var err: Error = EditorInterface.save_scene()
			return {"ok": err == OK, "error_code": err}
		"godot_get_selection":
			if not Engine.is_editor_hint():
				return {"selected_nodes": []}
			var sel: EditorSelection = EditorInterface.get_selection()
			var root: Node = _get_active_scene_root()
			var paths: Array[String] = []
			if sel != null:
				for n in sel.get_selected_nodes():
					if n is Node:
						paths.append(str(root.get_path_to(n)) if root != null else str(n.name))
			return {"selected_nodes": paths}
		"godot_capture_viewport_screenshot":
			return _tool_capture_viewport(args, extra_blocks)
		"godot_control_play_mode":
			return _tool_control_play_mode(args)
		"godot_filesystem_rescan":
			if Engine.is_editor_hint():
				var fs: EditorFileSystem = EditorInterface.get_resource_filesystem()
				if fs != null:
					fs.scan()
			return {"ok": true}
		"godot_ultra_vault_status":
			var signed_in: bool = _oauth != null and _oauth.is_signed_in()
			var manifest: Dictionary = AgyGDriveVault.load_vault_manifest()
			return {
				"signed_in": signed_in,
				"user": _oauth.get_user_info() if signed_in else {},
				"quota": _vault.get_last_quota() if _vault != null else {},
				"folders": _vault.get_cached_folders() if _vault != null else {},
				"manifest_entry_count": (manifest.get("entries", []) as Array).size(),
			}
		_:
			return {"error": "Unknown tool: %s" % tool_name}


func _serialize_node_tree(node: Node, root: Node, depth: int, max_depth: int) -> Dictionary:
	var rel_path: String = "." if node == root else str(root.get_path_to(node))
	var out: Dictionary = {
		"name": str(node.name),
		"type": node.get_class(),
		"path": rel_path,
		"script": node.get_script().resource_path if node.get_script() is Script else "",
	}
	if depth < max_depth:
		var children: Array = []
		for child in node.get_children():
			children.append(_serialize_node_tree(child, root, depth + 1, max_depth))
		out["children"] = children
	return out


func _inspect_node_properties(node: Node) -> Dictionary:
	var props: Dictionary = {}
	for info in node.get_property_list():
		var usage: int = int(info.get("usage", 0))
		if (usage & PROPERTY_USAGE_EDITOR) == 0:
			continue
		var pname: String = str(info.get("name", ""))
		if pname.is_empty():
			continue
		var val: Variant = node.get(pname)
		props[pname] = _variant_to_json_safe(val)
	return {
		"name": str(node.name),
		"type": node.get_class(),
		"properties": props,
	}


func _variant_to_json_safe(val: Variant) -> Variant:
	match typeof(val):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING:
			return val
		TYPE_VECTOR2:
			var v: Vector2 = val
			return {"x": v.x, "y": v.y}
		TYPE_VECTOR3:
			var v: Vector3 = val
			return {"x": v.x, "y": v.y, "z": v.z}
		TYPE_COLOR:
			var c: Color = val
			return {"r": c.r, "g": c.g, "b": c.b, "a": c.a}
		TYPE_NODE_PATH, TYPE_STRING_NAME:
			return str(val)
		TYPE_OBJECT:
			if val is Resource:
				return (val as Resource).resource_path
			return str(val)
		_:
			return str(val)


func _json_to_variant_for_property(node: Object, prop_name: String, raw_val: Variant) -> Variant:
	var current: Variant = node.get(prop_name)
	var target_type: int = typeof(current)
	if raw_val is Dictionary:
		var d: Dictionary = raw_val
		if target_type == TYPE_VECTOR2:
			return Vector2(float(d.get("x", 0.0)), float(d.get("y", 0.0)))
		if target_type == TYPE_VECTOR2I:
			return Vector2i(int(d.get("x", 0)), int(d.get("y", 0)))
		if target_type == TYPE_VECTOR3:
			return Vector3(float(d.get("x", 0.0)), float(d.get("y", 0.0)), float(d.get("z", 0.0)))
		if target_type == TYPE_VECTOR3I:
			return Vector3i(int(d.get("x", 0)), int(d.get("y", 0)), int(d.get("z", 0)))
		if target_type == TYPE_COLOR:
			return Color(float(d.get("r", 1.0)), float(d.get("g", 1.0)), float(d.get("b", 1.0)), float(d.get("a", 1.0)))
	if target_type == TYPE_NODE_PATH and raw_val is String:
		return NodePath(raw_val)
	if target_type == TYPE_STRING_NAME and raw_val is String:
		return StringName(raw_val)
	if target_type == TYPE_COLOR and raw_val is String:
		return Color.from_string(raw_val, Color.WHITE)
	return raw_val


func _tool_create_node(args: Dictionary) -> Dictionary:
	var root: Node = _get_active_scene_root()
	if root == null:
		return {"error": "No active scene is open."}
	var parent_path: String = str(args.get("parent_path", "."))
	var parent: Node = _resolve_node_by_path(parent_path)
	if parent == null:
		return {"error": "Parent node not found: %s" % parent_path}
	var node_type: String = str(args.get("node_type", "")).strip_edges()
	var node_name: String = str(args.get("node_name", node_type)).strip_edges()
	if node_type.is_empty() or not ClassDB.class_exists(node_type):
		return {"error": "Unknown Godot class: %s" % node_type}
	if not ClassDB.can_instantiate(node_type) or not ClassDB.is_parent_class(node_type, "Node"):
		return {"error": "Class is not an instantiable Node: %s" % node_type}

	var instance: Node = ClassDB.instantiate(node_type) as Node
	if instance == null:
		return {"error": "Failed to instantiate %s" % node_type}
	instance.name = node_name

	if args.has("properties") and args["properties"] is Dictionary:
		var props: Dictionary = args["properties"]
		for k in props.keys():
			var pname: String = str(k)
			instance.set(pname, _json_to_variant_for_property(instance, pname, props[k]))

	if _undo_redo != null and Engine.is_editor_hint():
		_undo_redo.create_action("Antigravity: Create %s" % node_name)
		_undo_redo.add_do_method(parent, "add_child", instance, true)
		_undo_redo.add_do_property(instance, "owner", root)
		_undo_redo.add_do_reference(instance)
		_undo_redo.add_undo_method(parent, "remove_child", instance)
		_undo_redo.commit_action()
	else:
		parent.add_child(instance, true)
		instance.owner = root

	return {
		"ok": true,
		"node_path": str(root.get_path_to(instance)),
		"node_name": str(instance.name),
		"node_type": instance.get_class(),
	}


func _tool_modify_node_properties(args: Dictionary) -> Dictionary:
	var node_path: String = str(args.get("node_path", "."))
	var node: Node = _resolve_node_by_path(node_path)
	if node == null:
		return {"error": "Node not found: %s" % node_path}
	var props: Variant = args.get("properties", {})
	if not (props is Dictionary) or (props as Dictionary).is_empty():
		return {"error": "properties dictionary is required."}

	var prop_dict: Dictionary = props
	var applied: Array[String] = []
	if _undo_redo != null and Engine.is_editor_hint():
		_undo_redo.create_action("Antigravity: Modify %s" % node.name)
		for k in prop_dict.keys():
			var pname: String = str(k)
			var old_val: Variant = node.get(pname)
			var new_val: Variant = _json_to_variant_for_property(node, pname, prop_dict[k])
			_undo_redo.add_do_property(node, pname, new_val)
			_undo_redo.add_undo_property(node, pname, old_val)
			applied.append(pname)
		_undo_redo.commit_action()
	else:
		for k in prop_dict.keys():
			var pname: String = str(k)
			var new_val: Variant = _json_to_variant_for_property(node, pname, prop_dict[k])
			node.set(pname, new_val)
			applied.append(pname)

	return {"ok": true, "node_path": node_path, "applied_properties": applied}


func _tool_delete_node(args: Dictionary) -> Dictionary:
	var root: Node = _get_active_scene_root()
	if root == null:
		return {"error": "No active scene is open."}
	var node_path: String = str(args.get("node_path", ""))
	var node: Node = _resolve_node_by_path(node_path)
	if node == null:
		return {"error": "Node not found: %s" % node_path}
	if node == root:
		return {"error": "Cannot delete the active scene root node."}
	var parent: Node = node.get_parent()
	if parent == null:
		return {"error": "Node has no parent."}

	if _undo_redo != null and Engine.is_editor_hint():
		_undo_redo.create_action("Antigravity: Delete %s" % node.name)
		_undo_redo.add_do_method(parent, "remove_child", node)
		_undo_redo.add_undo_method(parent, "add_child", node)
		_undo_redo.add_undo_property(node, "owner", root)
		_undo_redo.add_undo_reference(node)
		_undo_redo.commit_action()
	else:
		parent.remove_child(node)
		node.queue_free()

	return {"ok": true, "deleted_path": node_path}


func _tool_attach_or_create_script(args: Dictionary) -> Dictionary:
	var node_path: String = str(args.get("node_path", "."))
	var script_res_path: String = str(args.get("script_path", "")).strip_edges()
	var source_code: String = str(args.get("source_code", ""))
	if script_res_path.is_empty():
		return {"error": "script_path is required."}
	if not script_res_path.begins_with("res://"):
		script_res_path = "res://" + script_res_path.trim_prefix("/")

	var node: Node = _resolve_node_by_path(node_path)
	if node == null:
		return {"error": "Node not found: %s" % node_path}

	if not source_code.is_empty():
		var abs_path: String = ProjectSettings.globalize_path(script_res_path)
		DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
		var f: FileAccess = FileAccess.open(abs_path, FileAccess.WRITE)
		if f == null:
			return {"error": "Failed to write script file: %s" % script_res_path}
		f.store_string(source_code)
		f.close()
		if Engine.is_editor_hint():
			var fs: EditorFileSystem = EditorInterface.get_resource_filesystem()
			if fs != null:
				fs.update_file(script_res_path)

	var script_obj: Script = ResourceLoader.load(script_res_path, "Script", ResourceLoader.CACHE_MODE_REPLACE) as Script
	if script_obj == null:
		return {"error": "Failed to load script: %s" % script_res_path}

	if _undo_redo != null and Engine.is_editor_hint():
		_undo_redo.create_action("Antigravity: Attach %s" % script_res_path.get_file())
		_undo_redo.add_do_property(node, "script", script_obj)
		_undo_redo.add_undo_property(node, "script", node.get_script())
		_undo_redo.commit_action()
	else:
		node.set_script(script_obj)

	return {"ok": true, "node_path": node_path, "script_path": script_res_path}


func _tool_open_or_create_scene(args: Dictionary) -> Dictionary:
	var scene_path: String = str(args.get("scene_path", "")).strip_edges()
	var root_type: String = str(args.get("root_type", "Node3D")).strip_edges()
	var create_if_missing: bool = bool(args.get("create_if_missing", false))
	if scene_path.is_empty():
		return {"error": "scene_path is required."}
	if not scene_path.begins_with("res://"):
		scene_path = "res://" + scene_path.trim_prefix("/")

	if not FileAccess.file_exists(ProjectSettings.globalize_path(scene_path)):
		if not create_if_missing:
			return {"error": "Scene file does not exist: %s" % scene_path}
		if not ClassDB.class_exists(root_type) or not ClassDB.is_parent_class(root_type, "Node"):
			return {"error": "Invalid root_type: %s" % root_type}
		var new_root: Node = ClassDB.instantiate(root_type) as Node
		new_root.name = scene_path.get_file().get_basename()
		var packed := PackedScene.new()
		var pack_err: Error = packed.pack(new_root)
		new_root.queue_free()
		if pack_err != OK:
			return {"error": "Failed to pack new scene: %d" % pack_err}
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(scene_path).get_base_dir())
		var save_err: Error = ResourceSaver.save(packed, scene_path)
		if save_err != OK:
			return {"error": "Failed to save new scene: %d" % save_err}

	if Engine.is_editor_hint():
		EditorInterface.open_scene_from_path(scene_path)
	return {"ok": true, "scene_path": scene_path}


func _tool_capture_viewport(args: Dictionary, extra_blocks: Array) -> Dictionary:
	if not Engine.is_editor_hint():
		return {"error": "Viewport capture requires running inside the Godot 4.8 editor."}
	var dimension: String = str(args.get("dimension", "3d")).to_lower()
	var max_width: int = int(args.get("max_width", 1024))
	var vp: SubViewport = (
		EditorInterface.get_editor_viewport_2d()
		if dimension == "2d"
		else EditorInterface.get_editor_viewport_3d(0)
	)
	if vp == null or vp.get_texture() == null:
		return {"error": "Editor viewport texture unavailable."}
	var img: Image = vp.get_texture().get_image()
	if img == null or img.is_empty():
		return {"error": "Captured image was empty."}
	if max_width > 0 and img.get_width() > max_width:
		var scale_ratio: float = float(max_width) / float(img.get_width())
		img.resize(max_width, max(1, int(img.get_height() * scale_ratio)), Image.INTERPOLATE_BILINEAR)
	var png_bytes: PackedByteArray = img.save_png_to_buffer()
	var b64: String = Marshalls.raw_to_base64(png_bytes)
	extra_blocks.append({
		"type": "image",
		"mimeType": "image/png",
		"data": b64,
	})
	return {
		"ok": true,
		"dimension": dimension,
		"width": img.get_width(),
		"height": img.get_height(),
		"bytes": png_bytes.size(),
	}


func _tool_control_play_mode(args: Dictionary) -> Dictionary:
	if not Engine.is_editor_hint():
		return {"error": "Play mode control requires running inside the Godot 4.8 editor."}
	var action: String = str(args.get("action", "status")).to_lower()
	match action:
		"play_main":
			EditorInterface.play_main_scene()
		"play_current":
			EditorInterface.play_current_scene()
		"play_custom":
			var scene_path: String = str(args.get("scene_path", ""))
			if scene_path.is_empty():
				return {"error": "scene_path is required for play_custom."}
			EditorInterface.play_custom_scene(scene_path)
		"stop":
			EditorInterface.stop_playing_scene()
		"status":
			pass
		_:
			return {"error": "Unknown action: %s" % action}
	return {"ok": true, "is_playing": EditorInterface.is_playing_scene()}


func _get_tool_definitions() -> Array:
	return [
		{
			"name": "godot_get_project_info",
			"description": "Return Godot 4.8 project metadata, renderer, active scene path, and engine version.",
			"inputSchema": {"type": "object", "properties": {}},
		},
		{
			"name": "godot_get_scene_tree",
			"description": "Return the hierarchical node tree of the currently edited Godot scene.",
			"inputSchema": {
				"type": "object",
				"properties": {"max_depth": {"type": "integer", "description": "Maximum tree depth (default 8)."}},
			},
		},
		{
			"name": "godot_inspect_node",
			"description": "Inspect editor-visible properties of a node in the active Godot scene.",
			"inputSchema": {
				"type": "object",
				"properties": {"node_path": {"type": "string", "description": "Path relative to scene root ('.' for root)."}},
				"required": ["node_path"],
			},
		},
		{
			"name": "godot_create_node",
			"description": "Create any Godot 4.8 node (including Trail3D, CharacterBody3D, Node2D, Control) with Undo/Redo support.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"parent_path": {"type": "string", "description": "Parent node path relative to root (default '.')."},
					"node_type": {"type": "string", "description": "Godot class name (e.g. Trail3D, MeshInstance3D, Label)."},
					"node_name": {"type": "string", "description": "Optional node name."},
					"properties": {"type": "object", "description": "Optional initial property values."},
				},
				"required": ["node_type"],
			},
		},
		{
			"name": "godot_modify_node_properties",
			"description": "Modify properties on an existing node with Undo/Redo support. Supports Vector2/Vector3/Color dicts.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"node_path": {"type": "string"},
					"properties": {"type": "object"},
				},
				"required": ["node_path", "properties"],
			},
		},
		{
			"name": "godot_delete_node",
			"description": "Remove a non-root node from the active scene with Undo/Redo support.",
			"inputSchema": {
				"type": "object",
				"properties": {"node_path": {"type": "string"}},
				"required": ["node_path"],
			},
		},
		{
			"name": "godot_attach_or_create_script",
			"description": "Write optional GDScript source to res:// and attach the script to a node with Undo/Redo.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"node_path": {"type": "string"},
					"script_path": {"type": "string", "description": "Target res:// path for the .gd script."},
					"source_code": {"type": "string", "description": "Optional GDScript source to write before attaching."},
				},
				"required": ["node_path", "script_path"],
			},
		},
		{
			"name": "godot_open_or_create_scene",
			"description": "Open a scene in the Godot 4.8 editor, optionally creating it if missing.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"scene_path": {"type": "string"},
					"root_type": {"type": "string", "description": "Root Node class if creating (default Node3D)."},
					"create_if_missing": {"type": "boolean"},
				},
				"required": ["scene_path"],
			},
		},
		{
			"name": "godot_save_active_scene",
			"description": "Save the currently active scene in the Godot 4.8 editor.",
			"inputSchema": {"type": "object", "properties": {}},
		},
		{
			"name": "godot_get_selection",
			"description": "Return paths of nodes currently selected in the Godot Scene dock.",
			"inputSchema": {"type": "object", "properties": {}},
		},
		{
			"name": "godot_capture_viewport_screenshot",
			"description": "Capture the live 2D or 3D Godot editor viewport as a PNG image for multimodal vision analysis.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"dimension": {"type": "string", "enum": ["2d", "3d"]},
					"max_width": {"type": "integer", "description": "Maximum image width in pixels (default 1024)."},
				},
			},
		},
		{
			"name": "godot_control_play_mode",
			"description": "Play main/current/custom scene, stop playback, or query play state in the Godot editor.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"action": {"type": "string", "enum": ["play_main", "play_current", "play_custom", "stop", "status"]},
					"scene_path": {"type": "string"},
				},
				"required": ["action"],
			},
		},
		{
			"name": "godot_filesystem_rescan",
			"description": "Trigger EditorFileSystem.scan() so newly generated assets and scripts import immediately.",
			"inputSchema": {"type": "object", "properties": {}},
		},
		{
			"name": "godot_ultra_vault_status",
			"description": "Return 30 TB Google AI Ultra (Google One) sign-in status, cached storage quota, vault folders, and manifest count.",
			"inputSchema": {"type": "object", "properties": {}},
		},
		{
			"name": "godot_ultra_vault_search",
			"description": "Search files inside the user's connected 30 TB Google One Drive Vault.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"query": {"type": "string", "description": "Substring to match in filename."},
					"filter_kind": {"type": "string", "enum": ["all", "3d", "textures", "audio", "archives"]},
					"folder_id": {"type": "string", "description": "Optional Drive folder ID."},
				},
			},
		},
		{
			"name": "godot_ultra_vault_pull_asset",
			"description": "Stream a large asset from the 30 TB Google One Drive Vault directly into res:// and rescan.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"file_id": {"type": "string", "description": "Google Drive file ID."},
					"dest_res_path": {"type": "string", "description": "Destination path inside res://."},
				},
				"required": ["file_id", "dest_res_path"],
			},
		},
	]
