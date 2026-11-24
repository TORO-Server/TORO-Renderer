class_name WorldReader
extends RefCounted
## Reads Anvil region files: raw chunk NBT, decoded chunks (cached) and per-block lookups.

## a region file: the 8 KiB header and 1024 chunks of at most 255 sectors of 4 KiB
const MAX_REGION_BYTES := 8192 + 1024 * 255 * 4096
## one external compressed chunk (.mcc): matches MAX_CHUNK_BYTES headroom without trusting arbitrary file sizes
const MAX_EXTERNAL_CHUNK_BYTES := 16 * 1024 * 1024
## one decompressed chunk
const MAX_CHUNK_BYTES := 64 * 1024 * 1024
## the game's world border (30 million blocks) in regions
const MAX_REGION_COORD := 60000

var region_dir := ""
var table: BlockTable
## chunks hold StateRegistry state ids
var registry: StateRegistry = null
var chunk_cache_limit := 512
var _regions := {}
var _chunks := {}
var _unreadable := {}
var stats := {"chunks": 0, "chunk_ms": 0.0}


func _init(dir: String, tbl: BlockTable) -> void:
	region_dir = dir
	table = tbl


func _region(rx: int, rz: int) -> PackedByteArray:
	var key := Vector2i(rx, rz)
	if _regions.has(key):
		return _regions[key]
	if _regions.size() >= 4:
		_regions.clear()
	var path := region_dir.path_join("r.%d.%d.mca" % [rx, rz])
	var data := PackedByteArray()
	if FileAccess.file_exists(path):
		data = read_region(path)
	_regions[key] = data
	return data


## The whole file, empty when it cannot be read or is larger than a region file can be.
static func read_region(path: String) -> PackedByteArray:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var n := f.get_length()
	if n > MAX_REGION_BYTES:
		push_warning("%s: %d bytes is too large for a region file" % [path, n])
		return PackedByteArray()
	return f.get_buffer(n)


## [rx, rz] of a file named r.<rx>.<rz>.mca inside the world border; [] for any other name.
static func region_coords(file_name: String) -> Array:
	var p := file_name.split(".")
	if p.size() != 4 or p[0] != "r" or p[3] != "mca" or not p[1].is_valid_int() or not p[2].is_valid_int():
		return []
	var rx := int(p[1])
	var rz := int(p[2])
	if rx < -MAX_REGION_COORD or rx > MAX_REGION_COORD or rz < -MAX_REGION_COORD or rz > MAX_REGION_COORD:
		return []
	return [rx, rz]


static func _read_external_chunk(path: String) -> PackedByteArray:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var n := f.get_length()
	if n <= 0 or n > MAX_EXTERNAL_CHUNK_BYTES:
		push_warning("%s: %d bytes is invalid for an external chunk" % [path, n])
		return PackedByteArray()
	return f.get_buffer(n)


## True when the region header at (lx, lz) marks a chunk as present.
static func has_chunk_entry(rg: PackedByteArray, lx: int, lz: int) -> bool:
	if rg.size() < 8192:
		return false
	var idx := lx + lz * 32
	var off := ((rg[idx * 4] << 16) | (rg[idx * 4 + 1] << 8) | rg[idx * 4 + 2]) * 4096
	var sectors := rg[idx * 4 + 3]
	return off >= 8192 and sectors != 0


## Decompressed NBT of chunk (lx, lz) of a region file image (empty when the chunk is absent or out of bounds).
## When the chunk header has the external bit (0x80) and region_dir is set, reads c.<cx>.<cz>.mcc.
static func raw_chunk(rg: PackedByteArray, lx: int, lz: int, region_dir_ := "", cx := 0, cz := 0) -> PackedByteArray:
	var raw := PackedByteArray()
	if rg.size() < 8192:
		return raw
	var idx := lx + lz * 32
	var off := ((rg[idx * 4] << 16) | (rg[idx * 4 + 1] << 8) | rg[idx * 4 + 2]) * 4096
	var sectors := rg[idx * 4 + 3]
	if off < 8192 or sectors == 0 or off + 5 > rg.size():
		return raw
	var ln := (rg[off] << 24) | (rg[off + 1] << 16) | (rg[off + 2] << 8) | rg[off + 3]
	var comp_raw := rg[off + 4]
	var external := (comp_raw & 0x80) != 0
	var comp := comp_raw & 0x7f
	var body := PackedByteArray()
	if external:
		if region_dir_ == "" or ln != 1:
			return raw
		body = _read_external_chunk(region_dir_.path_join("c.%d.%d.mcc" % [cx, cz]))
		if body.is_empty():
			return raw
	else:
		if ln < 2 or off + 4 + ln > rg.size():
			return raw
		body = rg.slice(off + 5, off + 4 + ln)
	if comp == 2:
		raw = body.decompress_dynamic(MAX_CHUNK_BYTES, FileAccess.COMPRESSION_DEFLATE)
	elif comp == 1:
		raw = body.decompress_dynamic(MAX_CHUNK_BYTES, FileAccess.COMPRESSION_GZIP)
	elif comp == 3:
		raw = body if body.size() <= MAX_CHUNK_BYTES else PackedByteArray()
	else:
		push_warning("unsupported chunk compression %d at chunk %d,%d" % [comp, lx, lz])
	return raw


func clear_cache() -> void:
	_chunks.clear()
	_regions.clear()
	_unreadable.clear()


func clear_unreadable() -> void:
	_unreadable.clear()


func unreadable_count() -> int:
	return _unreadable.size()


func chunk(cx: int, cz: int) -> ChunkData:
	var key := Vector2i(cx, cz)
	if _chunks.has(key):
		return _chunks[key]
	if _chunks.size() >= chunk_cache_limit:
		_chunks.clear()
	var c: ChunkData = null
	var rg := _region(cx >> 5, cz >> 5)
	var lx := cx & 31
	var lz := cz & 31
	var raw := raw_chunk(rg, lx, lz, region_dir, cx, cz)
	if not raw.is_empty():
		var t0 := Time.get_ticks_usec()
		c = ChunkData.decode(raw, cx, cz, table, registry)
		stats["chunks"] += 1
		stats["chunk_ms"] += (Time.get_ticks_usec() - t0) / 1000.0
	if c == null and has_chunk_entry(rg, lx, lz):
		_unreadable[key] = true
	# A chunk that could not be read or decoded is NOT cached. The world is live: a read can race the
	# game saving the region file, and pinning that failure would blank the chunk's tiles for the rest
	# of the run -- the publisher then treats them as legitimately empty and the hole survives every
	# later pass over the same data. Absent chunks cost one header lookup per retry, which is cheap
	# against the cached region image.
	if c != null:
		_chunks[key] = c
	return c


func block_at(x: int, y: int, z: int) -> int:
	var c := chunk(x >> 4, z >> 4)
	if c == null:
		return 0
	return c.block(x & 15, y, z & 15)


## max(sky, block) light; 15 where the chunk is not loaded (like Dynmap's border handling).
func light_at(x: int, y: int, z: int) -> int:
	var c := chunk(x >> 4, z >> 4)
	if c == null:
		return 15
	return c.light(x & 15, y, z & 15)


func biome_at(x: int, y: int, z: int) -> int:
	var c := chunk(x >> 4, z >> 4)
	if c == null:
		return 0
	return c.biome(x & 15, y, z & 15)

