extends Control
## Speed lines over one player's view, plus the NITRO bar.
## Three looks:
##   1. Fast (past ~55% of top speed): a few faint white streaks at the screen edges.
##   2. Near top speed: more, longer, brighter streaks, added gradually as speed climbs.
##   3. Nitro / boost: dense coloured streaks (blue for nitro, orange for a boost pad).
## The NITRO bar turns from blue to a pulsing gold "NITRO READY" when the meter is full.

const MAX_LINES := 70
const START := 0.55   # fraction of top speed where the first lines appear

var kart: Node = null
var _lines: Array = []   # {ang, r, len, spd, w}
var _level := 0.0        # 0..1 smoothed intensity
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)
	for i in MAX_LINES:
		_lines.append(_new_line(true))


func _new_line(anywhere: bool) -> Dictionary:
	return {
		"ang": _rng.randf() * TAU,
		"r": _rng.randf_range(0.35, 1.0) if anywhere else _rng.randf_range(0.3, 0.5),
		"len": _rng.randf_range(0.08, 0.22),
		"spd": _rng.randf_range(1.4, 2.6),
		"w": _rng.randf_range(1.0, 2.6),
	}


func _process(delta: float) -> void:
	if kart == null or not is_instance_valid(kart):
		return
	var boosting: bool = kart.boost_time > 0.0 or kart.nitro_time > 0.0
	var frac := clampf(absf(kart.speed) / kart.MAX_SPEED, 0.0, 1.2)
	var want := clampf((frac - START) / (1.0 - START), 0.0, 1.0)
	if boosting:
		want = 1.0
	_level = move_toward(_level, want, delta * (3.0 if want > _level else 1.5))
	for l in _lines:
		l.r += l.spd * delta * (0.6 + _level)
		if l.r > 1.25:
			var fresh := _new_line(false)
			l.merge(fresh, true)
	queue_redraw()


func _draw() -> void:
	if kart == null or not is_instance_valid(kart):
		return
	var sz := size
	var centre := Vector2(sz.x * 0.5, sz.y * 0.42)
	var reach := sz.length() * 0.55
	var boosting: bool = kart.boost_time > 0.0 or kart.nitro_time > 0.0
	# How many lines and how strong: grows smoothly from look 1 to look 2; boost = look 3.
	var count := int(round(MAX_LINES * (0.12 + 0.5 * _level))) if _level > 0.01 else 0
	if boosting:
		count = MAX_LINES
	var col := Color(1, 1, 1)
	if kart.nitro_time > 0.0:
		col = Color("5fd0ff")
	elif kart.boost_time > 0.0:
		col = Color("ffa040")
	var alpha := (0.12 + 0.4 * _level) * (1.4 if boosting else 1.0)
	for i in count:
		var l: Dictionary = _lines[i]
		var dir := Vector2.from_angle(l.ang)
		# Keep the middle (the car and the road ahead) clear: lines live near the edges.
		var r0: float = maxf(l.r, 0.45)
		var r1: float = r0 + l.len * (0.6 + _level * 1.2)
		var a := centre + dir * r0 * reach
		var b := centre + dir * r1 * reach
		var fade := clampf((l.r - 0.35) * 3.0, 0.0, 1.0)
		draw_line(a, b, Color(col.r, col.g, col.b, alpha * fade), l.w * (1.0 + _level), true)
	_draw_nitro(sz)


func _draw_nitro(sz: Vector2) -> void:
	if kart.finished:
		return
	var w := clampf(sz.x * 0.28, 140.0, 360.0)
	var h := clampf(sz.y * 0.035, 12.0, 24.0)
	var pos := Vector2(18, sz.y - h - 74)  # above the screen help text
	var full: bool = kart.nitro >= 0.999
	var burning: bool = kart.nitro_time > 0.0
	var t := Time.get_ticks_msec() / 1000.0
	draw_rect(Rect2(pos - Vector2(3, 3), Vector2(w + 6, h + 6)), Color(0, 0, 0, 0.55))
	var fill_col := Color("3fa9ff")
	if burning:
		fill_col = Color("9fe8ff").lerp(Color.WHITE, 0.5 + 0.5 * sin(t * 30.0))
	elif full:
		fill_col = Color("ffcc33").lerp(Color("ff7a1a"), 0.5 + 0.5 * sin(t * 8.0))
	draw_rect(Rect2(pos, Vector2(w * clampf(kart.nitro, 0.0, 1.0), h)), fill_col)
	if full and not burning:
		var glow := 0.35 + 0.35 * sin(t * 8.0)
		draw_rect(Rect2(pos - Vector2(5, 5), Vector2(w + 10, h + 10)), Color(1, 0.8, 0.2, glow), false, 3.0)
	var font := get_theme_default_font()
	var label := "NITRO READY" if full and not burning else ("NITRO!" if burning else "NITRO")
	draw_string_outline(font, pos + Vector2(0, -8), label, HORIZONTAL_ALIGNMENT_LEFT, -1, int(h * 1.1), 4, Color(0, 0, 0, 0.8))
	draw_string(font, pos + Vector2(0, -8), label, HORIZONTAL_ALIGNMENT_LEFT, -1, int(h * 1.1),
		fill_col if full or burning else Color(1, 1, 1, 0.85))
