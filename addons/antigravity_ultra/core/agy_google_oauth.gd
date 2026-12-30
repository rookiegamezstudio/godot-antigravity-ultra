@tool
class_name AgyGoogleOAuth
extends Node

# Pure-GDScript Google OAuth 2.0 Desktop Loopback + PKCE (S256) flow
# (RFC 8252 + RFC 7636) for direct Google One (30 TB Google AI Ultra)
# Drive API v3 access inside Godot 4.8.

signal login_url_opened(auth_url: String)
signal login_succeeded(user_info: Dictionary)
signal login_failed(error_message: String)
signal token_refreshed(access_token: String)
signal signed_out()

const GOOGLE_AUTH_ENDPOINT := "https://accounts.google.com/o/oauth2/v2/auth"
const GOOGLE_TOKEN_ENDPOINT := "https://oauth2.googleapis.com/token"
const GOOGLE_USERINFO_ENDPOINT := "https://www.googleapis.com/oauth2/v3/userinfo"
const GOOGLE_REVOKE_ENDPOINT := "https://oauth2.googleapis.com/revoke"

const SCOPE_BASE := "openid email profile"
const SCOPE_DRIVE_FULL := "https://www.googleapis.com/auth/drive"
const SCOPE_DRIVE_SCOPED := "https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/drive.metadata.readonly"

const FALLBACK_PORT_START := 53682
const FALLBACK_PORT_END := 53732
const LOGIN_TIMEOUT_SECONDS := 180.0

var _callback_server: TCPServer = null
var _callback_peer: StreamPeerTCP = null
var _callback_buffer: String = ""
var _callback_port: int = 0
var _callback_deadline_sec: float = 0.0

var _pending_client_id: String = ""
var _pending_client_secret: String = ""
var _pending_redirect_uri: String = ""
var _pending_code_verifier: String = ""
var _pending_state: String = ""

var _access_token: String = ""
var _refresh_token: String = ""
var _expires_at_unix: int = 0
var _scope: String = ""
var _user_info: Dictionary = {}
var _token_client_id: String = ""
var _token_client_secret: String = ""

var _is_refreshing: bool = false
var _refresh_waiters: Array[Callable] = []


func _ready() -> void:
	set_process(true)
	_load_saved_tokens()


func _exit_tree() -> void:
	cancel_login()


static func base64url_encode(raw: PackedByteArray) -> String:
	var b64: String = Marshalls.raw_to_base64(raw)
	b64 = b64.replace("+", "-").replace("/", "_")
	while b64.ends_with("="):
		b64 = b64.left(b64.length() - 1)
	return b64


static func compute_pkce_s256_challenge(verifier: String) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(verifier.to_ascii_buffer())
	return base64url_encode(ctx.finish())


static func generate_random_urlsafe(byte_count: int = 32) -> String:
	var crypto := Crypto.new()
	var raw: PackedByteArray = crypto.generate_random_bytes(byte_count)
	return base64url_encode(raw)


static func build_auth_url(
	client_id: String,
	redirect_uri: String,
	state: String,
	code_challenge: String,
	full_drive_scope: bool = true
) -> String:
	var scopes: String = SCOPE_BASE + " " + (SCOPE_DRIVE_FULL if full_drive_scope else SCOPE_DRIVE_SCOPED)
	var params: PackedStringArray = PackedStringArray([
		"response_type=code",
		"client_id=" + client_id.uri_encode(),
		"redirect_uri=" + redirect_uri.uri_encode(),
		"scope=" + scopes.uri_encode(),
		"state=" + state.uri_encode(),
		"code_challenge=" + code_challenge.uri_encode(),
		"code_challenge_method=S256",
		"access_type=offline",
		"prompt=consent",
	])
	return GOOGLE_AUTH_ENDPOINT + "?" + "&".join(params)


static func parse_query_string(query: String) -> Dictionary:
	var out: Dictionary = {}
	if query.is_empty():
		return out
	for pair in query.split("&", false):
		var eq_idx: int = pair.find("=")
		if eq_idx == -1:
			out[pair.replace("+", " ").uri_decode()] = ""
		else:
			var k: String = pair.substr(0, eq_idx).replace("+", " ").uri_decode()
			var v: String = pair.substr(eq_idx + 1).replace("+", " ").uri_decode()
			out[k] = v
	return out


func is_signed_in() -> bool:
	return not _access_token.is_empty() or not _refresh_token.is_empty()


func is_token_expired() -> bool:
	if _access_token.is_empty():
		return true
	return Time.get_unix_time_from_system() >= float(_expires_at_unix - 60)


func get_access_token() -> String:
	return _access_token


func get_user_info() -> Dictionary:
	return _user_info.duplicate(true)


func get_scope() -> String:
	return _scope


func is_login_in_progress() -> bool:
	return _callback_server != null and _callback_server.is_listening()


func _load_saved_tokens() -> void:
	var data: Dictionary = AgySettings.load_encrypted_oauth_tokens()
	if data.is_empty():
		return
	_access_token = str(data.get("access_token", ""))
	_refresh_token = str(data.get("refresh_token", ""))
	_expires_at_unix = int(data.get("expires_at_unix", 0))
	_scope = str(data.get("scope", ""))
	_token_client_id = str(data.get("client_id", ""))
	_token_client_secret = str(data.get("client_secret", ""))
	var info: Variant = data.get("user_info", {})
	_user_info = info if info is Dictionary else {}


func _persist_tokens() -> void:
	AgySettings.save_encrypted_oauth_tokens({
		"access_token": _access_token,
		"refresh_token": _refresh_token,
		"expires_at_unix": _expires_at_unix,
		"scope": _scope,
		"client_id": _token_client_id,
		"client_secret": _token_client_secret,
		"user_info": _user_info,
	})


func start_browser_login(client_id: String, client_secret: String = "", full_drive_scope: bool = true) -> Error:
	var clean_id: String = client_id.strip_edges()
	if clean_id.is_empty():
		login_failed.emit("Google OAuth Desktop Client ID is required.")
		return ERR_INVALID_PARAMETER

	cancel_login()

	var server := TCPServer.new()
	var listen_err: Error = server.listen(0, "127.0.0.1")
	var bound_port: int = server.get_local_port() if listen_err == OK else 0
	if listen_err != OK or bound_port <= 0:
		server.stop()
		for p in range(FALLBACK_PORT_START, FALLBACK_PORT_END + 1):
			if server.listen(p, "127.0.0.1") == OK:
				bound_port = server.get_local_port()
				if bound_port <= 0:
					bound_port = p
				listen_err = OK
				break

	if listen_err != OK or bound_port <= 0:
		login_failed.emit("Failed to bind local loopback callback port on 127.0.0.1.")
		return ERR_CANT_CREATE

	_callback_server = server
	_callback_port = bound_port
	_callback_buffer = ""
	_callback_deadline_sec = Time.get_unix_time_from_system() + LOGIN_TIMEOUT_SECONDS

	_pending_client_id = clean_id
	_pending_client_secret = client_secret.strip_edges()
	_pending_redirect_uri = "http://127.0.0.1:%d/oauth2callback" % _callback_port
	_pending_code_verifier = generate_random_urlsafe(48)
	_pending_state = generate_random_urlsafe(24)

	var challenge: String = compute_pkce_s256_challenge(_pending_code_verifier)
	var auth_url: String = build_auth_url(
		_pending_client_id,
		_pending_redirect_uri,
		_pending_state,
		challenge,
		full_drive_scope
	)

	OS.shell_open(auth_url)
	login_url_opened.emit(auth_url)
	return OK


func cancel_login() -> void:
	if _callback_peer != null:
		_callback_peer.disconnect_from_host()
		_callback_peer = null
	if _callback_server != null:
		_callback_server.stop()
		_callback_server = null
	_callback_buffer = ""
	_callback_port = 0


func _process(_delta: float) -> void:
	if _callback_server == null:
		return

	if Time.get_unix_time_from_system() > _callback_deadline_sec:
		cancel_login()
		login_failed.emit("Google OAuth browser login timed out.")
		return

	if _callback_peer == null and _callback_server.is_connection_available():
		_callback_peer = _callback_server.take_connection()
		_callback_buffer = ""

	if _callback_peer == null:
		return

	_callback_peer.poll()
	if _callback_peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		_callback_peer = null
		_callback_buffer = ""
		return

	var avail: int = _callback_peer.get_available_bytes()
	if avail > 0:
		var raw: Array = _callback_peer.get_data(avail)
		if raw.size() == 2 and int(raw[0]) == OK:
			_callback_buffer += (raw[1] as PackedByteArray).get_string_from_utf8()

	if _callback_buffer.find("\r\n\r\n") == -1 and _callback_buffer.find("\n\n") == -1:
		return

	_handle_oauth_callback_http(_callback_buffer)


func _handle_oauth_callback_http(raw_http: String) -> void:
	var first_line_end: int = raw_http.find("\r\n")
	if first_line_end == -1:
		first_line_end = raw_http.find("\n")
	var req_line: String = raw_http.substr(0, first_line_end) if first_line_end > 0 else raw_http
	var parts: PackedStringArray = req_line.split(" ", false)
	if parts.size() < 2:
		_send_html_response(400, "Invalid Request", "Malformed OAuth callback request.")
		cancel_login()
		login_failed.emit("Received malformed HTTP callback.")
		return

	var target: String = parts[1]
	if target.begins_with("/favicon.ico"):
		_send_html_response(404, "Not Found", "")
		_callback_peer.disconnect_from_host()
		_callback_peer = null
		_callback_buffer = ""
		return

	var q_idx: int = target.find("?")
	var query_str: String = target.substr(q_idx + 1) if q_idx != -1 else ""
	var query: Dictionary = parse_query_string(query_str)

	if query.has("error"):
		var err_name: String = str(query.get("error", "access_denied"))
		var err_desc: String = str(query.get("error_description", err_name))
		_send_html_response(400, "Sign-In Cancelled", "Google returned an error: %s" % err_desc)
		cancel_login()
		login_failed.emit("Google OAuth error: %s" % err_desc)
		return

	var state_val: String = str(query.get("state", ""))
	if state_val.is_empty() or state_val != _pending_state:
		_send_html_response(403, "Security Check Failed", "State mismatch. Please retry sign-in from Godot 4.8.")
		cancel_login()
		login_failed.emit("OAuth state validation failed (CSRF protection).")
		return

	var auth_code: String = str(query.get("code", ""))
	if auth_code.is_empty():
		_send_html_response(400, "Missing Code", "Authorization code missing from Google redirect.")
		cancel_login()
		login_failed.emit("OAuth authorization code missing.")
		return

	_send_html_response(
		200,
		"Connected to Godot 4.8",
		"Your Google account is now linked with Antigravity Ultra for Godot 4.8. You can close this browser tab."
	)
	cancel_login()
	_exchange_code_for_tokens(auth_code)


func _send_html_response(status_code: int, title: String, message: String) -> void:
	if _callback_peer == null:
		return
	var reason: String = "OK" if status_code == 200 else "Error"
	var body: String = (
		"<!doctype html><html><head><meta charset='utf-8'><title>%s</title>" % title.xml_escape()
		+ "<style>body{font-family:system-ui,sans-serif;background:#111318;color:#e8eaed;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;}"
		+ ".card{background:#1c2128;border:1px solid #30363d;border-radius:12px;padding:32px;max-width:440px;text-align:center;}"
		+ "h1{margin:0 0 12px;font-size:20px;color:#8ab4f8;}p{margin:0;color:#c9d1d9;line-height:1.5;}</style></head>"
		+ "<body><div class='card'><h1>%s</h1><p>%s</p></div></body></html>" % [title.xml_escape(), message.xml_escape()]
	)
	var body_bytes: PackedByteArray = body.to_utf8_buffer()
	var resp: String = (
		"HTTP/1.1 %d %s\r\n" % [status_code, reason]
		+ "Content-Type: text/html; charset=utf-8\r\n"
		+ "Content-Length: %d\r\n" % body_bytes.size()
		+ "Connection: close\r\n\r\n"
	)
	_callback_peer.put_data(resp.to_utf8_buffer())
	_callback_peer.put_data(body_bytes)


func _exchange_code_for_tokens(auth_code: String) -> void:
	var form_parts: PackedStringArray = PackedStringArray([
		"grant_type=authorization_code",
		"code=" + auth_code.uri_encode(),
		"client_id=" + _pending_client_id.uri_encode(),
		"redirect_uri=" + _pending_redirect_uri.uri_encode(),
		"code_verifier=" + _pending_code_verifier.uri_encode(),
	])
	if not _pending_client_secret.is_empty():
		form_parts.append("client_secret=" + _pending_client_secret.uri_encode())

	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(_on_token_exchange_completed.bind(req))
	var headers := PackedStringArray(["Content-Type: application/x-www-form-urlencoded"])
	var err: Error = req.request(GOOGLE_TOKEN_ENDPOINT, headers, HTTPClient.METHOD_POST, "&".join(form_parts))
	if err != OK:
		req.queue_free()
		login_failed.emit("Failed to send token exchange HTTP request (code %d)." % err)


func _on_token_exchange_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	req: HTTPRequest
) -> void:
	req.queue_free()
	var text: String = body.get_string_from_utf8()
	if result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		login_failed.emit("Google token exchange failed (HTTP %d): %s" % [response_code, text.left(280)])
		return

	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		login_failed.emit("Invalid JSON response from Google token endpoint.")
		return
	var tok: Dictionary = parsed
	_access_token = str(tok.get("access_token", ""))
	if tok.has("refresh_token") and not str(tok["refresh_token"]).is_empty():
		_refresh_token = str(tok["refresh_token"])
	var expires_in: int = int(tok.get("expires_in", 3600))
	_expires_at_unix = int(Time.get_unix_time_from_system()) + expires_in
	_scope = str(tok.get("scope", ""))
	_token_client_id = _pending_client_id
	_token_client_secret = _pending_client_secret
	_persist_tokens()
	_fetch_user_info()


func _fetch_user_info() -> void:
	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(_on_userinfo_completed.bind(req))
	var headers := PackedStringArray(["Authorization: Bearer " + _access_token])
	var err: Error = req.request(GOOGLE_USERINFO_ENDPOINT, headers, HTTPClient.METHOD_GET)
	if err != OK:
		req.queue_free()
		login_succeeded.emit(_user_info)


func _on_userinfo_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	req: HTTPRequest
) -> void:
	req.queue_free()
	if result == HTTPRequest.RESULT_SUCCESS and response_code == 200:
		var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
		if parsed is Dictionary:
			_user_info = parsed
			_persist_tokens()
	login_succeeded.emit(_user_info)


func ensure_fresh_token(on_ready: Callable = Callable()) -> void:
	if not is_signed_in():
		if on_ready.is_valid():
			on_ready.call(false, "")
		return
	if not is_token_expired():
		if on_ready.is_valid():
			on_ready.call(true, _access_token)
		return
	if _refresh_token.is_empty() or _token_client_id.is_empty():
		if on_ready.is_valid():
			on_ready.call(false, "")
		return
	if on_ready.is_valid():
		_refresh_waiters.append(on_ready)
	if _is_refreshing:
		return

	_is_refreshing = true
	var form_parts: PackedStringArray = PackedStringArray([
		"grant_type=refresh_token",
		"refresh_token=" + _refresh_token.uri_encode(),
		"client_id=" + _token_client_id.uri_encode(),
	])
	if not _token_client_secret.is_empty():
		form_parts.append("client_secret=" + _token_client_secret.uri_encode())

	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(_on_refresh_completed.bind(req))
	var headers := PackedStringArray(["Content-Type: application/x-www-form-urlencoded"])
	var err: Error = req.request(GOOGLE_TOKEN_ENDPOINT, headers, HTTPClient.METHOD_POST, "&".join(form_parts))
	if err != OK:
		req.queue_free()
		_is_refreshing = false
		_notify_refresh_waiters(false, "")


func _on_refresh_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	req: HTTPRequest
) -> void:
	req.queue_free()
	_is_refreshing = false
	if result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		login_failed.emit("Google OAuth token refresh failed (HTTP %d)." % response_code)
		_notify_refresh_waiters(false, "")
		return

	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not (parsed is Dictionary):
		_notify_refresh_waiters(false, "")
		return
	var tok: Dictionary = parsed
	_access_token = str(tok.get("access_token", ""))
	if tok.has("refresh_token") and not str(tok["refresh_token"]).is_empty():
		_refresh_token = str(tok["refresh_token"])
	var expires_in: int = int(tok.get("expires_in", 3600))
	_expires_at_unix = int(Time.get_unix_time_from_system()) + expires_in
	if tok.has("scope"):
		_scope = str(tok["scope"])
	_persist_tokens()
	token_refreshed.emit(_access_token)
	_notify_refresh_waiters(true, _access_token)


func _notify_refresh_waiters(ok: bool, token: String) -> void:
	var waiters: Array[Callable] = _refresh_waiters.duplicate()
	_refresh_waiters.clear()
	for cb in waiters:
		if cb.is_valid():
			cb.call(ok, token)


func sign_out(revoke_remote: bool = true) -> void:
	cancel_login()
	var token_to_revoke: String = _refresh_token if not _refresh_token.is_empty() else _access_token
	if revoke_remote and not token_to_revoke.is_empty():
		var req := HTTPRequest.new()
		add_child(req)
		req.request_completed.connect(func(_r: int, _c: int, _h: PackedStringArray, _b: PackedByteArray) -> void:
			req.queue_free()
		)
		var headers := PackedStringArray(["Content-Type: application/x-www-form-urlencoded"])
		req.request(GOOGLE_REVOKE_ENDPOINT, headers, HTTPClient.METHOD_POST, "token=" + token_to_revoke.uri_encode())

	_access_token = ""
	_refresh_token = ""
	_expires_at_unix = 0
	_scope = ""
	_user_info.clear()
	_token_client_id = ""
	_token_client_secret = ""
	AgySettings.clear_encrypted_oauth_tokens()
	signed_out.emit()
