extends Node
## Tiny web server so friends can download the controller app by scanning the QR code.
## Serves a page at http://<this PC>:8080/ and the APK at /PhoneRacer.apk.

const PORT := 8080
const APK_NAMES := ["PhoneRacerController.apk", "PhoneRacer.apk"]

var server := TCPServer.new()
var listening := false
var apk_path := ""
var _clients: Array = []  # {peer, buf, out, sent, file}


func _ready() -> void:
	listening = server.listen(PORT, "*") == OK
	if not listening:
		push_warning("App download server could not use port %d" % PORT)
	apk_path = find_apk()


## Looks next to the game .exe, then in ../Build (where the Controller project exports to).
func find_apk() -> String:
	var dirs := [
		OS.get_executable_path().get_base_dir(),
		ProjectSettings.globalize_path("res://").path_join("../Build"),
		OS.get_executable_path().get_base_dir().path_join("../Build"),
	]
	for d in dirs:
		for n in APK_NAMES:
			var p: String = d.path_join(n).simplify_path()
			if FileAccess.file_exists(p):
				return p
	return ""


var ip_choice := 0  # Q in the lobby cycles through the PC's addresses


func addresses() -> PackedStringArray:
	return load("res://net_server.gd").lan_addresses()


func url() -> String:
	var ips := addresses()
	if ips.is_empty():
		return ""
	return "http://%s:%d/" % [ips[ip_choice % ips.size()], PORT]


func _process(_delta: float) -> void:
	if not listening:
		return
	while server.is_connection_available():
		_clients.append({"peer": server.take_connection(), "buf": "", "out": PackedByteArray(), "sent": 0, "file": null, "left": 0})
	for c in _clients.duplicate():
		var peer: StreamPeerTCP = c.peer
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_close(c)
			continue
		if c.out.is_empty() and c.file == null:
			var n := peer.get_available_bytes()
			if n > 0:
				c.buf += peer.get_utf8_string(n)
			if c.buf.contains("\r\n\r\n"):
				_respond(c, c.buf.get_slice(" ", 1))
			elif c.buf.length() > 8192:
				_close(c)
			continue
		_pump(c)


func _respond(c: Dictionary, path: String) -> void:
	if apk_path == "" or not FileAccess.file_exists(apk_path):
		apk_path = find_apk()  # exported while the game was running
	if path.begins_with("/PhoneRacer.apk") and apk_path != "":
		var f := FileAccess.open(apk_path, FileAccess.READ)
		if f:
			var head := "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.android.package-archive\r\n" + \
				"Content-Disposition: attachment; filename=\"PhoneRacer.apk\"\r\n" + \
				"Content-Length: %d\r\nConnection: close\r\n\r\n" % f.get_length()
			c.out = head.to_utf8_buffer()
			c.file = f
			c.left = f.get_length()
			return
	var body := _page().to_utf8_buffer()
	var h := "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % body.size()
	c.out = h.to_utf8_buffer() + body


func _pump(c: Dictionary) -> void:
	var peer: StreamPeerTCP = c.peer
	for i in 16:  # up to ~1 MB per frame per phone
		if c.sent >= c.out.size():
			if c.file != null and c.left > 0:
				c.out = c.file.get_buffer(mini(65536, c.left))
				c.left -= c.out.size()
				c.sent = 0
			else:
				_close(c)
				return
		var res: Array = peer.put_partial_data(c.out.slice(c.sent))
		if res[0] != OK:
			_close(c)
			return
		c.sent += int(res[1])
		if int(res[1]) == 0:
			return  # socket busy, try next frame


func _close(c: Dictionary) -> void:
	c.peer.disconnect_from_host()
	_clients.erase(c)


func _page() -> String:
	var ready := apk_path != ""
	var button := "<a class=b href=\"/PhoneRacer.apk\">Download the controller app</a>" if ready else \
		"<p class=w>The app file isn't on the PC yet. Ask the host to export it (PhoneRacer\\Build\\PhoneRacerController.apk).</p>"
	return """<!doctype html><html><head><meta name=viewport content="width=device-width,initial-scale=1">
<title>Phone Racer</title><style>
body{font-family:sans-serif;background:#12161c;color:#eee;padding:24px;line-height:1.5}
h1{color:#ffcc33}.b{display:block;background:#2e9d4a;color:#fff;text-align:center;padding:18px;border-radius:12px;
font-size:22px;text-decoration:none;margin:24px 0}.w{color:#ff8a8a}li{margin:8px 0}</style></head><body>
<h1>Phone Racer</h1>%s
<ol><li>Tap the button and open the downloaded file.</li>
<li>If Android asks, allow installing apps from your browser, then tap Install.</li>
<li>Open <b>Phone Racer</b>. It finds the game by itself. Stay on this Wi-Fi.</li>
<li>Hold the phone sideways like a steering wheel and tilt to steer.</li></ol>
<p>Already installed? Just open the app.</p></body></html>""" % button
