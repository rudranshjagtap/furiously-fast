extends Node3D
## Phone Racer: kart racing on closed-loop tracks, driven by phones used as tilt wheels.
## Keys on the PC: ENTER start race / back to lobby, T change track, arrow keys = test kart.

const NetServer := preload("res://net_server.gd")
const Kart := preload("res://kart.gd")
const Track := preload("res://track.gd")
const Tracks := preload("res://tracks.gd")
const Items := preload("res://items.gd")
const AppServer := preload("res://app_server.gd")
const SpeedLines := preload("res://speed_lines.gd")
const MiniMap := preload("res://minimap.gd")
const QR := preload("res://qr.gd")

const LAPS := 3
const KEYBOARD_ID := -1
const FINISH_GRACE_MS := 30000
const SFX := {
	"count": preload("res://sfx/count.wav"),
	"go": preload("res://sfx/go.wav"),
	"lap": preload("res://sfx/lap.wav"),
	"finish": preload("res://sfx/finish.wav"),
	"boost": preload("res://sfx/boost.wav"),
	"bump": preload("res://sfx/bump.wav"),
	"spark": preload("res://sfx/spark.wav"),
}
const ENGINE := preload("res://sfx/engine.wav")
const DRIFT := preload("res://sfx/drift.wav")

enum State { LOBBY, COUNTDOWN, RACE, RESULTS }

var state := State.LOBBY
var net: Node
var track: Node3D
var track_i := 0
var karts := {}  # player id -> kart
var cam: Camera3D
var world_env: Environment
var track_list: Array = Tracks.all()
var items: Node3D
var _prev_buttons := {}   # id -> buttons bitmask last frame (to react to presses only)
const SKIES := {
	"trees": [Color("8fc6ff"), Color("b9dcff")],
	"desert": [Color("f3c98b"), Color("f0d6ad")],
	"pines": [Color("b7cbe0"), Color("dde7f2")],
}
var race_start_ms := 0
var first_finish_ms := 0
var count_left := 0
var count_timer := 0.0
var finish_order: Array = []
var start_hold := 0.0
var _last_bump := {}

var views := {}  # kart id -> {box, vp, cam, label, yaw}
var _layout_key := ""
var view_layer: CanvasLayer
var app_server: Node
var qr_box: PanelContainer
var qr_rect: TextureRect
var qr_label: Label
var _qr_url := "-"
var hud: Label
var big: Label
var help: Label
var track_panel: PanelContainer
var track_buttons: VBoxContainer
var _track_sync := 0.0


func _ready() -> void:
	_build_env()
	_build_ui()
	net = NetServer.new()
	add_child(net)
	net.player_joined.connect(_on_join)
	net.player_left.connect(_on_leave)
	net.track_picked.connect(_on_track_picked)
	app_server = AppServer.new()
	add_child(app_server)
	_load_track(0)


# ---------------------------------------------------------------- flow

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				if state == State.LOBBY and not karts.is_empty():
					_start_countdown()
				elif state == State.RESULTS:
					_to_lobby()
			KEY_T:
				if state == State.LOBBY:
					_pick_track(track_i + 1)
			KEY_Q:
				app_server.ip_choice += 1
			KEY_ESCAPE:
				if state != State.LOBBY:
					_to_lobby()
			KEY_F11:
				var full := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
				DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED if full else DisplayServer.WINDOW_MODE_FULLSCREEN)


func _load_track(i: int) -> void:
	track_i = i
	if track:
		track.queue_free()
	track = Track.new()
	track.build(track_list[i])
	add_child(track)
	if items:
		items.queue_free()
	items = Items.new()
	add_child(items)
	items.setup(self, track)
	var sky: Array = SKIES.get(track_list[i].scenery, SKIES.trees)
	if world_env:
		world_env.background_color = sky[0]
		world_env.fog_light_color = sky[1]
		if cam and cam.environment:
			cam.environment.background_color = sky[0]
	_place_on_grid()


func _place_on_grid() -> void:
	var ordered := karts.values()
	ordered.sort_custom(func(a, b): return a.slot < b.slot)
	for n in ordered.size():
		var k = ordered[n]
		k.transform = track.grid_transform(n)
		k.speed = 0.0
		k.boost_time = 0.0
		k.lap = 0
		k.finished = false
		k.item = ""
		k.nitro = 0.0
		k.nitro_time = 0.0
		k.shield_time = 0.0
		k.spin_time = 0.0
		k.slide_time = 0.0
		k.pull_time = 0.0
		k.idx = track.locate(k.position).idx
		k.progress = k.idx - track.count()  # just behind the line = slightly negative


func _start_countdown() -> void:
	state = State.COUNTDOWN
	items.clear_all()
	_place_on_grid()
	for k in karts.values():
		k.frozen = true
	finish_order.clear()
	first_finish_ms = 0
	count_left = 3
	count_timer = 1.0
	track.set_lights(1, false)
	_play("count")


func _to_lobby() -> void:
	state = State.LOBBY
	items.clear_all()
	_place_on_grid()
	for k in karts.values():
		k.frozen = false
	big.text = ""
	track.set_lights(0, false)


func _physics_process(delta: float) -> void:
	_apply_inputs()
	match state:
		State.LOBBY:
			_lobby_start_check(delta)
		State.COUNTDOWN:
			count_timer -= delta
			if count_timer <= 0.0:
				count_left -= 1
				count_timer = 1.0
				if count_left > 0:
					track.set_lights(4 - count_left, false)
					_play("count")
				else:
					state = State.RACE
					track.set_lights(0, true)
					race_start_ms = Time.get_ticks_msec()
					for k in karts.values():
						k.frozen = false
					_play("go")
		State.RACE:
			var now := Time.get_ticks_msec()
			var all_done := not karts.is_empty()
			for k in karts.values():
				if not k.finished:
					all_done = false
			if all_done or (first_finish_ms > 0 and now - first_finish_ms > FINISH_GRACE_MS):
				state = State.RESULTS
				_play("finish")
	if state != State.COUNTDOWN:
		items.update(delta, karts.values().filter(func(k): return k.visible))
	_track_progress()
	_collisions()
	_update_camera(delta)
	_update_views(delta)
	_update_ui()
	_update_phone_status()
	_send_telemetry()


func _lobby_start_check(delta: float) -> void:
	# Everyone holding GAS + BRAKE on their phone for 1.5 s starts the race.
	var phones := 0
	var holding := 0
	for id in net.players:
		phones += 1
		if net.players[id].gas > 0.0 and net.players[id].brake > 0.0:
			holding += 1
	if phones > 0 and holding == phones:
		start_hold += delta
		if start_hold >= 1.5:
			start_hold = 0.0
			_start_countdown()
	else:
		start_hold = 0.0


func _apply_inputs() -> void:
	for id in net.players:
		if karts.has(id):
			var p: Dictionary = net.players[id]
			karts[id].steer = p.steer
			karts[id].gas = p.gas
			karts[id].brake = p.brake
			_buttons(karts[id], int(p.get("buttons", 0)))
			karts[id].set_look(p.name, NetServer.COLORS[p.color])
			if views.has(id):
				views[id].label.add_theme_color_override("font_color", NetServer.COLORS[p.color].lightened(0.3))
	var l := Input.is_physical_key_pressed(KEY_LEFT)
	var r := Input.is_physical_key_pressed(KEY_RIGHT)
	var u := Input.is_physical_key_pressed(KEY_UP)
	var d := Input.is_physical_key_pressed(KEY_DOWN)
	var sh := Input.is_physical_key_pressed(KEY_SHIFT)
	if not karts.has(KEYBOARD_ID):
		if state == State.LOBBY and (l or r or u or d):
			_spawn(KEYBOARD_ID, 7, "Keyboard", Color.WHITE)
		else:
			return
	var k = karts[KEYBOARD_ID]
	k.steer = float(r) - float(l)
	k.gas = float(u or (sh and d))
	k.brake = float(d or sh)  # Down (or Shift) while turning = drift
	_buttons(k, (1 if Input.is_physical_key_pressed(KEY_N) else 0) | (2 if Input.is_physical_key_pressed(KEY_I) else 0))


## NITRO (bit 1) and ITEM (bit 2) act once per press.
func _buttons(k, b: int) -> void:
	var prev: int = _prev_buttons.get(k.id, 0)
	var pressed := b & ~prev
	_prev_buttons[k.id] = b
	if state != State.RACE and state != State.LOBBY:
		return
	if pressed & 1:
		k.use_nitro()
	if pressed & 2:
		items.use(k)


# ---------------------------------------------------------------- karts

func _on_join(id: int, slot: int, player_name: String) -> void:
	_spawn(id, slot, player_name, NetServer.COLORS[net.players[id].color])


func _on_leave(id: int) -> void:
	if karts.has(id):
		karts[id].queue_free()
		karts.erase(id)


func _spawn(id: int, slot: int, player_name: String, color: Color) -> void:
	var k := Kart.new()
	k.id = id
	k.slot = slot
	k.setup(color, player_name, ENGINE, DRIFT)
	k.sfx.connect(_play)
	add_child(k)
	karts[id] = k
	var n := karts.size() - 1
	k.transform = track.grid_transform(n)
	k.idx = track.locate(k.position).idx
	k.progress = k.idx - track.count()
	# Late joiners watch the current race and join the next one.
	k.frozen = state != State.LOBBY
	if state != State.LOBBY:
		k.finished = true
		k.visible = state == State.RESULTS


func _track_progress() -> void:
	var n: int = track.count()
	var now := Time.get_ticks_msec()
	for k in karts.values():
		var loc: Dictionary = track.locate(k.position)
		var prev_idx: int = k.idx
		k.idx = loc.idx
		k.in_drift_zone = track.in_drift_zone(k.idx)
		var lat: float = loc.lateral
		k.on_road = absf(lat) <= track.half_w + 1.3
		# Barriers
		var lim: float = track.wall_limit()
		if absf(lat) > lim:
			k.position -= track.nors[k.idx] * signf(lat) * (absf(lat) - lim)
			_hit(k, 0.55, 90)
		# Boost pads
		for pi in track.pad_idx:
			var di := wrapi(k.idx - pi, -n / 2, n / 2)
			if absi(di) <= 3 and absf(lat) < 3.0:
				k.start_boost(0.9)
		# Laps: count only small steps along the track, so jumping between nearby parts of
		# the track (or spinning in circles) can never add laps.
		var step := wrapi(k.idx - prev_idx, -n / 2, n / 2)
		if absi(step) <= n / 16:
			k.progress += step
		var new_lap: int = floori(float(k.progress) / n) + 1
		if k.finished:
			new_lap = mini(new_lap, LAPS + 1)
		if new_lap > k.lap:
			k.lap = new_lap
			if state == State.RACE and not k.finished:
				if k.lap > LAPS:
					k.finished = true
					k.finish_ms = now - race_start_ms
					finish_order.append(k)
					if first_finish_ms == 0:
						first_finish_ms = now
					_play("finish")
					net.buzz(k.id, 400)
				elif k.lap > 1:
					_play("lap")
					net.buzz(k.id, 120)
		elif new_lap < k.lap:
			k.lap = new_lap


func _hit(k, power: float, ms: int) -> void:
	var now := Time.get_ticks_msec()
	if now - int(_last_bump.get(k.id, 0)) < 300:
		return
	_last_bump[k.id] = now
	k.bump(power)
	net.buzz(k.id, ms)
	_play("bump")


func _collisions() -> void:
	var list := karts.values().filter(func(k): return k.visible)
	for i in list.size():
		for j in range(i + 1, list.size()):
			var a = list[i]
			var b = list[j]
			# Each car is two circles (front and rear half), so the hitbox hugs the car's shape.
			if Vector2(b.position.x - a.position.x, b.position.z - a.position.z).length() > 6.0:
				continue
			var best := INF
			var push_dir := Vector3.ZERO
			for ca in _hit_circles(a):
				for cb in _hit_circles(b):
					var dd: Vector3 = cb - ca
					dd.y = 0
					var l := dd.length()
					if l < best:
						best = l
						push_dir = dd
			if best < CAR_R * 2.0 and best > 0.001:
				var push := push_dir / best * (CAR_R * 2.0 - best) * 0.5
				a.position -= push
				b.position += push
				if absf(a.speed - b.speed) > 4.0 or maxf(absf(a.speed), absf(b.speed)) > 12.0:
					_hit(a, 0.85, 60)
					_hit(b, 0.85, 60)


const CAR_R := 0.95   # radius of each of a car's two hit circles (car is ~4.4 m x 1.9 m)

func _hit_circles(k) -> Array:
	var f: Vector3 = -k.global_transform.basis.z * 1.25
	return [k.position + f, k.position - f]


func standings() -> Array:
	var racing := karts.values().filter(func(k): return not finish_order.has(k) and k.visible)
	var n: int = track.count()
	racing.sort_custom(func(a, b): return a.progress > b.progress)
	return finish_order + racing


# ---------------------------------------------------------------- split screen

## One third-person chase view per player, side by side on the PC screen.
func _update_views(delta: float) -> void:
	var ids := karts.keys().filter(func(id): return karts[id].visible)
	ids.sort_custom(func(a, b): return karts[a].slot < karts[b].slot)
	for id in views.keys():
		if not ids.has(id):
			views[id].box.queue_free()
			views.erase(id)
	for id in ids:
		if not views.has(id):
			_make_view(id)
	# The overview camera only draws when nobody is in yet.
	get_viewport().disable_3d = not ids.is_empty()
	var screen := get_viewport().get_visible_rect().size
	var key := "%s %s" % [ids, screen]
	if key != _layout_key:
		_layout_key = key
		var n := ids.size()
		var cols := 1 if n <= 2 else (2 if n <= 4 else (3 if n <= 6 else 4))
		var rows := 1 if n == 1 else 2
		var cell := Vector2(screen.x / cols, screen.y / rows)
		for i in n:
			var v: Dictionary = views[ids[i]]
			v.box.position = Vector2((i % cols) * cell.x, (i / cols) * cell.y)
			v.box.size = cell - Vector2(2, 2)
	var order := standings()
	for id in ids:
		_chase(views[id], karts[id], delta)
		var k = karts[id]
		var t := "P%d %s" % [k.slot + 1, k.player_name]
		if state == State.RACE or state == State.RESULTS:
			if finish_order.has(k):
				t = "%s  %s" % [_ordinal(finish_order.find(k) + 1), _time(k.finish_ms)]
			else:
				t = "%s   Lap %d/%d   %s" % [_ordinal(order.find(k) + 1), clampi(k.lap, 1, LAPS), LAPS, _time(Time.get_ticks_msec() - race_start_ms)]
		if not finish_order.has(k):
			t += "\n"
			if k.item != "":
				t += "ITEM: %s    " % Items.NAMES[k.item]
			if k.shield_time > 0.0:
				t += "SHIELD    "
			if k.drifting:
				t += "DRIFT %s%s" % ["#".repeat(k.drift_step), "-".repeat(k.DRIFT_STEPS - k.drift_step)]
		views[id].label.text = t


func _make_view(id: int) -> void:
	var k = karts[id]
	var box := SubViewportContainer.new()
	box.stretch = true
	box.clip_contents = true  # speed lines must not spill into the next player's view
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var vp := SubViewport.new()
	vp.world_3d = get_viewport().world_3d
	vp.audio_listener_enable_3d = false
	box.add_child(vp)
	var c := Camera3D.new()
	c.fov = 70
	c.far = 1200
	c.near = 0.25  # better depth precision: no flicker where road, bridge and water meet
	vp.add_child(c)
	c.current = true
	var lbl := Label.new()
	lbl.position = Vector2(14, 8)
	lbl.add_theme_font_size_override("font_size", 30)
	lbl.add_theme_color_override("font_color", k.color.lightened(0.3))
	lbl.add_theme_color_override("font_outline_color", Color.BLACK)
	lbl.add_theme_constant_override("outline_size", 8)
	var lines := SpeedLines.new()
	lines.kart = k
	box.add_child(lines)
	var map := MiniMap.new()
	map.main = self
	map.kart = k
	box.add_child(map)
	box.add_child(lbl)
	view_layer.add_child(box)
	views[id] = {"box": box, "vp": vp, "cam": c, "label": lbl, "yaw": k.rotation.y}
	_layout_key = ""
	_chase(views[id], k, 1.0)


func _chase(v: Dictionary, k, delta: float) -> void:
	# Follow from behind and above; the camera swings round a little after the car.
	v.yaw = lerp_angle(v.yaw, k.rotation.y, clampf(delta * 3.5, 0.0, 1.0))
	var back := Basis(Vector3.UP, v.yaw) * Vector3(0, 0, 1)
	var dist := 9.0 + clampf(k.speed, 0.0, 40.0) * 0.06
	var want: Vector3 = k.position + back * dist + Vector3(0, 4.8, 0)
	var cam: Camera3D = v.cam
	cam.position = cam.position.lerp(want, clampf(delta * 8.0, 0.0, 1.0)) if delta < 0.5 else want
	cam.look_at(k.position - back * 4.0 + Vector3(0, 1.2, 0), Vector3.UP)
	cam.fov = lerpf(cam.fov, 70.0 + (10.0 if k.boost_time > 0.0 or k.nitro_time > 0.0 else 0.0), clampf(delta * 4.0, 0.0, 1.0))


# ---------------------------------------------------------------- camera, sound

func _build_env() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color("8fc6ff")
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.75, 0.8, 0.9)
	e.ambient_light_energy = 0.3
	e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	e.fog_enabled = true
	e.fog_light_color = Color("b9dcff")
	e.fog_density = 0.0009
	world_env = e
	env.environment = e
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-60, -35, 0)
	sun.light_energy = 0.8
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 220.0
	add_child(sun)
	cam = Camera3D.new()
	cam.fov = 55
	cam.far = 1600
	cam.near = 2.0
	# The high overview camera looks through ~600 m of air: give it its own fog-free sky.
	cam.environment = e.duplicate()
	cam.environment.fog_enabled = false
	cam.position = Vector3(0, 460, 290)
	add_child(cam)
	cam.look_at(Vector3.ZERO, Vector3.UP)


func _update_camera(delta: float) -> void:
	var list := karts.values().filter(func(k): return k.visible)
	var center := Vector3.ZERO
	var height := 460.0
	if not list.is_empty():
		var lo := Vector3(INF, 0, INF)
		var hi := Vector3(-INF, 0, -INF)
		for k in list:
			lo.x = minf(lo.x, k.position.x)
			lo.z = minf(lo.z, k.position.z)
			hi.x = maxf(hi.x, k.position.x)
			hi.z = maxf(hi.z, k.position.z)
		center = (lo + hi) / 2.0
		var spread := maxf(hi.x - lo.x, (hi.z - lo.z) * 1.6)
		height = clampf(spread * 0.75 + 34.0, 40.0, 460.0)
	var target := center + Vector3(0, height, height * 0.62)
	var t := clampf(delta * 2.5, 0.0, 1.0)
	cam.position = cam.position.lerp(target, t)
	cam.look_at(cam.position + (center - target).normalized(), Vector3.UP)


func _play(name: String) -> void:
	var p := AudioStreamPlayer.new()
	p.stream = SFX[name]
	p.volume_db = -4.0
	add_child(p)
	p.play()
	p.finished.connect(p.queue_free)


# ---------------------------------------------------------------- UI

func _label(size: int, pos: Vector2, layer: CanvasLayer) -> Label:
	var l := Label.new()
	l.position = pos
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", size / 4)
	layer.add_child(l)
	return l


func _build_ui() -> void:
	view_layer = CanvasLayer.new()
	view_layer.layer = 0
	add_child(view_layer)
	var layer := CanvasLayer.new()
	layer.layer = 1
	add_child(layer)
	hud = _label(24, Vector2(20, 16), layer)
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0, 0, 0, 0.55)
	bg.set_content_margin_all(12)
	bg.set_corner_radius_all(8)
	hud.add_theme_stylebox_override("normal", bg)
	hud.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	hud.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud.position.y = 60
	big = _label(140, Vector2.ZERO, layer)
	big.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	big.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	big.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	big.grow_horizontal = Control.GROW_DIRECTION_BOTH
	big.grow_vertical = Control.GROW_DIRECTION_BOTH
	# QR code (bottom right): scan with the phone camera to download the controller app.
	qr_box = PanelContainer.new()
	var qbg := StyleBoxFlat.new()
	qbg.bg_color = Color.WHITE
	qbg.set_content_margin_all(10)
	qbg.set_corner_radius_all(10)
	qr_box.add_theme_stylebox_override("panel", qbg)
	var vb := VBoxContainer.new()
	qr_box.add_child(vb)
	qr_rect = TextureRect.new()
	qr_rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	qr_rect.custom_minimum_size = Vector2(220, 220)
	qr_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	vb.add_child(qr_rect)
	qr_label = Label.new()
	qr_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	qr_label.add_theme_color_override("font_color", Color.BLACK)
	qr_label.add_theme_font_size_override("font_size", 17)
	vb.add_child(qr_label)
	layer.add_child(qr_box)
	_build_track_panel(layer)
	help = _label(18, Vector2.ZERO, layer)
	help.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	help.position += Vector2(20, -40)


# ---------------------------------------------------------------- track picker

func _build_track_panel(layer: CanvasLayer) -> void:
	track_panel = PanelContainer.new()
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0, 0, 0, 0.6)
	bg.set_content_margin_all(12)
	bg.set_corner_radius_all(10)
	track_panel.add_theme_stylebox_override("panel", bg)
	track_panel.position = Vector2(20, 130)  # below the player view labels
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	track_panel.add_child(vb)
	var title := Label.new()
	title.text = "CHOOSE TRACK"
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color("ffcc33"))
	vb.add_child(title)
	track_buttons = VBoxContainer.new()
	track_buttons.add_theme_constant_override("separation", 4)
	vb.add_child(track_buttons)
	var rescan := Button.new()
	rescan.text = "Look for new track files"
	rescan.focus_mode = Control.FOCUS_NONE
	rescan.add_theme_font_size_override("font_size", 14)
	rescan.pressed.connect(func(): _pick_track(track_i))
	vb.add_child(rescan)
	var tip := Label.new()
	tip.text = "Click a track, press T, or pick it\non a phone (Garage screen)."
	tip.add_theme_font_size_override("font_size", 13)
	tip.add_theme_color_override("font_color", Color(1, 1, 1, 0.7))
	vb.add_child(tip)
	layer.add_child(track_panel)
	_refresh_track_panel()


const THEME_SWATCH := {"trees": Color("4f9a3a"), "desert": Color("d69a55"), "pines": Color("e6eef3")}

func _refresh_track_panel() -> void:
	if track_buttons == null:
		return
	for c in track_buttons.get_children():
		c.queue_free()
	for i in track_list.size():
		var d: Dictionary = track_list[i]
		var b := Button.new()
		b.text = ("  %s%s" % [d.name, "  (yours)" if d.get("custom", false) else ""])
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(260, 36)
		b.add_theme_font_size_override("font_size", 18)
		var st := StyleBoxFlat.new()
		st.bg_color = Color(1, 1, 1, 0.08) if i != track_i else Color("ff9a1f")
		st.set_corner_radius_all(6)
		st.border_width_left = 10
		st.border_color = THEME_SWATCH.get(d.scenery, Color.GRAY)
		st.set_content_margin_all(4)
		st.content_margin_left = 16
		for k in ["normal", "hover", "pressed"]:
			b.add_theme_stylebox_override(k, st)
		b.add_theme_color_override("font_color", Color.WHITE if i != track_i else Color("1a1205"))
		b.add_theme_color_override("font_hover_color", Color("ffe0a8") if i != track_i else Color("1a1205"))
		b.pressed.connect(_pick_track.bind(i))
		track_buttons.add_child(b)


## Change track (lobby only). Also re-reads the custom_tracks folder, so new editor files appear.
func _pick_track(i: int) -> void:
	if state != State.LOBBY:
		return
	track_list = Tracks.all()
	_load_track(posmod(i, track_list.size()))
	_refresh_track_panel()
	_send_tracks()


func _on_track_picked(_id: int, index: int) -> void:
	if state == State.LOBBY and index >= 0 and index < track_list.size() and index != track_i:
		_pick_track(index)


## Tell the phones which tracks exist and which one is chosen, for their Garage screen.
func _send_tracks() -> void:
	var names := PackedStringArray()
	for d in track_list:
		names.append(str(d.name).replace("|", " ").replace(";", " "))
	var msg := "TRK|%d|%d|%s" % [track_i, 1 if state == State.LOBBY else 0, ";".join(names)]
	for id in net.players:
		net.send_to(id, msg)


func _ordinal(n: int) -> String:
	if n % 100 in [11, 12, 13]:
		return "%dth" % n
	return "%d%s" % [n, ["th", "st", "nd", "rd", "th", "th", "th", "th", "th", "th"][n % 10]]


func _time(ms: int) -> String:
	return "%d:%02d.%d" % [ms / 60000, (ms / 1000) % 60, (ms % 1000) / 100]


func _update_ui() -> void:
	var t := ""
	var tr_name: String = track_list[track_i].name
	match state:
		State.LOBBY:
			var ips := ", ".join(NetServer.lan_addresses())
			t = "PHONE RACER   Track: %s\n" % tr_name
			if not net.bound_ok:
				t += "Could not open UDP port %d. Close other copies and restart.\n" % NetServer.PORT
			t += "This PC: %s   UDP %d\n\n" % [ips if ips != "" else "no Wi-Fi/LAN address", NetServer.PORT]
			if karts.is_empty():
				t += "Waiting for phones... open the controller app on the same Wi-Fi.\n"
			for k in karts.values():
				var p = net.players.get(k.id)
				t += "P%d  %s%s\n" % [k.slot + 1, k.player_name, ("   %d packets/s" % p.rate) if p else ""]
			big.text = "" if start_hold <= 0.0 else "%d" % ceili(1.5 - start_hold)
			help.text = "Drive around to warm up.  Start: ENTER, or everyone holds GAS + BRAKE.   Drift = BRAKE while turning (fills NITRO).  ? crates = items.  Keys: arrows, N, I.  F11"
		State.COUNTDOWN:
			t = "%s  -  %d laps\n" % [tr_name, LAPS]
			big.text = str(count_left)
			help.text = ""
		State.RACE, State.RESULTS:
			var now := Time.get_ticks_msec()
			t = "%s   %s\n\n" % [tr_name, _time(now - race_start_ms) if state == State.RACE else "RESULTS"]
			var pos := 1
			for k in standings():
				var info: String = _time(k.finish_ms) if k.finished and finish_order.has(k) else "Lap %d/%d" % [clampi(k.lap, 1, LAPS), LAPS]
				t += "%-4s P%d  %-14s %s\n" % [_ordinal(pos), k.slot + 1, k.player_name, info]
				pos += 1
			if state == State.RACE:
				big.text = "GO!" if now - race_start_ms < 1000 else ""
				help.text = "ESC: back to lobby"
			else:
				var w = finish_order[0] if not finish_order.is_empty() else null
				big.text = ("%s wins!" % w.player_name) if w else "Race over"
				help.text = "ENTER: back to lobby"
	_update_qr()
	track_panel.visible = state == State.LOBBY
	if state == State.RACE and not views.is_empty():
		t = ""  # each player's view shows their own position, lap and time
	hud.text = t
	hud.visible = t != ""


func _update_qr() -> void:
	qr_box.visible = state == State.LOBBY or state == State.RESULTS
	if not qr_box.visible:
		return
	var u: String = app_server.url()
	if u != _qr_url:
		_qr_url = u
		if not app_server.listening:
			qr_rect.texture = null
			qr_label.text = "Download server off:\nport %d is used by another program" % app_server.PORT
		elif u == "":
			qr_rect.texture = null
			qr_label.text = "Connect this PC to Wi-Fi"
		else:
			qr_rect.texture = ImageTexture.create_from_image(QR.make_image(u, 8))
			qr_label.text = "Scan to get the app\n" + u
			if app_server.addresses().size() > 1:
				qr_label.text += "\nWrong address? Press Q"
	var screen := get_viewport().get_visible_rect().size
	qr_box.reset_size()
	qr_box.position = screen - qr_box.size - Vector2(20, 80)


var _tel_frame := 0

## Speed and drift state for each phone's dashboard (every 3rd physics frame = 20 a second).
func _send_telemetry() -> void:
	_tel_frame += 1
	if _tel_frame % 60 == 0:
		_send_tracks()
	if _tel_frame % 3 != 0:
		return
	for k in karts.values():
		if k.id == KEYBOARD_ID:
			continue
		var drift := 0
		if k.drifting:
			drift = 3 if k.drift_time >= k.DRIFT_LV2 else (2 if k.drift_time >= k.DRIFT_LV1 else 1)
		var boosting: bool = k.boost_time > 0.0 or k.nitro_time > 0.0
		net.send_to(k.id, "TEL|%d|%d|%d|%d|%s|%d|%d" % [roundi(k.speed * 7.0), 1 if boosting else 0, drift,
			roundi(k.nitro * 100.0), k.item, 1 if k.shield_time > 0.0 else 0, k.drift_step if k.drifting else 0])


func _update_phone_status() -> void:
	var order := standings()
	var total := order.size()
	for k in karts.values():
		if k.id == KEYBOARD_ID:
			continue
		var s := ""
		match state:
			State.LOBBY:
				s = "Warm up! All hold GAS+BRAKE to start"
			State.COUNTDOWN:
				s = "Get ready... %d" % count_left
			State.RACE:
				if finish_order.has(k):
					s = "Finished %s!" % _ordinal(finish_order.find(k) + 1)
				elif k.finished:
					s = "Next race starts soon"
				else:
					s = "Lap %d/%d   %s of %d" % [clampi(k.lap, 1, LAPS), LAPS, _ordinal(order.find(k) + 1), total]
			State.RESULTS:
				s = ("You came %s" % _ordinal(finish_order.find(k) + 1)) if finish_order.has(k) else "Race over"
		net.status_text[k.id] = s
