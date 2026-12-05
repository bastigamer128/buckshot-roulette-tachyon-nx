extends Node
# Controller additions. The game has its own controller mode (ControllerManager): D-pad moves the focus, A = ui_accept,
# B = ui_cancel, X = reset, + = exit game, ZL = free look. It swaps to it on any joypad button and back to mouse mode on
# mouse input (the engine's virtual mouse: right stick, ZR / ZL clicks, touch). The game leaves the left stick unbound,
# so here it acts as a second D-pad: it sends D-pad presses (hold to repeat), which also switch the game to controller mode.
# Loaded by NxMenu.gd, so it ships in nx_patch.pck as well. Idle while the Minus menu is open.

var menu: Node # NxMenu, set by the menu; its panel being visible disables this node
var stick_nav := true

const PRESS := 0.6 # stick deflection that counts as a direction
const RELEASE := 0.4 # must drop below this before the direction is released (hysteresis)
const REPEAT_DELAY := 0.4
const REPEAT_RATE := 0.15

var dir := -1 # JoyButton currently held through the stick, or -1
var stick := Vector2.ZERO # left stick, tracked from the input events (works for real and injected input alike)
var repeat_t := 0.0

func _ready():
	process_mode = Node.PROCESS_MODE_ALWAYS

func _menu_open() -> bool:
	return menu != null and menu.panel != null and menu.panel.visible

func _input(event):
	if event is InputEventJoypadButton and event.pressed and !_menu_open():
		# After the game has handled it (it switches to controller mode on joypad buttons).
		_ensure_focus.call_deferred()
	if event is InputEventJoypadMotion and event.device == 0:
		if event.axis == JOY_AXIS_LEFT_X:
			stick.x = event.axis_value
		elif event.axis == JOY_AXIS_LEFT_Y:
			stick.y = event.axis_value

func _process(delta):
	if !stick_nav or _menu_open() or get_tree().paused:
		_set_dir(-1)
		return
	var v := stick
	var want := dir
	if v.length() < RELEASE:
		want = -1
	elif v.length() >= PRESS:
		# Dominant axis picks the direction.
		if abs(v.x) > abs(v.y):
			want = JOY_BUTTON_DPAD_RIGHT if v.x > 0 else JOY_BUTTON_DPAD_LEFT
		else:
			want = JOY_BUTTON_DPAD_DOWN if v.y > 0 else JOY_BUTTON_DPAD_UP
	if want != dir:
		_set_dir(want)
		repeat_t = -REPEAT_DELAY
	elif dir != -1:
		# Repeat with real time, not game time (the game slows time down in places).
		repeat_t += delta / max(Engine.time_scale, 0.01)
		if repeat_t >= REPEAT_RATE:
			repeat_t -= REPEAT_RATE
			_send(dir, false)
			_send(dir, true)

# The game puts the controller selection on a phase's first button only when controller mode is already on as the phase
# starts (waiver, items, shotgun...). After a touch it is off, and the game's way back (its previous focus) points at a
# button of an earlier phase that is gone: nothing gets selected. Then select the first visible button of this phase.
# Multiplayer has its own copies of these scripts (MP_...): there the game also misses the shotgun button now and then
# (the turn starts while the screen is still coming back from a shot), and A did nothing for the rest of the turn.
# There the button the game meant (its previousFocus) is taken first.
func _ensure_focus():
	var cursors := _find_scripts("CursorManager.gd") + _find_scripts("MP_CursorManager.gd")
	var active := cursors.any(func(c): return c.controller_active)
	if !active and _refresh_found():
		# multiplayer adds the players' own cursor managers after the scene starts: the active one may be new
		cursors = _find_scripts("CursorManager.gd") + _find_scripts("MP_CursorManager.gd")
		active = cursors.any(func(c): return c.controller_active)
	if OS.get_environment("NX_DEBUG_FOCUS") == "1":
		var fo := get_viewport().gui_get_focus_owner()
		print("[nx focus] cursors=%d active=%s focus=%s visible=%s" % [cursors.size(), active, fo, fo.is_visible_in_tree() if fo else "-"])
	if !active:
		return
	var f := get_viewport().gui_get_focus_owner()
	if f != null and f.is_visible_in_tree():
		return
	if _rescue_focus():
		return
	# The scene may have gained its controller scripts since they were looked up (multiplayer adds the players' nodes
	# after the scene starts): look again once.
	if _refresh_found() and _rescue_focus():
		return
	# not in the game's lists (e.g. the credits' return button): any selectable control on screen
	for c in get_tree().current_scene.find_children("*", "Control", true, false):
		if _selectable(c):
			c.grab_focus()
			if OS.get_environment("NX_DEBUG_FOCUS") == "1":
				print("[nx focus] grabbed %s, owner now %s" % [c, get_viewport().gui_get_focus_owner()])
			return
	if OS.get_environment("NX_DEBUG_FOCUS") == "1":
		for c in get_tree().current_scene.find_children("*", "Control", true, false):
			if c.focus_mode != Control.FOCUS_NONE:
				print("[nx focus] candidate %s visible=%s mode=%d" % [c.name, c.is_visible_in_tree(), c.focus_mode])

func _rescue_focus() -> bool:
	for cm in _find_scripts("MP_ControllerManager.gd"):
		var p = cm.previousFocus
		if is_instance_valid(p) and _selectable(p):
			p.grab_focus()
			print("[nx focus] multiplayer: selected %s again" % p.name)
			return true
	for cm in _find_scripts("ControllerManager.gd") + _find_scripts("MP_ControllerManager.gd"):
		for b in cm.buttons:
			# single player: the button script sits on the button; multiplayer: on a child of it
			var c = b if b is Control else (b.get_parent() if is_instance_valid(b) else null)
			if _selectable(c):
				c.grab_focus()
				return true
	return false

func _selectable(c) -> bool:
	if !is_instance_valid(c) or !(c is Control) or !c.is_visible_in_tree() or c.focus_mode == Control.FOCUS_NONE:
		return false
	return !(c is BaseButton and c.disabled)

# Nodes with a given script in the current scene, looked up in one pass per scene (searching the whole scene, about
# 2000 nodes, on every button press cost frames on the Switch).
var found_scene := 0 # instance id of the scene the lookup is for
var found := {} # script file name -> [nodes]
var found_at := -100.0 # when the lookup was made (seconds)

func _find_scripts(script_name: String) -> Array:
	var scene := get_tree().current_scene
	if scene == null:
		return []
	if found_scene != scene.get_instance_id():
		found_scene = scene.get_instance_id()
		found.clear()
		found_at = Time.get_ticks_msec() / 1000.0
		for n in scene.find_children("*", "", true, false):
			var sc = n.get_script()
			if sc:
				var file: String = sc.resource_path.get_file()
				if !found.has(file):
					found[file] = []
				found[file].append(n)
	return found.get(script_name, []).filter(func(n): return is_instance_valid(n))

# Looks the scene up again on the next _find_scripts call, at most every 2 s.
func _refresh_found() -> bool:
	if Time.get_ticks_msec() / 1000.0 - found_at < 2.0:
		return false
	found_scene = 0
	return true

func _set_dir(b: int):
	if b == dir:
		return
	if dir != -1:
		_send(dir, false)
	dir = b
	if dir != -1:
		_send(dir, true)

func _send(b: int, pressed: bool):
	var ev := InputEventJoypadButton.new()
	ev.device = 0
	ev.button_index = b
	ev.pressed = pressed
	ev.pressure = 1.0 if pressed else 0.0
	Input.parse_input_event(ev)
