extends RefCounted
## Track layouts. Each is a closed loop of control points (x, z); the race starts at the
## first point and drives towards the second. pads = boost pads, as a fraction of the lap.
## river = a winding river (open curve) with bridges where it meets the road; lakes = ponds.
## Points are in "layout units": track.gd scales them up (SCALE) to world size.

const LIST := [
	{
		"name": "Meadow Loop",
		"width": 15.0,
		"ground": Color("4f7d3a"),
		"road": Color("43464d"),
		"scenery": "trees",
		"texture": "res://textures/tex_grass.png",
		"river": [Vector2(-150, -70), Vector2(-110, -35), Vector2(-70, -18), Vector2(-42, -12)],
		"lakes": [[Vector2(-38, -10), 13.0]],
		"points": [
			Vector2(0, 60), Vector2(43, 62), Vector2(79, 50), Vector2(92, 23),
			Vector2(76, 1), Vector2(88, -26), Vector2(76, -57), Vector2(41, -62),
			Vector2(28, -38), Vector2(2, -29), Vector2(-15, -53), Vector2(-52, -69),
			Vector2(-88, -52), Vector2(-95, -18), Vector2(-79, 3), Vector2(-91, 30),
			Vector2(-74, 60), Vector2(-38, 53),
		],
		"pads": [0.22, 0.55, 0.83],
	},
	{
		"name": "Canyon Hook",
		"width": 14.0,
		"ground": Color("c98a4b"),
		"road": Color("4a4040"),
		"scenery": "desert",
		"texture": "res://textures/tex_sand.png",
		"river": [Vector2(-130, 5), Vector2(-70, 10), Vector2(-20, 20), Vector2(30, -10), Vector2(80, -35), Vector2(130, -30)],
		"lakes": [[Vector2(10, 5), 10.0]],
		"points": [
			Vector2(-9, 62), Vector2(39, 64), Vector2(72, 44), Vector2(67, 19),
			Vector2(87, -5), Vector2(83, -34), Vector2(57, -60), Vector2(30, -47),
			Vector2(6, -64), Vector2(-26, -53), Vector2(-47, -71), Vector2(-82, -52),
			Vector2(-86, -28), Vector2(-70, -16), Vector2(-64, -2), Vector2(-87, 16),
			Vector2(-95, 45), Vector2(-52, 55),
		],
		"pads": [0.12, 0.38, 0.62, 0.9],
	},
	{
		"name": "Snow Ring",
		"width": 16.0,
		"ground": Color("dfe8ee"),
		"road": Color("50555e"),
		"scenery": "pines",
		"texture": "res://textures/tex_snow.png",
		"river": [Vector2(-120, -15), Vector2(-60, 0), Vector2(0, 8), Vector2(60, -5), Vector2(120, 5)],
		"frozen": true,
		"lakes": [],
		"points": [
			Vector2(0, 62), Vector2(50, 60), Vector2(77, 40), Vector2(70, 15),
			Vector2(90, -11), Vector2(83, -48), Vector2(46, -69), Vector2(17, -47),
			Vector2(-12, -70), Vector2(-52, -69), Vector2(-86, -48), Vector2(-76, -17),
			Vector2(-98, 9), Vector2(-83, 45), Vector2(-45, 64),
		],
		"pads": [0.3, 0.75],
	},
]


## Themes a track file can pick (the track editor writes "theme": "grass" / "desert" / "snow").
const THEMES := {
	"grass": {"ground": Color("4f7d3a"), "road": Color("43464d"), "scenery": "trees", "texture": "res://textures/tex_grass.png", "frozen": false},
	"desert": {"ground": Color("c98a4b"), "road": Color("4a4040"), "scenery": "desert", "texture": "res://textures/tex_sand.png", "frozen": false},
	"snow": {"ground": Color("dfe8ee"), "road": Color("50555e"), "scenery": "pines", "texture": "res://textures/tex_snow.png", "frozen": true},
}

## Folders searched for track files made with TrackEditor.html (*.json).
static func custom_dirs() -> Array:
	return [
		"res://custom_tracks",
		OS.get_executable_path().get_base_dir().path_join("custom_tracks"),
		"user://custom_tracks",
	]


## The built-in tracks followed by every custom track file found.
static func all() -> Array:
	var out: Array = LIST.duplicate()
	var seen := {}
	for dir_path in custom_dirs():
		var dir := DirAccess.open(dir_path)
		if dir == null:
			continue
		var files := Array(dir.get_files())
		files.sort()
		for f in files:
			if not f.to_lower().ends_with(".json") or seen.has(f):
				continue
			var t = from_json(FileAccess.get_file_as_string(dir_path.path_join(f)), f.get_basename())
			if t is Dictionary:
				seen[f] = true
				out.append(t)
			else:
				push_warning("Track file %s skipped: %s" % [f, t])
	return out


static func _v2list(a) -> Array:
	var out: Array = []
	if a is Array:
		for p in a:
			if p is Array and p.size() >= 2:
				out.append(Vector2(float(p[0]), float(p[1])))
	return out


## Turns a track file into a track definition. Returns an error String if the file is unusable.
static func from_json(text: String, fallback_name: String) -> Variant:
	var j = JSON.parse_string(text)
	if not (j is Dictionary):
		return "not valid JSON"
	var pts := _v2list(j.get("points", []))
	if pts.size() < 4:
		return "needs at least 4 road points"
	var theme: Dictionary = THEMES.get(str(j.get("theme", "grass")), THEMES.grass)
	var d := {
		"name": str(j.get("name", fallback_name)).left(24),
		"width": clampf(float(j.get("width", 15.0)), 10.0, 24.0),
		"ground": theme.ground,
		"road": theme.road,
		"scenery": theme.scenery,
		"texture": theme.texture,
		"frozen": bool(j.get("frozen", theme.frozen)),
		"points": pts,
		"pads": [],
		"rivers": [],
		"lakes": [],
		"stands": _v2list(j.get("stands", [])),
		"objects": {},
		"amount": clampf(float(j.get("amount", 1.0)), 0.0, 2.0),
		"custom": true,
	}
	for f in j.get("pads", []):
		d.pads.append(fposmod(float(f), 1.0))
	for r in j.get("rivers", []):
		var line := _v2list(r)
		if line.size() >= 2:
			d.rivers.append(line)
	for l in j.get("lakes", []):
		if l is Array and l.size() >= 3:
			d.lakes.append([Vector2(float(l[0]), float(l[1])), clampf(float(l[2]), 3.0, 60.0)])
	var objs = j.get("objects", {})
	if objs is Dictionary:
		for kind in objs:
			d.objects[str(kind)] = _v2list(objs[kind])
	return d
