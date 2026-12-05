extends CanvasLayer
# Background scene loading + a "Loading..." indicator.
#
# The game switches scenes with get_tree().change_scene_to_file(), which loads the whole next scene on the main thread:
# on the Switch (SD card) that is a long black screen, e.g. after "Start" in the menu. While a scene runs, the scenes it
# can switch to next are loaded on a worker thread (ResourceLoader.load_threaded_request) and kept in memory, so the
# game's own load finds them ready (if a load is still running, the game simply waits for it).
# The indicator shows during the remaining wait: every scene change goes through NxMenu.nx_change_scene, which shows it
# and lets it be drawn before the main thread blocks on the load.
# Loaded by NxMenu.gd, after the shader warm-up (which reads the same scenes).

# Where the game can go next from each scene (from the game's change_scene_to_file calls).
const MP_LOBBY := "res://multiplayer/scenes/mp_lobby.tscn"
const MP_MAIN := "res://multiplayer/scenes/mp_main.tscn"
const NEXT := {
	"menu": ["res://scenes/main.tscn", MP_LOBBY],
	"mp_lobby": [MP_MAIN, "res://scenes/menu.tscn"],
	"mp_main": [MP_LOBBY, "res://scenes/menu.tscn"],
	"main": ["res://scenes/death.tscn", "res://scenes/heaven.tscn", "res://scenes/win.tscn"],
	"death": ["res://scenes/main.tscn", "res://scenes/menu.tscn"],
	"heaven": ["res://scenes/death.tscn"],
	"win": ["res://scenes/menu.tscn"],
}
# Kept if already loaded, though not loaded there: the lobby is usually left back to the menu and "Start", and the game
# scene takes ~25 s to load again. (Not in a multiplayer match: memory for both.)
# The game scene is also kept while it runs and through death/heaven/win: dying reloads it from scratch otherwise
# (45 s on the Switch before the revive).
const KEEP := {
	"mp_lobby": ["res://scenes/main.tscn"],
	"main": ["res://scenes/main.tscn"],
	"heaven": ["res://scenes/main.tscn"],
	"win": ["res://scenes/main.tscn"],
}
# Scenes whose next scenes are loaded right away, during their own load, instead of in the background.
const LOAD_NOW := ["main"]
var verbose := false
var loaded := {} # path -> PackedScene, kept so the cache holds it until the game uses it
var pending: Array = [] # paths requested on the worker thread
var adopted := {} # path -> PackedScene the shader warm-up already read (set before this node enters the tree)
var scene_name := ""
var lbl: Label

func _ready():
	layer = 126
	process_mode = Node.PROCESS_MODE_ALWAYS
	lbl = Label.new()
	lbl.text = "Loading..."
	lbl.add_theme_color_override("font_outline_color", Color.BLACK)
	lbl.add_theme_constant_override("outline_size", 4)
	lbl.anchor_left = 1.0
	lbl.anchor_top = 1.0
	lbl.anchor_right = 1.0
	lbl.anchor_bottom = 1.0
	lbl.offset_left = -130
	lbl.offset_top = -36
	lbl.offset_right = -14
	lbl.offset_bottom = -10
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lbl.visible = false
	add_child(lbl)
	get_tree().node_added.connect(_on_node_added)
	_on_scene(get_tree().current_scene)

func _on_node_added(n: Node):
	if n == get_tree().current_scene:
		_on_scene(n)

# A new scene is running: hide the indicator, drop what it no longer needs, start loading what may come next.
func _on_scene(scene: Node):
	if scene == null:
		return
	scene_name = scene.name
	lbl.visible = false
	var next: Array = NEXT.get(scene_name, [])
	var keep: Array = KEEP.get(scene_name, [])
	for path in loaded.keys():
		if !(path in next) and !(path in keep):
			loaded.erase(path) # the cache frees it once nothing uses it
	for path in next:
		if adopted.has(path):
			loaded[path] = adopted[path] # already in memory: nothing to read
			if verbose:
				print("[nx preload] %s taken over from the warm-up" % path)
		if !loaded.has(path) and !(path in pending) and !(path in queued) and ResourceLoader.exists(path):
			queued.append(path)
	queued = queued.filter(func(p): return p in next)
	adopted.clear() # what is not needed next is released
	if scene_name in LOAD_NOW:
		# Before the scene's own _ready (this runs as its root enters the tree): part of the load the player waits
		# through anyway. Loaded on the worker thread while the round runs, they froze the game for 40-45 ms twice at
		# the round start (the loader and the game's own camera updates take turns on the renderer).
		var t0 := Time.get_ticks_msec()
		for path in queued.duplicate():
			var res = ResourceLoader.load(path, "PackedScene")
			if res:
				loaded[path] = res
			queued.erase(path)
		if verbose:
			print("[nx preload] %s: next scenes loaded with the scene in %d ms" % [scene_name, Time.get_ticks_msec() - t0])
	_start_next()

# One load at a time, in NEXT's order (the likeliest scene first): two loads side by side both finish late.
var queued: Array = []
func _start_next():
	while pending.is_empty() and !queued.is_empty():
		var path: String = queued.pop_front()
		# One worker thread: with sub-threads, Godot 4.1 starts a system thread per sub-resource, more than the Switch
		# allows an app, and the load then waits forever.
		if ResourceLoader.load_threaded_request(path, "PackedScene", false) == OK:
			pending.append(path)

func busy() -> bool:
	return !pending.is_empty() or !queued.is_empty()

func show_loading():
	lbl.visible = true

func _process(_delta):
	for path in pending.duplicate():
		var st := ResourceLoader.load_threaded_get_status(path)
		if st == ResourceLoader.THREAD_LOAD_LOADED:
			loaded[path] = ResourceLoader.load_threaded_get(path)
			pending.erase(path)
			if verbose:
				print("[nx preload] %s ready" % path)
		elif st == ResourceLoader.THREAD_LOAD_FAILED or st == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			pending.erase(path)
	_start_next()
