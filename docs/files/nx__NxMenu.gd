extends CanvasLayer
# "Buckshot Roulette NX" menu, toggled with + (or - with "Swap + and -" off; the engine swaps the buttons, the menu
# always listens to JOY_BUTTON_BACK). Pauses the game (not in multiplayer). L/R switch tabs.
# GRAPHICS: 30 fps lock, 3D render scale (manual or dynamic), sharpening, low lighting, fps overlay.
# CONTROLS: left stick navigation, swap + and -, controls help.  ONLINE: multiplayer codes.
# Only Switch-specific settings: everything else is the game's own OPTIONS (which hides its PC-only window and device
# choices on the Switch, see _hide_pc_options).
# Settings are saved to sdmc:/switch/buckshot_roulette/nx_settings.cfg when the menu closes (only when one changed).

const CFG_PATH := "sdmc:/switch/buckshot_roulette/nx_settings.cfg"
const SCALE_MIN := 0.5
const SCALE_MAX := 1.0
const SCALE_STEP := 0.05
const DEBUG_FILE := "sdmc:/switch/buckshot_roulette/nx_debug.txt"

var lock30 := true
# 3D render scale. The game renders into a 960x540 viewport (stretch mode "viewport") that is scaled to the screen,
# so the 3D cost is the same docked (1080p) and handheld (720p): one setting covers both.
var rscale := 0.7
var dynamic := false
var sharpness := 0.5
var dyn_min := 0.6 # lowest 3D scale dynamic resolution may use (Switch: 0.8 cannot hold 30 in the corridor; saved as dyn_min_v2)
var overlay := false
var stick_nav := true
var swap_plus_minus := true # + opens this menu, - is the game's pause/exit (engine swaps the two buttons)
var lbl_controls_help: Label
# brightest lights kept per object: the pack's override.cfg sets it (6); part of the shader warm-up key
var lights_per_object := int(ProjectSettings.get_setting("rendering/limits/opengl/max_lights_per_object", 6))
var low_lighting := true
var compat: Node
var verbose := false # extra [nx] log lines; on when nx_debug.txt exists
var controls: Node

var panel: PanelContainer
var tabs: TabContainer
var slider: HSlider
var lbl_scale: Label
var lbl_info: Label
var lbl_overlay: Label
var first_focus := {} # tab index -> Control
var was_paused := false

# dynamic resolution state
var dyn_scale := 0.7
var miss_times: Array = []
var ok_time := 0.0
var cooldown := 0.0
var block_up_until := 0.0
var last_up_at := -100.0
# A step down is checked once the new scale has run for a while: if frames did not get faster (the slow part is not the
# number of pixels, e.g. the multiplayer table), the step is undone and no further steps down are tried for a while.
var check_at := -1.0 # when to compare, or -1
var check_ms := 0.0 # frame time before the step
var block_down_until := 0.0
var now := 0.0
var fps_acc := 0.0
var fps_frames := 0
var fps_value := 0.0
var ms_value := 0.0
var worst_ms := 0.0 # slowest frame in the last 0.5 s window (shows stutter that the average hides)
var win_worst := 0.0
var last_usec := 0
var spike_ms := 0.0 # a slow frame: the next frame logs what Godot measured for it
# Renderer switches (fixed: measured on the Switch, see docs/ADVANCED.md)
var dev_light_threshold := 0.0 # drop lights fainter than this fraction of the object's brightest
var dev_depth_prepass := true # on: faster since the dkgl barrier work (DEV test 2026-11: table 48 -> 60 fps, corridor 25.8 -> 28.6); saved as depth_prepass_v3
var dev_anisotropy := 2 # the game's own setting (4x)
var dev_screen_filters := true
var dev_merge_filters := true # one pass instead of the game's two post-processing passes (same picture)
var warmup_key := "" # NxWarmup key of the last completed shader warm-up ("" = run it on the next start)
var warmup_keys := {} # every renderer's warm-up key (the deko3d test build shares this settings file)
var warmup: Node # running warm-up, or null
var preload_node: Node

func _ready():
	layer = 127
	process_mode = Node.PROCESS_MODE_ALWAYS
	verbose = FileAccess.file_exists(DEBUG_FILE)
	_quiet_packets.call_deferred()
	if _is_deko():
		# deko3d is about three times faster: a steady 30 at full 3D resolution. Dynamic resolution is off by default (for
		# players who turn the 30 lock off); its floor stays at 75 %.
		lock30 = true
		rscale = 1.0
		dynamic = false
		dyn_min = 0.75
	_load()
	if OS.has_environment("NX_LOW_LIGHTING"): # test aid (PC reference renders)
		low_lighting = OS.get_environment("NX_LOW_LIGHTING") == "1"
	if ResourceLoader.exists("res://nx/NxControls.gd"):
		controls = load("res://nx/NxControls.gd").new()
		controls.name = "NxControls"
		controls.menu = self
		add_child(controls)
	_build_ui()
	_apply_all()
	# Per-object fade (GeometryInstance3D.transparency) emulation for the OpenGL renderer; script lives in the patch pack.
	if ResourceLoader.exists("res://nx/NxCompat.gd"):
		var nc = load("res://nx/NxCompat.gd").new()
		nc.name = "NxCompat"
		nc.verbose = verbose
		nc.low_lighting = low_lighting
		nc.screen_filters = dev_screen_filters
		nc.merge_filters = dev_merge_filters
		compat = nc
		add_child(nc)
	_maybe_warmup.call_deferred()

# Every scene change of the game comes here (tools/make_switch_pck.py points the game's change_scene_to_file calls at
# it): "Loading..." is drawn first, then the next scene loads (which blocks the main thread until it is in memory).
func nx_change_scene(path: String) -> void:
	if preload_node:
		preload_node.show_loading()
	await get_tree().process_frame
	await get_tree().process_frame
	get_tree().change_scene_to_file(path)

# Background loading of the next scenes (after the warm-up, which reads the same scenes itself and hands them over).
func _start_preload(adopt: Dictionary = {}):
	if preload_node or !ResourceLoader.exists("res://nx/NxPreload.gd") or OS.get_environment("NX_NO_PRELOAD") == "1":
		return
	var script = load("res://nx/NxPreload.gd")
	if script == null or !script.can_instantiate():
		return
	preload_node = script.new()
	preload_node.adopted = adopt
	preload_node.name = "NxPreload"
	preload_node.verbose = verbose
	add_child(preload_node)

# Shader warm-up on the first start, and again when the engine, the light cap or low lighting changed.
func _maybe_warmup():
	if !ResourceLoader.exists("res://nx/NxWarmup.gd") or OS.get_environment("NX_SKIP_WARMUP") == "1":
		_start_preload()
		return
	var script = load("res://nx/NxWarmup.gd")
	if script == null or !script.can_instantiate():
		_start_preload() # never let a broken warm-up take background loading down with it
		return
	var k: String = script.key(lights_per_object, low_lighting)
	if k == warmup_key and OS.get_environment("NX_FORCE_WARMUP") != "1":
		_start_preload()
		return
	warmup = script.new()
	if warmup == null:
		_start_preload()
		return
	warmup.name = "NxWarmup"
	add_child(warmup)
	warmup.finished.connect(func():
		var scenes: Dictionary = warmup.scenes
		warmup = null
		warmup_key = k
		_save()
		_start_preload(scenes))
	warmup.start()
	await get_tree().process_frame
	await get_tree().process_frame # let the "Preparing shaders" screen show before collecting
	warmup.begin()
# ---------------- settings ----------------
# The game logs every network packet twice, as long lines: each line is an SD card write, and frames with packets took
# 20-30 ms in the game's packet code. Its other multiplayer lines (turns, deaths, items) still show what happened.
func _quiet_packets():
	var gv = get_node_or_null("/root/GlobalVariables")
	if gv and "printing_packets" in gv:
		gv.printing_packets = false

static func _is_deko() -> bool:
	return RenderingServer.get_video_adapter_name().contains("deko3d")

# The deko3d test build keeps its own graphics settings (it shares this file with the Zink build, which needs others).
static func _gfx_section() -> String:
	return "nx_deko" if _is_deko() else "nx"

# Where this renderer's warm-up key is kept: the deko3d build compiles its own shaders (uam), so it warms up separately.
static func _warmup_slot() -> String:
	return "key_dkgl" if _is_deko() else "key"

func _load():
	var c := ConfigFile.new()
	var gfx := _gfx_section()
	if c.load(CFG_PATH) == OK:
		lock30 = c.get_value(gfx, "lock30", lock30)
		rscale = clamp(float(c.get_value(gfx, "scale", rscale)), SCALE_MIN, SCALE_MAX)
		dynamic = c.get_value(gfx, "dynamic", dynamic)
		overlay = c.get_value("nx", "overlay", overlay)
		sharpness = clamp(float(c.get_value("nx", "sharpness", sharpness)), 0.0, 1.0)
		dyn_min = clamp(float(c.get_value(gfx, "dyn_min_v2", dyn_min)), SCALE_MIN, SCALE_MAX)
		stick_nav = c.get_value("nx", "stick_nav", stick_nav)
		swap_plus_minus = c.get_value("nx", "swap_plus_minus", swap_plus_minus)
		low_lighting = c.get_value(gfx, "low_lighting", low_lighting)
		for slot in (c.get_section_keys("warmup") if c.has_section("warmup") else []):
			warmup_keys[slot] = c.get_value("warmup", slot, "")
		warmup_key = warmup_keys.get(_warmup_slot(), "")
	dyn_scale = rscale # dynamic resolution starts from the chosen 3D scale

func _save():
	var c := ConfigFile.new()
	var loaded := c.load(CFG_PATH) == OK # keep what the other build saved (its graphics section, its warm-up key)
	var before := c.encode_to_text()
	var gfx := _gfx_section()
	c.set_value(gfx, "lock30", lock30)
	c.set_value(gfx, "scale", rscale)
	c.set_value(gfx, "dynamic", dynamic)
	c.set_value("nx", "overlay", overlay)
	c.set_value("nx", "sharpness", sharpness)
	c.set_value(gfx, "dyn_min_v2", dyn_min)
	c.set_value("nx", "stick_nav", stick_nav)
	c.set_value("nx", "swap_plus_minus", swap_plus_minus)
	c.set_value(gfx, "low_lighting", low_lighting)
	warmup_keys[_warmup_slot()] = warmup_key
	# settings of earlier versions that are gone now (cheats, per-bus volume, lights per object, DEV tab)
	for k in ["show_shells", "bus_volume", "lights_per_object"]:
		if c.has_section_key("nx", k):
			c.erase_section_key("nx", k)
	if c.has_section("dev"):
		c.erase_section("dev")
	for slot in warmup_keys:
		c.set_value("warmup", slot, warmup_keys[slot])
	if loaded and c.encode_to_text() == before:
		return OK # nothing changed: no write to the SD card
	var err := c.save(CFG_PATH)
	if err != OK or verbose:
		print("[nx menu] saved settings: ", err)
	return err

func _apply_all():
	ProjectSettings.set_setting("nx/sharpness", sharpness)
	_apply_lock()
	_set_scale(dyn_scale if dynamic else rscale)
	lbl_overlay.visible = overlay
	_apply_controls()
	_apply_dev()

func _apply_lock():
	ProjectSettings.set_setting("nx/swap_interval", 2 if lock30 else 1)
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
	_reset_dynamic()

# Engine-side renderer switches are polled by the GLES3 renderer every frame (rasterizer_scene_gles3.cpp _nx_poll_settings).
func _apply_dev():
	ProjectSettings.set_setting("nx/light_threshold", dev_light_threshold)
	ProjectSettings.set_setting("nx/depth_prepass", dev_depth_prepass)
	ProjectSettings.set_setting("nx/anisotropy", dev_anisotropy)
	if compat:
		compat.set_screen_filters(dev_screen_filters)
		compat.set_merge_filters(dev_merge_filters)

func _set_overlay(on: bool):
	overlay = on
	lbl_overlay.visible = on

# Button names for the hints: the menu opens with + when swapped, - otherwise; the game's pause/exit is the other one.
func _menu_btn() -> String:
	return "+" if swap_plus_minus else "-"

func _game_btn() -> String:
	return "-" if swap_plus_minus else "+"

func _controls_help() -> String:
	return ("Controller: D-pad / left stick select, A confirm, B back, X reset, %s pause/exit.\n" % _game_btn()
		+ "Mouse: right stick moves the cursor, ZR click. Or tap the screen.\n"
		+ "The game switches between the two by itself. %s opens this menu." % _menu_btn())

func _apply_controls():
	ProjectSettings.set_setting("nx/swap_plus_minus", swap_plus_minus)
	if lbl_controls_help:
		lbl_controls_help.text = _controls_help()
	if controls:
		controls.stick_nav = stick_nav

func _set_scale(s: float):
	var root := get_tree().root
	if not is_equal_approx(root.scaling_3d_scale, s):
		print("[nx scale] 3D scale %.2f -> %.2f at frame %d" % [root.scaling_3d_scale, s, Engine.get_frames_drawn()])
	root.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	root.scaling_3d_scale = s

# ---------------- UI helpers ----------------
func _check(parent: Control, text: String, on: bool, cb: Callable) -> CheckBox:
	var c := CheckBox.new()
	c.text = text
	c.button_pressed = on
	c.toggled.connect(cb)
	parent.add_child(c)
	return c

func _button(parent: Control, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.pressed.connect(cb)
	parent.add_child(b)
	return b

func _slider_row(parent: Control, label: Label, lo: float, hi: float, step: float, value: float, cb: Callable) -> HSlider:
	var h := HBoxContainer.new()
	label.custom_minimum_size = Vector2(250, 0)
	h.add_child(label)
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = value
	s.custom_minimum_size = Vector2(220, 24)
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	s.focus_mode = Control.FOCUS_ALL
	_style_slider(s)
	s.value_changed.connect(cb)
	h.add_child(s)
	parent.add_child(h)
	return s

# The game's theme draws the slider track almost invisibly: at the lowest value only the knob shows and the slider
# looks like a broken checkbox. Explicit track (grey, light border) and fill (white, up to the knob).
var slider_track: StyleBoxFlat
var slider_fill: StyleBoxFlat
func _style_slider(s: HSlider):
	if slider_track == null:
		slider_track = StyleBoxFlat.new()
		slider_track.bg_color = Color(0.15, 0.15, 0.15)
		slider_track.border_color = Color(0.55, 0.55, 0.55)
		slider_track.set_border_width_all(1)
		slider_track.set_corner_radius_all(3)
		slider_track.content_margin_top = 3
		slider_track.content_margin_bottom = 3
		slider_fill = StyleBoxFlat.new()
		slider_fill.bg_color = Color(0.85, 0.85, 0.85)
		slider_fill.set_corner_radius_all(3)
		slider_fill.content_margin_top = 3
		slider_fill.content_margin_bottom = 3
	s.add_theme_stylebox_override("slider", slider_track)
	s.add_theme_stylebox_override("grabber_area", slider_fill)
	s.add_theme_stylebox_override("grabber_area_highlight", slider_fill)

func _page(name: String) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.name = name
	v.add_theme_constant_override("separation", 6)
	tabs.add_child(v)
	return v

# ---------------- UI ----------------
func _build_ui():
	panel = PanelContainer.new()
	panel.position = Vector2(40, 30)
	panel.custom_minimum_size = Vector2(560, 0)
	panel.visible = false
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.88)
	sb.border_color = Color(0.8, 0.8, 0.8)
	sb.set_border_width_all(2)
	sb.set_content_margin_all(14)
	panel.add_theme_stylebox_override("panel", sb)
	add_child(panel)

	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	panel.add_child(v)

	var title := Label.new()
	title.text = "BUCKSHOT ROULETTE NX"
	title.add_theme_font_size_override("font_size", 22)
	v.add_child(title)

	tabs = TabContainer.new()
	tabs.focus_mode = Control.FOCUS_NONE
	tabs.custom_minimum_size = Vector2(640, 280) # fixed size: the panel was laid out wrong the first time it opened
	tabs.tab_changed.connect(func(_t): call_deferred("_focus_tab")) # the new page is visible only after this signal
	v.add_child(tabs)

	_build_graphics_tab()
	_build_controls_tab()
	_build_online_tab()
	_build_footer(v)
	_build_overlays()
	_refresh()

func _build_graphics_tab():
	var g := _page("GRAPHICS")
	first_focus[0] = _check(g, "Lock 30 fps", lock30, func(on): lock30 = on; _apply_lock())
	_check(g, "Dynamic resolution", dynamic, func(on):
		dynamic = on
		dyn_scale = rscale
		_reset_dynamic()
		_set_scale(dyn_scale if dynamic else rscale)
		_refresh())
	lbl_scale = Label.new()
	slider = _slider_row(g, lbl_scale, SCALE_MIN, SCALE_MAX, SCALE_STEP, rscale, func(val):
		rscale = val
		dyn_scale = val
		_reset_dynamic()
		_set_scale(rscale)
		_refresh())
	var lbl_min := Label.new()
	lbl_min.text = "Dynamic: lowest 3D scale %d%%" % round(dyn_min * 100)
	_slider_row(g, lbl_min, SCALE_MIN, SCALE_MAX, SCALE_STEP, dyn_min, func(val):
		dyn_min = val
		if dyn_scale < dyn_min:
			dyn_scale = dyn_min
			if dynamic:
				_set_scale(dyn_scale)
		lbl_min.text = "Dynamic: lowest 3D scale %d%%" % round(val * 100)
		_refresh())
	var lbl_sharp := Label.new()
	lbl_sharp.text = "Sharpening %d%%" % round(sharpness * 100)
	_slider_row(g, lbl_sharp, 0.0, 1.0, 0.1, sharpness, func(val):
		sharpness = val
		ProjectSettings.set_setting("nx/sharpness", val)
		lbl_sharp.text = "Sharpening %d%%" % round(val * 100))
	_check(g, "Low lighting quality (no shine, faster)", low_lighting, func(on):
		low_lighting = on
		if compat:
			compat.set_low_lighting(on))
	_check(g, "Show fps and resolution", overlay, _set_overlay)

func _build_controls_tab():
	var k := _page("CONTROLS")
	first_focus[1] = _check(k, "Left stick moves the selection (like the D-pad)", stick_nav, func(on): stick_nav = on; _apply_controls())
	_check(k, "Swap + and - (+ opens this menu, - is the game's pause/exit)", swap_plus_minus, func(on): swap_plus_minus = on; _apply_controls())
	var help := Label.new()
	help.text = _controls_help()
	help.modulate = Color(0.7, 0.7, 0.7)
	lbl_controls_help = help
	k.add_child(help)


# Multiplayer over codes (the Steam stand-in, res://nx/SteamNet.gd): the host's code comes from the game's own lobby
# screen ("copy lobby ID" shows it). A player whose host cannot be reached reads their own code here, and the host
# lets them in with it (their router then accepts the connection).
var lbl_mycode: Label
var lbl_mp_status: Label

func _build_online_tab():
	var o := _page("ONLINE")
	var help := Label.new()
	help.text = "Host and join in MULTIPLAYER in the main menu\n(host: COPY LOBBY ID shows your code; others: JOIN WITH PASTED ID).\nPlayer from another network can't join? Many routers need this every time:\nthey send you their code (Show my code), you enter it below, then they join."
	help.modulate = Color(0.8, 0.8, 0.8)
	o.add_child(help)
	var name_btn: Button = null
	var stn = get_node_or_null("/root/Steam")
	if OS.get_name() == "Switch" and stn and stn.has_method("nx_pick_user"):
		lbl_name = Label.new()
		o.add_child(lbl_name)
		name_btn = _button(o, "Choose user (your multiplayer name)", func():
			if stn.nx_pick_user():
				name_changed = true
				_refresh_online())
	lbl_mycode = Label.new()
	o.add_child(lbl_mycode)
	first_focus[2] = _button(o, "Show my code", func():
		var st = get_node_or_null("/root/Steam")
		if st and st.has_method("nx_open"):
			st.nx_open()
		lbl_mp_status.text = "Looking up your internet address..."
		for i in 12:
			await get_tree().create_timer(0.5, true, false, true).timeout
			if st and st.nx_my_code() > 0:
				break
		_refresh_online()
		var code: int = st.nx_my_code() if st else 0
		lbl_mp_status.text = "Give this code to the host." if code > 0 else "No internet address found (no connection, or the network blocks it).")
	_button(o, "Host: let a player in with their code", func():
		var st = get_node_or_null("/root/Steam")
		var code := DisplayServer.clipboard_get().strip_edges()
		if code.is_empty():
			return
		if st and st.has_method("nx_add_player_code") and code.length() == 18 and code.is_valid_int() and st.nx_add_player_code(int(code)):
			lbl_mp_status.text = "Letting in %s for a minute: they can join now." % code
		else:
			lbl_mp_status.text = "That is not a valid code (18 digits).")
	if name_btn:
		first_focus[2] = name_btn
	var note := Label.new()
	note.text = "Only needed when a player cannot join: they tap Show my code,\nthe host enters it here, then they join again."
	note.modulate = Color(0.7, 0.7, 0.7)
	o.add_child(note)
	var st0 = get_node_or_null("/root/Steam")
	if st0 and st0.has_method("nx_forced_port"):
		_check(o, "My router forwards port 41950 to this Switch", st0.nx_forced_port(), func(on: bool):
			st0.nx_set_forced_port(on)
			_refresh_online())
		var fnote := Label.new()
		fnote.text = "Only for a port forward set up by hand in the router (UDP 41950):\nyour code then always uses that port. Host again after changing it."
		fnote.modulate = Color(0.7, 0.7, 0.7)
		o.add_child(fnote)
	lbl_mp_status = Label.new()
	o.add_child(lbl_mp_status)
	_refresh_online()

var lbl_name: Label
var name_changed := false # picked here: in use from the next lobby on
func _refresh_online():
	if lbl_mycode == null:
		return
	var st = get_node_or_null("/root/Steam")
	if lbl_name and st:
		# refreshed on every opening: the lobby's own prompt may have picked a user since
		lbl_name.text = "Your name: %s%s" % [st.getPersonaName(), " (from the next lobby on)" if name_changed else ""]
	var code: int = st.nx_my_code() if st and st.has_method("nx_my_code") else 0
	lbl_mycode.text = "Your code: %s" % (str(code) if code > 0 else "(tap Show my code)")

func _build_footer(v: VBoxContainer):
	var foot := HBoxContainer.new()
	lbl_info = Label.new()
	lbl_info.modulate = Color(0.75, 0.75, 0.75)
	foot.add_child(lbl_info)
	v.add_child(foot)

# The fps overlay and the shell reveal, drawn outside the menu panel.
func _build_overlays():
	lbl_overlay = Label.new()
	lbl_overlay.position = Vector2(8, 4)
	lbl_overlay.add_theme_color_override("font_outline_color", Color.BLACK)
	lbl_overlay.add_theme_constant_override("outline_size", 4)
	add_child(lbl_overlay)

func _refresh():
	var sc: float = dyn_scale if dynamic else rscale
	var vp := get_tree().root.get_visible_rect().size
	lbl_scale.text = "3D scale %d%%  (%dx%d)%s" % [round(sc * 100), round(vp.x * sc), round(vp.y * sc), " auto" if dynamic else ""]
	slider.editable = !dynamic

func _relayout():
	panel.reset_size()

func _focus_tab():
	if !panel.visible:
		return # never take focus from the game while the menu is closed (the D-pad would go to a hidden control)
	var f = first_focus.get(tabs.current_tab)
	if f:
		f.grab_focus()

func _toggle_menu():
	panel.visible = !panel.visible
	var tree := get_tree()
	if panel.visible:
		was_paused = tree.paused
		# single player only: pausing one side of an online match would stall it (the other player keeps going)
		if !_in_multiplayer():
			tree.paused = true
		_refresh()
		_refresh_online()
		lbl_info.text = "D-pad: move   Left/Right: change slider   A: select   L/R: tab   %s: close" % _menu_btn()
		panel.reset_size()
		_relayout.call_deferred()
		_focus_tab()
	else:
		tree.paused = was_paused
		_save()
		var f := panel.get_viewport().gui_get_focus_owner()
		if f:
			f.release_focus()

func _in_multiplayer() -> bool:
	var sc := get_tree().current_scene
	return sc != null and sc.scene_file_path.begins_with("res://multiplayer/")

func _input(event):
	if not (event is InputEventJoypadButton):
		return
	if event.button_index == JOY_BUTTON_BACK:
		if warmup != null:
			get_viewport().set_input_as_handled()
			return
		if event.pressed:
			_toggle_menu()
		get_viewport().set_input_as_handled()
	elif panel.visible and event.pressed and (event.button_index == JOY_BUTTON_LEFT_SHOULDER or event.button_index == JOY_BUTTON_RIGHT_SHOULDER):
		var d := -1 if event.button_index == JOY_BUTTON_LEFT_SHOULDER else 1
		tabs.current_tab = (tabs.current_tab + d + tabs.get_tab_count()) % tabs.get_tab_count()
		get_viewport().set_input_as_handled()

# The game's OPTIONS screens have PC-only choices that do nothing on a Switch (always full screen; the port switches
# between controller and touch/cursor by itself): windowed/fullscreen under AUDIO/VIDEO and the device choice under
# CONTROLLER (REBINDING stays). Their buttons, pictures and selection brackets are hidden; the game only fades them
# (modulate), never shows them again. Focus neighbours that point at a hidden button pass on to its own neighbour.
var last_scene: Node
const PC_OPTIONS := {
	"Camera/dialogue UI/menu ui/options_audio video": ["option monitor_windowed", "option monitor_fullscreen",
		"bracket selection_windowed", "bracket selection_fullscreen", "true button_windowed", "true button_fullscreen"],
	"Camera/dialogue UI/menu ui/options_controller": ["device controller", "device mouse", "select device",
		"bracket selection_controller", "bracket selection_mouse", "true button_controller enable", "true button_mouse enable"],
}
func _hide_pc_options(sc: Node):
	var hidden := 0
	for parent in PC_OPTIONS:
		for n in PC_OPTIONS[parent]:
			var c := sc.get_node_or_null(NodePath(parent + "/" + n))
			if c is CanvasItem:
				c.visible = false
				hidden += 1
	# where the game puts the focus when a screen opens: never on a hidden button
	var mm: Node = null
	for n in sc.find_children("*", "", true, false):
		var scr = n.get_script()
		if scr and str(scr.resource_path).ends_with("MenuManager.gd"):
			mm = n
			break
	if mm:
		for f in [["firstFocus_audioVideo", "options_audio video/true button_increase"], ["firstFocus_controller", "options_controller/true button_rebinding"]]:
			var cur = mm.get(f[0])
			if cur is Control and !cur.visible:
				var to := sc.get_node_or_null(NodePath("Camera/dialogue UI/menu ui/" + f[1]))
				if to:
					mm.set(f[0], to)
	if verbose or hidden != 13:
		print("[nx menu] hid %d PC-only option items of 13" % hidden)

# ---------------- dynamic resolution + overlay ----------------
var settle_until := 0.0

func _reset_dynamic():
	miss_times.clear()
	ok_time = 0.0
	cooldown = 1.0
	block_up_until = 0.0
	last_up_at = -100.0
	check_at = -1.0

func _process(delta):
	now += delta
	var cur := get_tree().current_scene
	if cur != last_scene:
		last_scene = cur
		if cur and cur.scene_file_path == "res://scenes/menu.tscn":
			_hide_pc_options(cur)
	# fps from real time (delta is scaled by Engine.time_scale, which the game changes for slow motion)
	var usec := Time.get_ticks_usec()
	var real: float = (usec - last_usec) / 1000000.0 if last_usec > 0 else delta
	last_usec = usec
	if spike_ms > 0.0:
		# Godot's timings now describe the slow frame
		print("[nx spike] %.0f ms at frame %d: scripts %.1f ms, physics %.1f ms, nodes %d, scene %s" % [spike_ms,
				Engine.get_frames_drawn() - 1, Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
				Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
				int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
				get_tree().current_scene.name if get_tree().current_scene else "-"])
		spike_ms = 0.0
	# At most one line a second: each log line is an SD write, and near 45 ms frames a line per frame kept the game slow.
	if real > 0.045 and now > 5.0 and now - spike_logged_at >= 1.0:
		spike_ms = real * 1000.0
		spike_logged_at = now
	fps_acc += real
	fps_frames += 1
	win_script += Performance.get_monitor(Performance.TIME_PROCESS) + Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
	win_worst = max(win_worst, real)
	if fps_acc >= 0.5:
		fps_value = fps_frames / fps_acc
		ms_value = fps_acc * 1000.0 / fps_frames
		worst_ms = win_worst * 1000.0
		script_ms = win_script * 1000.0 / fps_frames
		win_script = 0.0
		win_worst = 0.0
		fps_acc = 0.0
		fps_frames = 0
		if overlay:
			var sc: float = dyn_scale if dynamic else rscale
			var vp := get_tree().root.get_visible_rect().size
			lbl_overlay.text = "%.0f fps  %.1f ms  worst %.0f ms  3D %dx%d%s" % [fps_value, ms_value, worst_ms, round(vp.x * sc), round(vp.y * sc), " auto" if dynamic else ""]
		_log_slow()
	if !dynamic or get_tree().paused:
		return
	if preload_node and preload_node.busy():
		_reset_dynamic() # background loading uploads textures on this thread: its slow frames say nothing about the scale
		return
	var target := 1.0 / 30.0 if lock30 else 1.0 / 60.0
	cooldown -= delta
	if now < settle_until:
		return # a scale change itself costs a slow frame or two (new 3D buffers): not a sign the new scale is too heavy
	if check_at >= 0.0 and now >= check_at:
		check_at = -1.0
		# no gain: not 3 % faster, and still missing the target (with the 30 fps lock frames never go below 33.3 ms,
		# so a step that ends the missed frames counts as a gain even when the average barely moves)
		if ms_value > check_ms * 0.97 and ms_value > target * 1000.0 * 1.03:
			if verbose:
				print("[nx menu] dynamic 3D scale: %.1f ms before, %.1f ms after the step down: no gain, back up" % [check_ms, ms_value])
			_step(1)
			block_down_until = now + 30.0
			miss_times.clear()
			return
	if delta > target * 1.25:
		miss_times.append(now)
		ok_time = 0.0
		# A miss right after stepping up: go back and stop trying for a while.
		if now - last_up_at < 2.0:
			_step(-1)
			block_up_until = now + 20.0
			last_up_at = -100.0
			return
	else:
		ok_time += delta
	while miss_times.size() > 0 and now - miss_times[0] > 2.0:
		miss_times.pop_front()
	if cooldown <= 0.0 and miss_times.size() >= 3 and check_at < 0.0 and now > block_down_until:
		var before := ms_value
		if _step(-1):
			check_ms = before
			check_at = now + 1.5 # settled (0.5 s) and a full 0.5 s fps window at the new scale
		miss_times.clear()
	elif cooldown <= 0.0 and ok_time > 6.0 and now > block_up_until and dyn_scale < SCALE_MAX:
		_step(1)
		last_up_at = now
		ok_time = 0.0

# Logs where the game runs slowly (camera and position), to find the heavy scenes. At most every 2 s.
var slow_logged_at := -100.0
var spike_logged_at := -100.0
var win_script := 0.0
var script_ms := 0.0 # game logic (process + physics) per frame, averaged over the same 0.5 s as fps_value
func _log_slow():
	var tree := get_tree()
	if !verbose or tree.paused or fps_value >= 27.0 or now - slow_logged_at < 2.0 or now < 15.0:
		return
	slow_logged_at = now
	var cam := tree.root.get_camera_3d()
	var sc: float = dyn_scale if dynamic else rscale
	var scene = tree.current_scene
	print("[nx slow] fps=%.1f ms=%.1f (game logic %.1f, rest = rendering/GPU) time %.2fx scale=%.2f scene=%s cam=%s pos=%s rot=%s draws=%d objs=%d prims=%dk" % [fps_value, ms_value, script_ms, Engine.time_scale, sc,
		scene.name if scene else "?", String(cam.get_path()) if cam else "none",
		str(cam.global_position.snapped(Vector3(0.1, 0.1, 0.1))) if cam else "", str(cam.global_rotation_degrees.snapped(Vector3(1, 1, 1))) if cam else "",
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 1000])

func _step(dir: int) -> bool:
	var sc: float = clamp(dyn_scale + dir * SCALE_STEP, dyn_min, SCALE_MAX)
	if sc == dyn_scale:
		return false
	dyn_scale = sc
	_set_scale(sc)
	cooldown = 1.0
	settle_until = now + 0.5
	if verbose:
		print("[nx menu] dynamic 3D scale -> %.2f" % sc)
	if panel.visible:
		_refresh()
	return true
