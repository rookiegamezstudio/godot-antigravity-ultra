@tool
class_name AgyAcpClient
extends Node

# Non-blocking Agent Client Protocol (ACP) v1 JSON-RPC 2.0 client over stdio.
# Drives the unmodified `agy acp` subprocess via OS.execute_with_pipe().

signal connected(agent_info: Dictionary, agent_capabilities: Dictionary, auth_methods: Array)
signal disconnected(exit_reason: String)
signal protocol_error(code: int, message: String, method: String)
signal stderr_received(text: String)

signal auth_required(auth_methods: Array)
signal auth_status_changed(state: String, accounts: Array)
signal auth_completed(method_id: String)
signal logged_out()

signal session_created(session_id: String, config_options: Array, modes: Dictionary)
signal session_loaded(session_id: String, config_options: Array, modes: Dictionary)
signal session_resumed(session_id: String, config_options: Array, modes: Dictionary)
signal session_forked(session_id: String, config_options: Array, modes: Dictionary)
signal session_list_received(sessions: Array)
signal session_closed(session_id: String)

signal turn_started(session_id: String)
signal turn_finished(session_id: String, stop_reason: String)
signal message_chunk(session_id: String, text: String)
signal thought_chunk(session_id: String, text: String)
signal user_message_chunk(session_id: String, text: String)
signal tool_call_received(session_id: String, tool_call: Dictionary)
signal tool_call_updated(session_id: String, update: Dictionary)
signal plan_updated(session_id: String, entries: Array)
signal config_options_updated(session_id: String, config_options: Array)
signal mode_updated(session_id: String, mode_id: String)
signal usage_updated(session_id: String, usage: Dictionary)
signal available_commands_updated(session_id: String, commands: Array)
signal session_info_updated(session_id: String, info: Dictionary)
signal permission_requested(request_id: Variant, session_id: String, tool_call: Dictionary, options: Array)

const ACP_PROTOCOL_VERSION := 1
const ERROR_AUTH_REQUIRED := -32000
const ERROR_SESSION_NOT_FOUND := -32002

var _pid: int = -1
var _stdio: FileAccess = null
var _stderr: FileAccess = null
var _executable_path: String = ""
var _base_args: PackedStringArray = PackedStringArray()

var _stdout_buffer: PackedByteArray = PackedByteArray()
var _stderr_buffer: PackedByteArray = PackedByteArray()

var _next_request_id: int = 1
var _pending_requests: Dictionary = {}
var _pending_permissions: Dictionary = {}

var _is_initialized: bool = false
var _agent_info: Dictionary = {}
var _agent_capabilities: Dictionary = {}
var _auth_methods: Array = []
var _auth_state: String = "unknown"
var _auth_accounts: Array = []

var _active_session_id: String = ""
var _config_options: Array = []
var _modes_state: Dictionary = {}
var _is_turn_active: bool = false

var _mcp_url: String = ""
var _mcp_token: String = ""
var _mcp_server_name: String = "godot-4.8-editor"
var _cwd: String = ""


func _ready() -> void:
	set_process(true)


func _exit_tree() -> void:
	stop()


func set_mcp_server(url: String, bearer_token: String, server_name: String = "godot-4.8-editor") -> void:
	_mcp_url = url
	_mcp_token = bearer_token
	_mcp_server_name = server_name


func set_cwd(abs_cwd: String) -> void:
	_cwd = abs_cwd


func is_running() -> bool:
	return _pid > 0 and OS.is_process_running(_pid)


func is_initialized() -> bool:
	return _is_initialized and is_running()


func get_active_session_id() -> String:
	return _active_session_id


func get_auth_state() -> String:
	return _auth_state


func get_auth_accounts() -> Array:
	return _auth_accounts.duplicate(true)


func get_auth_methods() -> Array:
	return _auth_methods.duplicate(true)


func get_agent_capabilities() -> Dictionary:
	return _agent_capabilities.duplicate(true)


func get_agent_info() -> Dictionary:
	return _agent_info.duplicate(true)


func get_config_options() -> Array:
	return _config_options.duplicate(true)


func get_modes_state() -> Dictionary:
	return _modes_state.duplicate(true)


func is_turn_active() -> bool:
	return _is_turn_active


func get_executable_path() -> String:
	return _executable_path


func start(settings: AgySettings) -> Error:
	var exe: String = settings.get_agy_executable()
	if exe.is_empty():
		return ERR_FILE_NOT_FOUND
	var args := PackedStringArray(["acp", "--process-per-session"])
	if bool(settings.get_value(AgySettings.KEY_SANDBOX_ENABLED, false)):
		args.append("--sandbox")
	var extra_raw: String = str(settings.get_value(AgySettings.KEY_AGY_EXTRA_ARGS, "")).strip_edges()
	if not extra_raw.is_empty():
		for token in extra_raw.split(" ", false):
			args.append(token)
	if _cwd.is_empty():
		_cwd = AgySettings.get_project_cwd()
	return start_custom(exe, args)


func start_custom(exe_path: String, args: PackedStringArray) -> Error:
	stop()
	if exe_path.is_empty():
		return ERR_INVALID_PARAMETER
	if _cwd.is_empty():
		_cwd = AgySettings.get_project_cwd()

	var info: Dictionary = OS.execute_with_pipe(exe_path, args, false)
	if info.is_empty():
		return ERR_CANT_CREATE

	_executable_path = exe_path
	_base_args = args.duplicate()
	_stdio = info.get("stdio", null) as FileAccess
	_stderr = info.get("stderr", null) as FileAccess
	_pid = int(info.get("pid", -1))
	_stdout_buffer = PackedByteArray()
	_stderr_buffer = PackedByteArray()
	_pending_requests.clear()
	_pending_permissions.clear()
	_is_initialized = false
	_is_turn_active = false
	_active_session_id = ""
	_auth_state = "unknown"
	_auth_accounts.clear()

	if _stdio == null or _pid <= 0:
		stop()
		return ERR_CANT_CREATE

	_send_initialize()
	return OK


func stop() -> void:
	var had_pid: bool = _pid > 0
	var old_pid: int = _pid
	_pid = -1
	_is_initialized = false
	_is_turn_active = false

	# Cancel any open permission requests before tearing down references.
	for req_id in _pending_permissions.keys():
		if _stdio != null and _stdio.is_open():
			_write_json_line({
				"jsonrpc": "2.0",
				"id": req_id,
				"result": {"outcome": {"outcome": "cancelled"}},
			})
	_pending_permissions.clear()
	_pending_requests.clear()

	if _stdio != null:
		if _stdio.is_open():
			_stdio.close()
		_stdio = null
	if _stderr != null:
		if _stderr.is_open():
			_stderr.close()
		_stderr = null

	if old_pid > 0 and OS.is_process_running(old_pid):
		OS.kill(old_pid)

	_stdout_buffer = PackedByteArray()
	_stderr_buffer = PackedByteArray()

	if had_pid:
		disconnected.emit("stopped")


func _process(_delta: float) -> void:
	if _pid <= 0:
		return
	# Critical guard: never invoke get_length() on dead pipe handles (prevents Windows PeekNamedPipe errors).
	if not OS.is_process_running(_pid):
		_pid = -1
		_is_initialized = false
		_is_turn_active = false
		_pending_requests.clear()
		_pending_permissions.clear()
		if _stdio != null:
			if _stdio.is_open():
				_stdio.close()
			_stdio = null
		if _stderr != null:
			if _stderr.is_open():
				_stderr.close()
			_stderr = null
		disconnected.emit("process_exited")
		return

	_poll_stdio_pipe()
	_poll_stderr_pipe()


func _poll_stdio_pipe() -> void:
	if _stdio == null or not _stdio.is_open():
		return
	var avail: int = _stdio.get_length()
	if avail <= 0:
		return
	var chunk: PackedByteArray = _stdio.get_buffer(avail)
	if chunk.is_empty():
		return
	_stdout_buffer.append_array(chunk)

	while true:
		var nl_idx: int = _stdout_buffer.find(10)
		if nl_idx == -1:
			break
		var line_bytes: PackedByteArray = _stdout_buffer.slice(0, nl_idx)
		_stdout_buffer = _stdout_buffer.slice(nl_idx + 1)
		if line_bytes.size() > 0 and line_bytes[line_bytes.size() - 1] == 13:
			line_bytes = line_bytes.slice(0, line_bytes.size() - 1)
		if line_bytes.is_empty():
			continue
		var line_text: String = line_bytes.get_string_from_utf8()
		_handle_incoming_line(line_text)


func _poll_stderr_pipe() -> void:
	if _stderr == null or not _stderr.is_open():
		return
	var avail: int = _stderr.get_length()
	if avail <= 0:
		return
	var chunk: PackedByteArray = _stderr.get_buffer(avail)
	if chunk.is_empty():
		return
	_stderr_buffer.append_array(chunk)
	var text: String = _stderr_buffer.get_string_from_utf8()
	_stderr_buffer = PackedByteArray()
	if not text.is_empty():
		stderr_received.emit(text)


func _send_request(method: String, params: Dictionary, tag: String = "") -> int:
	if not is_running() or _stdio == null:
		protocol_error.emit(-32099, "Antigravity ACP process is not running.", method)
		return -1
	var req_id: int = _next_request_id
	_next_request_id += 1
	_pending_requests[req_id] = {
		"method": method,
		"tag": tag,
	}
	var payload := {
		"jsonrpc": "2.0",
		"id": req_id,
		"method": method,
		"params": params,
	}
	if not _write_json_line(payload):
		_pending_requests.erase(req_id)
		protocol_error.emit(-32098, "Failed writing JSON-RPC message to stdin pipe.", method)
		return -1
	return req_id


func _send_notification(method: String, params: Dictionary) -> bool:
	if not is_running() or _stdio == null:
		return false
	return _write_json_line({
		"jsonrpc": "2.0",
		"method": method,
		"params": params,
	})


func _write_json_line(payload: Dictionary) -> bool:
	if _stdio == null or not _stdio.is_open():
		return false
	var line: String = JSON.stringify(payload) + "\n"
	return _stdio.store_buffer(line.to_utf8_buffer())


func _send_initialize() -> void:
	_send_request("initialize", {
		"protocolVersion": ACP_PROTOCOL_VERSION,
		"clientCapabilities": {
			"auth": {
				"terminal": true,
			},
			"fs": {
				"readTextFile": false,
				"writeTextFile": false,
			},
			"terminal": false,
			"plan": {},
			"session": {
				"configOptions": {
					"boolean": {},
				},
				"notices": {},
			},
		},
		"clientInfo": {
			"name": "godot-antigravity-ultra",
			"title": "Antigravity Ultra for Godot 4.8",
			"version": "1.0.0",
		},
	})


func query_auth_status() -> int:
	var auth_caps: Variant = _agent_capabilities.get("auth", null)
	if not (auth_caps is Dictionary):
		return -1
	if (auth_caps as Dictionary).get("status", null) == null:
		return -1
	return _send_request("auth/status", {})


func authenticate(method_id: String = "oauth-personal", meta: Dictionary = {}) -> int:
	# Guard: never send JSON-RPC authenticate for terminal auth methods.
	for item in _auth_methods:
		if item is Dictionary and str(item.get("id", "")) == method_id:
			if str(item.get("type", "agent")) == "terminal":
				protocol_error.emit(-32602, "Method '%s' requires terminal login; use launch_terminal_login()." % method_id, "authenticate")
				return -1
	var params := {"methodId": method_id}
	if not meta.is_empty():
		params["_meta"] = meta
	return _send_request("authenticate", params, method_id)


func launch_terminal_login(extra_args: PackedStringArray = PackedStringArray()) -> int:
	var exe: String = _executable_path
	if exe.is_empty():
		exe = AgySettings.discover_agy_executable()
	if exe.is_empty():
		protocol_error.emit(-32097, "Could not locate agy executable for terminal login.", "terminal-login")
		return -1

	var login_args := PackedStringArray(["acp", "--login"])
	if not extra_args.is_empty():
		login_args = extra_args

	var os_name: String = OS.get_name()
	if os_name == "Windows":
		var cmd_parts := PackedStringArray(["/c", "start", "Antigravity Login", exe])
		cmd_parts.append_array(login_args)
		return OS.create_process("cmd.exe", cmd_parts)
	elif os_name == "macOS":
		var cmd_line: String = _shell_join(exe, login_args)
		return OS.create_process("osascript", PackedStringArray([
			"-e",
			"tell application \"Terminal\" to do script \"%s\"" % cmd_line.replace("\"", "\\\""),
		]))
	else:
		var cmd_line: String = _shell_join(exe, login_args) + "; read -p 'Press Enter to close...' _"
		var terminals := [
			["x-terminal-emulator", "-e", "bash", "-lc", cmd_line],
			["gnome-terminal", "--", "bash", "-lc", cmd_line],
			["konsole", "-e", "bash", "-lc", cmd_line],
			["xterm", "-e", "bash", "-lc", cmd_line],
		]
		for spec in terminals:
			var term_bin: String = spec[0]
			var check_out: Array = []
			if OS.execute("which", PackedStringArray([term_bin]), check_out, false) == 0:
				var launch_args := PackedStringArray()
				for i in range(1, spec.size()):
					launch_args.append(spec[i])
				return OS.create_process(term_bin, launch_args)
		return OS.create_process(exe, login_args)


func _shell_join(exe: String, args: PackedStringArray) -> String:
	var parts := PackedStringArray(["'" + exe.replace("'", "'\\''") + "'"])
	for arg in args:
		parts.append("'" + arg.replace("'", "'\\''") + "'")
	return " ".join(parts)


func logout() -> int:
	var auth_caps: Variant = _agent_capabilities.get("auth", null)
	if not (auth_caps is Dictionary):
		return -1
	if (auth_caps as Dictionary).get("logout", null) == null:
		return -1
	return _send_request("logout", {})


func _build_mcp_servers_payload() -> Array:
	var servers: Array = []
	if _mcp_url.is_empty():
		return servers
	var mcp_caps: Variant = _agent_capabilities.get("mcpCapabilities", null)
	if not (mcp_caps is Dictionary) or not bool((mcp_caps as Dictionary).get("http", false)):
		return servers
	var headers: Array = []
	if not _mcp_token.is_empty():
		headers.append({
			"name": "Authorization",
			"value": "Bearer " + _mcp_token,
		})
	servers.append({
		"type": "http",
		"name": _mcp_server_name,
		"url": _mcp_url,
		"headers": headers,
	})
	return servers


func new_session(initial_config_options: Array = []) -> int:
	var params := {
		"cwd": _cwd if not _cwd.is_empty() else AgySettings.get_project_cwd(),
		"mcpServers": _build_mcp_servers_payload(),
	}
	var session_caps: Variant = _agent_capabilities.get("sessionCapabilities", null)
	if not initial_config_options.is_empty() and session_caps is Dictionary and (session_caps as Dictionary).has("options"):
		params["configOptions"] = initial_config_options
	return _send_request("session/new", params)


func load_session(session_id: String) -> int:
	if not bool(_agent_capabilities.get("loadSession", false)):
		protocol_error.emit(-32601, "Agent does not advertise loadSession capability.", "session/load")
		return -1
	return _send_request("session/load", {
		"sessionId": session_id,
		"cwd": _cwd if not _cwd.is_empty() else AgySettings.get_project_cwd(),
		"mcpServers": _build_mcp_servers_payload(),
	}, session_id)


func resume_session(session_id: String) -> int:
	var session_caps: Variant = _agent_capabilities.get("sessionCapabilities", null)
	if not (session_caps is Dictionary) or (session_caps as Dictionary).get("resume", null) == null:
		return load_session(session_id)
	return _send_request("session/resume", {
		"sessionId": session_id,
		"cwd": _cwd if not _cwd.is_empty() else AgySettings.get_project_cwd(),
		"mcpServers": _build_mcp_servers_payload(),
	}, session_id)


func fork_session(session_id: String = "") -> int:
	var target_id: String = session_id if not session_id.is_empty() else _active_session_id
	if target_id.is_empty():
		return -1
	return _send_request("session/fork", {
		"sessionId": target_id,
		"cwd": _cwd if not _cwd.is_empty() else AgySettings.get_project_cwd(),
		"mcpServers": _build_mcp_servers_payload(),
	}, target_id)


func list_sessions() -> int:
	return _send_request("session/list", {
		"cwd": _cwd if not _cwd.is_empty() else AgySettings.get_project_cwd(),
	})


func close_session(session_id: String = "") -> int:
	var target_id: String = session_id if not session_id.is_empty() else _active_session_id
	if target_id.is_empty():
		return -1
	var session_caps: Variant = _agent_capabilities.get("sessionCapabilities", null)
	if not (session_caps is Dictionary) or (session_caps as Dictionary).get("close", null) == null:
		if target_id == _active_session_id:
			_active_session_id = ""
		session_closed.emit(target_id)
		return 0
	return _send_request("session/close", {"sessionId": target_id}, target_id)


func send_prompt(text: String, attachments: Array = [], session_id: String = "") -> int:
	var target_id: String = session_id if not session_id.is_empty() else _active_session_id
	if target_id.is_empty():
		protocol_error.emit(-32002, "No active session. Start or create a session first.", "session/prompt")
		return -1

	var blocks: Array = []
	if not text.is_empty():
		blocks.append({
			"type": "text",
			"text": text,
		})
	for att in attachments:
		if not (att is Dictionary):
			continue
		var kind: String = str(att.get("type", ""))
		if kind == "image":
			blocks.append({
				"type": "image",
				"mimeType": str(att.get("mimeType", "image/png")),
				"data": str(att.get("data", "")),
			})
		elif kind == "resource_link":
			var link := {
				"type": "resource_link",
				"name": str(att.get("name", "resource")),
				"uri": str(att.get("uri", "")),
			}
			if att.has("mimeType"):
				link["mimeType"] = str(att["mimeType"])
			blocks.append(link)
		elif kind == "text":
			blocks.append({
				"type": "text",
				"text": str(att.get("text", "")),
			})
		elif kind == "resource" and att.has("resource"):
			blocks.append({
				"type": "resource",
				"resource": att["resource"],
			})

	if blocks.is_empty():
		return -1

	_is_turn_active = true
	turn_started.emit(target_id)
	return _send_request("session/prompt", {
		"sessionId": target_id,
		"prompt": blocks,
	}, target_id)


func set_config_option(config_id: String, value: Variant, session_id: String = "") -> int:
	var target_id: String = session_id if not session_id.is_empty() else _active_session_id
	if target_id.is_empty():
		return -1
	# Fallback to legacy session/set_mode when the server omitted configOptions.
	if config_id == "mode" and _config_options.is_empty() and not _modes_state.is_empty():
		return _send_request("session/set_mode", {
			"sessionId": target_id,
			"modeId": str(value),
		}, target_id)
	var params := {
		"sessionId": target_id,
		"configId": config_id,
		"value": value,
	}
	if value is bool:
		params["type"] = "boolean"
	return _send_request("session/set_config_option", params, target_id)


func cancel_turn(session_id: String = "") -> void:
	var target_id: String = session_id if not session_id.is_empty() else _active_session_id
	if not target_id.is_empty():
		_send_notification("session/cancel", {"sessionId": target_id})
	# ACP v1: cancel any pending permission requests immediately.
	var to_cancel: Array = _pending_permissions.keys().duplicate()
	for req_id in to_cancel:
		var perm_sid: String = str(_pending_permissions[req_id])
		if target_id.is_empty() or perm_sid == target_id:
			respond_to_permission(req_id, "", true)


func respond_to_permission(request_id: Variant, option_id: String, cancelled: bool = false) -> void:
	_pending_permissions.erase(request_id)
	var outcome: Dictionary
	if cancelled or option_id.is_empty():
		outcome = {"outcome": "cancelled"}
	else:
		outcome = {
			"outcome": "selected",
			"optionId": option_id,
		}
	_write_json_line({
		"jsonrpc": "2.0",
		"id": request_id,
		"result": {
			"outcome": outcome,
		},
	})


func _handle_incoming_line(line: String) -> void:
	var json := JSON.new()
	var err: Error = json.parse(line)
	if err != OK:
		stderr_received.emit("[ACP parse error] %s\n" % line.left(240))
		return
	var data: Variant = json.data
	if not (data is Dictionary):
		return
	var msg: Dictionary = data

	# Distinguish agent-initiated JSON-RPC requests ("method" + non-null "id"),
	# notifications ("method" without "id"), and responses ("id" without "method").
	var has_method: bool = msg.has("method")
	var has_id: bool = msg.has("id") and msg["id"] != null

	if has_method and has_id:
		_handle_agent_request(msg)
	elif has_method:
		_handle_notification(msg)
	elif has_id:
		_handle_response(msg)


func _handle_agent_request(msg: Dictionary) -> void:
	var method: String = str(msg.get("method", ""))
	var req_id: Variant = msg["id"]
	var params: Dictionary = msg.get("params", {}) if msg.get("params", null) is Dictionary else {}

	if method == "session/request_permission":
		var sid: String = str(params.get("sessionId", ""))
		var tool_call: Dictionary = params.get("toolCall", {}) if params.get("toolCall", null) is Dictionary else {}
		var options: Array = params.get("options", []) if params.get("options", null) is Array else []
		_pending_permissions[req_id] = sid
		permission_requested.emit(req_id, sid, tool_call, options)
		return

	_write_json_line({
		"jsonrpc": "2.0",
		"id": req_id,
		"error": {
			"code": -32601,
			"message": "Client method not supported: %s" % method,
		},
	})


func _handle_notification(msg: Dictionary) -> void:
	var method: String = str(msg.get("method", ""))
	var params: Dictionary = msg.get("params", {}) if msg.get("params", null) is Dictionary else {}

	if method == "auth/status_update":
		_auth_state = str(params.get("state", "unknown"))
		_auth_accounts = params.get("accounts", []) if params.get("accounts", null) is Array else []
		auth_status_changed.emit(_auth_state, _auth_accounts)
		return

	if method != "session/update":
		return

	var sid: String = str(params.get("sessionId", _active_session_id))
	var update: Dictionary = params.get("update", {}) if params.get("update", null) is Dictionary else {}
	var kind: String = str(update.get("sessionUpdate", ""))

	match kind:
		"agent_message_chunk":
			var txt: String = _extract_content_text(update.get("content", null))
			if not txt.is_empty():
				message_chunk.emit(sid, txt)
		"agent_thought_chunk":
			var txt: String = _extract_content_text(update.get("content", null))
			if not txt.is_empty():
				thought_chunk.emit(sid, txt)
		"user_message_chunk":
			var txt: String = _extract_content_text(update.get("content", null))
			if not txt.is_empty():
				user_message_chunk.emit(sid, txt)
		"tool_call":
			tool_call_received.emit(sid, update)
		"tool_call_update":
			tool_call_updated.emit(sid, update)
		"plan":
			var entries: Array = update.get("entries", []) if update.get("entries", null) is Array else []
			plan_updated.emit(sid, entries)
		"config_option_update":
			var opts: Array = update.get("configOptions", []) if update.get("configOptions", null) is Array else []
			_config_options = opts
			config_options_updated.emit(sid, opts)
		"current_mode_update":
			var mode_id: String = str(update.get("currentModeId", update.get("modeId", "")))
			if not mode_id.is_empty():
				_modes_state["currentModeId"] = mode_id
				mode_updated.emit(sid, mode_id)
		"usage_update":
			usage_updated.emit(sid, update)
		"available_commands_update":
			var cmds: Array = update.get("availableCommands", []) if update.get("availableCommands", null) is Array else []
			available_commands_updated.emit(sid, cmds)
		"session_info_update":
			session_info_updated.emit(sid, update)


func _extract_content_text(content: Variant) -> String:
	if content is Dictionary:
		var dict: Dictionary = content
		if str(dict.get("type", "")) == "text":
			return str(dict.get("text", ""))
	elif content is String:
		return content
	return ""


func _handle_response(msg: Dictionary) -> void:
	var req_id: Variant = msg["id"]
	var pending_key: Variant = null
	if _pending_requests.has(req_id):
		pending_key = req_id
	elif req_id is float and _pending_requests.has(int(req_id)):
		pending_key = int(req_id)

	if pending_key == null:
		return

	var meta: Dictionary = _pending_requests[pending_key]
	_pending_requests.erase(pending_key)
	var method: String = str(meta.get("method", ""))
	var tag: String = str(meta.get("tag", ""))

	if msg.has("error") and msg["error"] is Dictionary:
		var err_obj: Dictionary = msg["error"]
		var code: int = int(err_obj.get("code", -1))
		var message: String = str(err_obj.get("message", "Unknown ACP error"))
		if method == "session/prompt":
			_is_turn_active = false
			turn_finished.emit(tag, "error")
		if code == ERROR_AUTH_REQUIRED:
			_auth_state = "unauthenticated"
			auth_status_changed.emit(_auth_state, _auth_accounts)
			auth_required.emit(_auth_methods)
		else:
			protocol_error.emit(code, message, method)
		return

	var result: Dictionary = msg.get("result", {}) if msg.get("result", null) is Dictionary else {}
	match method:
		"initialize":
			_is_initialized = true
			_agent_info = result.get("agentInfo", {}) if result.get("agentInfo", null) is Dictionary else {}
			_agent_capabilities = result.get("agentCapabilities", {}) if result.get("agentCapabilities", null) is Dictionary else {}
			_auth_methods = result.get("authMethods", []) if result.get("authMethods", null) is Array else []
			connected.emit(_agent_info, _agent_capabilities, _auth_methods)
			query_auth_status()
		"auth/status":
			_auth_state = str(result.get("state", "unknown"))
			_auth_accounts = result.get("accounts", []) if result.get("accounts", null) is Array else []
			auth_status_changed.emit(_auth_state, _auth_accounts)
		"authenticate":
			_auth_state = "authenticated"
			auth_status_changed.emit(_auth_state, _auth_accounts)
			auth_completed.emit(tag)
			query_auth_status()
		"logout":
			_auth_state = "unauthenticated"
			_auth_accounts.clear()
			_active_session_id = ""
			auth_status_changed.emit(_auth_state, _auth_accounts)
			logged_out.emit()
		"session/new":
			_apply_session_result(result, "")
			session_created.emit(_active_session_id, _config_options, _modes_state)
		"session/load":
			_apply_session_result(result, tag)
			session_loaded.emit(_active_session_id, _config_options, _modes_state)
		"session/resume":
			_apply_session_result(result, tag)
			session_resumed.emit(_active_session_id, _config_options, _modes_state)
		"session/fork":
			_apply_session_result(result, "")
			session_forked.emit(_active_session_id, _config_options, _modes_state)
		"session/list":
			var sessions: Array = result.get("sessions", []) if result.get("sessions", null) is Array else []
			session_list_received.emit(sessions)
		"session/close":
			if tag == _active_session_id:
				_active_session_id = ""
			session_closed.emit(tag)
		"session/prompt":
			_is_turn_active = false
			var stop_reason: String = str(result.get("stopReason", "end_turn"))
			turn_finished.emit(tag, stop_reason)
		"session/set_config_option":
			var opts: Array = result.get("configOptions", []) if result.get("configOptions", null) is Array else []
			_config_options = opts
			config_options_updated.emit(_active_session_id, opts)
		"session/set_mode":
			var new_mode: String = str(result.get("currentModeId", ""))
			if not new_mode.is_empty():
				_modes_state["currentModeId"] = new_mode
				mode_updated.emit(_active_session_id, new_mode)


func _apply_session_result(result: Dictionary, fallback_id: String) -> void:
	var sid: String = str(result.get("sessionId", fallback_id))
	if not sid.is_empty():
		_active_session_id = sid
	if result.has("configOptions") and result["configOptions"] is Array:
		_config_options = result["configOptions"]
	if result.has("modes") and result["modes"] is Dictionary:
		_modes_state = result["modes"]
