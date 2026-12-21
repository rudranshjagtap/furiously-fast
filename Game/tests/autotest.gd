extends SceneTree
## Headless check: two autopilot karts race every track. Run:
## godot --headless --path . --fixed-fps 60 --script res://tests/autotest.gd

var main: Node
var frame := 0
var track_n := 0
var results := []
var race_frame := 0
var stats := {}
var used := {}
var steps := {}
var spins := 0


func _initialize() -> void:
	main = load("res://main.tscn").instantiate()
	root.add_child(main)


func _physics_process(_delta: float) -> bool:
	frame += 1
	if frame == 2:
		_setup()
	if frame < 3:
		return false
	for k in main.karts.values():
		_autopilot(k)
	if main.state == main.State.RESULTS:
		var s: Array = main.standings()
		results.append("%s: %.1f s simulated: %s" % [main.track_list[track_n].name, (frame - race_frame) / 60.0, ", ".join(s.map(func(k): return "%s %s laps=%d" % [k.player_name, main._time(k.finish_ms), k.lap]))])
		track_n += 1
		if track_n >= main.track_list.size():
			print("ITEMS used: ", used, " spins: ", spins, " drift steps (frames): ", steps)
			for r in results:
				print("RESULT ", r)
			return true
		main._to_lobby()
		main._load_track(track_n)
		main._start_countdown()
		race_frame = frame
	if frame % 600 == 0:
		for k in main.karts.values():
			stats[k.player_name] = stats.get(k.player_name, 0.0) + k.nitro
	if frame > 60 * 60 * 40:
		print("TIMEOUT state=", main.state, " ", main.standings().map(func(k): return [k.lap, k.idx, k.progress]))
		return true
	return false


func _setup() -> void:
	main._spawn(101, 0, "Bot A", Color.RED)
	main._spawn(102, 1, "Bot B", Color.BLUE)
	main._start_countdown()
	race_frame = frame


func _autopilot(k) -> void:
	var tr = main.track
	var n: int = tr.count()
	var look := 14 if k.id == 101 else 9
	var target: Vector3 = tr.pts[(k.idx + look) % n]
	var to: Vector3 = target - k.position
	var fwd: Vector3 = -k.global_transform.basis.z
	var ang: float = fwd.signed_angle_to(to, Vector3.UP)  # + = target to the left
	k.steer = clampf(-ang * 2.0, -1.0, 1.0)
	k.gas = 1.0
	k.brake = 0.0
	# Heavier car: ease off and brake into sharp bends.
	if absf(ang) > 0.5 and k.speed > 16.0:
		k.gas = 0.0
		k.brake = 1.0 if k.id == 101 else 0.0
	# Use nitro on straights and items as soon as they arrive (exercises every power-up).
	if absf(ang) < 0.15 and k.nitro > 0.5:
		k.use_nitro()
	if k.item != "":
		used[k.item] = used.get(k.item, 0) + 1
		main.items.use(k)
	if k.drifting:
		steps[k.drift_step] = steps.get(k.drift_step, 0) + 1
	if k.spin_time > 1.25:
		spins += 1
	# Bot B drifts on sharp bends to exercise drift boosts.
	if k.id == 102 and absf(ang) > 0.35 and k.speed > 12.0:
		k.brake = 1.0
