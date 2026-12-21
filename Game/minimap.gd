extends Control
## Small track map in the top-right corner of one player's view.
## Shows the whole track, the start line, every car as a coloured dot,
## and this player's own car larger, ringed in white, with an arrow for its heading.

var main: Node = null
var kart: Node = null
var _track: Node = null
var _line := PackedVector2Array()   # track centre line, already fitted into the map box
var _box := Vector2.ZERO
var _scale := 1.0
var _origin := Vector2.ZERO
var _min := Vector2.ZERO


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)


func _process(_delta: float) -> void:
	queue_redraw()


func _map_size() -> Vector2:
	var side := clampf(minf(size.x, size.y) * 0.36, 120.0, 280.0)
	return Vector2(side, side)


func _fit() -> void:
	_track = main.track
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for p: Vector3 in _track.pts:
		lo = lo.min(Vector2(p.x, p.z))
		hi = hi.max(Vector2(p.x, p.z))
	var span := hi - lo
	var inner := _box - Vector2(20, 20)
	_scale = minf(inner.x / maxf(span.x, 1.0), inner.y / maxf(span.y, 1.0))
	_min = lo
	_origin = (_box - span * _scale) / 2.0
	_line = PackedVector2Array()
	for p: Vector3 in _track.pts:
		_line.append(_to_map(p))
	if not _line.is_empty():
		_line.append(_line[0])


func _to_map(p: Vector3) -> Vector2:
	return _origin + (Vector2(p.x, p.z) - _min) * _scale


func _draw() -> void:
	if main == null or kart == null or not is_instance_valid(kart) or main.track == null:
		return
	var box := _map_size()
	if main.track != _track or box != _box:
		_box = box
		_fit()
	var at := Vector2(size.x - box.x - 14, 14)
	draw_set_transform(at)
	draw_rect(Rect2(Vector2.ZERO, box), Color(0, 0, 0, 0.45))
	draw_rect(Rect2(Vector2.ZERO, box), Color(1, 1, 1, 0.25), false, 2.0)
	# Road: dark outline, light centre.
	draw_polyline(_line, Color(0, 0, 0, 0.6), 7.0, true)
	draw_polyline(_line, Color(0.85, 0.85, 0.85, 0.9), 4.0, true)
	# Start / finish line.
	var s0: Vector3 = _track.pts[0]
	var n0: Vector3 = _track.nors[0]
	draw_line(_to_map(s0 + n0 * _track.half_w * 1.6), _to_map(s0 - n0 * _track.half_w * 1.6), Color.WHITE, 3.0)
	# Other cars first, then this player's car on top.
	for k in main.karts.values():
		if k == kart or not k.visible:
			continue
		var q := _to_map(k.position)
		draw_circle(q, 5.5, Color.BLACK)
		draw_circle(q, 4.2, k.color)
	var me := _to_map(kart.position)
	var fwd3: Vector3 = -kart.global_transform.basis.z
	var fwd := Vector2(fwd3.x, fwd3.z).normalized()
	var side := Vector2(-fwd.y, fwd.x)
	var tip := me + fwd * 13.0
	draw_colored_polygon(PackedVector2Array([tip, me + side * 6.0 - fwd * 2.0, me - side * 6.0 - fwd * 2.0]), Color.WHITE)
	draw_circle(me, 8.5, Color.WHITE)
	draw_circle(me, 6.5, kart.color)
	draw_set_transform(Vector2.ZERO)
