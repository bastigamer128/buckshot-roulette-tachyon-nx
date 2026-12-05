extends Node
# Godot 4.1's Compatibility (OpenGL) renderer ignores GeometryInstance3D.transparency (the per-object fade).
# The game fades the blood splatter plane and the "DEALER"/"YOU" shot texts with it, so on Switch they never fade.
# This maps the property onto something OpenGL does honour: Label3D.modulate alpha, or the alpha of the node's
# StandardMaterial3D material_override (switched to alpha blending while faded).

var tracked: Array = [] # [node, last_transparency, base_alpha, base_transparency_mode]
# Lights: the game animates some lights' energy to 0 between effects (muzzle flash, masks, zippo...). In the OpenGL
# renderer a visible light costs per-pixel shading even at energy 0, so those are hidden while dark (same picture).
var lights: Array = [] # Light3D nodes
var stat_t := 0.0
var verbose := false # set by NxMenu when nx_debug.txt exists
# "Low lighting quality" (Minus menu): StandardMaterial3D/ORMMaterial3D with specular_mode DISABLED, a shader variant
# without the specular term in the per-light loop (measured +13% in the corridor). ShaderMaterials are left alone.
var low_lighting := false
var materials := {} # instance id -> [weakref(material), original specular_mode]
# DEV: the game's full-screen post-processing layers (ColorRect + ShaderMaterial under a BackBufferCopy).
var screen_filters := true
var filters := {} # instance id -> [weakref(node), visible as the game wants it]
var filter_t := 0.0
# Merged screen filters: the game draws two full-screen passes each frame, "opengl post processing" (vignette.gdshader:
# brightness/contrast/saturation/tint) and then "posterization test" (7 levels per channel), each with its own
# BackBufferCopy, and the posterization one also asks for a mipmapped screen texture. The vignette material gets a
# shader that does both in one pass (same uniforms, so the game's brightness animations keep working), and
# the posterization layer switched off.
const VIGNETTE_SHADER := "res://main player/vignette.gdshader"
const POSTERIZE_SHADER := "res://main player/posterization test.gdshader"
var merge_filters := true
var merged_shader: Shader
var vignettes := {} # instance id -> {ref, shader (original), pos, size (captured when merging starts), merged}
var posterizers := {} # instance id -> [weakref(ColorRect), visible as the game wants it]
var prune_t := 0.0

func _ready():
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().node_added.connect(_on_node_added)
	_scan.call_deferred(get_tree().root)

func _scan(n: Node):
	_on_node_added(n)
	for c in n.get_children():
		_scan(c)

# Nodes the shader warm-up draws (NxWarmup's SubViewport): only their materials are of interest (low lighting must
# apply to what it compiles); they are not game layers, lights or objects to track.
func _in_warmup(n: Node) -> bool:
	var w = get_node_or_null("/root/NxMenu/NxWarmup")
	return w != null and w.is_ancestor_of(n)

# Full-screen layers that read the screen (the multiplayer lobby's VHS effects sit on a CanvasLayer, without a
# BackBufferCopy): DEV > screen filters switches them too.
func _reads_screen(m: ShaderMaterial) -> bool:
	return m.shader != null and m.shader.code.contains("hint_screen_texture")

# The shotgun's smoke (muzzle: 82 quads ~14 m wide for 10 s; chamber: 17) is lit per pixel on every layer: right after
# a shot that was 8-10 ms a frame at the table and 145-170 ms frames when it filled the screen (dealer kill, defib).
# Drawn unshaded, with its albedo tinted to the lamps' light it got (warm beige, matched against lit renders at the
# table), it costs ~0.3 ms and looks the same. Also for the warm-up's copies, so the unshaded shader is ready.
const SMOKE_TINT := Color(1.2, 0.8, 0.45)
func _unlit_smoke(n: Node):
	if !(n is GPUParticles3D) or !String(n.name).begins_with("particle_smoke"):
		return
	# single player: the shotgun's emitters; multiplayer: each player's muzzle smoke (20 quads, spawned per shot), which
	# made the frames after being shot 50-90 ms on the GPU (17 ms otherwise)
	var cs := get_tree().current_scene
	if !String(n.get_path()).contains("shotgun main parent") and !(cs and cs.scene_file_path.begins_with("res://multiplayer/")):
		return
	var m = n.material_override if n.material_override else (n.draw_pass_1.surface_get_material(0) if n.draw_pass_1 else null)
	if !(m is BaseMaterial3D) or m.has_meta("nx_unlit_smoke") or m.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		return
	m.set_meta("nx_unlit_smoke", true)
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var c: Color = m.albedo_color
	m.albedo_color = Color(c.r * SMOKE_TINT.r, c.g * SMOKE_TINT.g, c.b * SMOKE_TINT.b, c.a)

const LOBBY_UI := "res://multiplayer/scripts/global scripts/MP_LobbyUI.gd"
var user_asked := false # the Switch user picker was shown this session

func _on_node_added(n: Node):
	_unlit_smoke(n)
	if _in_warmup(n):
		if n is GeometryInstance3D:
			_collect_materials(n)
		return
	var sc = n.get_script()
	if sc and sc.resource_path == LOBBY_UI:
		# Switch with several users: ask once which one is playing, for the multiplayer name (+ menu changes it).
		# Once per session even when cancelled; shown after the lobby scene is built (the picker blocks).
		var st = get_node_or_null("/root/Steam")
		if !user_asked and st and st.has_method("nx_needs_user") and st.nx_needs_user():
			user_asked = true
			st.nx_pick_user.call_deferred()
	if n is GeometryInstance3D:
		_collect_materials(n)
	if n is CanvasItem and n.material is ShaderMaterial and (n.get_parent() is BackBufferCopy or _reads_screen(n.material)):
		filters[n.get_instance_id()] = [weakref(n), n.visible]
		var path: String = n.material.shader.resource_path if n.material.shader else ""
		if path == VIGNETTE_SHADER:
			vignettes[n.get_instance_id()] = {"ref": weakref(n), "shader": n.material.shader, "pos": Vector2.ZERO, "size": Vector2.ZERO, "merged": false}
		elif path == POSTERIZE_SHADER:
			posterizers[n.get_instance_id()] = [weakref(n), n.visible]
		if !screen_filters:
			n.visible = false
	if n is Light3D and !n.has_meta("nx_light"):
		n.set_meta("nx_light", true)
		lights.append(n)
	if n.has_meta("nx_fade"):
		return
	if n is Label3D:
		n.set_meta("nx_fade", true)
		tracked.append([n, -1.0, n.modulate.a, 0])
	elif n is GeometryInstance3D and n.material_override is StandardMaterial3D:
		n.set_meta("nx_fade", true)
		var m: StandardMaterial3D = n.material_override
		tracked.append([n, -1.0, m.albedo_color.a, m.transparency])

func _collect_materials(g: GeometryInstance3D):
	var found := [g.material_override, g.material_overlay]
	if g is MeshInstance3D and g.mesh:
		for i in g.mesh.get_surface_count():
			found.append(g.get_surface_override_material(i))
			found.append(g.mesh.surface_get_material(i))
	for m in found:
		if m is BaseMaterial3D and !materials.has(m.get_instance_id()):
			materials[m.get_instance_id()] = [weakref(m), m.specular_mode]
			if low_lighting:
				m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED

func set_low_lighting(on: bool):
	low_lighting = on
	for id in materials.keys():
		var m = materials[id][0].get_ref()
		if m == null:
			materials.erase(id)
			continue
		m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED if on else materials[id][1]
	if verbose:
		print("[nx] low lighting %s (%d materials)" % [on, materials.size()])

func _merged() -> Shader:
	if merged_shader == null:
		merged_shader = Shader.new()
		merged_shader.code = MERGED_CODE
	return merged_shader

func set_merge_filters(on: bool):
	merge_filters = on
	_update_merge()

# Runs every frame (two nodes). Switching between merged and separate restores things once, at the switch; while
# separate, the game's own visibility changes are only recorded, never overwritten.
func _update_merge():
	for id in posterizers.keys():
		if posterizers[id][0].get_ref() == null:
			posterizers.erase(id)
	for id in vignettes.keys():
		var e = vignettes[id]
		var v = e.ref.get_ref()
		if v == null:
			vignettes.erase(id)
			continue
		var p = _posterizer_for(v)
		var pc = p[0].get_ref() if p != null else null
		var want: bool = merge_filters and screen_filters and pc != null and v.is_visible_in_tree()
		if want and !e.merged:
			_start_merge(e, v, p, pc)
		elif !want and e.merged:
			_stop_merge(e, v, p, pc)
		if e.merged:
			_follow_posterizer(v.material, p, pc)
		elif pc != null:
			p[1] = pc.visible # separate passes: just follow the game

# The posterization rect also covers the top pixel row, the vignette rect does not: grow the vignette rect upwards,
# the merged shader leaves that row without the vignette (as before).
func _start_merge(e: Dictionary, v: Control, p: Array, pc: Control):
	e.merged = true
	e.pos = v.position
	e.size = v.size
	p[1] = pc.visible
	v.material.shader = _merged()
	v.position = e.pos - Vector2(0, 4)
	v.size = e.size + Vector2(0, 4)
	pc.visible = false
	pc.get_parent().copy_mode = BackBufferCopy.COPY_MODE_DISABLED

# Back to the game's two passes, exactly as they were.
func _stop_merge(e: Dictionary, v: Control, p, pc):
	e.merged = false
	v.material.shader = e.shader
	v.position = e.pos
	v.size = e.size
	if pc == null:
		return
	pc.get_parent().copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	if screen_filters:
		pc.visible = p[1]
	elif filters.has(pc.get_instance_id()):
		filters[pc.get_instance_id()][1] = p[1] # shown again when the filters come back

# While merged: the game may switch its posterization layer on (keep that, but draw it merged) or change its levels.
func _follow_posterizer(m: ShaderMaterial, p: Array, pc: Control):
	if pc.visible:
		p[1] = true
		pc.visible = false
	var on: bool = p[1] and pc.get_parent().is_visible_in_tree()
	m.set_shader_parameter("nx_posterize", 1.0 if on else 0.0)
	if on:
		var pm: ShaderMaterial = pc.material
		m.set_shader_parameter("nx_red", pm.get_shader_parameter("RED_COMPONENT"))
		m.set_shader_parameter("nx_green", pm.get_shader_parameter("GREEN_COMPONENT"))
		m.set_shader_parameter("nx_blue", pm.get_shader_parameter("BLUE_COMPONENT"))

# The posterization layer of the same scene (both sit under the camera's "post processing" node; scene nodes have
# the scene root as owner).
func _posterizer_for(v: Node):
	if v.owner == null:
		return null
	for id in posterizers:
		var pc = posterizers[id][0].get_ref()
		if pc and pc.owner == v.owner:
			return posterizers[id]
	return null

const MERGED_CODE := """
shader_type canvas_item;
render_mode blend_mix, unshaded;
// vignette.gdshader (the game's), then the posterization pass, in one pass. Generated by Buckshot Roulette NX.
uniform float brightness : hint_range(-1, 1) = 0;
uniform float contrast : hint_range(0, 3) = 1.0;
uniform float saturation : hint_range(0, 3) = 1.0;
uniform float redVal : hint_range(0, 1) = 1.0;
uniform float greenVal : hint_range(0, 1) = 1.0;
uniform float blueVal : hint_range(0, 1) = 1.0;
uniform vec4 tint_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float tint_effect_factor : hint_range(0, 1) = 0.0;
uniform float nx_posterize = 0.0;
uniform float nx_red = 7.0;
uniform float nx_green = 7.0;
uniform float nx_blue = 7.0;
uniform sampler2D SCREEN_TEXTURE : hint_screen_texture;

mat4 contrastMatrix(float _contrast) {
	float t = (1.0 - _contrast) / 2.0;
	return mat4(vec4(_contrast, 0, 0, 0), vec4(0, _contrast, 0, 0), vec4(0, 0, _contrast, 0), vec4(t, t, t, 1));
}
mat4 brightnessMatrix(float _brightness) {
	return mat4(vec4(1, 0, 0, 0), vec4(0, 1, 0, 0), vec4(0, 0, 1, 0), vec4(_brightness, _brightness, _brightness, 1));
}
mat4 saturationMatrix(float _saturation) {
	vec3 luminance = vec3(0.3086, 0.6094, 0.0820);
	float oneMinusSat = 1.0 - _saturation;
	vec3 red = vec3(luminance.x * oneMinusSat);
	red += vec3(_saturation, 0, 0) * redVal;
	vec3 green = vec3(luminance.y * oneMinusSat);
	green += vec3(0, _saturation, 0) * greenVal;
	vec3 blue = vec3(luminance.z * oneMinusSat);
	blue += vec3(0, 0, _saturation) * blueVal;
	return mat4(vec4(red, 0), vec4(green, 0), vec4(blue, 0), vec4(0, 0, 0, 1));
}
void fragment() {
	vec4 c = texture(SCREEN_TEXTURE, SCREEN_UV);
	vec4 c2 = c * tint_color;
	vec4 v = brightnessMatrix(brightness) * contrastMatrix(contrast) * saturationMatrix(saturation) * mix(c, c2, tint_effect_factor);
	if (SCREEN_UV.y < SCREEN_PIXEL_SIZE.y) {
		v = c; // top pixel row: outside the original vignette rect (only reached through the grown rect)
		if (nx_posterize < 0.5) {
			discard;
		}
	}
	if (nx_posterize > 0.5) {
		// What the buffer holds after the vignette pass: its output alpha-blended (blend_mix) over the screen, then the
		// posterization pass on that.
		float a = clamp(v.a, 0.0, 1.0);
		vec3 col = clamp(v.rgb, 0.0, 1.0) * a + c.rgb * (1.0 - a);
		col.r = floor(col.r * nx_red) / nx_red;
		col.g = floor(col.g * nx_green) / nx_green;
		col.b = floor(col.b * nx_blue) / nx_blue;
		COLOR = vec4(col, 1.0);
	} else {
		COLOR = v;
	}
}
"""

func set_screen_filters(on: bool):
	if on == screen_filters:
		return # nothing to do (the DEV tab calls this on every change; don't touch the game's layers)
	screen_filters = on
	for id in filters.keys():
		var c = filters[id][0].get_ref()
		if c == null:
			filters.erase(id)
			continue
		if on:
			c.visible = filters[id][1]
		else:
			filters[id][1] = c.visible # as the game has it now
			c.visible = false

# While filters are off, the game may still switch layers on (e.g. effects): remember that, keep them hidden.
func _keep_filters_off(delta):
	filter_t += delta
	if screen_filters or filter_t < 0.25:
		return
	filter_t = 0.0
	for id in filters.keys():
		var c = filters[id][0].get_ref()
		if c == null:
			filters.erase(id)
		elif c.visible:
			filters[id][1] = true
			c.visible = false

# Drop entries of freed nodes/materials (scenes come and go; the tables would otherwise only grow).
func _prune():
	for table in [materials, filters]:
		for id in table.keys():
			if table[id][0].get_ref() == null:
				table.erase(id)

# Multiplayer needs Steam, which the Switch does not have. The game would only show "no connection" (after clearing the
# save file), and loading its lobby scene crashes on Switch, so the menu entry is hidden.
func _process(delta):
	_lights(delta)
	_keep_filters_off(delta)
	_update_merge()
	prune_t += delta
	if prune_t > 5.0:
		prune_t = 0.0
		_prune()
	var i := 0
	while i < tracked.size():
		var e = tracked[i]
		var n = e[0]
		if !is_instance_valid(n):
			tracked.remove_at(i)
			continue
		var t: float = n.transparency
		if t != e[1]:
			e[1] = t
			_apply(n, t, e)
		i += 1

func _apply(n, t: float, e):
	var a: float = clamp(1.0 - t, 0.0, 1.0)
	if n is Label3D:
		var c: Color = n.modulate
		c.a = e[2] * a
		n.modulate = c
		var oc: Color = n.outline_modulate
		oc.a = a
		n.outline_modulate = oc
		return
	var m = n.material_override
	if !(m is StandardMaterial3D):
		return
	# Switch to alpha blending once and keep it (changing it back and forth would recompile the shader).
	if t > 0.0 and m.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var col: Color = m.albedo_color
	col.a = e[2] * a
	m.albedo_color = col

func _lights(delta):
	var shown := 0
	var hidden_dark := 0
	var i := 0
	while i < lights.size():
		var l = lights[i]
		if !is_instance_valid(l):
			lights.remove_at(i)
			continue
		i += 1
		var dark: bool = l.light_energy <= 0.001 or l.light_color.v <= 0.001
		if l.has_meta("nx_dark"):
			if !dark:
				l.remove_meta("nx_dark")
				l.visible = true
			else:
				if l.visible:
					l.visible = false # the game switched it back on while still dark
				hidden_dark += 1
		elif dark and l.visible:
			l.set_meta("nx_dark", true)
			l.visible = false
			hidden_dark += 1
		if l.is_visible_in_tree():
			shown += 1
	stat_t += delta
	if verbose and stat_t >= 10.0:
		stat_t = 0.0
		print("[nx lights] visible %d, hidden while dark %d, total %d" % [shown, hidden_dark, lights.size()])
