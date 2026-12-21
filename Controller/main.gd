extends Control
## Phone Racer controller. Hold the phone sideways like a steering wheel.
## Right pedal = gas, left pedal = brake (and reverse). Tilt to steer.
## Shows a car dashboard: speedometer, rev counter, gear and shift lights from the PC.
## Sends "IN|id|seq|steer|gas|brake|name" to the PC 60 times a second over UDP.

const PORT := 4242
## Sensitivity 1-10. 1 = needs 90 degrees of tilt for full lock (very calm),
## 10 = full lock at 25 degrees (sharp). 5 is about the old "Calm" level.
const SENS_MIN := 1
const SENS_MAX := 10

static func sens_full_lock(s: int) -> float:
	return lerpf(90.0, 25.0, float(s - SENS_MIN) / float(SENS_MAX - SENS_MIN))

static func sens_dead_zone(s: int) -> float:
	return lerpf(8.0, 3.0, float(s - SENS_MIN) / float(SENS_MAX - SENS_MIN))
const CURVE := 1.6        # >1 = gentle near the centre, full lock still reachable
const FILTER := 0.2       # sensor smoothing per frame (lower = smoother, a bit more lag)
const SETTINGS := "user://settings.cfg"

var udp := PacketPeerUDP.new()
var host_ip := ""
var manual_ip := ""
var my_id := 0
var my_name := ""
var my_color := -1        # wanted car colour (index into COLORS), -1 = any
var taken: Array = []     # colour numbers other players already have
var garage: Control
var _garage_shown := false
var _name_edit: LineEdit
var _swatches: Array = []
var track_names: PackedStringArray = []   # from the PC (TRK message)
var track_cur := -1
var track_lobby := false
var _track_row: HBoxContainer
var _track_label: Label
const COLORS := ["e53935", "1e88e5", "43a047", "fdd835", "8e24aa", "fb8c00", "00acc1", "f06292"]
const COLOR_NAMES := ["Red", "Blue", "Green", "Yellow", "Purple", "Orange", "Teal", "Pink"]
var seq := 0
var steer := 0.0
var gas := 0.0
var brake := 0.0
var raw_deg := 0.0
var center_deg := 0.0
var calibrated := false
var invert := false
var level := 5  # sensitivity 1-10
var _filt_deg := 0.0
var slot := -1
var car_color := Color.WHITE
var last_ack_ms := 0
var race_text := ""  # lap / position text sent by the PC
var _find_timer := 0.0
var _touches := {}  # touch index -> position

var top_h := 64.0
const PEDAL_ZONE := 0.3   # outer 30% of the screen on each side are the pedals
# Telemetry from the PC (TEL packets, about 20 a second)
var tel_speed := 0.0      # km/h, negative when reversing
var tel_boost := false
var tel_drift := 0
var tel_step := 0  # drift step 1..5 from tilt (0 = counter-steer / not drifting)
var tel_nitro := 0        # nitro meter 0-100
var tel_item := ""        # power-up held (see ITEM_NAMES)
var tel_shield := false
var btn_nitro := false
var btn_item := false
const ITEM_NAMES := {"turbo": "TURBO CAN", "oil": "OIL SLICK", "dart": "DART", "shield": "SHIELD", "pulse": "SHOCKWAVE",
	"barrel": "BARREL", "banana": "BANANA", "marbles": "MARBLES", "tire": "TIRE"}
const ITEM_COLORS := {"turbo": Color("ff9a1f"), "oil": Color("8e7cc3"), "dart": Color("ff7a1a"), "shield": Color("4fc3ff"), "pulse": Color("6ad1ff"),
	"barrel": Color("e0402a"), "banana": Color("ffe135"), "marbles": Color("b06cff"), "tire": Color("c9ccd2")}
var shown_speed := 0.0
var shown_rpm := 900.0
var gear := "N"
var _axis_sign := 1.0
var status: Label
var ip_edit: LineEdit
var invert_btn: Button


func _ready() -> void:
	_load_settings()
	if my_name == "":
		my_name = OS.get_model_name() if OS.get_model_name() != "GenericDevice" else "Player"
	# Command line "-- --host=1.2.3.4" for testing on a PC.
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--host="):
			manual_ip = a.trim_prefix("--host=")
	var err := udp.bind(0, "*")
	if err != OK:
		udp.bind(40000 + randi() % 20000, "*")
	udp.set_broadcast_enabled(true)
	if manual_ip != "":
		host_ip = manual_ip
	_build_ui()


# ---------------------------------------------------------------- network

func _physics_process(delta: float) -> void:
	_read_tilt()
	_read_buttons()
	_receive()
	var now := Time.get_ticks_msec()
	if host_ip == "":
		_find_timer -= delta
		if _find_timer <= 0.0:
			_find_timer = 0.5
			_broadcast_find()
	else:
		seq = (seq + 1) & 0xFFFF
		_send(host_ip, "IN|%d|%d|%.3f|%.2f|%.2f|%s|%d|%d" % [my_id, seq, steer, gas, brake, my_name, my_color,
			(1 if btn_nitro else 0) | (2 if btn_item else 0)])
		# PC quiet for 3 s: go back to searching (unless an IP was typed in).
		if last_ack_ms > 0 and now - last_ack_ms > 3000 and manual_ip == "":
			host_ip = ""
			slot = -1
			last_ack_ms = 0
	_update_status(now)
	queue_redraw()


func _receive() -> void:
	while udp.get_available_packet_count() > 0:
		var msg := udp.get_packet().get_string_from_utf8()
		var ip := udp.get_packet_ip()
		var parts := msg.split("|")
		match parts[0]:
			"HOST":
				if host_ip == "":
					host_ip = ip
					last_ack_ms = Time.get_ticks_msec()
			"ACK":
				if parts.size() >= 3:
					var first := slot < 0
					slot = parts[1].to_int()
					car_color = Color.html(parts[2])
					last_ack_ms = Time.get_ticks_msec()
					taken = []
					if parts.size() >= 4 and parts[3] != "":
						for t in parts[3].split(","):
							taken.append(t.to_int())
					race_text = "|".join(parts.slice(4))
					if first:
						Input.vibrate_handheld(80)
						if not _garage_shown:
							_open_garage()
					if garage.visible:
						_refresh_swatches()
			"TEL":
				if parts.size() >= 4:
					tel_speed = parts[1].to_float()
					tel_boost = parts[2] == "1"
					tel_drift = parts[3].to_int()
					if parts.size() >= 7:
						tel_nitro = parts[4].to_int()
						tel_item = parts[5]
						tel_shield = parts[6] == "1"
					var step := parts[7].to_int() if parts.size() >= 8 else 0
					if tel_drift > 0 and step != tel_step:
						Input.vibrate_handheld(12 + 6 * step)  # a tick for every drift step
					tel_step = step
			"TRK":
				if parts.size() >= 4:
					track_cur = parts[1].to_int()
					track_lobby = parts[2] == "1"
					track_names = parts[3].split(";")
					_refresh_track_row()
			"BUZZ":
				if parts.size() >= 2:
					Input.vibrate_handheld(clampi(parts[1].to_int(), 10, 1000))
			"FULL":
				status.text = "Game is full (8 players)"


func _broadcast_find() -> void:
	_send("255.255.255.255", "FIND")
	# Also the /24 subnet broadcast, which some routers and phones prefer.
	for a in IP.get_local_addresses():
		var p := a.split(".")
		if p.size() == 4 and (a.begins_with("192.168.") or a.begins_with("10.") or a.begins_with("172.")):
			_send("%s.%s.%s.255" % [p[0], p[1], p[2]], "FIND")


func _send(ip: String, text: String) -> void:
	udp.set_dest_address(ip, PORT)
	udp.put_packet(text.to_utf8_buffer())


# ---------------------------------------------------------------- input

## Steering angle from gravity, using only the sideways (X) axis against the whole gravity.
## The Y axis (tipping the phone towards or away from you) is ignored completely, so
## holding the phone upright, tipped back or nearly flat all steer the same.
static func tilt_deg(g: Vector3) -> float:
	var len := g.length()
	if len < 0.001:
		return 0.0
	return rad_to_deg(asin(clampf(g.x / len, -1.0, 1.0)))


func _read_tilt() -> void:
	var g := Input.get_gravity()
	if g.length_squared() < 0.01:
		g = Input.get_accelerometer()
	var target := 0.0
	if g.length() > 1.0:
		# Keep the same left/right direction as the earlier app version (so a saved Invert
		# setting still means the same thing): that depended on which way the screen faced.
		if not calibrated and absf(g.y) > 2.0:
			_axis_sign = -signf(g.y)
			calibrated = true  # only the direction is learned; straight is always level
		var now_deg := tilt_deg(g) * _axis_sign
		# Straight ahead = the phone's long edge level with the ground, read from gravity.
		# It does NOT matter how the phone was held when the app started or connected.
		# center_deg stays 0 unless the player taps Center to choose their own straight.
		# Low-pass filter the angle to remove hand shake and sensor noise.
		_filt_deg += wrapf(now_deg - _filt_deg, -180.0, 180.0) * FILTER
		raw_deg = _filt_deg
		var d := wrapf(raw_deg - center_deg, -180.0, 180.0)
		if invert:
			d = -d
		var max_deg := sens_full_lock(level)
		var dead := sens_dead_zone(level)
		if absf(d) < dead:
			d = 0.0
		else:
			d -= signf(d) * dead
		var x := clampf(absf(d) / (max_deg - dead), 0.0, 1.0)
		target = signf(d) * pow(x, CURVE)
	# Keyboard, for testing on a PC.
	var kb := float(Input.is_physical_key_pressed(KEY_RIGHT)) - float(Input.is_physical_key_pressed(KEY_LEFT))
	if kb != 0.0:
		target = kb
	steer = lerpf(steer, target, 0.5)
	if absf(steer) < 0.005:
		steer = 0.0


## Round NITRO / ITEM buttons in the upper inner part of the pedal zones: [centre, radius].
func _nitro_button() -> Array:
	var r := minf(size.x * 0.13, size.y * 0.24)
	return [Vector2(size.x * 0.865, top_h + r * 0.9), r * 0.55]


func _item_button() -> Array:
	var r := minf(size.x * 0.13, size.y * 0.24)
	return [Vector2(size.x * 0.135, top_h + r * 0.9), r * 0.55]


func _read_buttons() -> void:
	var g := 0.0
	var b := 0.0
	var nb := _nitro_button()
	var ib := _item_button()
	var n := false
	var it := false
	for pos in _touches.values():
		if pos.y < top_h:
			continue
		if pos.distance_to(nb[0]) < nb[1] * 1.15:
			n = true
			g = 1.0  # thumb on NITRO keeps the gas down too
		elif pos.distance_to(ib[0]) < ib[1] * 1.15:
			it = true
		elif pos.x >= size.x * (1.0 - PEDAL_ZONE):
			g = 1.0
		elif pos.x <= size.x * PEDAL_ZONE:
			b = 1.0
	if Input.is_physical_key_pressed(KEY_UP):
		g = 1.0
	if Input.is_physical_key_pressed(KEY_DOWN):
		b = 1.0
	if Input.is_physical_key_pressed(KEY_N):
		n = true
	if Input.is_physical_key_pressed(KEY_I):
		it = true
	if garage and garage.visible:
		g = 0.0
		b = 0.0
		n = false
		it = false
	if n and not btn_nitro:
		Input.vibrate_handheld(30)
	if it and not btn_item and tel_item != "":
		Input.vibrate_handheld(30)
	gas = g
	brake = b
	btn_nitro = n
	btn_item = it


func _input(event: InputEvent) -> void:
	if event is InputEventScreenTouch:
		if event.pressed:
			_touches[event.index] = event.position
		else:
			_touches.erase(event.index)
	elif event is InputEventScreenDrag:
		_touches[event.index] = event.position


func _notification(what: int) -> void:
	# App sent to background: let go of everything.
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED:
		_touches.clear()


# ---------------------------------------------------------------- UI

func _build_ui() -> void:
	var th := Theme.new()
	th.default_font_size = 22
	var bs := StyleBoxFlat.new()
	bs.bg_color = Color(1, 1, 1, 0.08)
	bs.set_corner_radius_all(8)
	bs.set_content_margin_all(8)
	th.set_stylebox("normal", "Button", bs)
	th.set_stylebox("hover", "Button", bs)
	var bh := bs.duplicate()
	bh.bg_color = Color(1, 1, 1, 0.2)
	th.set_stylebox("pressed", "Button", bh)
	theme = th

	var bar := HBoxContainer.new()
	bar.position = Vector2(16, 10)
	bar.add_theme_constant_override("separation", 14)
	add_child(bar)

	status = Label.new()
	status.custom_minimum_size = Vector2(260, 0)
	bar.add_child(status)

	ip_edit = LineEdit.new()
	ip_edit.placeholder_text = "PC IP (auto)"
	ip_edit.text = manual_ip
	ip_edit.custom_minimum_size = Vector2(190, 0)
	ip_edit.text_submitted.connect(func(_t): _on_connect())
	bar.add_child(ip_edit)

	var connect_btn := Button.new()
	connect_btn.text = "Connect"
	connect_btn.pressed.connect(_on_connect)
	bar.add_child(connect_btn)

	# Straight = level (gravity) by default. Tap once to use the current angle as straight
	# instead, tap again to go back to true level.
	var center_btn := Button.new()
	center_btn.text = "Straight: level"
	center_btn.pressed.connect(func():
		if center_deg == 0.0:
			center_deg = raw_deg
			center_btn.text = "Straight: mine"
		else:
			center_deg = 0.0
			center_btn.text = "Straight: level"
		Input.vibrate_handheld(40))
	bar.add_child(center_btn)

	invert_btn = Button.new()
	invert_btn.text = "Invert: " + ("on" if invert else "off")
	invert_btn.pressed.connect(func():
		invert = not invert
		invert_btn.text = "Invert: " + ("on" if invert else "off")
		_save_settings())
	bar.add_child(invert_btn)

	var sens_lbl := Label.new()
	sens_lbl.text = "Sens %d" % level
	sens_lbl.custom_minimum_size = Vector2(90, 0)
	sens_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bar.add_child(sens_lbl)
	var sens := HSlider.new()
	sens.min_value = SENS_MIN
	sens.max_value = SENS_MAX
	sens.step = 1
	sens.tick_count = SENS_MAX - SENS_MIN + 1
	sens.ticks_on_borders = true
	sens.value = level
	sens.custom_minimum_size = Vector2(220, 44)
	sens.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var track_sb := StyleBoxFlat.new()
	track_sb.bg_color = Color(1, 1, 1, 0.18)
	track_sb.set_corner_radius_all(5)
	track_sb.content_margin_top = 5
	track_sb.content_margin_bottom = 5
	sens.add_theme_stylebox_override("slider", track_sb)
	var fill_sb := track_sb.duplicate()
	fill_sb.bg_color = Color("ff9a1f")
	sens.add_theme_stylebox_override("grabber_area", fill_sb)
	sens.add_theme_stylebox_override("grabber_area_highlight", fill_sb)
	sens.value_changed.connect(func(v: float):
		level = int(v)
		sens_lbl.text = "Sens %d" % level
		Input.vibrate_handheld(15)
		_save_settings())
	bar.add_child(sens)

	var garage_btn := Button.new()
	garage_btn.text = "Garage"
	garage_btn.pressed.connect(_open_garage)
	bar.add_child(garage_btn)
	_build_garage()


# ---------------------------------------------------------------- garage (name + colour)

func _build_garage() -> void:
	garage = PanelContainer.new()
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.03, 0.035, 0.05, 0.97)
	garage.add_theme_stylebox_override("panel", bg)
	garage.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(garage)
	garage.visible = false

	var center := CenterContainer.new()
	garage.add_child(center)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 18)
	center.add_child(vb)

	var title := Label.new()
	title.text = "GARAGE"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 46)
	title.add_theme_color_override("font_color", Color("ffcc33"))
	vb.add_child(title)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	vb.add_child(row)
	var nl := Label.new()
	nl.text = "Your name"
	nl.add_theme_font_size_override("font_size", 28)
	row.add_child(nl)
	_name_edit = LineEdit.new()
	_name_edit.max_length = 12
	_name_edit.custom_minimum_size = Vector2(420, 60)
	_name_edit.add_theme_font_size_override("font_size", 30)
	_name_edit.placeholder_text = "Type your name"
	_name_edit.text_submitted.connect(func(_t): _name_edit.release_focus())
	row.add_child(_name_edit)

	var cl := Label.new()
	cl.text = "Pick your car colour"
	cl.add_theme_font_size_override("font_size", 28)
	vb.add_child(cl)
	var grid := GridContainer.new()
	grid.columns = 8
	grid.add_theme_constant_override("h_separation", 14)
	vb.add_child(grid)
	for i in COLORS.size():
		var b := Button.new()
		b.custom_minimum_size = Vector2(92, 92)
		b.add_theme_font_size_override("font_size", 18)
		b.pressed.connect(func():
			if not taken.has(i):
				my_color = i
				_refresh_swatches())
		grid.add_child(b)
		_swatches.append(b)

	# Track choice (any phone can change it while everyone is in the lobby).
	_track_row = HBoxContainer.new()
	_track_row.add_theme_constant_override("separation", 14)
	_track_row.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_child(_track_row)
	var tl := Label.new()
	tl.text = "Track"
	tl.add_theme_font_size_override("font_size", 28)
	_track_row.add_child(tl)
	for dir in [-1, 1]:
		var b := Button.new()
		b.text = "<" if dir < 0 else ">"
		b.custom_minimum_size = Vector2(90, 70)
		b.add_theme_font_size_override("font_size", 34)
		b.pressed.connect(_step_track.bind(dir))
		if dir < 0:
			_track_row.add_child(b)
			_track_label = Label.new()
			_track_label.custom_minimum_size = Vector2(380, 0)
			_track_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			_track_label.add_theme_font_size_override("font_size", 30)
			_track_label.add_theme_color_override("font_color", Color("ff9a1f"))
			_track_row.add_child(_track_label)
		else:
			_track_row.add_child(b)
	_refresh_track_row()

	var drive := Button.new()
	drive.text = "DRIVE!"
	drive.custom_minimum_size = Vector2(0, 80)
	drive.add_theme_font_size_override("font_size", 36)
	var ds := StyleBoxFlat.new()
	ds.bg_color = Color("2e9d4a")
	ds.set_corner_radius_all(14)
	drive.add_theme_stylebox_override("normal", ds)
	drive.add_theme_stylebox_override("hover", ds)
	drive.add_theme_stylebox_override("pressed", ds)
	drive.pressed.connect(_close_garage)
	vb.add_child(drive)


func _step_track(dir: int) -> void:
	if track_names.is_empty() or not track_lobby or host_ip == "":
		return
	track_cur = posmod(track_cur + dir, track_names.size())
	_send(host_ip, "PICK|%d|%d" % [my_id, track_cur])
	Input.vibrate_handheld(20)
	_refresh_track_row()


func _refresh_track_row() -> void:
	if _track_row == null:
		return
	_track_row.visible = not track_names.is_empty()
	if track_cur >= 0 and track_cur < track_names.size():
		_track_label.text = track_names[track_cur] if track_lobby else track_names[track_cur] + " (racing)"
	for c in _track_row.get_children():
		if c is Button:
			c.disabled = not track_lobby


func _open_garage() -> void:
	_garage_shown = true
	_name_edit.text = my_name
	garage.visible = true
	_refresh_swatches()


func _close_garage() -> void:
	var n := _name_edit.text.strip_edges().replace("|", "")
	if n != "":
		my_name = n
	garage.visible = false
	_name_edit.release_focus()
	DisplayServer.virtual_keyboard_hide()
	_save_settings()


func _refresh_swatches() -> void:
	# The colour the PC actually gave us wins if our wish was taken.
	var current := my_color
	if slot >= 0:
		for i in COLORS.size():
			if Color(COLORS[i]).is_equal_approx(car_color):
				current = i
	for i in _swatches.size():
		var b: Button = _swatches[i]
		var st := StyleBoxFlat.new()
		var is_taken := taken.has(i)
		st.bg_color = Color(COLORS[i]).darkened(0.65 if is_taken else 0.0)
		st.set_corner_radius_all(46)
		if i == current:
			st.set_border_width_all(7)
			st.border_color = Color.WHITE
		for k in ["normal", "hover", "pressed", "disabled"]:
			b.add_theme_stylebox_override(k, st)
		b.text = "taken" if is_taken else ""
		b.tooltip_text = COLOR_NAMES[i]


func _on_connect() -> void:
	manual_ip = ip_edit.text.strip_edges()
	host_ip = manual_ip
	slot = -1
	last_ack_ms = 0
	ip_edit.release_focus()
	_save_settings()


func _update_status(now: int) -> void:
	if host_ip == "":
		status.text = "Searching for PC..."
	elif slot < 0:
		status.text = "Joining " + host_ip + "..."
	elif now - last_ack_ms > 3000:
		status.text = "No answer from " + host_ip
	else:
		status.text = "Connected as P%d" % (slot + 1)
	status.add_theme_color_override("font_color", car_color if slot >= 0 else Color.WHITE)


func _draw() -> void:
	var w := size.x
	var h := size.y
	var font := ThemeDB.fallback_font
	var dt := get_physics_process_delta_time()
	_update_gauges(dt)

	# Background: dark dashboard with a soft vignette.
	draw_rect(Rect2(0, 0, w, h), Color("0b0d11"))
	draw_circle(Vector2(w / 2.0, h * 0.42), h * 0.75, Color(0.10, 0.11, 0.14, 0.6))
	draw_rect(Rect2(0, 0, w, top_h), Color(0, 0, 0, 0.5))

	var r := minf(w * 0.13, h * 0.24)
	var cy := top_h + r * 1.25
	var lc := Vector2(w / 2.0 - r * 1.3, cy)
	var rc := Vector2(w / 2.0 + r * 1.3, cy)
	_shift_lights(Vector2(w / 2.0, cy), r)
	_gauge(lc, r, shown_speed, 280.0, 20.0, 40.0, "km/h", "%d", 1.0)
	_gauge(rc, r, shown_rpm, 8000.0, 500.0, 1000.0, "x1000 rpm", "%d", 0.001, 6500.0)

	# Centre display: gear, digital speed, race info.
	var cd := Rect2(w / 2.0 - r * 0.42, cy - r * 0.55, r * 0.84, r * 1.2)
	draw_rect(cd, Color("070809"))
	draw_rect(cd, Color(1, 1, 1, 0.15), false, 2.0)
	var gear_col := Color("ff9a1f") if gear != "R" else Color("ff4040")
	draw_string(font, Vector2(cd.position.x, cd.position.y + r * 0.5), gear, HORIZONTAL_ALIGNMENT_CENTER, cd.size.x, int(r * 0.5), gear_col)
	draw_string(font, Vector2(cd.position.x, cd.position.y + r * 0.78), "%d km/h" % roundi(shown_speed), HORIZONTAL_ALIGNMENT_CENTER, cd.size.x, int(r * 0.17), Color.WHITE)
	var info := race_text if slot >= 0 else ""
	if tel_boost:
		info = "BOOST!"
	elif tel_drift > 0:
		info = "DRIFT %s%s  +NITRO" % ["|".repeat(tel_step), ".".repeat(5 - tel_step)]
	var parts := info.split("   ")
	for i in mini(parts.size(), 2):
		draw_string(font, Vector2(cd.position.x, cd.position.y + r * (0.96 + 0.15 * i)), parts[i], HORIZONTAL_ALIGNMENT_CENTER, cd.size.x, int(r * 0.12), Color("ffcc33"))

	_pedal(Vector2(w * 0.11, h), r, brake > 0.0, true)
	_pedal(Vector2(w * 0.89, h), r, gas > 0.0, false)
	_draw_nitro_button(font)
	_draw_item_button(font)
	_steering_wheel(Vector2(w / 2.0, h - r * 0.2), r * 1.45, steer * deg_to_rad(110))

	draw_string(font, Vector2(0, h - 10), "tilt %+.2f" % steer, HORIZONTAL_ALIGNMENT_CENTER, w, 16, Color(1, 1, 1, 0.35))


func _draw_nitro_button(font: Font) -> void:
	var nb := _nitro_button()
	var c: Vector2 = nb[0]
	var R: float = nb[1]
	var full := tel_nitro >= 15
	draw_circle(c, R, Color("0d1a26") if not btn_nitro else Color("16314a"))
	draw_arc(c, R - R * 0.09, 0, TAU, 64, Color(1, 1, 1, 0.08), R * 0.16, true)
	# Full meter: the ring turns pulsing gold so you know it's fully charged.
	var maxed := tel_nitro >= 100
	var pulse := 0.5 + 0.5 * sin(Time.get_ticks_msec() / 1000.0 * 8.0)
	var ring := Color("ffcc33").lerp(Color("ff7a1a"), pulse) if maxed else Color("3fa9ff")
	if tel_nitro > 0:
		draw_arc(c, R - R * 0.09, -PI / 2.0, -PI / 2.0 + TAU * tel_nitro / 100.0, 64, ring, R * 0.16, true)
	if maxed:
		draw_arc(c, R * 1.1, 0, TAU, 64, Color(1, 0.8, 0.2, 0.3 + 0.4 * pulse), R * 0.07, true)
	draw_string(font, c + Vector2(-R, R * 0.05), "NITRO", HORIZONTAL_ALIGNMENT_CENTER, R * 2.0, int(R * 0.3),
		ring.lightened(0.2) if maxed else (Color("7fd0ff") if full else Color(1, 1, 1, 0.35)))
	draw_string(font, c + Vector2(-R, R * 0.42), "READY" if maxed else "%d%%" % tel_nitro, HORIZONTAL_ALIGNMENT_CENTER, R * 2.0, int(R * 0.2), Color(1, 1, 1, 0.6))


func _draw_item_button(font: Font) -> void:
	var ib := _item_button()
	var c: Vector2 = ib[0]
	var R: float = ib[1]
	var col: Color = ITEM_COLORS.get(tel_item, Color(0.4, 0.4, 0.45))
	draw_circle(c, R, Color("1a1410") if not btn_item else Color("3a2a14"))
	draw_arc(c, R - R * 0.09, 0, TAU, 64, col if tel_item != "" else Color(1, 1, 1, 0.08), R * 0.16, true)
	if tel_item == "":
		draw_string(font, c + Vector2(-R, R * 0.05), "ITEM", HORIZONTAL_ALIGNMENT_CENTER, R * 2.0, int(R * 0.3), Color(1, 1, 1, 0.3))
		draw_string(font, c + Vector2(-R, R * 0.42), "hit a ? crate", HORIZONTAL_ALIGNMENT_CENTER, R * 2.0, int(R * 0.15), Color(1, 1, 1, 0.35))
	else:
		draw_string(font, c + Vector2(-R, R * 0.02), ITEM_NAMES.get(tel_item, tel_item.to_upper()), HORIZONTAL_ALIGNMENT_CENTER, R * 2.0, int(R * 0.22), col.lightened(0.3))
		draw_string(font, c + Vector2(-R, R * 0.42), "TAP TO USE", HORIZONTAL_ALIGNMENT_CENTER, R * 2.0, int(R * 0.15), Color(1, 1, 1, 0.6))
	if tel_shield:
		draw_arc(c, R * 1.12, 0, TAU, 64, Color(0.3, 0.8, 1.0, 0.7), 3.0, true)


## Fake gearbox so the rev counter and gear look alive (6 gears, shift at 7000 rpm).
func _update_gauges(dt: float) -> void:
	shown_speed = lerpf(shown_speed, absf(tel_speed), clampf(dt * 8.0, 0.0, 1.0))
	var gear_top := [0.0, 45.0, 80.0, 115.0, 150.0, 190.0, 300.0]
	var target_rpm := 900.0
	if tel_speed < -1.0:
		gear = "R"
		target_rpm = 900.0 + absf(tel_speed) / 60.0 * 5000.0
	elif absf(tel_speed) < 1.0 and gas == 0.0:
		gear = "N"
		target_rpm = 900.0
	else:
		var gi := 1
		while gi < 6 and shown_speed > gear_top[gi]:
			gi += 1
		gear = str(gi)
		var lo: float = gear_top[gi - 1]
		var hi: float = gear_top[gi]
		target_rpm = 2600.0 + clampf((shown_speed - lo) / (hi - lo), 0.0, 1.0) * 4600.0
		if gi == 1:
			target_rpm = 1200.0 + clampf(shown_speed / hi, 0.0, 1.0) * 6000.0
	if slot < 0:
		target_rpm = 900.0 + gas * 5000.0
	shown_rpm = lerpf(shown_rpm, target_rpm, clampf(dt * 10.0, 0.0, 1.0))


func _gauge(c: Vector2, r: float, value: float, max_v: float, minor: float, major: float, unit: String, fmt: String, label_scale: float, red_from := -1.0) -> void:
	var font := ThemeDB.fallback_font
	# Bezel and face
	draw_circle(c, r * 1.06, Color("2a2d33"))
	draw_circle(c, r * 1.0, Color("c9ccd2"))
	draw_circle(c, r * 0.97, Color("050607"))
	draw_circle(c, r * 0.9, Color("0c0e12"))
	var a0 := deg_to_rad(135.0)
	var sweep := deg_to_rad(270.0)
	if red_from > 0.0:
		var ra := a0 + sweep * red_from / max_v
		draw_arc(c, r * 0.86, ra, a0 + sweep, 24, Color("d62020"), r * 0.06, true)
	var v := 0.0
	while v <= max_v + 0.01:
		var a := a0 + sweep * v / max_v
		var d := Vector2.from_angle(a)
		var is_major := is_equal_approx(fmod(v, major), 0.0)
		var inner := r * (0.76 if is_major else 0.82)
		var col := Color.WHITE if red_from < 0.0 or v < red_from else Color("ff4a4a")
		draw_line(c + d * inner, c + d * r * 0.89, col, r * (0.025 if is_major else 0.012), true)
		if is_major:
			var txt := fmt % roundi(v * label_scale)
			var fs := int(r * 0.14)
			var p := c + d * r * 0.62
			draw_string(font, p + Vector2(-r * 0.2, fs * 0.35), txt, HORIZONTAL_ALIGNMENT_CENTER, r * 0.4, fs, Color.WHITE)
		v += minor
	draw_string(font, c + Vector2(-r * 0.5, r * 0.42), unit, HORIZONTAL_ALIGNMENT_CENTER, r, int(r * 0.11), Color(1, 1, 1, 0.6))
	# Needle with a red glow
	var na := a0 + sweep * clampf(value / max_v, 0.0, 1.04)
	var nd := Vector2.from_angle(na)
	draw_line(c - nd * r * 0.15, c + nd * r * 0.86, Color(1, 0.1, 0.05, 0.25), r * 0.07, true)
	draw_line(c - nd * r * 0.15, c + nd * r * 0.86, Color("ff2a1a"), r * 0.025, true)
	draw_circle(c, r * 0.09, Color("1b1d22"))
	draw_circle(c, r * 0.05, Color("444850"))


## Row of LEDs arcing over the gauges that light up as the revs climb.
func _shift_lights(c: Vector2, r: float) -> void:
	var n := 10
	var lit := clampf((shown_rpm - 4500.0) / 2500.0, 0.0, 1.0) * n
	var flash := shown_rpm > 7000.0 and int(Time.get_ticks_msec() / 80) % 2 == 0
	for side in [-1.0, 1.0]:
		for i in n:
			# from the outside edge (i = 0) in towards the middle
			var t := float(i) / (n - 1)
			var x: float = c.x + side * r * (2.55 - t * 1.55)
			var y: float = c.y - r * (0.95 + 0.25 * sin(t * PI * 0.5))
			var on := i < lit and not flash
			var col := Color("ff2a1a") if on else Color(0.25, 0.05, 0.05)
			if on:
				draw_circle(Vector2(x, y), r * 0.075, Color(1, 0.15, 0.05, 0.25))
			draw_circle(Vector2(x, y), r * 0.04, col)


func _pedal(bottom_center: Vector2, r: float, pressed: bool, is_brake: bool) -> void:
	var font := ThemeDB.fallback_font
	var pw := r * (0.95 if is_brake else 0.6)
	var ph := r * (0.9 if is_brake else 1.35)
	var push := r * 0.08 if pressed else 0.0
	var rect := Rect2(bottom_center.x - pw / 2.0, bottom_center.y - ph - r * 0.35 + push, pw, ph)
	# zone glow
	var zone_w := size.x * PEDAL_ZONE
	var zone := Rect2(0 if is_brake else size.x - zone_w, top_h, zone_w, size.y - top_h)
	var zc := Color(0.9, 0.15, 0.1) if is_brake else Color(0.15, 0.85, 0.3)
	draw_rect(zone, Color(zc.r, zc.g, zc.b, 0.16 if pressed else 0.04))
	# pedal arm and plate
	draw_line(Vector2(rect.get_center().x, rect.position.y), Vector2(rect.get_center().x, top_h + r * 0.4), Color("1a1c20"), r * 0.08)
	var plate := Color("3a3d44") if not pressed else Color("55595f")
	draw_rect(rect, Color("17181b"))
	draw_rect(rect.grow(-r * 0.04), plate)
	var ridges := 6 if is_brake else 9
	for i in ridges:
		var y := rect.position.y + r * 0.1 + i * (rect.size.y - r * 0.2) / (ridges - 1)
		draw_line(Vector2(rect.position.x + r * 0.09, y), Vector2(rect.end.x - r * 0.09, y), Color("222327"), r * 0.035)
	draw_rect(rect.grow(-r * 0.04), zc.lightened(0.2) if pressed else Color(1, 1, 1, 0.12), false, 3.0)
	var label := "BRAKE / REVERSE" if is_brake else "GAS"
	draw_string(font, Vector2(rect.get_center().x - r, bottom_center.y - r * 0.12), label, HORIZONTAL_ALIGNMENT_CENTER, r * 2.0, int(r * 0.16), Color(1, 1, 1, 0.75))


## Three-spoke leather steering wheel, seen from the driver's seat.
func _steering_wheel(c: Vector2, R: float, ang: float) -> void:
	var font := ThemeDB.fallback_font
	var rim := R * 0.13
	draw_arc(c, R, 0, TAU, 96, Color("0e0f11"), rim + 6, true)
	draw_arc(c, R, 0, TAU, 96, Color("1f2024"), rim, true)
	draw_arc(c, R - rim * 0.25, 0, TAU, 96, Color("2c2e33"), rim * 0.3, true)  # leather highlight
	# stitching
	for i in 64:
		var a := TAU * i / 64.0
		draw_line(c + Vector2.from_angle(a) * (R + rim * 0.3), c + Vector2.from_angle(a + 0.03) * (R + rim * 0.3), Color(0.55, 0.1, 0.1, 0.8), 2.0)
	# 12 o'clock marker
	draw_arc(c, R, ang - PI / 2.0 - 0.07, ang - PI / 2.0 + 0.07, 8, Color("e0322a"), rim, true)
	# spokes: left, right, bottom
	for base in [PI, 0.0, PI / 2.0]:
		var d := Vector2.from_angle(base + ang)
		var n := Vector2(-d.y, d.x)
		var hub_w := R * (0.2 if base != PI / 2.0 else 0.12)
		var rim_w := R * (0.11 if base != PI / 2.0 else 0.07)
		var pts := PackedVector2Array([
			c + n * hub_w, c + d * (R - rim * 0.4) + n * rim_w,
			c + d * (R - rim * 0.4) - n * rim_w, c - n * hub_w])
		draw_colored_polygon(pts, Color("232529"))
		draw_line(pts[0], pts[1], Color("5c6068"), 2.0, true)
		draw_line(pts[3], pts[2], Color("5c6068"), 2.0, true)
	# hub with the player's colour ring
	draw_circle(c, R * 0.3, Color("16171a"))
	draw_arc(c, R * 0.3, 0, TAU, 48, car_color if slot >= 0 else Color("8a8f99"), R * 0.025, true)
	draw_circle(c, R * 0.24, Color("1d1f23"))
	var up := Vector2.from_angle(ang - PI / 2.0)
	draw_string(font, c + up * R * 0.12 + Vector2(-R * 0.2, 0), "PR", HORIZONTAL_ALIGNMENT_CENTER, R * 0.4, int(R * 0.12), Color("c9ccd2"))


# ---------------------------------------------------------------- settings

func _load_settings() -> void:
	var cf := ConfigFile.new()
	cf.load(SETTINGS)
	my_id = cf.get_value("c", "id", 0)
	if my_id == 0:
		randomize()
		my_id = 1 + randi() % 2000000000
	invert = cf.get_value("c", "invert", false)
	level = clampi(cf.get_value("c", "sens10", 5), SENS_MIN, SENS_MAX)
	manual_ip = cf.get_value("c", "ip", "")
	my_name = cf.get_value("c", "name", "")
	my_color = cf.get_value("c", "color", -1)
	_save_settings()


func _save_settings() -> void:
	var cf := ConfigFile.new()
	cf.set_value("c", "id", my_id)
	cf.set_value("c", "invert", invert)
	cf.set_value("c", "sens10", level)
	cf.set_value("c", "ip", manual_ip)
	cf.set_value("c", "name", my_name)
	cf.set_value("c", "color", my_color)
	cf.save(SETTINGS)
