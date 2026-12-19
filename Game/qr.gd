extends RefCounted
## Minimal QR code maker (byte mode, error correction level M, versions 1-6, up to 106
## bytes): enough for a short web address. Follows the QR spec (ISO 18004), using the
## same steps as Project Nayuki's public-domain reference encoder.

const ECC_PER_BLOCK := [10, 16, 26, 18, 24, 16]
const NUM_BLOCKS := [1, 1, 1, 2, 2, 4]
const RAW_CODEWORDS := [26, 44, 70, 100, 134, 172]
const ALIGN := [[], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34]]
const FORMAT_M := 0

var size := 0
var modules := []    # [y][x] bool, true = dark
var is_func := []


## Returns a Image (black on white, with the 4-module quiet zone), scale px per module.
static func make_image(text: String, scale := 6) -> Image:
	var q = load("res://qr.gd").new()
	if not q.encode(text.to_utf8_buffer()):
		return null
	var border := 4
	var n: int = q.size + border * 2
	var img := Image.create(n * scale, n * scale, false, Image.FORMAT_RGB8)
	img.fill(Color.WHITE)
	for y in q.size:
		for x in q.size:
			if q.modules[y][x]:
				img.fill_rect(Rect2i((x + border) * scale, (y + border) * scale, scale, scale), Color.BLACK)
	return img


func encode(data: PackedByteArray) -> bool:
	var ver := 0
	for v in range(1, 7):
		var cap: int = RAW_CODEWORDS[v - 1] - ECC_PER_BLOCK[v - 1] * NUM_BLOCKS[v - 1]
		if 4 + 8 + data.size() * 8 <= cap * 8:
			ver = v
			break
	if ver == 0:
		return false
	var cap_bytes: int = RAW_CODEWORDS[ver - 1] - ECC_PER_BLOCK[ver - 1] * NUM_BLOCKS[ver - 1]
	# Bit stream: mode 0100, 8-bit length, the bytes, terminator, padding.
	var bits: Array[int] = []
	_append(bits, 4, 4)
	_append(bits, data.size(), 8)
	for b in data:
		_append(bits, b, 8)
	for i in mini(4, cap_bytes * 8 - bits.size()):
		bits.append(0)
	while bits.size() % 8 != 0:
		bits.append(0)
	var codewords: Array[int] = []
	for i in range(0, bits.size(), 8):
		var v := 0
		for j in 8:
			v = (v << 1) | bits[i + j]
		codewords.append(v)
	var pad := 0xEC
	while codewords.size() < cap_bytes:
		codewords.append(pad)
		pad = 0x11 if pad == 0xEC else 0xEC

	size = ver * 4 + 17
	modules = []
	is_func = []
	for y in size:
		var row := []
		var frow := []
		row.resize(size)
		frow.resize(size)
		row.fill(false)
		frow.fill(false)
		modules.append(row)
		is_func.append(frow)
	_draw_function_patterns(ver)
	_draw_codewords(_add_ecc_and_interleave(codewords, ver))

	var best := 0
	var best_penalty := 1 << 30
	for m in 8:
		_apply_mask(m)
		_draw_format(m)
		var p := _penalty()
		if p < best_penalty:
			best_penalty = p
			best = m
		_apply_mask(m)  # undo (XOR)
	_apply_mask(best)
	_draw_format(best)
	return true


func _append(bits: Array[int], val: int, n: int) -> void:
	for i in range(n - 1, -1, -1):
		bits.append((val >> i) & 1)


func _set_func(x: int, y: int, dark: bool) -> void:
	modules[y][x] = dark
	is_func[y][x] = true


func _draw_function_patterns(ver: int) -> void:
	for i in size:
		_set_func(6, i, i % 2 == 0)
		_set_func(i, 6, i % 2 == 0)
	for c in [Vector2i(3, 3), Vector2i(size - 4, 3), Vector2i(3, size - 4)]:
		for dy in range(-4, 5):
			for dx in range(-4, 5):
				var xx: int = c.x + dx
				var yy: int = c.y + dy
				if xx >= 0 and xx < size and yy >= 0 and yy < size:
					var dist := maxi(absi(dx), absi(dy))
					_set_func(xx, yy, dist != 2 and dist != 4)
	var al: Array = ALIGN[ver - 1]
	var last := al.size() - 1
	for i in al.size():
		for j in al.size():
			if (i == 0 and j == 0) or (i == 0 and j == last) or (i == last and j == 0):
				continue
			for dy in range(-2, 3):
				for dx in range(-2, 3):
					_set_func(al[i] + dx, al[j] + dy, maxi(absi(dx), absi(dy)) != 1)
	_draw_format(0)  # reserve the format areas


func _draw_format(mask: int) -> void:
	var data := (FORMAT_M << 3) | mask
	var rem := data
	for i in 10:
		rem = (rem << 1) ^ ((rem >> 9) * 0x537)
	var bits := ((data << 10) | rem) ^ 0x5412
	for i in range(0, 6):
		_set_func(8, i, (bits >> i) & 1 == 1)
	_set_func(8, 7, (bits >> 6) & 1 == 1)
	_set_func(8, 8, (bits >> 7) & 1 == 1)
	_set_func(7, 8, (bits >> 8) & 1 == 1)
	for i in range(9, 15):
		_set_func(14 - i, 8, (bits >> i) & 1 == 1)
	for i in range(0, 8):
		_set_func(size - 1 - i, 8, (bits >> i) & 1 == 1)
	for i in range(8, 15):
		_set_func(8, size - 15 + i, (bits >> i) & 1 == 1)
	_set_func(8, size - 8, true)


func _add_ecc_and_interleave(data: Array[int], ver: int) -> Array[int]:
	var nblocks: int = NUM_BLOCKS[ver - 1]
	var ecc_len: int = ECC_PER_BLOCK[ver - 1]
	var raw: int = RAW_CODEWORDS[ver - 1]
	var num_short := nblocks - raw % nblocks
	var short_len := raw / nblocks
	var div := _rs_divisor(ecc_len)
	var blocks := []
	var k := 0
	for i in nblocks:
		var n := short_len - ecc_len + (0 if i < num_short else 1)
		var dat: Array[int] = data.slice(k, k + n)
		k += n
		var ecc := _rs_remainder(dat, div)
		if i < num_short:
			dat.append(0)
		blocks.append(dat + ecc)
	var out: Array[int] = []
	for i in blocks[0].size():
		for j in blocks.size():
			if i != short_len - ecc_len or j >= num_short:
				out.append(blocks[j][i])
	return out


func _gf_mul(x: int, y: int) -> int:
	var z := 0
	for i in range(7, -1, -1):
		z = (z << 1) ^ ((z >> 7) * 0x11D)
		z ^= ((y >> i) & 1) * x
	return z


func _rs_divisor(degree: int) -> Array[int]:
	var r: Array[int] = []
	r.resize(degree)
	r.fill(0)
	r[degree - 1] = 1
	var root := 1
	for i in degree:
		for j in r.size():
			r[j] = _gf_mul(r[j], root)
			if j + 1 < r.size():
				r[j] ^= r[j + 1]
		root = _gf_mul(root, 0x02)
	return r


func _rs_remainder(data: Array[int], div: Array[int]) -> Array[int]:
	var r: Array[int] = []
	r.resize(div.size())
	r.fill(0)
	for b in data:
		var factor: int = b ^ r[0]
		r.remove_at(0)
		r.append(0)
		for i in div.size():
			r[i] ^= _gf_mul(div[i], factor)
	return r


func _draw_codewords(data: Array[int]) -> void:
	var i := 0
	var right := size - 1
	while right >= 1:
		if right == 6:
			right = 5
		for vert in size:
			for j in 2:
				var x := right - j
				var upward := ((right + 1) & 2) == 0
				var y := (size - 1 - vert) if upward else vert
				if not is_func[y][x] and i < data.size() * 8:
					modules[y][x] = ((data[i >> 3] >> (7 - (i & 7))) & 1) == 1
					i += 1
		right -= 2


func _apply_mask(m: int) -> void:
	for y in size:
		for x in size:
			if is_func[y][x]:
				continue
			var inv := false
			match m:
				0: inv = (x + y) % 2 == 0
				1: inv = y % 2 == 0
				2: inv = x % 3 == 0
				3: inv = (x + y) % 3 == 0
				4: inv = (x / 3 + y / 2) % 2 == 0
				5: inv = x * y % 2 + x * y % 3 == 0
				6: inv = (x * y % 2 + x * y % 3) % 2 == 0
				7: inv = ((x + y) % 2 + x * y % 3) % 2 == 0
			if inv:
				modules[y][x] = not modules[y][x]


## Simplified penalty (runs of 5+, 2x2 blocks, dark/light balance) to pick a clean mask.
func _penalty() -> int:
	var p := 0
	for horiz in [true, false]:
		for a in size:
			var run := 0
			var last := false
			for b in size:
				var c: bool = modules[a][b] if horiz else modules[b][a]
				if b > 0 and c == last:
					run += 1
					if run == 5:
						p += 3
					elif run > 5:
						p += 1
				else:
					run = 1
				last = c
	var dark := 0
	for y in size:
		for x in size:
			if modules[y][x]:
				dark += 1
			if x < size - 1 and y < size - 1:
				var c: bool = modules[y][x]
				if c == modules[y][x + 1] and c == modules[y + 1][x] and c == modules[y + 1][x + 1]:
					p += 3
	var total := size * size
	p += (absi(dark * 20 - total * 10) + total - 1) / total * 10
	return p
