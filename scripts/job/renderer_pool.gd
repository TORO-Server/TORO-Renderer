class_name RendererPool
extends RefCounted
## Everything the GPU side needs, set up once per process: one RenderingDevice, the block models and block table, and
## one IsoRenderer per (perspective, region directory).

## Rectangles at most this many tiles wide on both axes are not split further into smaller tile rectangles.
const MIN_SPLIT := 1

var rd: RenderingDevice
var reg: StateRegistry
var table: BlockTable
var device_name := ""
var _renderers := {}
var _shot_renderers := {}


static func create(data_dir: String) -> RendererPool:
	var p := RendererPool.new()
	p.table = BlockTable.new()
	if not p.table.load_dir(data_dir):
		return null
	p.reg = StateRegistry.new()
	if not p.reg.load_dir(data_dir):
		return null
	p.rd = RenderingServer.create_local_rendering_device()
	if p.rd == null:
		push_error("no RenderingDevice (--headless has none: run under a display driver, see docker/entrypoint.sh)")
		return null
	p.device_name = p.rd.get_device_name()
	return p


func renderer(persp_name: String, region_dir: String) -> IsoRenderer:
	var key := persp_name + "|" + region_dir
	if _renderers.has(key):
		return _renderers[key]
	var persp := Persp.by_name(persp_name)
	if persp == null:
		push_error("unknown perspective %s" % persp_name)
		return null
	var iso := IsoRenderer.new()
	iso.rd = rd
	if not iso.setup(persp, reg, table, WorldReader.new(region_dir, table)):
		return null
	_renderers[key] = iso
	return iso


## One ShotRenderer per region directory (perspective stills; docs/render-api.md).
func shot_renderer(region_dir: String) -> ShotRenderer:
	if _shot_renderers.has(region_dir):
		return _shot_renderers[region_dir]
	var sr := ShotRenderer.new()
	sr.rd = rd
	if not sr.setup_shot(reg, table, WorldReader.new(region_dir, table)):
		return null
	_shot_renderers[region_dir] = sr
	return sr


## Mega tiles the last render_megas call could not draw in full, and why (Vector2i -> reason text).
## The tiles of a failed mega tile stay as they are; the caller decides what happens to its queue
## entry, so a failure is never silently treated as done.
var last_failed: Array[Vector2i] = []
var last_failed_reasons := {}


## Renders each mega tile (mega x mega tiles) -> Vector2i -> null (blank) or {"img": Image, "hash": int}.
## A mega tile that could not be drawn adds nothing for the parts that failed, so its existing rows stay
## as they are; the failure is logged, because a silent skip here is how a tile goes missing without a
## trace, and the mega tile is listed in last_failed.
## An area the renderer refuses as a whole is retried in smaller rectangles first: the quad limit is on
## the total of one draw, and an unreadable chunk only poisons the rectangles that need it, so most of
## a mega tile still lands even when the whole of it cannot be drawn.
func render_megas(iso: IsoRenderer, megas: Array[Vector2i], mega: int, min_y: int, max_y: int) -> Dictionary:
	var tiles := {}
	last_failed.clear()
	last_failed_reasons.clear()
	iso.min_y = min_y
	iso.max_y = max_y
	for m in megas:
		iso.next_generation()
		iso.last_error = ""
		if not _render_rect(iso, m.x * mega, m.y * mega, mega, mega, tiles):
			last_failed.append(m)
			last_failed_reasons[m] = iso.last_error
			Term.say("warning: mega tile %s could not be rendered (%s); its tiles are unchanged" % [m, iso.last_error])
		iso.drop_caches()
	return tiles


## Draws the tile rectangle [tx0, tx0+w) x [ty0, ty0+h) into tiles; false when some part of it could
## not be drawn even at the smallest split size. A rectangle that does not draw is split in half per
## axis down to MIN_SPLIT x MIN_SPLIT, and only at the smallest tile size may the renderer fall back
## to chunk batching, keeping exact per-tile translucent sorting whenever possible.
func _render_rect(iso: IsoRenderer, tx0: int, ty0: int, w: int, h: int, tiles: Dictionary) -> bool:
	var prev_split := iso.allow_chunk_split
	var prev_suppress := iso._suppress_too_large_warning
	var at_min := (w <= MIN_SPLIT and h <= MIN_SPLIT)
	iso.allow_chunk_split = at_min
	iso._suppress_too_large_warning = not at_min
	var images := iso.render(tx0, ty0, w, h)
	iso.allow_chunk_split = prev_split
	iso._suppress_too_large_warning = prev_suppress
	if not images.is_empty():
		var i := 0
		for ty in h:
			for tx in w:
				var img := images[i]
				i += 1
				var data := img.get_data()
				tiles[Vector2i(tx0 + tx, ty0 + ty)] = null if TileCodec.is_blank(data) else {"img": img, "hash": TileCodec.crc_hash(data)}
		return true
	if w <= MIN_SPLIT and h <= MIN_SPLIT:
		return false
	var ws := [w]
	if w > MIN_SPLIT:
		ws = [w / 2, w - w / 2]
	var hs := [h]
	if h > MIN_SPLIT:
		hs = [h / 2, h - h / 2]
	var ok := true
	var oy := ty0
	for hh in hs:
		var ox := tx0
		for ww in ws:
			ok = _render_rect(iso, ox, oy, ww, hh, tiles) and ok
			ox += ww
		oy += hh
	return ok
