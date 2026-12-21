extends Node
## Listens on one UDP port for phone controllers.
## Phone -> PC:  "FIND"  (broadcast, to discover the PC)
##               "IN|id|seq|steer|gas|brake|name|colour"  (about 60 times a second;
##               colour = wanted colour number 0-7, or -1 for "any")
## PC -> phone:  "HOST|pc name"  (answer to FIND)
##               "ACK|slot|colour hex|taken colours|status text"  (4 times a second: connected + race info)
##               "TEL|km/h|boost 0/1|drift 0/1/2"  (20 times a second, for the phone's dashboard)
##               "BUZZ|ms"  (vibrate the phone, e.g. on a bump)
##               "FULL"  (no free slot)

signal player_joined(id: int, slot: int, player_name: String)
signal track_picked(id: int, index: int)  # a phone chose a track in the lobby
signal player_left(id: int)

const PORT := 4242
const MAX_PLAYERS := 8
const TIMEOUT_MS := 3000
const COLORS := [
	Color("e53935"), Color("1e88e5"), Color("43a047"), Color("fdd835"),
	Color("8e24aa"), Color("fb8c00"), Color("00acc1"), Color("f06292"),
]

var udp := PacketPeerUDP.new()
var bound_ok := false
## id -> {ip, port, slot, name, seq, last_ms, steer, gas, brake, count, rate}
var players := {}
var _ack_timer := 0.0
## id -> short text shown on that phone (lap, position...). Set by main.gd.
var status_text := {}
var _rate_timer := 0.0


func _ready() -> void:
	var err := udp.bind(PORT, "*")
	bound_ok = err == OK
	if not bound_ok:
		push_error("Could not open UDP port %d (error %d). Is another copy running?" % [PORT, err])
	else:
		print("Phone Racer listening on UDP ", PORT)


func _physics_process(delta: float) -> void:
	if not bound_ok:
		return
	var now := Time.get_ticks_msec()
	while udp.get_available_packet_count() > 0:
		var pkt := udp.get_packet()
		var ip := udp.get_packet_ip()
		var port := udp.get_packet_port()
		_handle(pkt.get_string_from_utf8(), ip, port, now)

	for id in players.keys():
		if now - players[id].last_ms > TIMEOUT_MS:
			print("Player left: ", players[id].name)
			players.erase(id)
			player_left.emit(id)

	_ack_timer -= delta
	if _ack_timer <= 0.0:
		_ack_timer = 0.25
		for id in players:
			_ack(id)

	_rate_timer += delta
	if _rate_timer >= 1.0:
		for p in players.values():
			p.rate = int(p.count / _rate_timer)
			p.count = 0
		_rate_timer = 0.0


func _handle(msg: String, ip: String, port: int, now: int) -> void:
	var parts := msg.split("|")
	match parts[0]:
		"FIND":
			_send(ip, port, "HOST|" + _pc_name())
		"PICK":
			if parts.size() >= 3 and players.has(parts[1].to_int()):
				track_picked.emit(parts[1].to_int(), parts[2].to_int())
		"IN":
			if parts.size() < 7:
				return
			var id := parts[1].to_int()
			var seq := parts[2].to_int()
			if not players.has(id):
				var slot := _free_slot()
				if slot < 0:
					_send(ip, port, "FULL")
					return
				players[id] = {
					"ip": ip, "port": port, "slot": slot, "name": parts[6].left(16), "color": _free_color(slot),
					"seq": seq, "last_ms": now, "steer": 0.0, "gas": 0.0, "brake": 0.0,
					"count": 0, "rate": 0, "buttons": 0,
				}
				print("Player joined: ", parts[6], " from ", ip)
				player_joined.emit(id, slot, players[id].name)
				_ack(id)
			else:
				# Drop packets that arrive late or twice (sequence wraps at 65536).
				var diff: int = (seq - int(players[id].seq)) & 0xFFFF
				if diff == 0 or diff > 32768:
					return
			var p: Dictionary = players[id]
			p.seq = seq
			p.last_ms = now
			p.ip = ip
			p.port = port
			p.steer = clampf(parts[3].to_float(), -1.0, 1.0)
			p.gas = clampf(parts[4].to_float(), 0.0, 1.0)
			p.brake = clampf(parts[5].to_float(), 0.0, 1.0)
			p.count += 1
			p.name = parts[6].strip_edges().left(16)
			if p.name == "":
				p.name = "Player %d" % (p.slot + 1)
			# Buttons bitmask: 1 = NITRO, 2 = ITEM (sent by app versions with those buttons).
			p.buttons = parts[8].to_int() if parts.size() >= 9 else 0
			# Colour wish from the phone's garage screen: granted if nobody else has it.
			if parts.size() >= 8:
				var want := parts[7].to_int()
				if want >= 0 and want < COLORS.size() and want != p.color and not _color_taken(want, id):
					p.color = want


func _ack(id: int) -> void:
	var p: Dictionary = players[id]
	var taken := PackedStringArray()
	for other_id in players:
		if other_id != id:
			taken.append(str(players[other_id].color))
	_send(p.ip, p.port, "ACK|%d|%s|%s|%s" % [p.slot, COLORS[p.color].to_html(false), ",".join(taken), status_text.get(id, "")])


func send_to(id: int, text: String) -> void:
	if players.has(id):
		_send(players[id].ip, players[id].port, text)


func buzz(id: int, ms: int) -> void:
	if players.has(id):
		_send(players[id].ip, players[id].port, "BUZZ|%d" % ms)


func _color_taken(c: int, except_id: int) -> bool:
	for other_id in players:
		if other_id != except_id and players[other_id].color == c:
			return true
	return false


func _free_color(prefer: int) -> int:
	if not _color_taken(prefer, -999):
		return prefer
	for c in COLORS.size():
		if not _color_taken(c, -999):
			return c
	return prefer


func _free_slot() -> int:
	var used := []
	for p in players.values():
		used.append(p.slot)
	for i in MAX_PLAYERS:
		if not used.has(i):
			return i
	return -1


func _send(ip: String, port: int, text: String) -> void:
	udp.set_dest_address(ip, port)
	udp.put_packet(text.to_utf8_buffer())


func _pc_name() -> String:
	var n := OS.get_environment("COMPUTERNAME")
	if n == "":
		n = OS.get_environment("HOSTNAME")
	return n if n != "" else "PC"


## Private LAN IPv4 addresses of this PC, for showing on screen.
const _VIRTUAL := ["vethernet", "virtualbox", "vmware", "hyper-v", "wsl", "docker", "loopback", "bluetooth",
	"tailscale", "zerotier", "hamachi", "radmin", "npcap", "tap-", "tun", "vpn", "wireguard", "openvpn", "virtual"]


static func _is_private(a: String) -> bool:
	if a.begins_with("192.168.") or a.begins_with("10."):
		return true
	var p := a.split(".")
	return a.begins_with("172.") and p.size() == 4 and int(p[1]) >= 16 and int(p[1]) <= 31


## Private IPv4 addresses, best guess first: Wi-Fi, then Ethernet, then the rest.
## Virtual adapters (WSL, Hyper-V, VirtualBox, VPNs) go last, since phones can't reach them.
static func lan_addresses() -> PackedStringArray:
	var scored: Array = []
	for iface in IP.get_local_interfaces():
		var label := (str(iface.get("friendly", "")) + " " + str(iface.get("name", ""))).to_lower()
		var score := 2
		if "wi-fi" in label or "wifi" in label or "wlan" in label or "wireless" in label or label.strip_edges().begins_with("wl"):
			score = 0
		elif "ethernet" in label or label.strip_edges().begins_with("en") or label.strip_edges().begins_with("eth"):
			score = 1
		for v in _VIRTUAL:
			if v in label:
				score = 9
		if "vethernet" in label:
			score = 9
		for a in iface.get("addresses", []):
			var ip := str(a)
			if _is_private(ip):
				# Phone hotspots and home routers are almost always 192.168.x / 10.x.
				scored.append([score * 10 + (0 if ip.begins_with("192.168.") else 1), ip])
	scored.sort_custom(func(x, y): return x[0] < y[0])
	var out := PackedStringArray()
	for e in scored:
		if not out.has(e[1]):
			out.append(e[1])
	if out.is_empty():
		for a in IP.get_local_addresses():
			if _is_private(a):
				out.append(a)
	return out
