extends Node3D
## Arcade racer using the Blender coupe. Inputs: steer (-1 left .. 1 right), gas and brake (0..1).
## Drift: press BRAKE while turning at speed. Drifting fills the nitro meter (faster once the
## sparks turn orange). Press NITRO to burn the whole meter for a speed burst.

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
## Drift follows the phone's tilt in 5 steps per side (step 0 = counter-steer to straighten out).
## Each step sets how far the car slides sideways (degrees) and how tight it turns.
const DRIFT_ANGLES := [8.0, 14.0, 21.0, 28.0, 36.0, 45.0]
const DRIFT_TURNS := [0.45, 0.75, 0.95, 1.15, 1.38, 1.62]
const DRIFT_STEPS := 5

var steer := 0.0
var gas := 0.0
var brake := 0.0
var speed := 0.0
var on_road := true
var frozen := true  # true during countdown / after finishing

var drifting := false
var drift_dir := 0.0
var drift_time := 0.0
var in_drift_zone := false  # set by main: inside a marked turn zone, the lightest tilt starts a drift
var _recover := 0.0         # seconds of easy straightening after a drift ends
const RECOVER_SEC := 0.7
var drift_step := 0         # 0..5, from how far the phone is tilted into the drift
var _drift_ang := 0.0       # current sideways slide angle (radians), eases toward the step's angle
var _drift_turn := 0.0      # current turn strength, eases toward the step's value
var boost_time := 0.0
var nitro := 0.0          # meter 0..1, filled by drifting
var nitro_time := 0.0     # seconds of nitro burn left
var item := ""            # power-up held (see items.gd), "" = none
var shield_time := 0.0
var spin_time := 0.0      # > 0 while spun out by a hit
const NITRO_FULL_SEC := 2.6   # a full meter burns for this long
const NITRO_MIN := 0.15
const NITRO_DRIFT_METRES := 120.0  # metres of drifting for a full meter
var slide_time := 0.0     # marbles: no grip, the car carries straight on
var pull_time := 0.0      # tire: steering pulls to one side
var pull_dir := 0.0
var _air := 0.0           # barrel: thrown into the air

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
var _shield: MeshInstance3D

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

	# Shield bubble (power-up)
	_shield = MeshInstance3D.new()
	var shm := SphereMesh.new()
	shm.radius = 2.6
	shm.height = 3.6
	_shield.mesh = shm
	var shmat := StandardMaterial3D.new()
	shmat.albedo_color = Color(0.35, 0.8, 1.0, 0.22)
	shmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	shmat.emission_enabled = true
	shmat.emission = Color(0.3, 0.7, 1.0)
	shmat.emission_energy_multiplier = 0.6
	shmat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_shield.material_override = shmat
	_shield.position = Vector3(0, 0.8, 0)
	_shield.visible = false
	add_child(_shield)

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


## Burns the whole nitro meter. Returns false if there wasn't enough.
func use_nitro() -> bool:
	if nitro < NITRO_MIN or frozen or spin_time > 0.0:
		return false
	nitro_time = maxf(nitro_time, nitro * NITRO_FULL_SEC)
	nitro = 0.0
	sfx.emit("boost")
	return true


## Hit by a track hazard. Returns false if a shield took the hit.
func hazard(kind: String) -> bool:
	match kind:
		"banana":
			return spin_out(1.2)
		"barrel":
			if spin_out(1.8):
				speed *= 0.2
				_air = 1.0
				return true
			return false
		"marbles":
			if shield_time > 0.0:
				return spin_out(0.0)
			slide_time = 1.6
			sfx.emit("bump")
			return true
		"tire":
			if shield_time > 0.0:
				return spin_out(0.0)
			pull_time = 3.0
			pull_dir = -1.0 if randf() < 0.5 else 1.0
			sfx.emit("bump")
			return true
	return false


## Knocked off balance (by an item). A shield absorbs the hit instead.
func spin_out(sec: float) -> bool:
	if shield_time > 0.0:
		shield_time = 0.0
		sfx.emit("bump")
		return false
	spin_time = maxf(spin_time, sec)
	speed *= 0.35
	boost_time = 0.0
	nitro_time = 0.0
	if drifting:
		drifting = false
		_squeal.stop()
	sfx.emit("bump")
	return true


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

	# --- spun out: no control until it passes
	if spin_time > 0.0:
		spin_time -= delta
		g = 0.0
		b = 0.0
		st = 0.0
	if shield_time > 0.0:
		shield_time -= delta
	if pull_time > 0.0:
		pull_time -= delta
		st = clampf(st + pull_dir * 0.6, -1.0, 1.0)
	if slide_time > 0.0:
		# On marbles: no grip at all. Gas, brake and steering do nothing and the car slides
		# straight on, into the outside of the next corner.
		slide_time -= delta
		g = 0.0
		b = 0.0
		st = 0.0
		_yaw_rate = move_toward(_yaw_rate, 0.0, 3.0 * delta)

	# --- drift: brake while turning at speed. Keeps going while BRAKE is held.
	var need_tilt := 0.04 if in_drift_zone else 0.3
	var need_speed := 7.0 if in_drift_zone else 10.0
	if not drifting and b > 0.0 and speed > need_speed and absf(st) > need_tilt:
		drifting = true
		drift_dir = signf(st)
		drift_time = 0.0
		drift_step = clampi(ceili(absf(st) * DRIFT_STEPS), 1, DRIFT_STEPS)
		_drift_ang = deg_to_rad(DRIFT_ANGLES[1])
		_drift_turn = DRIFT_TURNS[1]
		_squeal.play()
	elif drifting and (b <= 0.0 or speed < 6.0):
		drifting = false
		_squeal.stop()
		# Coming out of a drift the car keeps going where it is already travelling:
		# most of the spin is dropped at once, so no big counter-tilt is needed.
		_yaw_rate *= 0.25
		_recover = RECOVER_SEC
	if drifting:
		var before := drift_time
		drift_time += delta
		if (before < DRIFT_LV1 and drift_time >= DRIFT_LV1) or (before < DRIFT_LV2 and drift_time >= DRIFT_LV2):
			sfx.emit("spark")
		# Nitro fills in proportion to the drift: every metre drifted adds the same amount,
		# so a long fast drift fills more than a short slow one.
		nitro = minf(1.0, nitro + absf(speed) * delta / NITRO_DRIFT_METRES)

	# --- speed
	var top := (MAX_SPEED if on_road else GRASS_MAX)
	if nitro_time > 0.0:
		nitro_time -= delta
	if boost_time > 0.0 or nitro_time > 0.0:
		boost_time -= delta
		top = BOOST_SPEED if boost_time > 0.0 or on_road else GRASS_MAX + 8.0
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
		# The tilt picks one of 5 steps: more tilt = wider slide and tighter arc.
		# Tilting the other way (counter-steer) eases the car out of the slide.
		var lean := st * drift_dir
		var want := clampi(ceili(lean * DRIFT_STEPS - 0.001), 0, DRIFT_STEPS)
		# Small hysteresis so the step doesn't flicker on a boundary.
		var lo := -INF if drift_step == 0 else float(drift_step - 1) / DRIFT_STEPS
		var hi := float(drift_step) / DRIFT_STEPS
		if lean < lo - 0.03 or lean > hi + 0.03:
			drift_step = want
		_drift_ang = move_toward(_drift_ang, deg_to_rad(DRIFT_ANGLES[drift_step]), deg_to_rad(70.0) * delta)
		_drift_turn = move_toward(_drift_turn, DRIFT_TURNS[drift_step], 2.2 * delta)
		turn = drift_dir * _drift_turn
	var response := YAW_RESPONSE
	if _recover > 0.0 and not drifting:
		# Straightening out: the tilt left over from the drift is mostly ignored and the car
		# settles quickly onto its line of travel (its momentum), instead of where the nose points.
		_recover -= delta
		var calm := 1.0 - _recover / RECOVER_SEC  # 0 right after the drift, 1 when done
		turn *= lerpf(0.25, 1.0, calm)
		response = YAW_RESPONSE * 2.5
	# The car's turning builds up and dies down gradually, like a heavy car.
	var want_yaw := -turn * TURN * grip
	# Faster than normal (nitro or boost pad): turn faster too, so the car follows the same
	# line instead of being carried wide in a straight line by the extra speed.
	var over := clampf(absf(speed) / (MAX_SPEED * 0.92), 1.0, 1.6)
	if drifting:
		want_yaw *= over
		response *= 1.0 + (over - 1.0) * 2.5
	elif over > 1.0:
		want_yaw *= lerpf(1.0, over, 0.7)
		response *= over
	_yaw_rate = move_toward(_yaw_rate, want_yaw, response * delta)
	rotation.y += _yaw_rate * delta
	position += -global_transform.basis.z * speed * delta
	position.y = 0.1  # road surface height (track.ROAD_Y)

	# --- visuals and sound
	if not drifting:
		_drift_ang = move_toward(_drift_ang, 0.0, deg_to_rad(120.0) * delta)
	var slide := drift_dir * _drift_ang
	if spin_time <= 0.0:
		_body.rotation.y = lerp_angle(_body.rotation.y, -slide, 0.15)
	# Weight transfer: lean out of corners, squat when accelerating, dip when braking.
	_body.rotation.z = lerpf(_body.rotation.z, -_yaw_rate * 0.05 * clampf(absf(speed) / MAX_SPEED, 0.0, 1.0), 0.08)
	_accel_vis = lerpf(_accel_vis, g - b * signf(speed), 0.06)
	if _air <= 0.0:
		_body.rotation.x = 0.025 * _accel_vis
	if spin_time > 0.0:
		_body.rotation.y += delta * 13.0  # spinning round
	if _air > 0.0:
		_air = maxf(0.0, _air - delta)
		_body.position.y = sin((1.0 - _air) * PI) * 2.6
		_body.rotation.x = (1.0 - _air) * TAU
	else:
		_body.position.y = 0.0
	_flame.visible = boost_time > 0.0 or nitro_time > 0.0
	(_flame.material_override as StandardMaterial3D).emission = Color("3fa9ff") if nitro_time > 0.0 else Color("ff7a1a")
	if _shield:
		_shield.visible = shield_time > 0.0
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
