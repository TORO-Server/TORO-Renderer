class_name DirtyFeed
extends RefCounted
## Receives block-change events from the game server (TORO-Core's map-dirty module) over one WebSocket.
## The game server connects here and shows the shared token in a first {"t":"auth","token":...} message --
## Godot's WebSocket server cannot read the handshake headers, so the token cannot travel in one the way
## dynmap-live sends it to the map site; the style (one socket, one shared token, reconnect with backoff on
## the sender side) is the same. Until a connection is authenticated its messages are dropped.
##
## After that the server sends {"t":"dirty","worlds":{"<world>":{"bukkit":[[cx,cz],...],"worldedit":[...]}}}
## once per debounce window. Chunks wait here, per world, until the watch drains them into its pending queue;
## nothing is rendered from this class.

const MAX_CLIENTS := 8
const MAX_WORLDS := 64
const MAX_CHUNKS_PER_MESSAGE := 1_000_000
const INBOUND_BUFFER_BYTES := 262_144
const OUTBOUND_BUFFER_BYTES := 65_535
const MAX_QUEUED_PACKETS := 64
const HEARTBEAT_SEC := 15.0
const AUTH_MSEC := 10_000
const AUTH_IDLE_MSEC := 1_800_000
## A peer that stays in STATE_CLOSING longer than this is dropped: it never finished its close
## handshake, and left alone it would hold one of the MAX_CLIENTS slots forever.
const CLOSING_MSEC := 5_000

var _server := TCPServer.new()
var _token := ""
var _clients: Array = []  # {peer: WebSocketPeer, authed: bool, deadline: int (ticks msec), closing_since: int}
var _queue := {}  # world -> {Vector2i: true}
var _connected := false
## Authenticated dirty messages and their chunks since the last received_counts() call. The queue
## alone cannot show receipt: chunks for mega tiles the watch already queued leave no trace in it.
var _received_messages := 0
var _received_chunks := 0
var _auth_rejected := 0


## Starts listening. Returns false (and never listens) without a token or when the port is taken.
func start(port: int, token: String) -> bool:
	if port <= 0 or token == "":
		return false
	if _server.listen(port) != OK:
		push_warning("dirty feed: cannot listen on port %d" % port)
		return false
	_token = token
	_connected = true
	(Engine.get_main_loop() as SceneTree).process_frame.connect(poll)
	Term.say("dirty feed listening on port %d" % port)
	return true


func stop() -> void:
	if _connected:
		(Engine.get_main_loop() as SceneTree).process_frame.disconnect(poll)
		_connected = false
	for c in _clients:
		(c["peer"] as WebSocketPeer).close()
	_clients.clear()
	_server.stop()


## Accepts connections and reads messages. Runs every frame of the main loop while started.
func poll() -> void:
	var now := Time.get_ticks_msec()
	while _server.is_connection_available() and _clients.size() < MAX_CLIENTS:
		var peer := WebSocketPeer.new()
		peer.inbound_buffer_size = INBOUND_BUFFER_BYTES
		peer.outbound_buffer_size = OUTBOUND_BUFFER_BYTES
		peer.max_queued_packets = MAX_QUEUED_PACKETS
		peer.heartbeat_interval = HEARTBEAT_SEC
		if peer.accept_stream(_server.take_connection()) != OK:
			continue
		_clients.append({"peer": peer, "authed": false, "deadline": now + AUTH_MSEC, "last_rx": now, "closing_since": 0})
	var alive: Array = []
	for c in _clients:
		var peer: WebSocketPeer = c["peer"]
		peer.poll()
		match peer.get_ready_state():
			WebSocketPeer.STATE_OPEN:
				c["closing_since"] = 0
				while peer.get_available_packet_count() > 0:
					c["last_rx"] = now
					_message(c, peer.get_packet().get_string_from_utf8())
				if not c["authed"] and now > int(c["deadline"]):
					peer.close(1008, "auth timeout")
					c["closing_since"] = now
				elif c["authed"] and now - int(c.get("last_rx", now)) > AUTH_IDLE_MSEC:
					peer.close(1000, "idle")
					c["closing_since"] = now
				alive.append(c)
			WebSocketPeer.STATE_CONNECTING:
				if not c["authed"] and now > int(c["deadline"]):
					peer.close()
				else:
					alive.append(c)
			WebSocketPeer.STATE_CLOSING:
				var since := int(c.get("closing_since", 0))
				if since == 0:
					c["closing_since"] = now
					alive.append(c)
				elif now - since > CLOSING_MSEC:
					peer.close()
				else:
					alive.append(c)
	_clients = alive


func _message(c: Dictionary, text: String) -> void:
	var msg = JSON.parse_string(text)
	if not (msg is Dictionary):
		return
	if not c["authed"]:
		if msg.get("t") is String and msg["t"] == "auth" and msg.get("token") is String and const_eq(msg["token"], _token):
			c["authed"] = true
		else:
			_auth_rejected += 1
			Term.say("dirty feed: auth rejected (%d total)" % _auth_rejected)
			(c["peer"] as WebSocketPeer).close()
		return
	if msg.get("t") is String and msg["t"] == "dirty":
		var parsed := parse_dirty(msg)
		var n := 0
		for world: String in parsed:
			n += (parsed[world] as Array).size()
			if not _queue.has(world):
				_queue[world] = {}
			var seen: Dictionary = _queue[world]
			for chunk in parsed[world]:
				seen[chunk] = true
		_received_messages += 1
		_received_chunks += n


## The chunks of one dirty message: world -> Array[Vector2i]. Bad entries are dropped, and a message is
## capped so a broken or hostile sender cannot grow the queue without bound.
static func parse_dirty(msg: Dictionary) -> Dictionary:
	var out := {}
	var worlds = msg.get("worlds")
	if not (worlds is Dictionary):
		return out
	var total := 0
	for world: String in worlds:
		if out.size() >= MAX_WORLDS:
			break
		var by_source = worlds[world]
		if not (by_source is Dictionary):
			continue
		var chunks: Array = []
		var seen := {}
		for source: String in by_source:
			var list = by_source[source]
			if not (list is Array):
				continue
			for e in list:
				if not (e is Array) or e.size() != 2 or not _coord(e[0]) or not _coord(e[1]):
					continue
				var chunk := Vector2i(int(e[0]), int(e[1]))
				if seen.has(chunk):
					continue
				seen[chunk] = true
				chunks.append(chunk)
				total += 1
				if total >= MAX_CHUNKS_PER_MESSAGE:
					break
			if total >= MAX_CHUNKS_PER_MESSAGE:
				break
		if not chunks.is_empty():
			out[world] = chunks
		if total >= MAX_CHUNKS_PER_MESSAGE:
			break
	return out


static func _coord(v: Variant) -> bool:
	return v is int or (v is float and is_finite(v) and v == floorf(v))


## All received chunks so far: world -> Array[Vector2i]. Empties the queue.
func drain() -> Dictionary:
	var out := {}
	for world: String in _queue:
		var chunks: Array = []
		chunks.assign((_queue[world] as Dictionary).keys())
		out[world] = chunks
	_queue.clear()
	return out


func queued() -> int:
	var n := 0
	for world: String in _queue:
		n += (_queue[world] as Dictionary).size()
	return n


## [messages, chunks] received from authenticated connections since the last call; resets both
## counters. Read it together with drain(), once per watch cycle: receipt is the fact that a
## message arrived at all, which the queue cannot show (see _received_messages).
func received_counts() -> Array:
	var out := [_received_messages, _received_chunks]
	_received_messages = 0
	_received_chunks = 0
	return out


static func const_eq(a: String, b: String) -> bool:
	var ha := a.sha256_buffer()
	var hb := b.sha256_buffer()
	var diff := 0
	for i in 32:
		diff |= ha[i] ^ hb[i]
	return diff == 0 and a.length() == b.length()


## Connections that completed the token check.
func authenticated() -> int:
	var n := 0
	for c in _clients:
		if c["authed"]:
			n += 1
	return n
