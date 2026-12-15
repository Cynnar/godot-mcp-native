@tool
extends VBoxContainer
## Bottom-panel UI: server status plus one-click setup snippets for each client.

# Server name used in the generated client configs. Deliberately not plain
# "godot" so it does not collide with other Godot MCP servers people may have.
const CLIENT_SERVER_NAME := "godot-native"

var _status_label := Label.new()
var _url_label := Label.new()
var _buttons: Array[Button] = []
var _port := 0
var _preferred_port := 6550
var _port_spin := SpinBox.new()
var _read_only_check := CheckButton.new()
var _log_view := RichTextLabel.new()
var _registry = null
var _log_dirty := false
var _add_button := Button.new()
var _cli_status := Label.new()
var _worker := Thread.new()

## Emitted when the user flips the read-only switch.
signal read_only_toggled(enabled: bool)

## Emitted when the user applies a new port number.
signal port_change_requested(port: int)


func _init() -> void:
	name = "MCP"
	var title := Label.new()
	title.text = "Godot MCP Native"
	add_child(title)
	add_child(_status_label)
	add_child(_url_label)
	_read_only_check.text = "Read-only mode (block all changes)"
	_read_only_check.tooltip_text = "When on, AI clients can read the project but every tool that changes it, runs the game or edits files is refused."
	_read_only_check.toggled.connect(func(on: bool): read_only_toggled.emit(on))
	add_child(_read_only_check)
	var port_row := HBoxContainer.new()
	var port_label := Label.new()
	port_label.text = "Port (saved in project.godot):"
	port_row.add_child(port_label)
	_port_spin.min_value = 1024
	_port_spin.max_value = 65535
	_port_spin.step = 1
	_port_spin.value = _preferred_port
	port_row.add_child(_port_spin)
	var apply_button := Button.new()
	apply_button.text = "Apply"
	apply_button.tooltip_text = "Restart the server on this port. Clients configured for the old port must be updated with the copy buttons below."
	apply_button.pressed.connect(func(): port_change_requested.emit(int(_port_spin.value)))
	port_row.add_child(apply_button)
	add_child(port_row)
	var code_row := HBoxContainer.new()
	_add_copy_button("Copy Claude Code command", _claude_code_command, code_row)
	_add_button.text = "Add to Claude Code"
	_add_button.tooltip_text = "Runs the command for you, in this project's folder. Checks first whether godot-native is already set up and only changes it if the URL is different."
	_add_button.pressed.connect(_on_add_pressed)
	code_row.add_child(_add_button)
	add_child(code_row)
	_cli_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_cli_status)
	_add_copy_button("Copy Claude Desktop config", _claude_desktop_config)
	_add_copy_button("Copy Claude Desktop entry only (to merge into an existing config)", _claude_desktop_entry)
	var log_title := Label.new()
	log_title.text = "Tool calls (newest at the bottom)"
	add_child(log_title)
	_log_view.bbcode_enabled = true
	_log_view.scroll_following = true
	_log_view.selection_enabled = true
	_log_view.custom_minimum_size = Vector2(0, 140)
	_log_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_log_view)
	var clear_button := Button.new()
	clear_button.text = "Clear call log"
	clear_button.pressed.connect(_on_clear_pressed)
	add_child(clear_button)
	set_port(0)


## Connects the call log view to the tool registry.
func set_registry(registry) -> void:
	_registry = registry
	registry.call_log_changed.connect(func(): _log_dirty = true)
	_log_dirty = true
	set_process(true)


func _on_clear_pressed() -> void:
	if _registry != null:
		_registry.clear_call_log()


func _process(_delta: float) -> void:
	if _log_dirty:
		_log_dirty = false
		_refresh_log()


func _refresh_log() -> void:
	if _registry == null:
		return
	_log_view.clear()
	for entry in _registry.call_log:
		var color := "gray"
		var mark := "..."
		match str(entry["status"]):
			"ok":
				color = "green"
				mark = "ok %d ms" % int(entry["ms"])
			"error":
				color = "red"
				mark = "error %d ms" % int(entry["ms"])
			"blocked":
				color = "orange"
				mark = "BLOCKED (read-only)"
		var args_text := str(entry["args"]).replace("[", "[lb]")
		_log_view.append_text("[color=gray]%s[/color]  [b]%s[/b]  %s  [color=%s]%s[/color]\n" % [entry["time"], entry["tool"], args_text, color, mark])


## Sets the switch without emitting read_only_toggled.
func set_read_only(enabled: bool) -> void:
	_read_only_check.set_pressed_no_signal(enabled)


## Shows the port setting (the one the server tries first) in the spin box.
func set_preferred_port(port: int) -> void:
	_preferred_port = port
	_port_spin.set_value_no_signal(port)


## Pass the listening port, or 0 when the server is not running.
func set_port(port: int) -> void:
	_port = port
	if port > 0:
		_status_label.text = "Status: running on 127.0.0.1:%d" % port
		if port != _preferred_port:
			_status_label.text += " (port %d was busy)" % _preferred_port
		_url_label.text = "Endpoint: %s" % _endpoint_url()
	else:
		_status_label.text = "Status: not running (no free port found)"
		_url_label.text = ""
	for button in _buttons:
		button.disabled = port <= 0
	_add_button.disabled = port <= 0 or _worker.is_started()


func _add_copy_button(label: String, builder: Callable, parent: Node = null) -> void:
	var button := Button.new()
	button.text = label
	button.pressed.connect(func(): DisplayServer.clipboard_set(builder.call()))
	(parent if parent != null else self).add_child(button)
	_buttons.append(button)


func _exit_tree() -> void:
	if _worker.is_started():
		_worker.wait_to_finish()


func _on_add_pressed() -> void:
	if _port <= 0 or _worker.is_started():
		return
	_add_button.disabled = true
	_cli_status.text = "Talking to Claude Code..."
	_worker.start(_add_worker.bind(_endpoint_url()))


# Runs on a worker thread so the editor does not freeze while the CLI starts.
func _add_worker(url: String) -> void:
	_add_finished.call_deferred(_add_to_claude_code(url))


func _add_finished(message: String) -> void:
	_worker.wait_to_finish()
	_cli_status.text = message
	_add_button.disabled = _port <= 0


# Adds the server to Claude Code's local config for this project. If a server
# with the same name already exists it is left alone when the URL matches and
# replaced when it does not (for example after a port change).
func _add_to_claude_code(url: String) -> String:
	var version: Dictionary = _run_claude(["--version"])
	if int(version["code"]) != 0:
		return "Claude Code was not found on PATH. Install it, or use the copy button and run the command yourself.\n" + str(version["output"])
	var info: Dictionary = _run_claude(["mcp", "get", CLIENT_SERVER_NAME])
	var exists: bool = int(info["code"]) == 0
	if exists and url in str(info["output"]):
		return "Already set up: '%s' points at %s. Nothing to do." % [CLIENT_SERVER_NAME, url]
	if exists:
		var removed: Dictionary = _run_claude(["mcp", "remove", CLIENT_SERVER_NAME, "-s", "local"])
		if int(removed["code"]) != 0:
			return "'%s' already exists with a different URL and could not be replaced:\n%s" % [CLIENT_SERVER_NAME, removed["output"]]
	var added: Dictionary = _run_claude(["mcp", "add", "--transport", "http", CLIENT_SERVER_NAME, url])
	if int(added["code"]) != 0:
		return "Claude Code reported an error:\n%s" % added["output"]
	return "%s '%s' -> %s. Start a new Claude Code session to use it." % ["Updated" if exists else "Added", CLIENT_SERVER_NAME, url]


# Runs `claude <args>` from the project folder (Claude Code keys its local
# config by folder) and returns {code, output}.
func _run_claude(args: Array) -> Dictionary:
	var project_dir := ProjectSettings.globalize_path("res://").trim_suffix("/")
	var output: Array = []
	var code := -1
	if OS.get_name() == "Windows":
		var parts := PackedStringArray()
		for arg in args:
			parts.append(_ps_quote(str(arg)))
		var script := "Set-Location -LiteralPath %s -ErrorAction Stop; claude %s" % [_ps_quote(project_dir), " ".join(parts)]
		code = OS.execute("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script], output, true)
	else:
		var parts := PackedStringArray()
		for arg in args:
			parts.append(_sh_quote(str(arg)))
		var script := "cd %s && claude %s" % [_sh_quote(project_dir), " ".join(parts)]
		code = OS.execute("/bin/sh", ["-lc", script], output, true)
	return {"code": code, "output": "".join(output).strip_edges()}


func _ps_quote(text: String) -> String:
	return "'" + text.replace("'", "''") + "'"


func _sh_quote(text: String) -> String:
	return "'" + text.replace("'", "'\\''") + "'"


func _endpoint_url() -> String:
	return "http://127.0.0.1:%d/mcp" % _port


func _claude_code_command() -> String:
	return "claude mcp add --transport http %s %s" % [CLIENT_SERVER_NAME, _endpoint_url()]


func _desktop_server_entry() -> Dictionary:
	return {"command": "npx", "args": ["-y", "mcp-remote", _endpoint_url()]}


# Just the server entry, for people who already have other servers configured.
func _claude_desktop_entry() -> String:
	var text := JSON.stringify({CLIENT_SERVER_NAME: _desktop_server_entry()}, "  ")
	# Strip the outer braces so it can be pasted inside an existing "mcpServers" object.
	return text.trim_prefix("{\n").trim_suffix("\n}")


# Claude Desktop launches stdio servers from its config file, so the HTTP
# endpoint is reached through the mcp-remote bridge (needs Node.js).
func _claude_desktop_config() -> String:
	var config := {"mcpServers": {CLIENT_SERVER_NAME: _desktop_server_entry()}}
	return JSON.stringify(config, "  ")
