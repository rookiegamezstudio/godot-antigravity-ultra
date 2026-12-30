@tool
class_name AgySettings
extends RefCounted

# Persistent configuration and encrypted credential store for Antigravity Ultra.
# Uses EditorSettings when inside the Godot 4.8 editor and falls back to a
# ConfigFile under user:// for standalone headless tests or CLI scripts.

const SETTINGS_PREFIX := "antigravity_ultra/"
const FALLBACK_CONFIG_PATH := "user://antigravity_ultra_settings.cfg"
const OAUTH_ENCRYPTED_PATH := "user://antigravity_google_oauth.enc"

const KEY_AGY_EXECUTABLE := "antigravity_ultra/agy_executable_path"
const KEY_AGY_EXTRA_ARGS := "antigravity_ultra/agy_extra_args"
const KEY_SANDBOX_ENABLED := "antigravity_ultra/sandbox_enabled"
const KEY_DEFAULT_MODEL := "antigravity_ultra/default_model"
const KEY_DEFAULT_MODE := "antigravity_ultra/default_mode"
const KEY_OAUTH_CLIENT_ID := "antigravity_ultra/google_oauth_client_id"
const KEY_OAUTH_CLIENT_SECRET := "antigravity_ultra/google_oauth_client_secret"
const KEY_FULL_DRIVE_SCOPE := "antigravity_ultra/full_drive_scope"
const KEY_VAULT_ROOT_NAME := "antigravity_ultra/vault_root_folder_name"
const KEY_LAST_SESSION_ID := "antigravity_ultra/last_session_id"
const KEY_MCP_ENABLED := "antigravity_ultra/mcp_server_enabled"

const DEFAULTS := {
	KEY_AGY_EXECUTABLE: "",
	KEY_AGY_EXTRA_ARGS: "",
	KEY_SANDBOX_ENABLED: false,
	KEY_DEFAULT_MODEL: "gemini-neon",
	KEY_DEFAULT_MODE: "auto",
	KEY_OAUTH_CLIENT_ID: "",
	KEY_OAUTH_CLIENT_SECRET: "",
	KEY_FULL_DRIVE_SCOPE: true,
	KEY_VAULT_ROOT_NAME: "Godot Antigravity Vault",
	KEY_LAST_SESSION_ID: "",
	KEY_MCP_ENABLED: true,
}

var _editor_settings: EditorSettings = null
var _fallback_config: ConfigFile = null
var _using_editor_settings: bool = false


func _init() -> void:
	if Engine.is_editor_hint():
		var ei: Object = EditorInterface
		if ei != null and ei.has_method("get_editor_settings"):
			var es: EditorSettings = EditorInterface.get_editor_settings()
			if es != null:
				_editor_settings = es
				_using_editor_settings = true
				_register_editor_defaults()
				return
	_fallback_config = ConfigFile.new()
	if FileAccess.file_exists(FALLBACK_CONFIG_PATH):
		_fallback_config.load(FALLBACK_CONFIG_PATH)


func _register_editor_defaults() -> void:
	if _editor_settings == null:
		return
	for key in DEFAULTS.keys():
		if not _editor_settings.has_setting(key):
			_editor_settings.set_setting(key, DEFAULTS[key])
		_editor_settings.set_initial_value(key, DEFAULTS[key], false)

	_add_hint(KEY_AGY_EXECUTABLE, TYPE_STRING, PROPERTY_HINT_GLOBAL_FILE, "")
	_add_hint(KEY_AGY_EXTRA_ARGS, TYPE_STRING, PROPERTY_HINT_NONE, "")
	_add_hint(KEY_SANDBOX_ENABLED, TYPE_BOOL, PROPERTY_HINT_NONE, "")
	_add_hint(
		KEY_DEFAULT_MODEL,
		TYPE_STRING,
		PROPERTY_HINT_ENUM_SUGGESTION,
		"gemini-neon,gemini-carbon,gemini-helium,gemini-hydrogen,orchestrator"
	)
	_add_hint(
		KEY_DEFAULT_MODE,
		TYPE_STRING,
		PROPERTY_HINT_ENUM,
		"default,accept-edits,auto,plan"
	)
	_add_hint(KEY_OAUTH_CLIENT_ID, TYPE_STRING, PROPERTY_HINT_NONE, "")
	_add_hint(KEY_OAUTH_CLIENT_SECRET, TYPE_STRING, PROPERTY_HINT_PASSWORD, "")
	_add_hint(KEY_FULL_DRIVE_SCOPE, TYPE_BOOL, PROPERTY_HINT_NONE, "")
	_add_hint(KEY_VAULT_ROOT_NAME, TYPE_STRING, PROPERTY_HINT_NONE, "")
	_add_hint(KEY_LAST_SESSION_ID, TYPE_STRING, PROPERTY_HINT_NONE, "")
	_add_hint(KEY_MCP_ENABLED, TYPE_BOOL, PROPERTY_HINT_NONE, "")


func _add_hint(key: String, type: int, hint: int, hint_string: String) -> void:
	if _editor_settings == null:
		return
	_editor_settings.add_property_info({
		"name": key,
		"type": type,
		"hint": hint,
		"hint_string": hint_string,
	})


func get_value(key: String, fallback: Variant = null) -> Variant:
	var default_val: Variant = fallback
	if default_val == null and DEFAULTS.has(key):
		default_val = DEFAULTS[key]
	if _using_editor_settings and _editor_settings != null:
		if _editor_settings.has_setting(key):
			return _editor_settings.get_setting(key)
		return default_val
	var section_key: PackedStringArray = _split_key(key)
	return _fallback_config.get_value(section_key[0], section_key[1], default_val)


func set_value(key: String, value: Variant) -> void:
	if _using_editor_settings and _editor_settings != null:
		_editor_settings.set_setting(key, value)
		return
	var section_key: PackedStringArray = _split_key(key)
	_fallback_config.set_value(section_key[0], section_key[1], value)
	_fallback_config.save(FALLBACK_CONFIG_PATH)


func _split_key(key: String) -> PackedStringArray:
	var slash_idx: int = key.find("/")
	if slash_idx == -1:
		return PackedStringArray(["antigravity_ultra", key])
	return PackedStringArray([key.substr(0, slash_idx), key.substr(slash_idx + 1)])


func get_agy_executable() -> String:
	var configured: String = str(get_value(KEY_AGY_EXECUTABLE, "")).strip_edges()
	if not configured.is_empty():
		return configured
	return discover_agy_executable()


static func discover_agy_executable() -> String:
	var os_name: String = OS.get_name()
	var candidates: PackedStringArray = PackedStringArray()

	if os_name == "Windows":
		var out: Array = []
		var code: int = OS.execute("where", PackedStringArray(["agy"]), out, false)
		if code == 0 and out.size() > 0:
			for raw_line in str(out[0]).split("\n", false):
				var candidate: String = raw_line.strip_edges()
				if not candidate.is_empty() and FileAccess.file_exists(candidate):
					return candidate
		var local_app_data: String = OS.get_environment("LOCALAPPDATA")
		var user_profile: String = OS.get_environment("USERPROFILE")
		if not local_app_data.is_empty():
			candidates.append(local_app_data.path_join("agy/bin/agy.exe"))
			candidates.append(local_app_data.path_join("Programs/agy/agy.exe"))
		if not user_profile.is_empty():
			candidates.append(user_profile.path_join(".gemini/bin/agy.exe"))
			candidates.append(user_profile.path_join(".local/bin/agy.exe"))
	else:
		var out: Array = []
		var code: int = OS.execute("which", PackedStringArray(["agy"]), out, false)
		if code == 0 and out.size() > 0:
			var first_line: String = str(out[0]).split("\n", false)[0].strip_edges()
			if not first_line.is_empty() and FileAccess.file_exists(first_line):
				return first_line
		var home_dir: String = OS.get_environment("HOME")
		if not home_dir.is_empty():
			candidates.append(home_dir.path_join(".gemini/bin/agy"))
			candidates.append(home_dir.path_join(".local/bin/agy"))
			candidates.append(home_dir.path_join(".agy/bin/agy"))
		candidates.append("/opt/antigravity/bin/agy")
		candidates.append("/usr/local/bin/agy")
		candidates.append("/opt/homebrew/bin/agy")
		candidates.append("/usr/bin/agy")

	for path in candidates:
		if FileAccess.file_exists(path):
			return path
	return ""


static func get_project_cwd() -> String:
	var raw_path: String = ProjectSettings.globalize_path("res://").replace("\\", "/")
	if raw_path.length() > 3 and raw_path.ends_with("/"):
		raw_path = raw_path.left(raw_path.length() - 1)
	elif raw_path.length() > 1 and raw_path.ends_with("/") and not raw_path.ends_with(":/"):
		raw_path = raw_path.left(raw_path.length() - 1)
	return raw_path


static func _derive_machine_key() -> String:
	var raw_id: String = OS.get_unique_id()
	if raw_id.is_empty():
		raw_id = OS.get_environment("USER") + "|" + OS.get_environment("USERNAME") + "|" + OS.get_name()
	var seed_text: String = "godot48-antigravity-ultra-v1::" + raw_id + "::" + OS.get_user_data_dir()
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(seed_text.to_utf8_buffer())
	return ctx.finish().hex_encode()


static func save_encrypted_oauth_tokens(data: Dictionary) -> Error:
	var file: FileAccess = FileAccess.open_encrypted_with_pass(
		OAUTH_ENCRYPTED_PATH,
		FileAccess.WRITE,
		_derive_machine_key()
	)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(data))
	file.close()
	return OK


static func load_encrypted_oauth_tokens() -> Dictionary:
	if not FileAccess.file_exists(OAUTH_ENCRYPTED_PATH):
		return {}
	var file: FileAccess = FileAccess.open_encrypted_with_pass(
		OAUTH_ENCRYPTED_PATH,
		FileAccess.READ,
		_derive_machine_key()
	)
	if file == null:
		return {}
	var text: String = file.get_as_text()
	file.close()
	if text.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(text)
	if parsed is Dictionary:
		return parsed
	return {}


static func clear_encrypted_oauth_tokens() -> Error:
	if not FileAccess.file_exists(OAUTH_ENCRYPTED_PATH):
		return OK
	var abs_path: String = ProjectSettings.globalize_path(OAUTH_ENCRYPTED_PATH)
	return DirAccess.remove_absolute(abs_path)
