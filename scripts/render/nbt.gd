class_name Nbt
extends RefCounted
## Minimal big-endian NBT reader.
## Compound -> Dictionary, List -> Array, Byte/Int array -> Packed*Array,
## LongArray -> PackedByteArray (raw big-endian, decode with long_at()).
##
## Region files are input from outside: every length is checked against the bytes left, and depth and value count are
## limited, so a damaged file costs little. parse() returns {} for anything that does not fit (the chunk counts as absent).

const T_END := 0
const T_BYTE := 1
const T_SHORT := 2
const T_INT := 3
const T_LONG := 4
const T_FLOAT := 5
const T_DOUBLE := 6
const T_BYTE_ARRAY := 7
const T_STRING := 8
const T_LIST := 9
const T_COMPOUND := 10
const T_INT_ARRAY := 11
const T_LONG_ARRAY := 12

## smallest encoding of a value of each tag, to check a list's length against the bytes left
const MIN_BYTES := [0, 1, 2, 4, 8, 4, 8, 4, 2, 5, 1, 4, 4]
## levels of nesting: chunks use about 10 (a few dozen with containers inside containers)
const MAX_DEPTH := 128
## list elements and compound entries of one chunk: a full-height chunk with every palette full stays below this
const MAX_VALUES := 2_000_000


static func parse(bytes: PackedByteArray) -> Dictionary:
	return _parse_internal(bytes, false)


## Chunk-focused NBT parser: skips top-level compounds/lists not needed for rendering (signs, books, entities)
## and decodes strings as Java Modified UTF-8 without Godot's strict UTF-8 error logging.
static func parse_chunk(bytes: PackedByteArray) -> Dictionary:
	return _parse_internal(bytes, true)


static func _parse_internal(bytes: PackedByteArray, chunk_only: bool) -> Dictionary:
	var sp := StreamPeerBuffer.new()
	sp.big_endian = true
	sp.data_array = bytes
	if bytes.is_empty():
		return {}
	var tag := sp.get_u8()
	if tag != T_COMPOUND:
		return {}
	var r := Reader.new(sp, bytes.size(), chunk_only)
	r.read_string()
	var root = r.read_payload(tag, 0)
	if r.failed:
		push_warning("NBT rejected: a length or nesting limit was exceeded")
		return {}
	return root


static func decode_mutf8(raw: PackedByteArray) -> String:
	var n := raw.size()
	if n == 0:
		return ""
	var ascii := true
	for i in n:
		var b := raw[i]
		if b == 0 or b >= 0x80:
			ascii = false
			break
	if ascii:
		return raw.get_string_from_ascii()
	var out := ""
	var i := 0
	while i < n:
		var b0 := raw[i]
		if b0 < 0x80:
			out += String.chr(b0) if b0 != 0 else ""
			i += 1
		elif (b0 & 0xE0) == 0xC0 and i + 1 < n:
			var b1 := raw[i + 1]
			if b0 == 0xC0 and b1 == 0x80:
				i += 2
			elif (b1 & 0xC0) == 0x80:
				var cp := ((b0 & 0x1F) << 6) | (b1 & 0x3F)
				out += String.chr(cp)
				i += 2
			else:
				out += String.chr(0xFFFD)
				i += 1
		elif (b0 & 0xF0) == 0xE0 and i + 2 < n:
			var b1 := raw[i + 1]
			var b2 := raw[i + 2]
			if (b1 & 0xC0) == 0x80 and (b2 & 0xC0) == 0x80:
				var u1 := ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
				# Modified UTF-8 encodes supplementary chars as a UTF-16 surrogate pair (two 3-byte sequences)
				if u1 >= 0xD800 and u1 <= 0xDBFF and i + 5 < n and (raw[i + 3] & 0xF0) == 0xE0 and (raw[i + 4] & 0xC0) == 0x80 and (raw[i + 5] & 0xC0) == 0x80:
					var u2 := ((raw[i + 3] & 0x0F) << 12) | ((raw[i + 4] & 0x3F) << 6) | (raw[i + 5] & 0x3F)
					if u2 >= 0xDC00 and u2 <= 0xDFFF:
						var cp := 0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00)
						out += String.chr(cp)
						i += 6
						continue
				if u1 >= 0xD800 and u1 <= 0xDFFF:
					out += String.chr(0xFFFD)
				else:
					out += String.chr(u1)
				i += 3
			else:
				out += String.chr(0xFFFD)
				i += 1
		elif (b0 & 0xF8) == 0xF0 and i + 3 < n:
			var b1 := raw[i + 1]
			var b2 := raw[i + 2]
			var b3 := raw[i + 3]
			if (b1 & 0xC0) == 0x80 and (b2 & 0xC0) == 0x80 and (b3 & 0xC0) == 0x80:
				var cp := ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F)
				out += String.chr(cp) if cp <= 0x10FFFF else String.chr(0xFFFD)
				i += 4
			else:
				out += String.chr(0xFFFD)
				i += 1
		else:
			out += String.chr(0xFFFD)
			i += 1
	return out


class Reader:
	extends RefCounted
	const ROOT_KEEP := {"Status": true, "sections": true}
	const SECTION_KEEP := {"Y": true, "block_states": true, "biomes": true, "SkyLight": true, "BlockLight": true}
	var sp: StreamPeerBuffer
	var size := 0
	var values := 0
	var failed := false
	var chunk_only := false

	func _init(sp_: StreamPeerBuffer, size_: int, chunk_only_ := false) -> void:
		sp = sp_
		size = size_
		chunk_only = chunk_only_

	func read_string() -> String:
		if 2 > size - sp.get_position():
			failed = true
			return ""
		var n := sp.get_u16()
		if n == 0:
			return ""
		if n > size - sp.get_position():
			failed = true
			return ""
		var got := sp.get_data(n)
		if got[0] != OK:
			failed = true
			return ""
		return Nbt.decode_mutf8(got[1] as PackedByteArray)

	func skip_string() -> void:
		if 2 > size - sp.get_position():
			failed = true
			return
		var n := sp.get_u16()
		if n > size - sp.get_position():
			failed = true
			return
		sp.seek(sp.get_position() + n)

	func skip_payload(tag: int, depth: int) -> void:
		match tag:
			Nbt.T_BYTE:
				if 1 > size - sp.get_position():
					failed = true
					return
				sp.seek(sp.get_position() + 1)
			Nbt.T_SHORT:
				if 2 > size - sp.get_position():
					failed = true
					return
				sp.seek(sp.get_position() + 2)
			Nbt.T_INT, Nbt.T_FLOAT:
				if 4 > size - sp.get_position():
					failed = true
					return
				sp.seek(sp.get_position() + 4)
			Nbt.T_LONG, Nbt.T_DOUBLE:
				if 8 > size - sp.get_position():
					failed = true
					return
				sp.seek(sp.get_position() + 8)
			Nbt.T_BYTE_ARRAY:
				if 4 > size - sp.get_position():
					failed = true
					return
				var n := sp.get_32()
				if n < 0 or n > size - sp.get_position():
					failed = true
					return
				sp.seek(sp.get_position() + n)
			Nbt.T_STRING:
				skip_string()
			Nbt.T_LIST:
				if 5 > size - sp.get_position():
					failed = true
					return
				var et := sp.get_u8()
				var n := sp.get_32()
				if n <= 0:
					return
				if depth >= Nbt.MAX_DEPTH or et == Nbt.T_END or et > Nbt.T_LONG_ARRAY or not reserve(n, Nbt.MIN_BYTES[et]):
					failed = true
					return
				for _i in n:
					skip_payload(et, depth + 1)
					if failed:
						return
			Nbt.T_COMPOUND:
				if depth >= Nbt.MAX_DEPTH:
					failed = true
					return
				while true:
					if sp.get_position() >= size:
						failed = true
						return
					var t := sp.get_u8()
					if t == Nbt.T_END:
						break
					values += 1
					if values > Nbt.MAX_VALUES:
						failed = true
						return
					skip_string()
					if failed:
						return
					skip_payload(t, depth + 1)
					if failed:
						return
			Nbt.T_INT_ARRAY:
				if 4 > size - sp.get_position():
					failed = true
					return
				var n := sp.get_32()
				if not reserve(n, 4):
					return
				sp.seek(sp.get_position() + n * 4)
			Nbt.T_LONG_ARRAY:
				if 4 > size - sp.get_position():
					failed = true
					return
				var n := sp.get_32()
				if n < 0 or n * 8 > size - sp.get_position():
					failed = true
					return
				sp.seek(sp.get_position() + n * 8)
			_:
				failed = true

	## Reserves `n` values taking `unit` bytes each; false (and failed) when they cannot be there.
	func reserve(n: int, unit: int) -> bool:
		values += n
		if n < 0 or n * unit > size - sp.get_position() or values > Nbt.MAX_VALUES:
			failed = true
			return false
		return true

	func read_payload(tag: int, depth: int) -> Variant:
		match tag:
			Nbt.T_BYTE:
				return sp.get_8()
			Nbt.T_SHORT:
				return sp.get_16()
			Nbt.T_INT:
				return sp.get_32()
			Nbt.T_LONG:
				return sp.get_64()
			Nbt.T_FLOAT:
				return sp.get_float()
			Nbt.T_DOUBLE:
				return sp.get_double()
			Nbt.T_BYTE_ARRAY:
				var n := sp.get_32()
				if n < 0 or n > size - sp.get_position():
					failed = true
					return null
				return sp.get_data(n)[1] as PackedByteArray
			Nbt.T_STRING:
				return read_string()
			Nbt.T_LIST:
				var et := sp.get_u8()
				var n := sp.get_32()
				if n <= 0:  # a length of 0 or less is an empty list, with any element type
					return []
				if depth >= Nbt.MAX_DEPTH or et == Nbt.T_END or et > Nbt.T_LONG_ARRAY or not reserve(n, Nbt.MIN_BYTES[et]):
					failed = true
					return null
				var arr := []
				arr.resize(n)
				for i in n:
					arr[i] = read_payload(et, depth + 1)
					if failed:
						return null
				return arr
			Nbt.T_COMPOUND:
				if depth >= Nbt.MAX_DEPTH:
					failed = true
					return null
				var d := {}
				while true:
					if sp.get_position() >= size:  # ran out before the end tag
						failed = true
						return null
					var t := sp.get_u8()
					if t == Nbt.T_END:
						break
					values += 1
					if values > Nbt.MAX_VALUES:
						failed = true
						return null
					var key := read_string()
					if failed:
						return null
					if chunk_only and ((depth == 0 and not ROOT_KEEP.has(key)) or (depth == 2 and not SECTION_KEEP.has(key))):
						skip_payload(t, depth + 1)
						if failed:
							return null
						continue
					d[key] = read_payload(t, depth + 1)
					if failed:
						return null
				return d
			Nbt.T_INT_ARRAY:
				var n := sp.get_32()
				if not reserve(n, 4):
					return null
				var a := PackedInt32Array()
				a.resize(n)
				for i in n:
					a[i] = sp.get_32()
				return a
			Nbt.T_LONG_ARRAY:
				var n := sp.get_32()
				if n < 0 or n * 8 > size - sp.get_position():
					failed = true
					return null
				return sp.get_data(n * 8)[1] as PackedByteArray
		failed = true  # not a tag
		return null


## Converts a raw big-endian long array into signed 64-bit ints.
static func longs(raw: PackedByteArray) -> PackedInt64Array:
	var n := raw.size() / 8
	var out := PackedInt64Array()
	out.resize(n)
	for i in n:
		var o := i * 8
		out[i] = (raw[o] << 56) | (raw[o + 1] << 48) | (raw[o + 2] << 40) | (raw[o + 3] << 32) \
			| (raw[o + 4] << 24) | (raw[o + 5] << 16) | (raw[o + 6] << 8) | raw[o + 7]
	return out


## Unpacks `count` palette indices of `bits` bits from a long array (no entry spans two longs, 1.16+ layout).
static func unpack(longs_arr: PackedInt64Array, bits: int, count: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(count)
	var per := 64 / bits
	var mask := (1 << bits) - 1
	for i in count:
		var li := i / per
		if li < longs_arr.size():
			out[i] = (longs_arr[li] >> ((i % per) * bits)) & mask
	return out
