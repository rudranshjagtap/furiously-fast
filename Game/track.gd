extends Node3D
## Builds a closed-loop race track from a layout in tracks.gd and answers
## "where on the track is this point?" for laps, positions and walls.

const SAMPLES_PER_SEGMENT := 24
const WALL_GAP := 3.5  # grass between road edge and barrier
const SCALE := 2.8  # layout points are multiplied by this (2x the first version)
const GROUND := Vector2(820, 640)
const ROAD_Y := 0.14  # road sits clearly above the ground, water and bridge decks (no flicker)
const CELL := 4.0     # grid used to keep scenery off the road and out of the river

var def: Dictionary
var pts: PackedVector3Array = []    # centre line samples
var tans: PackedVector3Array = []   # unit direction of travel
var nors: PackedVector3Array = []   # unit vector to the left
var half_w := 7.0
var pad_idx: Array[int] = []
var bridge := PackedByteArray()      # 1 where a road sample is over water
var river_pts: PackedVector3Array = []
var river_half := 8.0
var lamps: Array[StandardMaterial3D] = []
var _blocked := PackedByteArray()
var _gw := 0
var _gh := 0
var _clouds: Node3D
var _water_mat: ShaderMaterial
var _amount := 1.0
var _placed := {}        # kind -> Array of world positions placed in the track editor
var _used_kinds := {}
var _lakes: Array = []     # [centre (world), radius]
## Drift zones: every turn plus DRIFT_LEAD metres before and after it. Inside, the lightest
## tilt with BRAKE starts a drift. Zones closer than DRIFT_JOIN metres are joined into one.
var drift_zone := PackedByteArray()
const DRIFT_LEAD := 18.0
const DRIFT_JOIN := 20.0
const DRIFT_TURN_RADIUS := 70.0  # bends tighter than this count as turns


func build(d: Dictionary) -> void:
	def = d
	half_w = d.width / 2.0
	_sample(d.points)
	for f in d.pads:
		pad_idx.append(int(f * pts.size()) % pts.size())
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(d.name)
	_grid_init()
	for p in pts:
		_stamp(p, half_w + WALL_GAP + 5.0)
	_ground(d)
	_water(d)
	_road(d.road)
	_curbs()
	_drift_zones()
	_start_line()
	_arch()
	_traffic_light()
	_finish_flags()
	var stands: Array = d.get("stands", [])
	if stands.is_empty():
		_grandstand(rng, pts[2] + nors[2] * (wall_limit() + 7.0), nors[2])
	else:
		for s: Vector2 in stands:
			var at := Vector3(s.x, 0, s.y) * SCALE
			var near: Vector3 = pts[locate(at).idx]
			var across := Vector3(at.x - near.x, 0, at.z - near.z).normalized()
			if across.length() < 0.5:
				across = Vector3.FORWARD
			_grandstand(rng, at, across)
	_pads()
	_barriers()
	_bridges()
	_amount = d.get("amount", 1.0)
	var objs: Dictionary = d.get("objects", {})
	for kind in objs:
		_placed[kind] = []
		for o: Vector2 in objs[kind]:
			var w := Vector3(o.x, 0, o.y) * SCALE
			_placed[kind].append(w)
			_stamp(w, 2.0)
	_scenery(d.scenery, rng)
	# Things placed in the editor that this theme doesn't scatter by itself.
	for kind in _placed:
		if not _used_kinds.has(kind):
			_scatter_kind(kind, rng, 0)
	_sky_clouds(rng, d.scenery)


func _process(delta: float) -> void:
	if _clouds:
		_clouds.rotation.y += delta * 0.004


## Start lights: reds = how many red lamps are lit (0-3), green = the GO lamp.
func set_lights(reds: int, green: bool) -> void:
	for i in lamps.size():
		var on := (i < 3 and i < reds and not green) or (i == 3 and green)
		var m := lamps[i]
		m.emission_enabled = on
		m.albedo_color = (Color("ff2a1a") if i < 3 else Color("2bff4a")) if on else Color(0.12, 0.12, 0.12)


func count() -> int:
	return pts.size()


## Nearest centre-line sample: {idx, lateral (signed, + = left)}.
func locate(p: Vector3) -> Dictionary:
	var best := 0
	var best_d := INF
	for i in pts.size():
		var dx := p.x - pts[i].x
		var dz := p.z - pts[i].z
		var dd := dx * dx + dz * dz
		if dd < best_d:
			best_d = dd
			best = i
	var off := p - pts[best]
	off.y = 0
	return {"idx": best, "lateral": off.dot(nors[best])}


func wall_limit() -> float:
	return half_w + WALL_GAP


## Grid spot for a starting slot, behind the start line.
func grid_transform(slot: int) -> Transform3D:
	var row := slot / 2
	var lane := slot % 2
	var p: Vector3 = pts[0] - tans[0] * (6.0 + row * 10.0) + nors[0] * (3.4 if lane == 0 else -3.4)
	var basis := Basis(Vector3.UP, atan2(-tans[0].x, -tans[0].z))
	return Transform3D(basis, p)


# ---------------------------------------------------------------- geometry

func _sample(cps: Array) -> void:
	var n := cps.size()
	for i in n:
		var p0: Vector2 = cps[(i - 1 + n) % n]
		var p1: Vector2 = cps[i]
		var p2: Vector2 = cps[(i + 1) % n]
		var p3: Vector2 = cps[(i + 2) % n]
		for s in SAMPLES_PER_SEGMENT:
			var t := float(s) / SAMPLES_PER_SEGMENT
			var v := 0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t * t + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t * t * t)
			pts.append(Vector3(v.x, 0, v.y) * SCALE)
	var m := pts.size()
	for i in m:
		var t := (pts[(i + 1) % m] - pts[(i - 1 + m) % m]).normalized()
		tans.append(t)
		nors.append(Vector3(t.z, 0, -t.x))


func _mat(c: Color, vertex_colors := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.vertex_color_use_as_albedo = vertex_colors
	m.vertex_color_is_srgb = vertex_colors
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _strip(a: float, b: float, y: float, colors: Array) -> MeshInstance3D:
	# Band between lateral offsets a and b, coloured per sample (alternating colours).
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_normal(Vector3.UP)
	var m := pts.size()
	for i in m:
		var j := (i + 1) % m
		var c: Color = colors[(i / 2) % colors.size()]
		st.set_color(c)
		var qa := pts[i] + nors[i] * a + Vector3(0, y, 0)
		var qb := pts[i] + nors[i] * b + Vector3(0, y, 0)
		var ra := pts[j] + nors[j] * a + Vector3(0, y, 0)
		var rb := pts[j] + nors[j] * b + Vector3(0, y, 0)
		for v in [qa, ra, qb, qb, ra, rb]:
			st.add_vertex(v)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat(Color.WHITE, true)
	add_child(mi)
	return mi



# ---------------------------------------------------------------- helpers

func _grid_init() -> void:
	_gw = int(GROUND.x / CELL)
	_gh = int(GROUND.y / CELL)
	_blocked.resize(_gw * _gh)
	_blocked.fill(0)


func _cell(p: Vector3) -> Vector2i:
	return Vector2i(int((p.x + GROUND.x / 2.0) / CELL), int((p.z + GROUND.y / 2.0) / CELL))


func _stamp(p: Vector3, r: float) -> void:
	var c := _cell(p)
	var n := int(ceil(r / CELL))
	for y in range(c.y - n, c.y + n + 1):
		for x in range(c.x - n, c.x + n + 1):
			if x >= 0 and y >= 0 and x < _gw and y < _gh:
				var cx := (x + 0.5) * CELL - GROUND.x / 2.0
				var cz := (y + 0.5) * CELL - GROUND.y / 2.0
				if Vector2(cx - p.x, cz - p.z).length() <= r + CELL * 0.7:
					_blocked[y * _gw + x] = 1


func _free(p: Vector3) -> bool:
	var c := _cell(p)
	if c.x < 0 or c.y < 0 or c.x >= _gw or c.y >= _gh:
		return false
	return _blocked[c.y * _gw + c.x] == 0


func _spot(rng: RandomNumberGenerator, keep_clear: float) -> Variant:
	for t in 40:
		var p: Vector3 = Vector3(rng.randf_range(-GROUND.x / 2.0 + 8, GROUND.x / 2.0 - 8), 0, rng.randf_range(-GROUND.y / 2.0 + 8, GROUND.y / 2.0 - 8))
		if _free(p):
			_stamp(p, keep_clear)
			return p
	return null


## Positions for one kind of scenery: first everything placed in the track editor, then
## count random free spots (scaled by the track's scenery amount).
func _spots(rng: RandomNumberGenerator, count: int, keep_clear: float, kind: String) -> Array:
	_used_kinds[kind] = true
	var out: Array = _placed.get(kind, []).duplicate()
	for k in int(count * _amount):
		var p = _spot(rng, keep_clear)
		if p != null:
			out.append(p)
	return out


## Builds just the editor-placed objects of a kind (count = extra random ones).
func _scatter_kind(kind: String, rng: RandomNumberGenerator, count: int) -> void:
	match kind:
		"tree": _trees(rng, count)
		"pine": _pines(rng, count)
		"bush": _bushes(rng, count, [Color("3f7d32"), Color("5a9a3c"), Color("2f6b2a")])
		"flowers": _flowers(rng, count)
		"rock": _rocks(rng, count, Color("8d8f93"), 0.8)
		"mesa": _mesas(rng, count)
		"cactus": _cacti(rng, count)
		"palm": _palms_near_water(rng, false)
		"snowman": _snowmen(rng, count)


func _tex_mat(path: String, tint: Color, world_scale: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_texture = load(path)
	m.albedo_color = tint
	m.uv1_triplanar = true
	m.uv1_world_triplanar = true
	m.uv1_scale = Vector3.ONE / world_scale
	m.roughness = 0.95
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


## Many copies of one mesh in a single draw (for trees, rocks, crowd...).
func _mm(mesh: Mesh, mat: Material, xforms: Array, colors: Array = []) -> void:
	if xforms.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = not colors.is_empty()
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
		if mm.use_colors:
			mm.set_instance_color(i, colors[i])
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.material_override = mat
	add_child(mi)


func _vc_mat() -> StandardMaterial3D:
	var m := _mat(Color.WHITE, true)
	m.cull_mode = BaseMaterial3D.CULL_BACK
	return m


func _xf(pos: Vector3, scale: Vector3, yaw := 0.0) -> Transform3D:
	return Transform3D(Basis(Vector3.UP, yaw).scaled(scale), pos)


func _sphere(r := 1.0, h := 2.0) -> SphereMesh:
	var m := SphereMesh.new()
	m.radius = r
	m.height = h
	m.radial_segments = 12
	m.rings = 6
	return m


func _cyl(top: float, bottom: float, h: float) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = top
	m.bottom_radius = bottom
	m.height = h
	m.radial_segments = 10
	m.rings = 1
	return m


# ---------------------------------------------------------------- ground, water, road

func _ground(d: Dictionary) -> void:
	var g := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = GROUND
	g.mesh = pm
	g.material_override = _tex_mat(d.texture, Color.WHITE, 14.0)
	g.position.y = -0.08
	add_child(g)
	# A far ring of the same ground so the edge of the world isn't visible.
	var far := MeshInstance3D.new()
	var fm := PlaneMesh.new()
	fm.size = GROUND * 4.0
	far.mesh = fm
	far.material_override = _tex_mat(d.texture, Color(0.9, 0.9, 0.9), 14.0)
	far.position.y = -0.4
	add_child(far)


const WATER_SHADER := """
shader_type spatial;
uniform vec4 deep : source_color = vec4(0.08, 0.32, 0.55, 1.0);
uniform vec4 shallow : source_color = vec4(0.25, 0.62, 0.85, 1.0);
uniform float flow = 1.0;
void fragment() {
	vec3 w = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float t = TIME * flow;
	float ripple = sin(w.x * 0.45 + t * 1.7) * sin(w.z * 0.38 - t * 1.3) + 0.5 * sin((w.x + w.z) * 0.9 + t * 2.3);
	ALBEDO = mix(deep.rgb, shallow.rgb, 0.5 + 0.3 * ripple);
	ROUGHNESS = mix(0.05, 0.3, 1.0 - flow);
	SPECULAR = 0.9;
}
"""


func _water(d: Dictionary) -> void:
	var frozen: bool = d.get("frozen", false)
	_water_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = WATER_SHADER
	_water_mat.shader = sh
	if frozen:
		_water_mat.set_shader_parameter("deep", Color("5f9fc8"))
		_water_mat.set_shader_parameter("shallow", Color("a9d4ec"))
		_water_mat.set_shader_parameter("flow", 0.0)
	var bank_col := Color("8a6b44") if d.scenery != "pines" else Color("7f8d96")
	var lines: Array = d.get("rivers", []).duplicate()
	if d.has("river"):
		lines.append(d.river)
	for rp: Array in lines:
		_river(rp, bank_col)
	for lake in d.get("lakes", []):
		var c: Vector2 = lake[0] * SCALE
		var r: float = lake[1] * SCALE
		var bank := MeshInstance3D.new()
		bank.mesh = _cyl(r + 4.0, r + 4.0, 0.01)
		bank.material_override = _mat(bank_col)
		bank.position = Vector3(c.x, 0.0, c.y)
		add_child(bank)
		var w := MeshInstance3D.new()
		w.mesh = _cyl(r, r, 0.01)
		w.material_override = _water_mat
		w.position = Vector3(c.x, 0.0, c.y)
		add_child(w)
		_stamp(Vector3(c.x, 0, c.y), r + 6.0)
		_lakes.append([Vector3(c.x, 0, c.y), r])  # roads over the lake get a bridge too


## One river: an open Catmull-Rom curve through the points, with banks.
func _river(rp: Array, bank_col: Color) -> void:
	if rp.size() < 2:
		return
	var line := PackedVector3Array()
	# Open Catmull-Rom curve through the river points.
	var n := rp.size()
	for i in n - 1:
		var p0: Vector2 = rp[maxi(i - 1, 0)]
		var p1: Vector2 = rp[i]
		var p2: Vector2 = rp[i + 1]
		var p3: Vector2 = rp[mini(i + 2, n - 1)]
		for s in 16:
			var t := float(s) / 16.0
			var v := 0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t * t + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t * t * t)
			line.append(Vector3(v.x, 0, v.y) * SCALE)
	var last: Vector2 = rp[n - 1]
	line.append(Vector3(last.x, 0, last.y) * SCALE)
	_ribbon(line, river_half + 4.0, -0.04, bank_col)
	var water := _ribbon(line, river_half, 0.0, Color.WHITE)
	water.material_override = _water_mat
	for p in line:
		_stamp(p, river_half + 6.0)
	river_pts.append_array(line)


func _ribbon(line: PackedVector3Array, half: float, y: float, c: Color) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_normal(Vector3.UP)
	st.set_color(c)
	for i in line.size() - 1:
		var t0 := (line[mini(i + 1, line.size() - 1)] - line[maxi(i - 1, 0)]).normalized()
		var t1 := (line[mini(i + 2, line.size() - 1)] - line[i]).normalized()
		var n0 := Vector3(t0.z, 0, -t0.x) * half
		var n1 := Vector3(t1.z, 0, -t1.x) * half
		var a: Vector3 = line[i] + n0 + Vector3(0, y, 0)
		var b: Vector3 = line[i] - n0 + Vector3(0, y, 0)
		var a2 := line[i + 1] + n1 + Vector3(0, y, 0)
		var b2 := line[i + 1] - n1 + Vector3(0, y, 0)
		for v in [a, a2, b, b, a2, b2]:
			st.add_vertex(v)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat(Color.WHITE, true)
	add_child(mi)
	return mi


func _road(c: Color) -> void:
	var road := _strip(-half_w, half_w, ROAD_Y, [Color.WHITE])
	road.material_override = _tex_mat("res://textures/tex_asphalt.png", c.lightened(0.55), 8.0)
	# dashed centre line
	_strip(-0.25, 0.25, ROAD_Y + 0.03, [Color(1, 1, 1, 1), Color(0, 0, 0, 0), Color(0, 0, 0, 0)])
	# the dash strip's gaps must be invisible: use alpha
	var dash: MeshInstance3D = get_child(get_child_count() - 1)
	var dm := _mat(Color.WHITE, true)
	dm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	dash.material_override = dm


func _curbs() -> void:
	var red := Color("d63a3a")
	_strip(half_w, half_w + 1.3, ROAD_Y + 0.04, [red, Color.WHITE])
	_strip(-half_w - 1.3, -half_w, ROAD_Y + 0.04, [red, Color.WHITE])


func _drift_zones() -> void:
	var m := pts.size()
	var seg := PackedFloat32Array()  # distance from sample i to i+1
	seg.resize(m)
	var total := 0.0
	for i in m:
		seg[i] = pts[i].distance_to(pts[(i + 1) % m])
		total += seg[i]
	var step := total / m
	# 1) Where is the road turning? Heading change over ~8 m, as a curvature.
	var w := maxi(1, roundi(4.0 / step))
	var turn := PackedByteArray()
	turn.resize(m)
	for i in m:
		var a := tans[(i - w + m) % m]
		var b := tans[(i + w) % m]
		var ang := absf(Vector2(a.x, a.z).angle_to(Vector2(b.x, b.z)))
		turn[i] = 1 if ang / (2.0 * w * step) > 1.0 / DRIFT_TURN_RADIUS else 0
	# 2) Grow every turn by DRIFT_LEAD metres each way.
	var grow := maxi(1, roundi(DRIFT_LEAD / step))
	drift_zone.resize(m)
	drift_zone.fill(0)
	for i in m:
		if turn[i] == 1:
			for k in range(-grow, grow + 1):
				drift_zone[(i + k + m) % m] = 1
	# 3) Join zones with short gaps between them.
	var gap := roundi(DRIFT_JOIN / step)
	var start := -1
	for i in m:
		if drift_zone[i] == 1 and drift_zone[(i + 1) % m] == 0:
			start = i
			break
	if start >= 0:
		var run := 0
		for c in m:
			var j := (start + 1 + c) % m
			if drift_zone[j] == 0:
				run += 1
			else:
				if run > 0 and run <= gap:
					for k in run:
						drift_zone[(j - 1 - k + m) % m] = 1
				run = 0
	# 4) Paint them: blue dashed lane markings just inside both road edges.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_normal(Vector3.UP)
	var y := Vector3(0, ROAD_Y + 0.03, 0)
	var blue := Color(0.25, 0.75, 1.0, 1.0)
	for i in m:
		var j := (i + 1) % m
		if drift_zone[i] == 0 or drift_zone[j] == 0 or (i / 3) % 2 == 1:
			continue
		for side: float in [1.0, -1.0]:
			var a := (half_w - 2.1) * side
			var b := (half_w - 0.4) * side
			var qa := pts[i] + nors[i] * a + y
			var qb := pts[i] + nors[i] * b + y
			var ra := pts[j] + nors[j] * a + y
			var rb := pts[j] + nors[j] * b + y
			for v in [qa, ra, qb, qb, ra, rb]:
				st.set_color(blue)
				st.add_vertex(v)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mi.material_override = mat
	add_child(mi)


func in_drift_zone(idx: int) -> bool:
	return drift_zone.size() > idx and drift_zone[idx] == 1


func _start_line() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_normal(Vector3.UP)
	var cells := 10
	var cw := half_w * 2.0 / cells
	for row in 2:
		for k in cells:
			st.set_color(Color.WHITE if (k + row) % 2 == 0 else Color.BLACK)
			var l0 := -half_w + k * cw
			var f0 := row * 1.0 - 1.0
			var o := pts[0] + Vector3(0, ROAD_Y + 0.05, 0)
			var a: Vector3 = o + nors[0] * l0 + tans[0] * f0
			var b: Vector3 = o + nors[0] * (l0 + cw) + tans[0] * f0
			var c := a + tans[0]
			var d := b + tans[0]
			for v in [a, b, c, c, b, d]:
				st.add_vertex(v)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat(Color.WHITE, true)
	add_child(mi)


func _box(size: Vector3, pos: Vector3, c: Color, yaw := 0.0, glow := false) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	var m := _mat(c)
	m.cull_mode = BaseMaterial3D.CULL_BACK
	if glow:
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = 0.8
	mi.material_override = m
	mi.position = pos
	mi.rotation.y = yaw
	add_child(mi)
	return mi


# ---------------------------------------------------------------- start / finish

func _arch() -> void:
	var yaw := atan2(-tans[0].x, -tans[0].z)
	for side: float in [-1.0, 1.0]:
		_box(Vector3(1.2, 9, 1.2), pts[0] + nors[0] * side * (half_w + 2.0) + Vector3(0, 4.5, 0), Color("2f3b52"), yaw)
	# Banner across the road (box X axis lines up with the road's width).
	_box(Vector3(half_w * 2.0 + 5.2, 1.8, 0.6), pts[0] + Vector3(0, 9.0, 0), Color("ffcc33"), yaw)
	var lbl := Label3D.new()
	lbl.text = "FINISH"
	lbl.font_size = 160
	lbl.pixel_size = 0.02
	lbl.outline_size = 24
	lbl.modulate = Color("1b1b1b")
	lbl.outline_modulate = Color("ffcc33")
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = pts[0] + Vector3(0, 13.0, 0)
	add_child(lbl)


## Four lamps hanging under the start banner, facing the grid: 3 red, then green for GO.
func _traffic_light() -> void:
	var yaw := atan2(-tans[0].x, -tans[0].z)
	var base := pts[0] + Vector3(0, 6.9, 0) - tans[0] * 0.2
	_box(Vector3(7.0, 1.6, 0.9), base, Color("15171b"), yaw)
	for k in 4:
		var lamp := MeshInstance3D.new()
		lamp.mesh = _sphere(0.55, 1.1)
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.12, 0.12, 0.12)
		m.emission = Color("ff2a1a") if k < 3 else Color("2bff4a")
		m.emission_energy_multiplier = 3.0
		lamp.material_override = m
		lamp.position = base + nors[0] * (2.4 - k * 1.6) - tans[0] * 0.5
		add_child(lamp)
		lamps.append(m)
	set_lights(0, false)


const FLAG_SHADER := """
shader_type spatial;
render_mode cull_disabled;
uniform sampler2D tex : filter_nearest, source_color;
uniform float speed = 4.0;
void vertex() {
	float w = UV.x;
	VERTEX.z += sin(TIME * speed + UV.x * 6.0) * 0.35 * w;
	VERTEX.y += sin(TIME * speed * 0.7 + UV.x * 4.0) * 0.1 * w;
}
void fragment() {
	ALBEDO = texture(tex, UV).rgb;
}
"""


func _flag_material(tex: Texture2D, speed := 4.0) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = FLAG_SHADER
	m.shader = sh
	m.set_shader_parameter("tex", tex)
	m.set_shader_parameter("speed", speed)
	return m


func _flag(pole_base: Vector3, height: float, size: Vector2, mat: Material, yaw: float) -> void:
	var pole := MeshInstance3D.new()
	pole.mesh = _cyl(0.12, 0.12, height)
	pole.material_override = _mat(Color("d8dce2"))
	pole.position = pole_base + Vector3(0, height / 2.0, 0)
	add_child(pole)
	var f := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = size
	pm.orientation = PlaneMesh.FACE_Z
	pm.subdivide_width = 12
	pm.subdivide_depth = 4
	f.mesh = pm
	f.material_override = mat
	# PlaneMesh is centred: shift so its left edge (UV.x = 0) sits on the pole.
	f.position = pole_base + Vector3(0, height - size.y / 2.0, 0) + Basis(Vector3.UP, yaw) * Vector3(size.x / 2.0, 0, 0)
	f.rotation.y = yaw
	add_child(f)


func _finish_flags() -> void:
	var img := Image.create(8, 6, false, Image.FORMAT_RGB8)
	for y in 6:
		for x in 8:
			img.set_pixel(x, y, Color.WHITE if (x + y) % 2 == 0 else Color.BLACK)
	var checker := _flag_material(ImageTexture.create_from_image(img))
	var yaw := atan2(-tans[0].x, -tans[0].z)
	for side: float in [-1.0, 1.0]:
		for k in 2:
			var p: Vector3 = pts[0] + nors[0] * side * (half_w + 3.4 + k * 2.5) + tans[0] * (k * 1.5 - 0.5)
			_flag(p, 7.5 - k * 1.2, Vector2(3.6, 2.4), checker, yaw + (PI / 2.0 if side > 0 else -PI / 2.0))
	# Colourful pennants on a rope along both sides of the start straight.
	var cols := [Color("e53935"), Color("fdd835"), Color("1e88e5"), Color("43a047"), Color("fb8c00"), Color.WHITE]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var n := pts.size()
	for side: float in [-1.0, 1.0]:
		for j in range(-8, 8):
			var i0 := (j + n) % n
			var i1 := (j + 1 + n) % n
			var a: Vector3 = pts[i0] + nors[i0] * side * (wall_limit() + 0.6) + Vector3(0, 3.2, 0)
			var b: Vector3 = pts[i1] + nors[i1] * side * (wall_limit() + 0.6) + Vector3(0, 3.2, 0)
			var flags := 5
			for f in flags:
				var p0: Vector3 = a.lerp(b, float(f) / flags)
				var p1: Vector3 = a.lerp(b, float(f + 0.8) / flags)
				var tip: Vector3 = (p0 + p1) / 2.0 - Vector3(0, 1.0, 0)
				st.set_color(cols[(f + j) % cols.size()])
				for v in [p0, p1, tip]:
					st.add_vertex(v)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var pm := _mat(Color.WHITE, true)
	mi.material_override = pm
	add_child(mi)
	for side: float in [-1.0, 1.0]:
		for j in range(-8, 9, 4):
			var i := (j + n) % n
			var pole := MeshInstance3D.new()
			pole.mesh = _cyl(0.1, 0.1, 3.4)
			pole.material_override = _mat(Color("d8dce2"))
			pole.position = pts[i] + nors[i] * side * (wall_limit() + 0.6) + Vector3(0, 1.7, 0)
			add_child(pole)


## A grandstand full of fans beside the start straight.
## A grandstand whose front edge is at start, rising away from the track along across.
func _grandstand(rng: RandomNumberGenerator, start: Vector3, across: Vector3) -> void:
	var along_dir := Vector3(across.z, 0, -across.x)
	var yaw := atan2(-along_dir.z, along_dir.x)
	var basis := Basis(Vector3.UP, yaw)
	var length := 46.0
	var fans: Array = []
	var fan_cols: Array = []
	var shirt := [Color("e53935"), Color("1e88e5"), Color("fdd835"), Color("43a047"), Color.WHITE, Color("fb8c00"), Color("8e24aa"), Color("f06292")]
	for tier in 6:
		var c := start + across * (tier * 2.0 + 1.0) + Vector3(0, tier * 1.1 + 0.55, 0)
		var step := _box(Vector3(length, tier * 1.1 + 1.1, 2.0), c - Vector3(0, (tier * 1.1 + 0.55) / 2.0, 0), Color("8f96a3").darkened(tier * 0.04), yaw)
		step.mesh.size.y = tier * 1.1 + 1.1
		step.position.y = (tier * 1.1 + 1.1) / 2.0
		for k in int(length / 1.3):
			if rng.randf() < 0.85:
				var along := -length / 2.0 + 0.6 + k * 1.3
				var p: Vector3 = c + basis * Vector3(along, 0, 0) + Vector3(0, 0.55 + 0.45, 0)
				fans.append(_xf(p, Vector3(0.7, 0.9 + rng.randf() * 0.3, 0.5), yaw))
				fan_cols.append(shirt[rng.randi() % shirt.size()])
	var fan_mesh := BoxMesh.new()
	_mm(fan_mesh, _vc_mat(), fans, fan_cols)
	# heads
	var heads: Array = []
	var head_cols: Array = []
	var skin := [Color("f1c27d"), Color("c68642"), Color("8d5524"), Color("ffdbac"), Color("e0ac69")]
	for t in fans:
		heads.append(Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * 0.32), t.origin + Vector3(0, 0.7, 0)))
		head_cols.append(skin[rng.randi() % skin.size()])
	_mm(_sphere(1.0, 2.0), _vc_mat(), heads, head_cols)
	# roof on posts
	for k in 5:
		var along := -length / 2.0 + k * length / 4.0
		var p: Vector3 = start + basis * Vector3(along, 0, 0) + across * 13.0
		_box(Vector3(0.5, 12.0, 0.5), p + Vector3(0, 6.0, 0), Color("c9ccd2"), yaw)
	var roof := _box(Vector3(length + 2.0, 0.5, 14.0), start + across * 6.5 + Vector3(0, 12.2, 0), Color("d63a3a"), yaw)
	roof.rotation.y = yaw
	_stamp(start + across * 7.0, 30.0)


func _pads() -> void:
	for i in pad_idx:
		var yaw := atan2(-tans[i].x, -tans[i].z)
		_box(Vector3(5, 0.08, 6), pts[i] + Vector3(0, ROAD_Y + 0.07, 0), Color("ff9a1f"), yaw, true)
		for k in 3:
			_box(Vector3(3.2, 0.1, 0.5), pts[i] + tans[i] * (k * 1.6 - 1.6) + Vector3(0, ROAD_Y + 0.12, 0), Color("fff2a8"), yaw, true)


# ---------------------------------------------------------------- barriers and bridges

func _barriers() -> void:
	bridge.resize(pts.size())
	bridge.fill(0)
	for i in pts.size():
		for q in river_pts:
			if Vector2(pts[i].x - q.x, pts[i].z - q.z).length() < half_w + river_half + 5.0:
				bridge[i] = 1
				break
		for l in _lakes:
			var lc: Vector3 = l[0]
			if Vector2(pts[i].x - lc.x, pts[i].z - lc.z).length() < l[1] + 6.0:
				bridge[i] = 1
	var lim := wall_limit()
	var blocks: Array = []
	var cols: Array = []
	for i in range(0, pts.size(), 2):
		if bridge[i] == 1:
			continue
		for side: float in [-1.0, 1.0]:
			var p: Vector3 = pts[i] + nors[i] * side * lim + Vector3(0, 0.5, 0)
			blocks.append(_xf(p, Vector3.ONE, atan2(-tans[i].x, -tans[i].z)))
			cols.append(Color("e8e8e8") if (i / 2) % 2 == 0 else Color("2d6cdf"))
	_mm(BoxMesh.new(), _vc_mat(), blocks, cols)


## Stone bridges where the road crosses water: a deck under the road, side walls and piers.
func _bridges() -> void:
	var n := pts.size()
	var walls: Array = []
	var deck: Array = []
	for i in n:
		if bridge[i] == 0 or bridge[(i + 1) % n] == 0:
			continue
		var j := (i + 1) % n
		var mid := (pts[i] + pts[j]) / 2.0
		var seg := pts[j] - pts[i]
		var yaw := atan2(-seg.x, -seg.z)
		var len := seg.length() + 0.4
		var nn := (nors[i] + nors[j]).normalized()
		deck.append(_xf(mid + Vector3(0, ROAD_Y - 0.12, 0), Vector3(half_w * 2.0 + 4.0, 0.12, len), yaw))
		for side: float in [-1.0, 1.0]:
			walls.append(_xf(mid + nn * side * (half_w + 1.8) + Vector3(0, 0.6, 0), Vector3(0.7, 1.2, len), yaw))
	var stone := _mat(Color("a89f91"))
	stone.cull_mode = BaseMaterial3D.CULL_BACK
	_mm(BoxMesh.new(), stone, walls)
	_mm(BoxMesh.new(), stone, deck)


# ---------------------------------------------------------------- scenery

func _scenery(kind: String, rng: RandomNumberGenerator) -> void:
	match kind:
		"trees":
			_trees(rng, 420)
			_bushes(rng, 260, [Color("3f7d32"), Color("5a9a3c"), Color("2f6b2a")])
			_rocks(rng, 50, Color("8d8f93"), 0.6)
			_flowers(rng, 220)
		"desert":
			_cacti(rng, 180)
			_rocks(rng, 160, Color("a95b33"), 1.0)
			_mesas(rng, 26)
			_bushes(rng, 140, [Color("8a7a3c"), Color("9b8a4c"), Color("6f6233")])
			_palms_near_water(rng)
		"pines":
			_pines(rng, 460)
			_rocks(rng, 80, Color("dfe6ea"), 0.7)
			_snowmen(rng, 14)


func _trees(rng: RandomNumberGenerator, count: int) -> void:
	var trunks: Array = []
	var crowns: Array = []
	var cc: Array = []
	for p: Vector3 in _spots(rng, count, 3.0, "tree"):
		var s := rng.randf_range(0.9, 1.9)
		trunks.append(_xf(p + Vector3(0, 1.4 * s, 0), Vector3(1, 1, 1) * s))
		crowns.append(_xf(p + Vector3(0, 4.0 * s, 0), Vector3(2.4, 2.2, 2.4) * s, rng.randf() * TAU))
		cc.append(Color("2f7a35").lerp(Color("6bb04a"), rng.randf()))
	_mm(_cyl(0.3, 0.4, 2.8), _mat(Color("6b4a2b")), trunks)
	_mm(_sphere(1.0, 2.0), _vc_mat(), crowns, cc)


func _pines(rng: RandomNumberGenerator, count: int) -> void:
	var trunks: Array = []
	var layers := [[], [], []]
	var cols := [[], [], []]
	for p: Vector3 in _spots(rng, count, 3.0, "pine"):
		var s := rng.randf_range(0.9, 2.0)
		trunks.append(_xf(p + Vector3(0, 0.9 * s, 0), Vector3.ONE * s))
		for l in 3:
			layers[l].append(_xf(p + Vector3(0, (2.4 + l * 1.5) * s, 0), Vector3.ONE * s * (1.0 - l * 0.25), rng.randf() * TAU))
			cols[l].append(Color("f2f6f8") if l == 2 else Color("1f5c3a").lerp(Color("2f7a4f"), rng.randf()))
	_mm(_cyl(0.25, 0.35, 1.8), _mat(Color("5a3d25")), trunks)
	for l in 3:
		_mm(_cyl(0.0, 2.4, 2.6), _vc_mat(), layers[l], cols[l])


func _bushes(rng: RandomNumberGenerator, count: int, palette: Array) -> void:
	var xs: Array = []
	var cs: Array = []
	for p: Vector3 in _spots(rng, count, 1.5, "bush"):
		var s := rng.randf_range(0.6, 1.4)
		xs.append(_xf(p + Vector3(0, 0.5 * s, 0), Vector3(1.4, 0.9, 1.4) * s))
		cs.append(palette[rng.randi() % palette.size()])
	_mm(_sphere(1.0, 2.0), _vc_mat(), xs, cs)


func _flowers(rng: RandomNumberGenerator, count: int) -> void:
	var xs: Array = []
	var cs: Array = []
	var pal := [Color("ffeb3b"), Color("ffffff"), Color("e91e63"), Color("ab47bc"), Color("ff7043")]
	for p: Vector3 in _spots(rng, count, 0.5, "flowers"):
		# small clusters
		var c: Color = pal[rng.randi() % pal.size()]
		for f in 5:
			xs.append(_xf(p + Vector3(rng.randf_range(-1.5, 1.5), 0.25, rng.randf_range(-1.5, 1.5)), Vector3.ONE * 0.22))
			cs.append(c)
	_mm(_sphere(1.0, 2.0), _vc_mat(), xs, cs)


func _rocks(rng: RandomNumberGenerator, count: int, c: Color, size: float) -> void:
	var xs: Array = []
	var cs: Array = []
	for p: Vector3 in _spots(rng, count, 3.0, "rock"):
		var s := rng.randf_range(1.0, 3.5) * size
		var sc := Vector3(rng.randf_range(1.0, 2.0), rng.randf_range(0.6, 1.4), rng.randf_range(1.0, 2.0)) * s
		var b: Basis = Basis(Vector3.UP, rng.randf() * TAU) * Basis(Vector3.RIGHT, rng.randf_range(-0.3, 0.3))
		xs.append(Transform3D(b.scaled(sc), p + Vector3(0, sc.y * 0.3, 0)))
		cs.append(c.darkened(rng.randf() * 0.25))
	_mm(_sphere(1.0, 2.0), _vc_mat(), xs, cs)


func _mesas(rng: RandomNumberGenerator, count: int) -> void:
	# Big flat-topped red rock towers, mostly far from the track.
	var xs: Array = []
	var cs: Array = []
	for p: Vector3 in _spots(rng, count, 18.0, "mesa"):
		var h := rng.randf_range(10, 28)
		var r := rng.randf_range(8, 18)
		xs.append(_xf(p + Vector3(0, h / 2.0, 0), Vector3(r, h, r * rng.randf_range(0.7, 1.3)), rng.randf() * TAU))
		cs.append(Color("b5653a").lerp(Color("d08a57"), rng.randf()))
	_mm(_cyl(0.8, 1.0, 1.0), _vc_mat(), xs, cs)


func _cacti(rng: RandomNumberGenerator, count: int) -> void:
	var bodies: Array = []
	var arms: Array = []
	for p: Vector3 in _spots(rng, count, 2.0, "cactus"):
		var s := rng.randf_range(0.8, 1.6)
		var yaw := rng.randf() * TAU
		var b: Basis = Basis(Vector3.UP, yaw)
		bodies.append(_xf(p + Vector3(0, 2.5 * s, 0), Vector3.ONE * s, yaw))
		for side: float in [-1.0, 1.0]:
			if rng.randf() < 0.75:
				var h := rng.randf_range(1.6, 2.8) * s
				arms.append(Transform3D(b.scaled(Vector3.ONE * s * 0.7), p + b * Vector3(side * 0.9 * s, h, 0)))
	var green := _mat(Color("4f8a3c"))
	_mm(_cyl(0.45, 0.5, 5.0), green, bodies)
	_mm(_cyl(0.35, 0.35, 2.2), green, arms)


func _palms_near_water(rng: RandomNumberGenerator, random := true) -> void:
	# An oasis: palm trees along the river banks.
	var trunks: Array = []
	var leaves: Array = []
	var spots: Array = _spots(rng, 0, 2.0, "palm")
	for k in int(60 * _amount) if random else 0:
		if river_pts.is_empty():
			break
		var q := river_pts[rng.randi() % river_pts.size()]
		var off := Vector3(rng.randf_range(-1, 1), 0, rng.randf_range(-1, 1)).normalized() * (river_half + rng.randf_range(5, 10))
		var p: Vector3 = q + off
		var c := _cell(p)
		if c.x < 0 or c.y < 0 or c.x >= _gw or c.y >= _gh:
			continue
		var road_near := false
		for i in range(0, pts.size(), 4):
			if Vector2(pts[i].x - p.x, pts[i].z - p.z).length() < half_w + WALL_GAP + 4.0:
				road_near = true
				break
		if not road_near:
			spots.append(p)
	for p: Vector3 in spots:
		var s := rng.randf_range(0.9, 1.4)
		var lean := Basis(Vector3.UP, rng.randf() * TAU) * Basis(Vector3.RIGHT, rng.randf_range(0.05, 0.2))
		trunks.append(Transform3D(lean.scaled(Vector3.ONE * s), p + Vector3(0, 3.5 * s, 0)))
		for l in 5:
			var lb := Basis(Vector3.UP, l * TAU / 5.0 + rng.randf()) * Basis(Vector3.RIGHT, 0.5)
			leaves.append(Transform3D(lb.scaled(Vector3(1.2, 0.15, 3.2) * s), p + lean * Vector3(0, 7.0 * s, 0) + lb * Vector3(0, 0, -1.6 * s)))
	_mm(_cyl(0.22, 0.32, 7.0), _mat(Color("8b6a43")), trunks)
	_mm(_sphere(1.0, 2.0), _mat(Color("3f8f3a")), leaves)


func _snowmen(rng: RandomNumberGenerator, count: int) -> void:
	var balls: Array = []
	var noses: Array = []
	for p: Vector3 in _spots(rng, count, 2.0, "snowman"):
		balls.append(_xf(p + Vector3(0, 0.9, 0), Vector3.ONE * 1.0))
		balls.append(_xf(p + Vector3(0, 2.3, 0), Vector3.ONE * 0.7))
		balls.append(_xf(p + Vector3(0, 3.3, 0), Vector3.ONE * 0.48))
		var yaw := rng.randf() * TAU
		noses.append(Transform3D(Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, PI / 2.0), p + Basis(Vector3.UP, yaw) * Vector3(0, 3.3, -0.6)))
	_mm(_sphere(1.0, 2.0), _mat(Color("f7fbfd")), balls)
	_mm(_cyl(0.0, 0.1, 0.5), _mat(Color("ff7a1a")), noses)


func _sky_clouds(rng: RandomNumberGenerator, kind: String) -> void:
	_clouds = Node3D.new()
	add_child(_clouds)
	var xs: Array = []
	for k in 26:
		var c := Vector3(rng.randf_range(-500, 500), rng.randf_range(110, 170), rng.randf_range(-450, 450))
		for b in 5:
			xs.append(_xf(c + Vector3(rng.randf_range(-25, 25), rng.randf_range(-4, 4), rng.randf_range(-12, 12)), Vector3(rng.randf_range(14, 26), rng.randf_range(6, 10), rng.randf_range(10, 18))))
	var m := _mat(Color(1, 1, 1, 0.92) if kind != "desert" else Color(1, 0.98, 0.94, 0.8))
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _sphere(1.0, 2.0)
	mm.instance_count = xs.size()
	for i in xs.size():
		mm.set_instance_transform(i, xs[i])
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_clouds.add_child(mi)
