extends CanvasLayer
# Switch: draws the mouse cursor (there is no hardware cursor). The display server passes
# the game's custom cursor image and the mouse mode through ProjectSettings ("nx/cursor*").

var sprite := Sprite2D.new()
var fallback: Texture2D

func _ready():
	layer = 128
	process_mode = Node.PROCESS_MODE_ALWAYS
	sprite.centered = false
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	for y in 16:
		for x in 16:
			if x <= y and x + y < 24:
				img.set_pixel(x, y, Color.BLACK if (x == 0 or x == y or x + y == 23) else Color.WHITE)
	fallback = ImageTexture.create_from_image(img)
	add_child(sprite)

func _process(_delta):
	_draw_cursor()

func _draw_cursor():
	var vis: bool = ProjectSettings.get_setting("nx/cursor_visible", true)
	sprite.visible = vis
	if !vis:
		return
	var tex = ProjectSettings.get_setting("nx/cursor", null)
	var hot: Vector2 = ProjectSettings.get_setting("nx/cursor_hotspot", Vector2.ZERO)
	if tex is Texture2D:
		sprite.texture = tex
	else:
		sprite.texture = fallback
		hot = Vector2.ZERO
	# Window pixels -> canvas coordinates (the game uses a stretched viewport).
	var vp := get_viewport()
	var xf := vp.get_final_transform()
	var p := xf.affine_inverse() * Vector2(DisplayServer.mouse_get_position())
	sprite.scale = Vector2.ONE / xf.get_scale()
	sprite.position = p - hot * sprite.scale
