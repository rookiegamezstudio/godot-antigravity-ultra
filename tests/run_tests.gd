extends SceneTree

# End-to-end automated test suite for Antigravity Ultra Godot 4.8 addon.
# Runs via: godot --headless --path . -s res://tests/run_tests.gd

var _failures: Array[String] = []
var _passed: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failures.append(msg)
		push_error("ASSERT FAILED: " + msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		var detail := "%s (expected=%s, actual=%s)" % [msg, str(expected), str(actual)]
		_failures.append(detail)
		push_error("ASSERT FAILED: " + detail)


func _initialize() -> void:
	_run_all.call_deferred()


func _run_all() -> void:
	print("=== Antigravity Ultra Godot 4.8 Test Suite ===")
	_test_settings_and_encrypted_tokens()
	_test_pkce_and_oauth_helpers()
	_test_vault_tier_formatting_zip_and_manifest()
	await _test_mcp_server_live_http()
	await _test_acp_client_end_to_end()

	if _failures.is_empty():
		print("ALL TESTS PASSED (%d assertions)." % _passed)
		quit(0)
	else:
		print("TESTS FAILED: %d failed, %d passed." % [_failures.size(), _passed])
		for f in _failures:
			print("  - " + f)
		quit(1)


func _test_settings_and_encrypted_tokens() -> void:
	print("[1/5] AgySettings & encrypted OAuth storage...")
	var settings := AgySettings.new()
	settings.set_value(AgySettings.KEY_DEFAULT_MODEL, "gemini-carbon")
	_assert_eq(str(settings.get_value(AgySettings.KEY_DEFAULT_MODEL)), "gemini-carbon", "Settings round-trip")
	settings.set_value(AgySettings.KEY_DEFAULT_MODEL, "gemini-neon")

	var sample_tokens := {
		"access_token": "tok_test_abc123",
		"refresh_token": "ref_test_xyz789",
		"expires_at_unix": 1999999999,
		"user_info": {"email": "ultra@example.com"},
	}
	var save_err: Error = AgySettings.save_encrypted_oauth_tokens(sample_tokens)
	_assert_eq(save_err, OK, "save_encrypted_oauth_tokens returns OK")
	var loaded: Dictionary = AgySettings.load_encrypted_oauth_tokens()
	_assert_eq(str(loaded.get("access_token", "")), "tok_test_abc123", "Encrypted token access_token round-trip")
	_assert_eq(str(loaded.get("refresh_token", "")), "ref_test_xyz789", "Encrypted token refresh_token round-trip")
	_assert_eq(AgySettings.clear_encrypted_oauth_tokens(), OK, "clear_encrypted_oauth_tokens returns OK")
	_assert_true(AgySettings.load_encrypted_oauth_tokens().is_empty(), "Cleared encrypted tokens return empty dict")


func _test_pkce_and_oauth_helpers() -> void:
	print("[2/5] AgyGoogleOAuth PKCE S256 (RFC 7636 Appendix B)...")
	var rfc_verifier := "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
	var rfc_expected := "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
	var challenge: String = AgyGoogleOAuth.compute_pkce_s256_challenge(rfc_verifier)
	_assert_eq(challenge, rfc_expected, "RFC 7636 PKCE S256 challenge matches exact vector")

	var auth_url: String = AgyGoogleOAuth.build_auth_url(
		"123.apps.googleusercontent.com",
		"http://127.0.0.1:53682/oauth2callback",
		"state_xyz",
		challenge,
		true
	)
	_assert_true(auth_url.begins_with("https://accounts.google.com/o/oauth2/v2/auth?"), "Auth URL endpoint")
	_assert_true(auth_url.contains("code_challenge_method=S256"), "Auth URL has S256")
	_assert_true(auth_url.contains("access_type=offline"), "Auth URL requests offline refresh token")

	var parsed_q: Dictionary = AgyGoogleOAuth.parse_query_string("code=abc%2F123&state=hello+world")
	_assert_eq(str(parsed_q.get("code", "")), "abc/123", "Query parser decodes percent encoding")
	_assert_eq(str(parsed_q.get("state", "")), "hello world", "Query parser decodes plus space")


func _test_vault_tier_formatting_zip_and_manifest() -> void:
	print("[3/5] AgyGDriveVault 30 TB tier detection, ZIPPacker & manifest...")
	_assert_eq(AgyGDriveVault.detect_plan_tier(32985348833280), "Google AI Ultra (30 TB)", "30 TiB detected as Ultra 30 TB")
	_assert_eq(AgyGDriveVault.detect_plan_tier(30000000000000), "Google AI Ultra (30 TB)", "30 TB decimal detected as Ultra 30 TB")
	_assert_eq(AgyGDriveVault.detect_plan_tier(2199023255552), "Google AI Pro (2 TB)", "2 TiB detected as AI Pro 2 TB")
	_assert_eq(AgyGDriveVault.format_bytes(32985348833280), "30.00 TB", "30 TiB formats as 30.00 TB")
	_assert_eq(AgyGDriveVault.format_bytes(512), "512 B", "512 bytes format")

	# Test ZIPPacker full project snapshot
	var zip_out := "user://test_snapshot_check.zip"
	var snap: Dictionary = AgyGDriveVault.create_project_snapshot_zip(zip_out)
	_assert_true(bool(snap.get("ok", false)), "create_project_snapshot_zip succeeds")
	_assert_true(int(snap.get("file_count", 0)) >= 10, "Snapshot includes addon files (>=10)")

	var reader := ZIPReader.new()
	var open_err: Error = reader.open(str(snap["zip_path"]))
	_assert_eq(open_err, OK, "ZIPReader opens generated snapshot")
	var zip_files: PackedStringArray = reader.get_files()
	reader.close()
	_assert_true(zip_files.has("project.godot"), "Snapshot contains project.godot")
	var has_bad := false
	for zf in zip_files:
		if zf.ends_with(".enc") or zf.begins_with(".godot/"):
			has_bad = true
	_assert_true(not has_bad, "Snapshot excludes .enc and .godot/")
	DirAccess.remove_absolute(str(snap["zip_path"]))

	# Test manifest save/load round-trip (clean up afterward)
	var manifest_abs: String = ProjectSettings.globalize_path(AgyGDriveVault.MANIFEST_PATH)
	var had_manifest: bool = FileAccess.file_exists(manifest_abs)
	var prev_manifest: String = ""
	if had_manifest:
		var rf := FileAccess.open(manifest_abs, FileAccess.READ)
		prev_manifest = rf.get_as_text()
		rf.close()

	_assert_eq(AgyGDriveVault.register_manifest_entry("res://assets/hero.glb", "drive_id_42", 999999, "md5abc"), OK, "register_manifest_entry returns OK")
	var m: Dictionary = AgyGDriveVault.load_vault_manifest()
	var entries: Array = m.get("entries", [])
	_assert_eq(entries.size(), 1, "Manifest holds 1 entry")
	_assert_eq(str((entries[0] as Dictionary).get("drive_file_id", "")), "drive_id_42", "Manifest stores drive_file_id")

	if had_manifest:
		var wf := FileAccess.open(manifest_abs, FileAccess.WRITE)
		wf.store_string(prev_manifest)
		wf.close()
	else:
		DirAccess.remove_absolute(manifest_abs)


func _raw_http_post(port: int, path: String, host_header: String, auth_header: String, body_str: String) -> Dictionary:
	var peer := StreamPeerTCP.new()
	var err: Error = peer.connect_to_host("127.0.0.1", port)
	if err != OK:
		return {"code": 0, "body": ""}
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline:
		peer.poll()
		if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			break
		await process_frame
	if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return {"code": 0, "body": ""}

	var body_bytes: PackedByteArray = body_str.to_utf8_buffer()
	var req := "POST %s HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n" % [
		path,
		host_header,
		body_bytes.size(),
	]
	if not auth_header.is_empty():
		req += "Authorization: %s\r\n" % auth_header
	req += "Connection: close\r\n\r\n"
	peer.put_data(req.to_utf8_buffer())
	peer.put_data(body_bytes)

	var resp_buf := PackedByteArray()
	deadline = Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline:
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			break
		var avail: int = peer.get_available_bytes()
		if avail > 0:
			var d: Array = peer.get_data(avail)
			if d.size() == 2 and int(d[0]) == OK:
				resp_buf.append_array(d[1] as PackedByteArray)
		await process_frame
	peer.disconnect_from_host()

	var resp_text: String = resp_buf.get_string_from_utf8()
	var sep: int = resp_text.find("\r\n\r\n")
	var head: String = resp_text.substr(0, sep) if sep != -1 else resp_text
	var body: String = resp_text.substr(sep + 4) if sep != -1 else ""
	var status_line: String = head.split("\r\n")[0] if not head.is_empty() else ""
	var parts: PackedStringArray = status_line.split(" ", false)
	var code: int = int(parts[1]) if parts.size() >= 2 else 0
	return {"code": code, "body": body}


func _test_mcp_server_live_http() -> void:
	print("[4/5] AgyGodotMcpServer live HTTP + 16 tools + Trail3D...")
	var test_root := Node3D.new()
	test_root.name = "TestRoot"
	root.add_child(test_root)

	var oauth := AgyGoogleOAuth.new()
	root.add_child(oauth)
	var vault := AgyGDriveVault.new()
	root.add_child(vault)
	var mcp := AgyGodotMcpServer.new()
	mcp.setup(null, vault, oauth)
	mcp.set_test_scene_root(test_root)
	root.add_child(mcp)

	_assert_eq(mcp.start(), OK, "MCP server starts on loopback")
	var port: int = mcp.get_port()
	var auth := "Bearer " + mcp.get_bearer_token()
	var host := "127.0.0.1:%d" % port

	# Security checks
	var r_unauth: Dictionary = await _raw_http_post(port, "/mcp", host, "", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")
	_assert_eq(int(r_unauth["code"]), 401, "Missing bearer returns 401")

	var r_host: Dictionary = await _raw_http_post(port, "/mcp", "evil.example.com", auth, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")
	_assert_eq(int(r_host["code"]), 403, "Non-loopback Host returns 403")

	# Notification check
	var r_notif: Dictionary = await _raw_http_post(port, "/mcp", host, auth, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")
	_assert_eq(int(r_notif["code"]), 202, "JSON-RPC notification returns 202 Accepted")

	# Initialize & tools/list
	var r_init: Dictionary = await _raw_http_post(port, "/mcp", host, auth, JSON.stringify({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}}))
	_assert_eq(int(r_init["code"]), 200, "MCP initialize returns 200")
	var init_json: Dictionary = JSON.parse_string(str(r_init["body"]))
	_assert_eq(str(init_json["result"]["serverInfo"]["name"]), "godot-4.8-editor", "MCP serverInfo name")

	var r_list: Dictionary = await _raw_http_post(port, "/mcp", host, auth, JSON.stringify({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}))
	var list_json: Dictionary = JSON.parse_string(str(r_list["body"]))
	var tools: Array = list_json["result"]["tools"]
	_assert_eq(tools.size(), 16, "MCP exposes exactly 16 tools")

	# Create Godot 4.8 Trail3D node (if Trail3D exists in 4.8) or Node3D fallback check
	var target_class := "Trail3D" if ClassDB.class_exists("Trail3D") else "Node3D"
	var r_create: Dictionary = await _raw_http_post(port, "/mcp", host, auth, JSON.stringify({
		"jsonrpc": "2.0",
		"id": 3,
		"method": "tools/call",
		"params": {
			"name": "godot_create_node",
			"arguments": {
				"parent_path": ".",
				"node_type": target_class,
				"node_name": "SwordTrail",
			},
		},
	}))
	var create_payload: Dictionary = JSON.parse_string(str(JSON.parse_string(str(r_create["body"]))["result"]["content"][0]["text"]))
	_assert_true(bool(create_payload.get("ok", false)), "godot_create_node created " + target_class)
	_assert_true(test_root.get_node_or_null("SwordTrail") != null, "SwordTrail exists in scene tree")

	# Modify property
	var r_mod: Dictionary = await _raw_http_post(port, "/mcp", host, auth, JSON.stringify({
		"jsonrpc": "2.0",
		"id": 4,
		"method": "tools/call",
		"params": {
			"name": "godot_modify_node_properties",
			"arguments": {
				"node_path": "SwordTrail",
				"properties": {"position": {"x": 2.0, "y": 3.0, "z": -1.0}},
			},
		},
	}))
	var mod_payload: Dictionary = JSON.parse_string(str(JSON.parse_string(str(r_mod["body"]))["result"]["content"][0]["text"]))
	_assert_true(bool(mod_payload.get("ok", false)), "godot_modify_node_properties ok")
	var trail_node: Node3D = test_root.get_node("SwordTrail") as Node3D
	_assert_eq(trail_node.position, Vector3(2.0, 3.0, -1.0), "Vector3 property updated via MCP")

	# Vault status & delete
	var r_vstat: Dictionary = await _raw_http_post(port, "/mcp", host, auth, JSON.stringify({
		"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "godot_ultra_vault_status", "arguments": {}},
	}))
	var vstat_payload: Dictionary = JSON.parse_string(str(JSON.parse_string(str(r_vstat["body"]))["result"]["content"][0]["text"]))
	_assert_true(vstat_payload.has("manifest_entry_count"), "godot_ultra_vault_status returns manifest_entry_count")

	var r_del: Dictionary = await _raw_http_post(port, "/mcp", host, auth, JSON.stringify({
		"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "godot_delete_node", "arguments": {"node_path": "SwordTrail"}},
	}))
	var del_payload: Dictionary = JSON.parse_string(str(JSON.parse_string(str(r_del["body"]))["result"]["content"][0]["text"]))
	_assert_true(bool(del_payload.get("ok", false)), "godot_delete_node ok")

	mcp.stop()
	mcp.queue_free()
	vault.queue_free()
	oauth.queue_free()
	test_root.queue_free()
	await process_frame


func _wait_for_flag(state: Dictionary, key: String, timeout_ms: int = 6000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(state.get(key, false)):
			return true
		await process_frame
	return bool(state.get(key, false))


func _test_acp_client_end_to_end() -> void:
	print("[5/5] AgyAcpClient end-to-end against mock_agy_acp.py...")
	var state := {
		"connected": false,
		"auth_required": false,
		"auth_completed": false,
		"session_id": "",
		"session_ready": false,
		"model_switched": false,
		"thought_seen": false,
		"plan_seen": false,
		"diff_seen": false,
		"perm_seen": false,
		"perm_req_id": null,
		"msg_text": "",
		"turn_done": false,
		"stop_reason": "",
	}

	var acp := AgyAcpClient.new()
	acp.set_cwd(AgySettings.get_project_cwd())
	acp.set_mcp_server("http://127.0.0.1:59999/mcp", "test_bearer_token", "godot-4.8-editor")
	acp.connected.connect(func(_info: Dictionary, _caps: Dictionary, _methods: Array) -> void:
		state["connected"] = true
	)
	acp.auth_required.connect(func(_methods: Array) -> void:
		state["auth_required"] = true
	)
	acp.auth_completed.connect(func(_m: String) -> void:
		state["auth_completed"] = true
	)
	acp.session_created.connect(func(sid: String, _opts: Array, _modes: Dictionary) -> void:
		state["session_id"] = sid
		state["session_ready"] = true
	)
	acp.config_options_updated.connect(func(_sid: String, opts: Array) -> void:
		for opt in opts:
			if opt is Dictionary and str((opt as Dictionary).get("id", "")) == "model" and str((opt as Dictionary).get("currentValue", "")) == "gemini-carbon":
				state["model_switched"] = true
	)
	acp.thought_chunk.connect(func(_sid: String, _txt: String) -> void:
		state["thought_seen"] = true
	)
	acp.plan_updated.connect(func(_sid: String, entries: Array) -> void:
		if entries.size() == 2:
			state["plan_seen"] = true
	)
	acp.tool_call_received.connect(func(_sid: String, tc: Dictionary) -> void:
		var content: Array = tc.get("content", [])
		for c in content:
			if c is Dictionary and str((c as Dictionary).get("type", "")) == "diff":
				state["diff_seen"] = true
	)
	acp.permission_requested.connect(func(req_id: Variant, _sid: String, _tc: Dictionary, _opts: Array) -> void:
		state["perm_seen"] = true
		state["perm_req_id"] = req_id
	)
	acp.message_chunk.connect(func(_sid: String, txt: String) -> void:
		state["msg_text"] = str(state["msg_text"]) + txt
	)
	acp.turn_finished.connect(func(_sid: String, stop_reason: String) -> void:
		state["turn_done"] = true
		state["stop_reason"] = stop_reason
	)
	root.add_child(acp)

	var mock_script: String = ProjectSettings.globalize_path("res://tests/mock_agy_acp.py")
	var start_err: Error = acp.start_custom("python3", PackedStringArray([mock_script]))
	_assert_eq(start_err, OK, "AgyAcpClient spawns mock_agy_acp.py")
	_assert_true(await _wait_for_flag(state, "connected"), "ACP initialize completes")

	# Unauthenticated session/new must trigger auth_required (-32000)
	acp.new_session()
	_assert_true(await _wait_for_flag(state, "auth_required"), "Unauthenticated session/new emits auth_required")

	# Authenticate with oauth-personal
	acp.authenticate("oauth-personal")
	_assert_true(await _wait_for_flag(state, "auth_completed"), "authenticate(oauth-personal) completes")

	# Now create session with strict McpServerHttp validation in mock
	acp.new_session()
	_assert_true(await _wait_for_flag(state, "session_ready"), "Authenticated session/new with McpServerHttp succeeds")
	_assert_eq(str(state["session_id"]), "sess_ultra_001", "Session ID stored")

	# Switch model via session/set_config_option
	acp.set_config_option("model", "gemini-carbon")
	_assert_true(await _wait_for_flag(state, "model_switched"), "Model switched to gemini-carbon")

	# Prompt with thoughts, plan, diff, colliding-id permission request, approve, and message chunk
	acp.send_prompt("Add Trail3D sword swipe")
	_assert_true(await _wait_for_flag(state, "perm_seen"), "permission_requested emitted")
	_assert_true(bool(state["thought_seen"]), "thought_chunk streamed")
	_assert_true(bool(state["plan_seen"]), "plan_updated emitted")
	_assert_true(bool(state["diff_seen"]), "tool_call diff emitted")

	acp.respond_to_permission(state["perm_req_id"], "allow_once", false)
	_assert_true(await _wait_for_flag(state, "turn_done"), "turn_finished emitted after approval")
	_assert_eq(str(state["stop_reason"]), "end_turn", "Stop reason is end_turn")
	_assert_true(str(state["msg_text"]).contains("gemini-carbon"), "Message chunk references switched model")

	# Test mid-turn cancellation
	state["perm_seen"] = false
	state["turn_done"] = false
	state["stop_reason"] = ""
	acp.send_prompt("Please cancel me")
	_assert_true(await _wait_for_flag(state, "perm_seen"), "Second permission request emitted for cancel test")
	acp.cancel_turn()
	_assert_true(await _wait_for_flag(state, "turn_done"), "turn_finished emitted after cancel_turn()")
	_assert_eq(str(state["stop_reason"]), "cancelled", "Cancelled turn stop_reason is cancelled")

	acp.stop()
	acp.queue_free()
	await process_frame
