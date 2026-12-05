extends CanvasLayer
# Shader warm-up: on the first start (and after anything that changes the compiled shaders), draws every material of the
# game once, off screen, behind a "Preparing shaders" screen. Godot (user://shader_cache) and Mesa/Zink
# (sdmc:/switch/.mesa_shader_cache) keep what was compiled, so effects no longer hitch the first time they appear.
#
# Materials are found by reading the game's scenes as data (SceneState): no game script runs. Nested scenes and resources
# that point at scenes (items) are followed. Each mesh surface is drawn with and without a light (the renderer compiles
# separate variants), in an off-screen SubViewport using the game's own Environment (fog/tonemap variants).
# Loaded by NxMenu.gd. Started only when the stored key differs (see _key()).

signal finished

const SCENES := ["res://scenes/menu.tscn", "res://scenes/main.tscn", "res://scenes/death.tscn", "res://scenes/heaven.tscn", "res://scenes/win.tscn",
		"res://multiplayer/scenes/mp_lobby.tscn", "res://multiplayer/scenes/mp_main.tscn"]
const PER_FRAME := 64 # surfaces drawn per batch (8 x 8 grid, all inside the camera view)

var vp: SubViewport
var world_root: Node3D
var cam: Camera3D
var light: OmniLight3D
var dir_light: DirectionalLight3D # the multiplayer passes (see MP_PASSES)
var spot: SpotLight3D
var canvas_root: Node2D
var lbl: Label
var bar: ProgressBar

var scenes := {} # path -> PackedScene read here; handed to NxPreload afterwards (no second read from the SD card)
var surfaces: Array = [] # [Mesh, surface index, Material or null, Skin or null]
# Surfaces inside a SubViewport (its own 3D world, e.g. a small screen): those render without the scene's environment,
# so without fog - one more shader combination, drawn in a last pass with no environment.
var sv_surfaces: Array = []
var cur_under_sv := false # the node being walked sits inside a SubViewport
var cur: Array = surfaces # the list the surface passes draw
var sv_pass := false # cur is sv_surfaces
var stand_in: Mesh = null # the box loose 3D materials are drawn on (see _walk_value)
var fade_copies := {} # material_override instance id -> its alpha-blended copy (see _walk_node)
var unlit_copies := {} # smoke material instance id -> its unshaded copy (see _walk_node)
var canvas_mats: Array = [] # ShaderMaterial for CanvasItems
var particles: Array = [] # [process material, draw pass mesh, material_override or null]
var envs: Array = [] # Environment, one per distinct shader-relevant setup (fog, sky)
# Environments whose sky has its own shader, beyond the one in envs with the same fog/sky setup (the multiplayer ending's
# sky, swapped in by a script: 2 x 2.3 s compiled when the match ended). Each is shown for a few frames on its own.
var sky_envs: Array = []
var sky_idx := 0
var slow_batch := false # this batch needs a few frames: new particles are drawn once processed, a new sky first renders its radiance
# The multiplayer scene has a directional light (the moon, for the outside only) and a spot light, which single player
# never uses: the scene shader has variants per light type (directional / omni / spot each on or off), so surfaces
# compiled in the match (about 30 at the start, more when a player was shot). Everything the multiplayer scenes draw gets
# extra passes with the match's environment and these light setups ([omni, spot]; the directional is on, with the
# moon's cull mask, and each surface keeps its layers from the scene: the renderer then picks the variants the match
# uses). Setups a surface already had in the passes before cost no compile.
# [omni, spot, directional]. In the match the moon's light reaches nothing at the table, so the surfaces there use the
# variants without the directional: with the spot on those were compiled mid-game (shotgun loaded, player shot). Without
# the spot they come from the passes before (the match's environment is one of envs).
const MP_PASSES := [[false, false, true], [true, false, true], [false, true, true], [true, true, true],
		[false, true, false], [true, true, false]]
var mp_part := 0 # the particles after the multiplayer passes: 0 with the directional, 1 without
var mp_surfaces: Array = [] # [mesh, surface, material, skin, layers]
var mp_env: Environment = null
var mp_dir_mask := 0xFFFFFFFF # the match's directional light's cull mask
var mp_pass := 0
var collecting_mp := false # the second walk: multiplayer scenes only, into mp_surfaces
var env_idx := 0
var env_node: WorldEnvironment
var seen := {}
var idx := 0
var stage := 0
var wait := 0
var t0 := 0
var root_disable_3d := false

func _ready():
	layer = 129 # above the Minus menu (127) and the cursor (128)
	process_mode = Node.PROCESS_MODE_ALWAYS

static func key(lights_per_object: int, low_lighting: bool) -> String:
	# Anything that changes the compiled shaders: the engine binary (and with it Mesa/Zink), the light cap
	# (a shader constant) and low lighting (another material variant).
	var exe := OS.get_executable_path()
	# "v1": bump only when the set of warmed shaders changes.
	var key := "v8|%s|%d|%d|%d|%s" % [Engine.get_version_info().string, FileAccess.get_modified_time(exe), lights_per_object, int(low_lighting), exe.get_file()]
	# deko3d build: its GL version names the shader binary version and compiler options (compiled shaders from another
	# combination are not reused, so the warm-up has to run again)
	if RenderingServer.get_video_adapter_name().contains("deko3d"):
		key += "|" + RenderingServer.get_video_adapter_api_version()
	return key

func start():
	_build_ui()
	get_tree().paused = true
	# Don't draw the menu's 3D scene behind this screen: on the first start its shaders would compile before the first
	# frame can be shown (a long black screen). They are compiled by the warm-up instead, with progress.
	root_disable_3d = get_tree().root.disable_3d
	get_tree().root.disable_3d = true
	t0 = Time.get_ticks_msec()
	# The engine compiles every variant of a new material only while this is set (otherwise just the ones drawn), so
	# the cache also covers the passes the warm-up does not draw itself.
	ProjectSettings.set_setting("nx/shader_compile_all", true)
	lbl.text = "Preparing shaders (first start only)..."

# ---------------- collecting (data only) ----------------
func _collect():
	for i in SCENES.size():
		# Loading a scene is the slow part here: show where we are, and let that frame draw first.
		lbl.text = "Reading game scenes...  %d / %d" % [i + 1, SCENES.size()]
		bar.max_value = SCENES.size()
		bar.value = i
		await get_tree().process_frame
		await get_tree().process_frame
		if ResourceLoader.exists(SCENES[i]):
			scenes[SCENES[i]] = load(SCENES[i])
			_walk_value(scenes[SCENES[i]], 0)
	# Again for the multiplayer scenes only, with a fresh "seen" (what single player shares with them was skipped the
	# first time), into mp_surfaces. Scenes are already loaded: no SD card reads.
	var seen_main := seen
	seen = {}
	collecting_mp = true
	for path in SCENES:
		if path.begins_with("res://multiplayer/") and scenes.has(path):
			_walk_value(scenes[path], 0)
	collecting_mp = false
	seen = seen_main
	var mps: PackedScene = scenes.get("res://multiplayer/scenes/mp_main.tscn")
	if mps:
		var st := mps.get_state()
		for i in st.get_node_count():
			if st.get_node_type(i) == "WorldEnvironment":
				for p in st.get_node_property_count(i):
					if st.get_node_property_name(i, p) == "environment" and st.get_node_property_value(i, p) is Environment:
						mp_env = st.get_node_property_value(i, p)
			elif st.get_node_type(i) == "DirectionalLight3D":
				var vis := true
				var mask := 0xFFFFFFFF
				for p in st.get_node_property_count(i):
					match String(st.get_node_property_name(i, p)):
						"visible": vis = bool(st.get_node_property_value(i, p))
						"light_cull_mask": mask = int(st.get_node_property_value(i, p))
				if vis:
					mp_dir_mask = mask
	if mp_env == null:
		mp_surfaces.clear()
	# The merged screen filter (NxCompat) replaces the game's vignette shader in play: warm that one up too.
	var compat = get_node_or_null("/root/NxMenu/NxCompat")
	if compat and compat.merge_filters:
		var sm := ShaderMaterial.new()
		sm.shader = compat._merged()
		sm.set_shader_parameter("nx_posterize", 1.0)
		canvas_mats.append(sm)
	print("[nx warmup] %d surfaces (%d in SubViewports, %d in multiplayer), %d canvas shaders, %d particle systems, %d environments (+%d skies) in %d ms" % [surfaces.size(), sv_surfaces.size(), mp_surfaces.size(), canvas_mats.size(), particles.size(), envs.size(), sky_envs.size(), Time.get_ticks_msec() - t0])

func _walk_scene(ps: PackedScene, depth: int):
	var st := ps.get_state()
	var sv_paths: Array = []
	for i in st.get_node_count():
		if st.get_node_type(i) == "SubViewport":
			sv_paths.append(str(st.get_node_path(i)) + "/")
	var outer := cur_under_sv # a scene instanced inside a SubViewport of the scene that contains it
	for i in st.get_node_count():
		var path := str(st.get_node_path(i))
		var under := outer
		for svp in sv_paths:
			if path.begins_with(svp):
				under = true
		cur_under_sv = under
		_walk_node(st, i, depth)
	cur_under_sv = outer

# One node of a scene (as data): what it draws (mesh surfaces, particles) and what it points at (nested scenes...).
func _walk_node(st: SceneState, i: int, depth: int):
	var inst := st.get_node_instance(i)
	if inst:
		_walk_value(inst, depth + 1)
	if String(st.get_node_type(i)) in ["Label3D", "Sprite3D"]:
		_add_sprite(st, i)
	var node := {"mesh": null, "skin": null, "material_override": null, "process_material": null,
		"surface_overrides": {}, "draw_passes": [], "layers": 1}
	for p in st.get_node_property_count(i):
		_walk_property(node, st.get_node_property_name(i, p), st.get_node_property_value(i, p), depth)
	var mesh = node.mesh
	if mesh is Mesh:
		for s in mesh.get_surface_count():
			var m: Material = node.material_override if node.material_override else node.surface_overrides.get(s, mesh.surface_get_material(s))
			_add_surface(mesh, s, m, node.skin if node.skin is Skin else null, int(node.layers))
			# NxCompat fades objects (blood splatter, the shot texts) by switching their StandardMaterial3D override to
			# alpha blending in play: another shader, compiled mid-game unless it is warmed here too.
			var mo = node.material_override
			if mo is StandardMaterial3D and mo.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED:
				var fm = fade_copies.get(mo.get_instance_id())
				if fm == null:
					fm = mo.duplicate()
					fm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
					fade_copies[mo.get_instance_id()] = fm
				_add_surface(mesh, s, fm, node.skin if node.skin is Skin else null, int(node.layers))
	if node.process_material and !collecting_mp:
		for pm in node.draw_passes:
			particles.append([node.process_material, pm, node.material_override])
			# NxCompat draws the shotgun's smoke unshaded in play (NxCompat._unlit_smoke), another shader: warm that
			# one as well, as particles and as a plain surface (it was compiled mid-game, 0.3-0.7 s, once per install).
			if String(st.get_node_name(i)).begins_with("particle_smoke"):
				var um := _unlit_copy(node.material_override if node.material_override else (pm.surface_get_material(0) if pm is Mesh and pm.get_surface_count() > 0 else null))
				if um:
					particles.append([node.process_material, pm, um])
					if pm is Mesh:
						_add_surface(pm, 0, um)

# 3D text and sprites (the bathroom TV leaderboard, the waiver letters, "DEALER"/"YOU"...) have no material of
# their own in the scene: Godot makes one from these node settings when they are drawn (it was compiled mid-game,
# right after the main scene loaded). One stand-in node per distinct setup.
const SPRITE_PROPS := ["shaded", "double_sided", "no_depth_test", "fixed_size", "alpha_cut", "alpha_scissor_threshold",
	"alpha_hash_scale", "alpha_antialiasing_mode", "alpha_antialiasing_edge", "texture_filter", "billboard", "transparent",
	"render_priority", "outline_render_priority", "texture", "outline_size"]
func _add_sprite(st: SceneState, i: int):
	var t := String(st.get_node_type(i))
	var props := {}
	var layers := 1
	for p in st.get_node_property_count(i):
		var pn := String(st.get_node_property_name(i, p))
		if pn == "layers":
			layers = int(st.get_node_property_value(i, p))
		if pn in SPRITE_PROPS:
			props[pn] = st.get_node_property_value(i, p)
	if t == "Sprite3D" and !(props.get("texture") is Texture2D):
		return # nothing drawn without a texture
	var shape := props.duplicate()
	shape.erase("texture")
	var keys := shape.keys()
	keys.sort()
	var k := t
	for pn in keys:
		k += "|%s=%s" % [pn, str(shape[pn])]
	if collecting_mp:
		k += ":%d" % layers
		if !seen.has(k):
			seen[k] = true
			mp_surfaces.append([t, 0, props, null, layers])
		return
	if !seen.has(k):
		seen[k] = true
		surfaces.append([t, 0, props, null])
	if cur_under_sv and !seen.has("sv" + k):
		seen["sv" + k] = true
		sv_surfaces.append([t, 0, props, null])

func _make_sprite(e) -> Node3D:
	var n = Label3D.new() if e[0] == "Label3D" else Sprite3D.new()
	for pn in e[2]:
		n.set(pn, e[2][pn])
	n.fixed_size = false
	if n is Label3D:
		n.text = "Ag"
		n.pixel_size = 0.015
	else:
		n.pixel_size = 0.5 / max(n.texture.get_width(), 1)
	return n

func _unlit_copy(m) -> Material:
	if !(m is BaseMaterial3D) or m.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		return null
	var c = unlit_copies.get(m.get_instance_id())
	if c == null:
		c = m.duplicate()
		c.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		unlit_copies[m.get_instance_id()] = c
	return c

func _walk_property(node: Dictionary, pname: String, v, depth: int):
	if pname in ["mesh", "skin", "material_override", "process_material", "layers"]:
		node[pname] = v
	elif pname.begins_with("surface_material_override/"):
		node.surface_overrides[int(pname.get_slice("/", 1))] = v
	elif pname.begins_with("draw_pass_") and v is Mesh:
		node.draw_passes.append(v)
		_walk_value(v, depth + 1) # its surfaces as ordinary meshes too
	elif pname == "material" and v is ShaderMaterial:
		if !_seen(v) and !collecting_mp:
			canvas_mats.append(v) # CanvasItem material (3D nodes use material_override)
	elif pname == "environment" and v is Environment:
		if !_seen(v) and !collecting_mp:
			_add_env(v)
	else:
		_walk_value(v, depth + 1)

# The scene shader is specialized on fog and on the sky (radiance map): one pass per distinct combination is enough.
func _add_env(e: Environment):
	var k := "%d|%d" % [int(e.fog_enabled), int(e.background_mode == Environment.BG_SKY and e.sky != null)]
	for o in envs:
		if "%d|%d" % [int(o.fog_enabled), int(o.background_mode == Environment.BG_SKY and o.sky != null)] == k:
			_add_sky_env(e, o)
			return
	envs.append(e)

func _sky_material(e: Environment) -> Material:
	return e.sky.sky_material if e.background_mode == Environment.BG_SKY and e.sky != null else null

func _add_sky_env(e: Environment, same_setup: Environment):
	var m := _sky_material(e)
	if m == null or m == _sky_material(same_setup):
		return
	for o in envs + sky_envs:
		if _sky_material(o) == m:
			return
	sky_envs.append(e)

func _seen(o: Object) -> bool:
	var id := o.get_instance_id()
	if seen.has(id):
		return true
	seen[id] = true
	return false

func _add_surface(mesh: Mesh, s: int, m: Material, skin: Skin = null, layers: int = 1):
	var k := "%d:%d:%d:%d" % [mesh.get_instance_id(), s, m.get_instance_id() if m else 0, int(skin != null)]
	if collecting_mp:
		k += ":%d" % layers
		if !seen.has(k):
			seen[k] = true
			mp_surfaces.append([mesh, s, m, skin, layers])
		return
	if !seen.has(k):
		seen[k] = true
		surfaces.append([mesh, s, m, skin])
	if cur_under_sv and !seen.has("sv" + k):
		seen["sv" + k] = true
		sv_surfaces.append([mesh, s, m, skin])

# Follows scenes, arrays and script resources (e.g. the item definitions that point at item scenes).
func _walk_value(v, depth: int):
	if depth > 12 or v == null:
		return
	if v is PackedScene:
		if !_seen(v):
			_walk_scene(v, depth)
	elif v is Array:
		for e in v:
			_walk_value(e, depth + 1)
	elif v is Mesh:
		if !_seen(v):
			for s in v.get_surface_count():
				_add_surface(v, s, v.surface_get_material(s))
	elif v is BaseMaterial3D or (v is ShaderMaterial and v.shader != null and v.shader.get_mode() == Shader.MODE_SPATIAL):
		# A 3D material on its own (a script variable such as the shells' mat_live / mat_blank, swapped onto meshes in
		# play): draw it on a stand-in box, its shader does not depend on the mesh.
		if !_seen(v):
			if stand_in == null:
				stand_in = BoxMesh.new()
			_add_surface(stand_in, 0, v)
	elif v is Environment:
		# an environment a script swaps in (a variable, not a WorldEnvironment's own)
		if !_seen(v) and !collecting_mp:
			_add_env(v)
	elif v is Resource and v.get_script() != null and !_seen(v):
		for p in v.get_property_list():
			if p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
				_walk_value(v.get(p.name), depth + 1)

# ---------------- drawing ----------------
func _build_world():
	vp = SubViewport.new()
	vp.size = Vector2i(960, 540)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	add_child(vp)
	world_root = Node3D.new()
	vp.add_child(world_root)
	cam = Camera3D.new()
	cam.position = Vector3(0, 0, 4)
	world_root.add_child(cam)
	cam.current = true
	light = OmniLight3D.new()
	light.position = Vector3(0, 1, 3)
	light.omni_range = 20.0
	world_root.add_child(light)
	dir_light = DirectionalLight3D.new()
	dir_light.rotation_degrees = Vector3(-45, 20, 0)
	dir_light.visible = false
	world_root.add_child(dir_light)
	spot = SpotLight3D.new()
	spot.position = Vector3(0, 0, 3)
	spot.spot_angle = 70.0 # covers the whole grid
	spot.spot_range = 20.0
	spot.visible = false
	world_root.add_child(spot)
	canvas_root = Node2D.new()
	vp.add_child(canvas_root)

func _clear_batch():
	for c in world_root.get_children():
		if c != cam and c != light and c != dir_light and c != spot and !(c is WorldEnvironment):
			c.queue_free()
	for c in canvas_root.get_children():
		c.queue_free()

# An 8 x 8 grid of small objects in front of the camera (z = 4, 75 degree fov: about +-3 units visible),
# all inside the light's range. Objects outside the view would be culled and so never compiled.
func _place(n: Node3D, i: int):
	n.position = Vector3((i % 8) * 0.7 - 2.45, (i / 8) * 0.7 - 2.45, 0)
	world_root.add_child(n)

func _draw_surfaces(from: int, to: int):
	for i in range(from, to):
		var e = cur[i]
		if e[0] is String:
			var sp := _make_sprite(e)
			if e.size() > 4:
				sp.layers = e[4]
			_place(sp, i - from)
			continue
		var mi := MeshInstance3D.new()
		if e.size() > 4:
			mi.layers = e[4]
		mi.mesh = e[0]
		var aabb: AABB = e[0].get_aabb()
		var sc: float = 0.5 / max(aabb.get_longest_axis_size(), 0.001)
		mi.scale = Vector3.ONE * sc
		for s in e[0].get_surface_count():
			if s != e[1]:
				mi.set_surface_override_material(s, _invisible())
		if e[2]:
			mi.set_surface_override_material(e[1], e[2])
		if e[3]:
			# Skinned (the dealer, hands...): the GPU skinning shader has its own variants. A stand-in skeleton with
			# one identity bone per bind is enough to run it.
			var sk := Skeleton3D.new()
			var skin_res: Skin = e[3]
			for b in skin_res.get_bind_count():
				var bn: String = skin_res.get_bind_name(b)
				sk.add_bone(bn if bn != "" else "b%d" % b)
			_place(sk, i - from)
			sk.add_child(mi)
			mi.skin = skin_res
			mi.skeleton = NodePath("..")
			continue
		_place(mi, i - from)

var invisible_mat: StandardMaterial3D
func _invisible() -> Material:
	# Other surfaces of the same mesh are drawn with a cheap shared material (they get their own entry anyway).
	if invisible_mat == null:
		invisible_mat = StandardMaterial3D.new()
		invisible_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return invisible_mat

func _draw_particles(from: int, to: int):
	for i in range(from, to):
		var gp := GPUParticles3D.new()
		gp.process_material = particles[i][0]
		gp.draw_pass_1 = particles[i][1]
		if particles[i][2]:
			gp.material_override = particles[i][2]
		gp.amount = 4
		gp.emitting = true
		_place(gp, i - from)
		slow_batch = true

func _draw_canvas(from: int, to: int):
	for i in range(from, to):
		var bbc := BackBufferCopy.new()
		bbc.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
		canvas_root.add_child(bbc)
		var r := ColorRect.new()
		# 13 x 5 grid of 64 px rects inside the 960 x 540 view (off-screen items would be culled, never compiled).
		var k := i - from
		r.size = Vector2(64, 64)
		r.position = Vector2((k % 13) * 72, (k / 13) * 72)
		r.material = canvas_mats[i]
		bbc.add_child(r)

enum Stage { IDLE, NEXT_ENV, LIT, UNLIT, MP, PARTICLES, SKY, CANVAS, DONE }

func _process(_delta):
	if stage == Stage.IDLE:
		return
	if wait > 0:
		wait -= 1
		return
	var done := -1 # items finished so far; -1: no batch drawn this frame
	match stage:
		Stage.NEXT_ENV:
			_next_env()
		Stage.LIT, Stage.UNLIT:
			done = _surface_batch()
		Stage.MP:
			done = _mp_batch()
		Stage.PARTICLES:
			done = _particle_batch()
		Stage.SKY:
			done = _sky_batch()
		Stage.CANVAS:
			done = _canvas_batch()
		Stage.DONE:
			_finish()
	if done < 0:
		return
	wait = 1 # let the batch render (and compile) before replacing it
	if slow_batch:
		# a single frame was not always enough (the multiplayer smoke's shader was compiled mid-game although its
		# batch had been shown)
		wait = 4
		slow_batch = false
	var total := _total()
	bar.max_value = max(total, 1)
	bar.value = done
	lbl.text = "Preparing shaders (first start only)...  %d / %d" % [done, total]

# Per environment setup (fog/sky variants of the scene shader) every surface is drawn with and without the light.
func _total() -> int:
	return _base_total() + particles.size() + _mp_total() + sky_envs.size() + canvas_mats.size()

func _mp_total() -> int:
	return 0 if mp_surfaces.is_empty() else mp_surfaces.size() * MP_PASSES.size() + particles.size() * 2

func _base_total() -> int:
	return surfaces.size() * max(envs.size(), 1) * 2 + sv_surfaces.size() * 2

func _next_env():
	if env_node:
		env_node.queue_free()
		env_node = null
	cur = surfaces
	sv_pass = false
	if env_idx < envs.size():
		env_node = WorldEnvironment.new()
		env_node.environment = envs[env_idx]
		world_root.add_child(env_node)
	elif env_idx == envs.size() and env_idx > 0:
		cur = sv_surfaces # the last pass: no environment, only the SubViewport surfaces
		sv_pass = true
	stage = Stage.LIT
	idx = 0

func _surface_batch() -> int:
	light.visible = stage == Stage.LIT
	_clear_batch()
	var to: int = min(idx + PER_FRAME, cur.size())
	_draw_surfaces(idx, to)
	idx = to
	var done: int = idx + surfaces.size() * (mini(env_idx, envs.size()) * 2 + (1 if stage == Stage.UNLIT and !sv_pass else 0))
	if sv_pass:
		done = surfaces.size() * max(envs.size(), 1) * 2 + idx + (sv_surfaces.size() if stage == Stage.UNLIT else 0)
	if idx < cur.size():
		return done
	idx = 0
	if stage == Stage.LIT:
		stage = Stage.UNLIT
	elif env_idx + 1 < envs.size() or (!sv_pass and env_idx + 1 == envs.size() and !sv_surfaces.is_empty()):
		env_idx += 1
		stage = Stage.NEXT_ENV
		wait = 2
		return -1
	else:
		stage = Stage.PARTICLES
	return done

func _start_mp():
	idx = 0
	mp_pass = 0
	mp_part = 0
	if mp_surfaces.is_empty():
		stage = Stage.SKY
		return
	if env_node:
		env_node.queue_free()
	env_node = WorldEnvironment.new()
	env_node.environment = mp_env
	world_root.add_child(env_node)
	cur = mp_surfaces
	sv_pass = false
	stage = Stage.MP

func _mp_batch() -> int:
	if mp_pass >= MP_PASSES.size():
		dir_light.visible = mp_part == 0
		dir_light.light_cull_mask = mp_dir_mask
		light.visible = true
		spot.visible = true
		_clear_batch()
		var pto: int = min(idx + PER_FRAME, particles.size())
		_draw_particles(idx, pto)
		idx = pto
		var pdone: int = _base_total() + particles.size() + mp_surfaces.size() * MP_PASSES.size() + mp_part * particles.size() + idx
		if idx >= particles.size():
			idx = 0
			mp_part += 1
			if mp_part > 1:
				stage = Stage.SKY
		return pdone
	dir_light.visible = MP_PASSES[mp_pass][2]
	dir_light.light_cull_mask = mp_dir_mask
	light.visible = MP_PASSES[mp_pass][0]
	spot.visible = MP_PASSES[mp_pass][1]
	_clear_batch()
	var to: int = min(idx + PER_FRAME, mp_surfaces.size())
	_draw_surfaces(idx, to)
	idx = to
	var done: int = _base_total() + particles.size() + mp_pass * mp_surfaces.size() + idx
	if idx >= mp_surfaces.size():
		idx = 0
		mp_pass += 1
		# after the last pass: the particles once more, in the match's light (a player's death compiled one mid-game)
	return done

func _particle_batch() -> int:
	light.visible = true # particles in the game are lit too
	_clear_batch()
	var to: int = min(idx + PER_FRAME, particles.size())
	_draw_particles(idx, to)
	idx = to
	if idx >= particles.size():
		_start_mp()
		return _base_total() + particles.size()
	return _base_total() + idx

# Each extra sky behind an empty view (its background and radiance shaders), a few frames each.
func _sky_batch() -> int:
	if sky_idx >= sky_envs.size():
		stage = Stage.CANVAS
		idx = 0
		return -1
	_clear_batch()
	if env_node == null:
		env_node = WorldEnvironment.new()
		world_root.add_child(env_node)
	env_node.environment = sky_envs[sky_idx]
	sky_idx += 1
	slow_batch = true
	return _total() - canvas_mats.size() - sky_envs.size() + sky_idx

func _canvas_batch() -> int:
	_clear_batch()
	var to: int = min(idx + PER_FRAME, canvas_mats.size())
	_draw_canvas(idx, to)
	idx = to
	if idx >= canvas_mats.size():
		stage = Stage.DONE
	return _total() - canvas_mats.size() + idx

func begin():
	# Called the frame after the UI is up, so the screen shows before the collection.
	await _collect()
	_build_world()
	stage = Stage.NEXT_ENV

func _finish():
	print("[nx warmup] done in %.1f s" % ((Time.get_ticks_msec() - t0) / 1000.0))
	ProjectSettings.set_setting("nx/shader_compile_all", false)
	stage = Stage.IDLE
	get_tree().root.disable_3d = root_disable_3d
	get_tree().paused = false
	finished.emit()
	queue_free()

func _build_ui():
	# Full-screen black panel with a centered column; anchored so it fits any window/stretch size.
	var bg := ColorRect.new()
	bg.color = Color.BLACK
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.add_child(center)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(480, 0)
	box.add_theme_constant_override("separation", 10)
	center.add_child(box)
	lbl = Label.new()
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(lbl)
	bar = ProgressBar.new()
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(0, 14)
	# Explicit colours: the theme's dark bar disappears on a black (OLED) screen.
	var track := StyleBoxFlat.new()
	track.bg_color = Color(0.13, 0.13, 0.13)
	track.border_color = Color(0.55, 0.55, 0.55)
	track.set_border_width_all(1)
	track.set_corner_radius_all(3)
	var fill := StyleBoxFlat.new()
	fill.bg_color = Color(0.9, 0.9, 0.9)
	fill.set_corner_radius_all(3)
	bar.add_theme_stylebox_override("background", track)
	bar.add_theme_stylebox_override("fill", fill)
	box.add_child(bar)
	var note := Label.new()
	note.text = "Only on the first start: this avoids stutters later in the game."
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.modulate = Color(0.6, 0.6, 0.6)
	box.add_child(note)
