extends Node3D
## Arcade racer using the Blender coupe. Inputs: steer (-1 left .. 1 right), gas and brake (0..1).
## Drift: hold GAS and BRAKE together while turning at speed. Let go for a boost;
## the longer the drift, the bigger the boost (blue sparks, then orange).

signal sfx(name: String)

const MAX_SPEED := 27.0
const GRASS_MAX := 11.0
const BOOST_SPEED := 38.0
const MAX_REVERSE := 8.0
const ACCEL := 11.0
const BRAKE := 30.0
const DRAG := 0.35
const TURN := 1.7
## Weight: how fast the car can change its turning rate (rad/s per second). Lower = heavier.
const YAW_RESPONSE := 2.6
## Steering wheel speed: full lock to full lock takes about 1 / STEER_RATE * 2 seconds.
const STEER_RATE := 2.2
## At top speed the car turns this much less (heavier, more stable at speed).
const HIGH_SPEED_UNDERSTEER := 0.45
const DRIFT_LV1 := 0.9
const DRIFT_LV2 := 2.0

var steer := 0.0
var gas := 0.0
var brake := 0.0
var speed := 0.0
var on_road := true
var frozen := true  # true during countdown / after finishing

var drifting := false
var drift_dir := 0.0
var drift_time := 0.0
var boost_time := 0.0

# race state (managed by main.gd)
var id := 0
var slot := 0
var player_name := ""
var color := Color.WHITE
var idx := 0
var progress := 0  # track samples driven since the start line (negative = behind it)
var lap := 0
var finished := false
var finish_ms := 0

var _body: Node3D
var _flame: MeshInstance3D
var _sparks: Array[MeshInstance3D] = []
var _engine: AudioStreamPlayer
var _squeal: AudioStreamPlayer
var _wheels: Array[Node3D] = []
var tag: Label3D
var _paint_mat: StandardMaterial3D
var _wheel_spin := 0.0
var _st := 0.0
var _yaw_rate := 0.0
var _accel_vis := 0.0

const COUPE := preload("res://models/coupe.glb")


func setup(c: Color, label_text: String, engine_stream: AudioStream, drift_stream: AudioStream) -> void:
	color = c
	player_name = label_text
	_body = Node3D.new()
	add_child(_body)
	# The coupe from AR car game\assets\blend\coupe.blend (exported to models/coupe.glb).
	var car: Node3D = COUPE.instantiate()
	_body.add_child(car)
	_paint(car, c)
	for n in car.find_children("Wheel_*", "Node3D", true, false):
		if n.name.count("_") == 1:  # Wheel_FL, Wheel_FR, Wheel_RL, Wheel_RR
			_wheels.append(n)
	# boost flame and drift sparks
	_flame = MeshInstance3D.new()
	var fm := CylinderMesh.new()
	fm.top_radius = 0.0
	fm.bottom_radius = 0.3
	fm.height = 1.4
	_flame.mesh = fm
	var flame_mat := _mat(Color("ffb02e"))
	flame_mat.emission_enabled = true
	flame_mat.emission = Color("ff7a1a")
	flame_mat.emission_energy_multiplier = 3.0
	_flame.material_override = flame_mat
	_flame.rotation.x = PI / 2.0
	_flame.position = Vector3(0, 0.4, 2.8)
	_flame.visible = false
	_body.add_child(_flame)
	for x in [-0.95, 0.95]:
		var s := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = 0.25
		sm.height = 0.5
		s.mesh = sm
		var smat := _mat(Color.WHITE)
		smat.emission_enabled = true
		smat.emission_energy_multiplier = 4.0
		s.material_override = smat
		s.position = Vector3(x * 0.9, 0.2, 1.75)
		s.visible = false
		_body.add_child(s)
		_sparks.append(s)

	tag = Label3D.new()
	tag.text = label_text
	tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	tag.position = Vector3(0, 2.3, 0)
	tag.font_size = 64
	tag.pixel_size = 0.012
	tag.visibility_range_begin = 7.0  # hide when a camera is right on top of it
	tag.visibility_range_end = 120.0
	tag.outline_size = 18
	tag.modulate = c.lightened(0.35)
	add_child(tag)

	_engine = AudioStreamPlayer.new()
	_engine.stream = engine_stream
	_engine.volume_db = -16.0
	_engine.autoplay = true
	add_child(_engine)
	_squeal = AudioStreamPlayer.new()
	_squeal.stream = drift_stream
	_squeal.volume_db = -14.0
	add_child(_squeal)


## Gives this car its own copy of the CarPaint material in the player's colour,
## and makes the head and tail lights glow.
func _paint(root: Node, c: Color) -> void:
	var paint: StandardMaterial3D = null
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		for i in mi.mesh.get_surface_count():
			var m := mi.mesh.surface_get_material(i) as BaseMaterial3D
			if m == null:
				continue
			match m.resource_name:
				"CarPaint":
					if paint == null:
						paint = m.duplicate()
						paint.albedo_color = c
						paint.metallic = 0.3
						paint.roughness = 0.35
					mi.set_surface_override_material(i, paint)
					_paint_mat = paint
				"HeadLight", "TailLight":
					var glow: StandardMaterial3D = m.duplicate()
					glow.emission_enabled = true
					glow.emission = m.albedo_color
					glow.emission_energy_multiplier = 2.0
					mi.set_surface_override_material(i, glow)


func _box(size: Vector3, pos: Vector3, c: Color) -> MeshInstance3D:
	var m := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	m.mesh = bm
	m.material_override = _mat(c)
	m.position = pos
	return m


func _mat(c: Color) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = c
	return mat


## Live update from the phone's garage screen.
func set_look(new_name: String, c: Color) -> void:
	if new_name == player_name and c == color:
		return
	player_name = new_name
	color = c
	tag.text = new_name
	tag.modulate = c.lightened(0.35)
	if _paint_mat:
		_paint_mat.albedo_color = c


func start_boost(sec: float) -> void:
	if boost_time <= 0.0:
		sfx.emit("boost")
	boost_time = maxf(boost_time, sec)


func _physics_process(delta: float) -> void:
	var g := 0.0 if frozen else gas
	var b := 0.0 if frozen else brake
	# Ease the wheel towards the phone's value so small jitters don't twitch the car.
	_st = move_toward(_st, 0.0 if frozen else steer, STEER_RATE * delta)
	var st := _st

	# --- drift
	var want_drift := g > 0.0 and b > 0.0 and speed > 10.0
	if not drifting and want_drift and absf(st) > 0.3:
		drifting = true
		drift_dir = signf(st)
		drift_time = 0.0
		_squeal.play()
	elif drifting and (not want_drift):
		drifting = false
		_squeal.stop()
		if drift_time >= DRIFT_LV2:
			start_boost(1.3)
		elif drift_time >= DRIFT_LV1:
			start_boost(0.7)
	if drifting:
		var before := drift_time
		drift_time += delta
		if (before < DRIFT_LV1 and drift_time >= DRIFT_LV1) or (before < DRIFT_LV2 and drift_time >= DRIFT_LV2):
			sfx.emit("spark")

	# --- speed
	var top := (MAX_SPEED if on_road else GRASS_MAX)
	if boost_time > 0.0:
		boost_time -= delta
		top = BOOST_SPEED
		speed = move_toward(speed, top, 60.0 * delta)
	elif drifting:
		speed = move_toward(speed, top * 0.92, 6.0 * delta)
	else:
		speed += ACCEL * g * delta
		if b > 0.0:
			speed -= BRAKE * b * delta
		speed -= speed * DRAG * delta
		if speed > top:
			speed = move_toward(speed, top, 25.0 * delta)
	speed = clampf(speed, -MAX_REVERSE, BOOST_SPEED)
	if absf(speed) < 0.05 and g == 0.0 and b == 0.0:
		speed = 0.0

	# --- steering
	var grip := clampf(absf(speed) / 6.0, 0.0, 1.0) * signf(speed)
	var turn := st * (1.0 - HIGH_SPEED_UNDERSTEER * clampf(absf(speed) / MAX_SPEED, 0.0, 1.0))
	if drifting:
		# Tight arc in the drift direction; steering only widens or tightens it.
		turn = drift_dir * (1.15 + 0.55 * st * drift_dir)
	# The car's turning builds up and dies down gradually, like a heavy car.
	var want_yaw := -turn * TURN * grip
	_yaw_rate = move_toward(_yaw_rate, want_yaw, YAW_RESPONSE * delta)
	rotation.y += _yaw_rate * delta
	position += -global_transform.basis.z * speed * delta
	position.y = 0.0

	# --- visuals and sound
	var slide := drift_dir * 0.45 if drifting else 0.0
	_body.rotation.y = lerpf(_body.rotation.y, -slide, 0.15)
	# Weight transfer: lean out of corners, squat when accelerating, dip when braking.
	_body.rotation.z = lerpf(_body.rotation.z, -_yaw_rate * 0.05 * clampf(absf(speed) / MAX_SPEED, 0.0, 1.0), 0.08)
	_accel_vis = lerpf(_accel_vis, g - b * signf(speed), 0.06)
	_body.rotation.x = 0.025 * _accel_vis
	_flame.visible = boost_time > 0.0
	if _flame.visible:
		_flame.scale = Vector3.ONE * randf_range(0.8, 1.3)
	var spark_on := drifting and drift_time >= DRIFT_LV1
	var spark_color := Color("ff8a1f") if drift_time >= DRIFT_LV2 else Color("3fa9ff")
	for s in _sparks:
		s.visible = spark_on and randf() > 0.25
		(s.material_override as StandardMaterial3D).emission = spark_color
		(s.material_override as StandardMaterial3D).albedo_color = spark_color
	_wheel_spin -= speed / 0.34 * delta
	for w in _wheels:
		w.rotation = Vector3(_wheel_spin, (-st * 0.45) if w.name.begins_with("Wheel_F") else 0.0, 0.0)
	_engine.pitch_scale = 0.55 + 1.3 * clampf(absf(speed) / BOOST_SPEED, 0.0, 1.0) + (0.15 * g)


func bump(power: float) -> void:
	speed *= power
	_yaw_rate *= 0.5
	if drifting:
		drifting = false
		_squeal.stop()
