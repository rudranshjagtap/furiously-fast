extends Node3D
## Power-ups. Drive through a glowing crate to get one, press ITEM on the phone to use it.
## Players further back get stronger items, so the leader always has something to fear.
##
##   turbo   Turbo Can  - instant speed burst
##   oil     Oil Slick  - thrown onto the road in front of the car ahead of you; it spins out
##   dart    Dart       - fired at the car ahead of you; knocks over the first car it hits
##   shield  Shield     - a bubble that blocks the next hit (10 s)
##   pulse   Shockwave  - every car ahead of you wobbles and slows down
##
## Track pickups: lying on the road at 5 spots per track (you can see which one it is).
## Drive over one to collect it, press ITEM to use it.
##   barrel  Barrel     - thrown in front of the car ahead; explodes and throws the car up
##   banana  Banana     - thrown in front of the car ahead; the car spins and loses control
##   marbles Marbles    - thrown in front of the car ahead; no grip, slides into the next corner
##   tire    Tire       - rolled at the car ahead; the car it hits pulls to one side for 3 s
## Everything you use goes FORWARD, at the car one place ahead of you, so whoever is
## behind always has a way to catch up. (Leading with nobody ahead: it lands on the road ahead.)

const NAMES := {
	"turbo": "Turbo Can", "oil": "Oil Slick", "dart": "Dart",
	"shield": "Shield", "pulse": "Shockwave",
	"barrel": "Barrel", "banana": "Banana", "marbles": "Marbles", "tire": "Tire",
}
const PICKUPS := ["barrel", "banana", "marbles", "tire"]
const PICKUP_SPOTS := [0.1, 0.33, 0.6, 0.68, 0.9]   # 5 spots per track (fraction of the lap)
const PICKUP_RESPAWN := 6.0
const CRATE_ROWS := [0.2, 0.47, 0.76]   # where crates sit, as a fraction of the lap
const CRATE_RESPAWN := 4.0
const PICK_RADIUS := 2.4

## Chance weights for the leader, the middle of the pack, and last place.
const W_FIRST := {"oil": 1.0, "shield": 4.0, "dart": 1.0, "turbo": 4.0, "pulse": 0.0}
const W_MID := {"oil": 1.0, "shield": 1.0, "dart": 3.0, "turbo": 3.0, "pulse": 1.0}
const W_LAST := {"oil": 0.0, "shield": 0.5, "dart": 2.0, "turbo": 4.0, "pulse": 3.0}

var main: Node      # main.gd (karts, track, standings, _play, net)
var track: Node3D
var crates: Array = []      # {node, pos, timer}
var pickups: Array = []     # {node, pos, timer, kind}
var shots: Array = []       # projectiles and hazards: {kind, node, pos, ...}
var rng := RandomNumberGenerator.new()
var _crate_mat: StandardMaterial3D
var _t := 0.0


func setup(m: Node, t: Node3D) -> void:
	main = m
	track = t
	rng.randomize()
	_crate_mat = StandardMaterial3D.new()
	_crate_mat.albedo_color = Color(1, 1, 1, 0.75)
	_crate_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_crate_mat.emission_enabled = true
	_crate_mat.emission = Color("ffcc33")
	_crate_mat.emission_energy_multiplier = 1.2
	var n: int = track.count()
	for f in CRATE_ROWS:
		var i := int(f * n) % n
		for k in 4:
			var lat: float = lerpf(-track.half_w * 0.7, track.half_w * 0.7, k / 3.0)
			var p: Vector3 = track.pts[i] + track.nors[i] * lat + Vector3(0, 1.1, 0)
			crates.append({"node": _make_crate(p), "pos": p, "timer": 0.0})
	# Track pickups, off-centre so you have to aim for them.
	for k in PICKUP_SPOTS.size():
		var i := int(PICKUP_SPOTS[k] * n) % n
		var lat: float = track.half_w * (0.45 if k % 2 == 0 else -0.45)
		var p: Vector3 = track.pts[i] + track.nors[i] * lat + Vector3(0, track.ROAD_Y, 0)
		var pk := {"node": null, "pos": p, "timer": 0.0, "kind": ""}
		_respawn_pickup(pk)
		pickups.append(pk)


func clear_all() -> void:
	for s in shots:
		s.node.queue_free()
	shots.clear()
	for c in crates:
		c.timer = 0.0
		c.node.visible = true
	for pk in pickups:
		if pk.node == null:
			_respawn_pickup(pk)


func _make_crate(p: Vector3) -> Node3D:
	var root := Node3D.new()
	root.position = p
	var box := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE * 1.4
	box.mesh = bm
	box.material_override = _crate_mat
	box.rotation = Vector3(0.6, 0, 0.6)
	root.add_child(box)
	var q := Label3D.new()
	q.text = "?"
	q.font_size = 96
	q.pixel_size = 0.012
	q.outline_size = 16
	q.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	q.modulate = Color("1a1205")
	q.outline_modulate = Color("ffcc33")
	q.no_depth_test = false
	root.add_child(q)
	add_child(root)
	return root


func _glow_mat(c: Color, energy := 2.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.emission_enabled = true
	m.emission = c
	m.emission_energy_multiplier = energy
	return m


## Picks an item for a kart in place `rank` (0 = leader) out of `count` racers.
func roll(rank: int, count: int) -> String:
	var p := 0.5 if count <= 1 else float(rank) / float(count - 1)
	var w := {}
	for key in W_FIRST:
		var a: float = W_FIRST[key] if p < 0.5 else W_MID[key]
		var b: float = W_MID[key] if p < 0.5 else W_LAST[key]
		w[key] = lerpf(a, b, p * 2.0 if p < 0.5 else (p - 0.5) * 2.0)
	var total := 0.0
	for key in w:
		total += w[key]
	var r := rng.randf() * total
	for key in w:
		r -= w[key]
		if r <= 0.0:
			return key
	return "turbo"


func update(delta: float, karts: Array) -> void:
	_t += delta
	# crates: spin, respawn, pick up
	for c in crates:
		if c.timer > 0.0:
			c.timer -= delta
			if c.timer <= 0.0:
				c.node.visible = true
			continue
		c.node.rotation.y = _t * 1.6
		c.node.position.y = c.pos.y + sin(_t * 3.0 + c.pos.x) * 0.15
		for k in karts:
			if Vector2(k.position.x - c.pos.x, k.position.z - c.pos.z).length() < PICK_RADIUS:
				c.timer = CRATE_RESPAWN
				c.node.visible = false
				if k.item == "" and not k.finished:
					var order: Array = main.standings().filter(func(x): return not x.finished)
					k.item = roll(maxi(order.find(k), 0), order.size())
					main.net.buzz(k.id, 60)
					main._play("spark")
				break
	# track pickups
	for pk in pickups:
		if pk.node == null:
			pk.timer -= delta
			if pk.timer <= 0.0:
				_respawn_pickup(pk)
			continue
		pk.node.rotation.y = _t * 1.2
		for k in karts:
			if k.item == "" and not k.finished and _flat_dist(k.position, pk.pos) < PICK_RADIUS:
				k.item = pk.kind
				pk.node.queue_free()
				pk.node = null
				pk.timer = PICKUP_RESPAWN
				main.net.buzz(k.id, 60)
				main._play("spark")
				break
	# projectiles and hazards
	for s in shots.duplicate():
		if s.has("dur") and s.flight < s.dur:
			# Still in the air: a lob from the thrower to the landing spot.
			s.flight = minf(s.flight + delta, s.dur)
			var f: float = s.flight / s.dur
			s.node.position = s.from.lerp(s.pos, f) + Vector3(0, track.ROAD_Y + sin(f * PI) * (3.0 + s.dur * 4.0), 0)
			s.node.rotation.y += delta * 8.0
			continue
		s.life -= delta
		var done: bool = s.life <= 0.0
		match s.kind:
			"oil":
				s.node.rotation.y += delta * 0.3
				for k in karts:
					if (k != s.owner or s.age > 1.0) and _flat_dist(k.position, s.pos) < 2.0:
						_hit(k, 1.3, s.owner)
						done = true
						break
				s.age += delta
			"dart":
				s.pos += s.dir * 62.0 * delta
				s.node.position = s.pos
				var loc: Dictionary = track.locate(s.pos)
				if absf(loc.lateral) > track.wall_limit() + 0.5:
					done = true
				for k in karts:
					if k != s.owner and _flat_dist(k.position, s.pos) < 2.2:
						_hit(k, 1.4, s.owner)
						done = true
						break
			"banana", "barrel", "marbles":
				s.age += delta
				var r: float = 3.2 if s.kind == "marbles" else 1.8
				for k in karts:
					if (k != s.owner or s.age > 1.0) and _flat_dist(k.position, s.pos) < r:
						if k.hazard(s.kind):
							main.net.buzz(k.id, 500 if s.kind == "barrel" else 300)
						if s.kind == "barrel":
							_boom(s.pos)
						done = true
						break
			"tire":
				s.pos += s.dir * 40.0 * delta
				s.node.position = s.pos + Vector3(0, track.ROAD_Y, 0)
				s.node.look_at(s.node.position + s.dir, Vector3.UP)
				s.node.get_child(0).rotate_x(-40.0 / 0.75 * delta)
				var tloc: Dictionary = track.locate(s.pos)
				if absf(tloc.lateral) > track.wall_limit():
					# bounce off the barrier back towards the road
					var nor: Vector3 = track.nors[tloc.idx] * signf(tloc.lateral)
					s.dir = s.dir - 2.0 * s.dir.dot(nor) * nor
					s.pos -= nor * 0.5
				for k in karts:
					if k != s.owner and _flat_dist(k.position, s.pos) < 2.2:
						if k.hazard("tire"):
							main.net.buzz(k.id, 300)
						done = true
						break
		if done:
			s.node.queue_free()
			shots.erase(s)


func _flat_dist(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


func _hit(k, sec: float, by) -> void:
	if k.spin_out(sec):
		main.net.buzz(k.id, 350)
	else:
		main.net.buzz(k.id, 80)  # shield popped


## Uses the kart's item. Called when the player presses ITEM.
func use(k) -> void:
	var it: String = k.item
	if it == "" or k.frozen or k.spin_time > 0.0:
		return
	k.item = ""
	var fwd: Vector3 = -k.global_transform.basis.z
	fwd.y = 0
	fwd = fwd.normalized()
	match it:
		"turbo":
			k.start_boost(1.6)
		"shield":
			k.shield_time = 10.0
			main._play("spark")
		"oil":
			var node := MeshInstance3D.new()
			var cm := CylinderMesh.new()
			cm.top_radius = 1.9
			cm.bottom_radius = 1.9
			cm.height = 0.04
			node.mesh = cm
			var m := StandardMaterial3D.new()
			m.albedo_color = Color("141018")
			m.metallic = 0.6
			m.roughness = 0.08
			node.material_override = m
			node.scale = Vector3(1.0, 1.0, 0.75)
			add_child(node)
			_throw(k, "oil", node)
		"dart":
			fwd = _aim(k, fwd)
			var node := MeshInstance3D.new()
			var bm := CylinderMesh.new()
			bm.top_radius = 0.0
			bm.bottom_radius = 0.35
			bm.height = 1.8
			node.mesh = bm
			node.material_override = _glow_mat(Color("ff7a1a"))
			var p: Vector3 = k.position + fwd * 3.2 + Vector3(0, 0.7, 0)
			node.position = p
			add_child(node)
			node.look_at(p + fwd, Vector3.UP)
			node.rotate_object_local(Vector3.RIGHT, -PI / 2.0)
			shots.append({"kind": "dart", "node": node, "pos": p, "dir": fwd, "owner": k, "life": 2.5})
			main._play("boost")
		"banana", "barrel", "marbles":
			var node := _pickup_model(it)
			add_child(node)
			_throw(k, it, node)
		"tire":
			fwd = _aim(k, fwd)
			var node := _pickup_model("tire")
			var p: Vector3 = k.position + fwd * 3.5
			node.position = p + Vector3(0, track.ROAD_Y, 0)
			add_child(node)
			node.look_at(node.position + fwd, Vector3.UP)
			shots.append({"kind": "tire", "node": node, "pos": p, "dir": fwd, "owner": k, "life": 5.0})
			main._play("boost")
		"pulse":
			var order: Array = main.standings().filter(func(x): return not x.finished)
			var r: int = order.find(k)
			for j in r:
				_hit(order[j], 0.9, k)
			_ring(k.position)
			main._play("finish")


func _ring(at: Vector3) -> void:
	var ring := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 2.5
	tm.outer_radius = 3.2
	ring.mesh = tm
	var m := _glow_mat(Color("6ad1ff"), 3.0)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring.material_override = m
	ring.position = at + Vector3(0, 0.6, 0)
	add_child(ring)
	var tw := create_tween()
	tw.set_parallel(true)
	tw.tween_property(ring, "scale", Vector3.ONE * 14.0, 0.7)
	tw.tween_property(m, "albedo_color:a", 0.0, 0.7)
	tw.chain().tween_callback(ring.queue_free)


func _respawn_pickup(pk: Dictionary) -> void:
	pk.kind = PICKUPS[rng.randi() % PICKUPS.size()]
	pk.node = _pickup_model(pk.kind)
	pk.node.position = pk.pos
	add_child(pk.node)


func _boom(at: Vector3) -> void:
	var ball := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 1.0
	sm.height = 2.0
	ball.mesh = sm
	var m := _glow_mat(Color("ff7a1a"), 4.0)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ball.material_override = m
	ball.position = at + Vector3(0, 1.0, 0)
	add_child(ball)
	var tw := create_tween()
	tw.set_parallel(true)
	tw.tween_property(ball, "scale", Vector3.ONE * 6.0, 0.45)
	tw.tween_property(m, "albedo_color:a", 0.0, 0.45)
	tw.chain().tween_callback(ball.queue_free)
	main._play("bump")


## Simple models for the track pickups (also used once they are dropped).
func _pickup_model(kind: String) -> Node3D:
	var root := Node3D.new()
	match kind:
		"barrel":
			var body := MeshInstance3D.new()
			var cm := CylinderMesh.new()
			cm.top_radius = 0.6
			cm.bottom_radius = 0.6
			cm.height = 1.4
			body.mesh = cm
			body.material_override = _glow_mat(Color("d62f1f"), 0.4)
			body.position.y = 0.7
			root.add_child(body)
			for y in [0.25, 1.15]:
				var band := MeshInstance3D.new()
				var bm := CylinderMesh.new()
				bm.top_radius = 0.63
				bm.bottom_radius = 0.63
				bm.height = 0.12
				band.mesh = bm
				band.material_override = _glow_mat(Color("ffd21a"), 0.6)
				band.position.y = y
				root.add_child(band)
		"banana":
			for i in 3:
				var seg := MeshInstance3D.new()
				var cm := CapsuleMesh.new()
				cm.radius = 0.18
				cm.height = 1.0
				seg.mesh = cm
				seg.material_override = _glow_mat(Color("ffe135"), 0.5)
				seg.position = Vector3((i - 1) * 0.35, 0.2, absf(i - 1) * -0.15)
				seg.rotation = Vector3(PI / 2.0, (i - 1) * 0.5, 0)
				root.add_child(seg)
		"marbles":
			var cols := [Color("e53935"), Color("1e88e5"), Color("43a047"), Color("fdd835"), Color("ffffff"), Color("8e24aa")]
			for i in 14:
				var ball := MeshInstance3D.new()
				var sm := SphereMesh.new()
				sm.radius = 0.18
				sm.height = 0.36
				ball.mesh = sm
				var m := _glow_mat(cols[i % cols.size()], 0.5)
				m.metallic = 0.4
				m.roughness = 0.1
				ball.material_override = m
				var a := i * 2.4
				var r := 0.4 + (i % 5) * 0.45
				ball.position = Vector3(cos(a) * r, 0.18, sin(a) * r)
				root.add_child(ball)
		"tire":
			var t := MeshInstance3D.new()
			var tm := TorusMesh.new()
			tm.inner_radius = 0.35
			tm.outer_radius = 0.75
			t.mesh = tm
			var m := StandardMaterial3D.new()
			m.albedo_color = Color("1b1b1d")
			m.roughness = 0.9
			t.material_override = m
			t.rotation.z = PI / 2.0
			t.position.y = 0.75
			root.add_child(t)
	# A soft glow ring under every pickup so it is easy to spot.
	var ring := MeshInstance3D.new()
	var rm := CylinderMesh.new()
	rm.top_radius = 1.6
	rm.bottom_radius = 1.6
	rm.height = 0.02
	ring.mesh = rm
	var gm := _glow_mat(Color(1.0, 0.85, 0.3, 0.55), 1.5)
	gm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring.material_override = gm
	ring.position.y = 0.03
	root.add_child(ring)
	return root


## The car one place ahead of k (not finished), or null when k is leading.
func _car_ahead(k):
	var order: Array = main.standings().filter(func(x): return not x.finished)
	var r: int = order.find(k)
	return order[r - 1] if r > 0 else null


## Direction to fire at the car ahead, if it is in front of us and not too far; else straight on.
func _aim(k, fwd: Vector3) -> Vector3:
	var t = _car_ahead(k)
	if t == null:
		return fwd
	var to: Vector3 = t.position - k.position
	to.y = 0
	if to.length() > 110.0 or to.normalized().dot(fwd) < 0.4:
		return fwd
	return to.normalized()


## Lobs a hazard forward so it lands on the road just in front of the car ahead
## (where that car will be when it lands). Leading: lands about 45 m ahead of you.
func _throw(k, kind: String, node: Node3D) -> void:
	var n: int = track.count()
	var from: Vector3 = k.position + Vector3(0, 1.2, 0)
	var t = _car_ahead(k)
	if t != null and t.position.distance_to(k.position) > 140.0:
		t = null
	var base: Dictionary = track.locate(t.position if t != null else k.position)
	var lat: float = clampf(base.lateral, -track.half_w * 0.8, track.half_w * 0.8)
	var ahead_m := 45.0 if t == null else 12.0
	var p: Vector3 = k.position
	var dur := 0.6
	for _round in 3:
		# Where will the target be when the throw lands? Walk that far along the road.
		var want: float = ahead_m + (maxf(t.speed, 0.0) * dur if t != null else 0.0)
		var i: int = int(base.idx)
		var walked := 0.0
		while walked < want:
			var j := (i + 1) % n
			walked += track.pts[i].distance_to(track.pts[j])
			i = j
		p = track.pts[i] + track.nors[i] * lat
		dur = clampf(from.distance_to(p) / 60.0, 0.4, 1.5)
	node.position = from
	shots.append({"kind": kind, "node": node, "pos": p, "from": from, "flight": 0.0, "dur": dur,
		"owner": k, "life": 30.0, "age": 0.0})
	main._play("boost")
