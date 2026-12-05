extends RefCounted
## Multiplayer transport for the Steam stand-in (SteamStub.gd): lobbies and reliable messages between players over
## UDP, without any server of our own.
##
## - A lobby code is the host's internet address (IPv4 + UDP port) as an 18-digit number, the length the game expects
##   for a Steam lobby ID: "1" + 10 digits address + 5 digits port + 2 check digits.
## - The address comes from a public STUN server (the same socket, so it is the router's mapping for this game).
##   The host also asks its router to forward the port (UPnP), when the engine has UPnP and the router allows it.
## - Hole punching: both sides send to each other's code; the routers then let the replies through. A guest learns the
##   host's address from the lobby code; the host learns a guest's address from the guest's first packet (UPnP) or
##   from the guest's own code (entered on the host: SteamStub.nx_add_player_code).
## - The host is the hub: guests talk only to the host (as the game does with Steam); packets for another guest go
##   through the host.
## - LAN: a host announces its lobby on the local network every second (broadcast to LAN_PORT). Players on the same
##   network see it in the game's lobby search and connect to the host's local address directly (no trip through the
##   router, which some routers do not allow: NAT loopback).
## - Every message is reliable and ordered per peer (sequence numbers, acks, resends), split into pieces that fit a
##   UDP datagram.

const MAGIC := 0x58_4E_52_42 # "BRNX"
const VERSION := 1
const PORT := 41950
const LAN_PORT := 41949 # lobby announcements on the local network
const BEACON_MS := 1000
const LAN_FRESH_MS := 4000 # an announced lobby counts as present this long after its last announcement
const STUN_SERVERS := [["stun.l.google.com", 19302], ["stun1.l.google.com", 19302], ["stun.cloudflare.com", 3478]]

enum { T_HELLO = 1, T_WELCOME, T_MEMBERS, T_DATA, T_ACK, T_LEAVE, T_PUNCH, T_PING, T_LOBBYDATA, T_BEACON, T_DISCOVER }

const PIECE := 1100 # payload bytes per datagram (below a typical 1280-1500 path MTU with the header)
const RESEND_MS := 200
const TIMEOUT_MS := 90000 # a peer silent this long is gone (loading a scene blocks a Switch for half a minute and more;
                            # players who leave on purpose say so)
const JOIN_TIMEOUT_MS := 15000 # a host that does not answer a joining player
const PING_MS := 1000

var udp := PacketPeerUDP.new()
var bound := false
var lan := PacketPeerUDP.new() # listens for lobby announcements
var lan_bound := false
var lan_lobbies := {} # code -> {ip, port, seen, members, limit}
var last_beacon_ms := 0
var discover_until_ms := 0 # searching for lobbies: ask the network who hosts (see discover())
var last_discover_ms := 0
var beacon_error_logged := false
var my_id := 0
var my_name := "Player"
var public_ip := ""
var public_port := 0
# "My router forwards port 41950": codes use this socket's own port instead of the one STUN saw. A port forwarded by
# hand keeps working when a router gives outgoing packets another port (the STUN port would then be the wrong one).
var forced_port := false
var stun_tid := PackedByteArray()
var stun_done := false
var stun_sent_ms := 0
var stun_tries := 0
var last_knock_ms := 0
var upnp_thread: Thread
var upnp_ok := false

# Socket thread: every send and receive happens on it. On a Switch a socket call now and then takes 30-50 ms (and up to
# 250 ms while the lobby loads), even with nothing to read; on the main thread each of those was a dropped frame. The
# main thread only hands packets over through two queues.
var io_thread: Thread
var io_mutex := Mutex.new()
var io_run := false
var io_in := [] # received: [from the lobby announcement socket, bytes, ip, port]
var io_out := [] # to send: [ip, port, bytes, log an error]
var io_idle := true # nothing going on (no lobby, no peers, no search): the thread polls less often
var local_port := 0 # the game socket's own port

# Peers by id: {ip, port, next_send_seq, next_recv_seq, out: {seq: [bytes, last_ms]}, in_buf: {seq: [flags, bytes]},
# assembling: PackedByteArray, last_heard_ms, name}
var peers := {}
# Addresses to punch toward (codes entered on the host), until a HELLO arrives from them.
var punch_targets := []
# Complete messages ready for the game: [sender_id, PackedByteArray]
var inbox := []

var is_host := false
var host_id := 0
var lobby_code := 0
var lobby_data := {}
var members := [] # [{id, name}] in join order, host first
var joining_code := 0
var join_started_ms := 0
var pending_host := Vector2i.ZERO # ip as int, port

signal lobby_ready(code: int) # host: the code is known
signal join_result(code: int, ok: bool)
signal member_entered(id: int)
signal member_left(id: int)
signal message_ready()

func _init(id: int, name: String) -> void:
	my_id = id
	my_name = name

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		close() # stops the socket thread before the sockets go

# ---------------------------------------------------------------- codes

static func ip_to_int(ip: String) -> int:
	var p := ip.split(".")
	if p.size() != 4:
		return -1
	return (int(p[0]) << 24) | (int(p[1]) << 16) | (int(p[2]) << 8) | int(p[3])

static func int_to_ip(v: int) -> String:
	return "%d.%d.%d.%d" % [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]

static func make_code(ip: String, port: int) -> int:
	var body := "%010d%05d" % [ip_to_int(ip), port]
	var check := 0
	for c in body:
		check = (check * 31 + c.unicode_at(0)) % 97
	return int("1" + body + "%02d" % check)

# [ip, port] for a valid code, or [] when it is not one of ours.
static func parse_code(code: int) -> Array:
	var s := str(code)
	if s.length() != 18 or s[0] != "1":
		return []
	var body := s.substr(1, 15)
	var check := 0
	for c in body:
		check = (check * 31 + c.unicode_at(0)) % 97
	if int(s.substr(16, 2)) != check:
		return []
	var ip := int(body.substr(0, 10))
	var port := int(body.substr(10, 5))
	if ip <= 0 or ip > 0xFFFFFFFF or port <= 0 or port > 65535:
		return []
	return [int_to_ip(ip), port]

func my_code() -> int:
	if public_ip == "":
		return 0
	return make_code(public_ip, local_port if forced_port and bound else public_port)

# ---------------------------------------------------------------- socket, STUN, UPnP

func open() -> bool:
	if bound:
		return true
	udp.set_broadcast_enabled(true)
	for port in [PORT, PORT + 1, PORT + 2, 0]:
		if udp.bind(port, "*") == OK:
			bound = true
			break
	if not bound:
		push_warning("[nx mp] could not open a UDP port")
		return false
	local_port = udp.get_local_port()
	if lan.bind(LAN_PORT, "*") == OK:
		lan_bound = true
	else:
		print("[nx mp] LAN announcements: port %d is taken (another copy of the game on this device?)" % LAN_PORT)
	io_run = true
	io_thread = Thread.new()
	io_thread.start(_io_loop)
	_stun()
	upnp_thread = Thread.new()
	upnp_thread.start(_upnp.bind(local_port))
	return true

func close() -> void:
	if io_thread:
		io_mutex.lock()
		io_run = false
		io_mutex.unlock()
		io_thread.wait_to_finish()
		io_thread = null
	io_in.clear()
	io_out.clear()
	if bound:
		udp.close()
		bound = false
	if lan_bound:
		lan.close()
		lan_bound = false

func _out(ip: String, port: int, bytes: PackedByteArray, log_error: bool = false) -> void:
	io_mutex.lock()
	io_out.append([ip, port, bytes, log_error])
	io_mutex.unlock()

func _io_loop() -> void:
	while true:
		io_mutex.lock()
		var run := io_run
		var idle := io_idle
		var out := io_out
		io_out = []
		io_mutex.unlock()
		for o in out: # also when stopping: a LEAVE queued just before close() still goes out
			udp.set_dest_address(o[0], o[1])
			var err := udp.put_packet(o[2])
			if err != OK and o[3] and not beacon_error_logged:
				beacon_error_logged = true
				print("[nx mp] lobby announcement to %s failed (error %d); searching players still find us by asking" % [o[0], err])
		if not run:
			return
		var got := []
		while udp.get_available_packet_count() > 0:
			var pkt := udp.get_packet()
			got.append([false, pkt, udp.get_packet_ip(), udp.get_packet_port()])
		while lan_bound and lan.get_available_packet_count() > 0:
			var pkt := lan.get_packet()
			got.append([true, pkt, lan.get_packet_ip(), lan.get_packet_port()])
		if not got.is_empty():
			io_mutex.lock()
			io_in.append_array(got)
			io_mutex.unlock()
		OS.delay_msec(30 if idle else 3)

var bcast_cache: Array = []
var bcast_cache_ms := -100000

func _broadcast_addresses() -> Array:
	var now := Time.get_ticks_msec()
	if now - bcast_cache_ms > 10000:
		bcast_cache_ms = now
		bcast_cache = ["255.255.255.255"]
		for a in IP.get_local_addresses():
			var p := a.split(".")
			if p.size() == 4 and not a.begins_with("127.") and not a.begins_with("169.254."):
				var d := "%s.%s.%s.255" % [p[0], p[1], p[2]]
				if not d in bcast_cache:
					bcast_cache.append(d)
	return bcast_cache

func _beacon() -> PackedByteArray:
	var b := _header(T_BEACON)
	b.append_array(var_to_bytes({"code": lobby_code, "port": local_port, "members": members.size(),
			"limit": int(lobby_data.get("player_limit", "4"))}))
	return b

# A lobby search: for the next few seconds ask the local network who hosts. Hosts answer straight to the asker, so a
# host whose own announcements never get out still shows up (a Switch: homebrew there cannot send broadcasts, it seems,
# while it hears them fine).
func discover(ms: int = 4000) -> void:
	discover_until_ms = Time.get_ticks_msec() + ms
	last_discover_ms = 0

# Lobbies announced on the local network recently: [code].
func lan_codes() -> Array:
	var now := Time.get_ticks_msec()
	var out := []
	for code in lan_lobbies.keys():
		if now - lan_lobbies[code].seen <= LAN_FRESH_MS and code != lobby_code:
			out.append(code)
	return out

# STUN servers are looked up without blocking (a name lookup can take seconds, or time out without a connection):
# the requests go out from poll() once the addresses are known.
var stun_lookups := [] # [[queue id, port]]

func _stun() -> void:
	stun_done = false
	stun_sent_ms = Time.get_ticks_msec()
	stun_tries += 1
	stun_tid = PackedByteArray()
	for i in 12:
		stun_tid.append(randi() % 256)
	for sl in stun_lookups:
		IP.erase_resolve_item(sl[0])
	stun_lookups.clear()
	for srv in STUN_SERVERS:
		var q := IP.resolve_hostname_queue_item(srv[0], IP.TYPE_IPV4)
		if q != IP.RESOLVER_INVALID_ID:
			stun_lookups.append([q, srv[1]])

func _stun_poll() -> void:
	for sl in stun_lookups.duplicate():
		var st := IP.get_resolve_item_status(sl[0])
		if st == IP.RESOLVER_STATUS_WAITING:
			continue
		if st == IP.RESOLVER_STATUS_DONE:
			var ip := IP.get_resolve_item_address(sl[0])
			if ip != "" and not stun_done:
				var req := PackedByteArray([0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42])
				req.append_array(stun_tid)
				_out(ip, sl[1], req)
		IP.erase_resolve_item(sl[0])
		stun_lookups.erase(sl)

# A STUN binding response: the XOR-MAPPED-ADDRESS (or MAPPED-ADDRESS) is this socket's address on the internet.
func _on_stun(p: PackedByteArray) -> bool:
	if p.size() < 20 or p[0] != 0x01 or p[1] != 0x01 or p.slice(8, 20) != stun_tid:
		return false
	var i := 20
	while i + 4 <= p.size():
		var t := (p[i] << 8) | p[i + 1]
		var l := (p[i + 2] << 8) | p[i + 3]
		var v := p.slice(i + 4, i + 4 + l)
		if (t == 0x0020 or t == 0x0001) and v.size() >= 8 and v[1] == 0x01:
			var port := (v[2] << 8) | v[3]
			var a := [v[4], v[5], v[6], v[7]]
			if t == 0x0020:
				port ^= 0x2112
				a = [a[0] ^ 0x21, a[1] ^ 0x12, a[2] ^ 0xA4, a[3] ^ 0x42]
			if not stun_done:
				stun_done = true
				public_ip = "%d.%d.%d.%d" % a
				public_port = port
				print("[nx mp] internet address %s:%d (code %d)" % [public_ip, public_port, my_code()])
				if is_host and lobby_code == 0:
					lobby_code = my_code()
					lobby_ready.emit(lobby_code)
			return true
		i += 4 + ((l + 3) & ~3)
	return true

# Port forwarding on the router (best effort, on a thread: discovery takes seconds).
func _upnp(port: int) -> void:
	if not ClassDB.class_exists("UPNP"):
		return
	var u = ClassDB.instantiate("UPNP")
	if u.discover(2000, 2, "InternetGatewayDevice") != 0 or u.get_gateway() == null or not u.get_gateway().is_valid_gateway():
		return
	if u.add_port_mapping(port, port, "Buckshot Roulette NX", "UDP", 3600) == 0:
		upnp_ok = true
		print("[nx mp] router forwards UDP port %d (UPnP)" % port)

# ---------------------------------------------------------------- lobby

func host() -> void:
	if not open():
		return
	is_host = true
	host_id = my_id
	members = [{"id": my_id, "name": my_name}]
	if stun_done:
		lobby_code = my_code()
		call_deferred("emit_signal", "lobby_ready", lobby_code)
	else:
		# No STUN answer within a few seconds (offline, LAN only): the local address still works on the same network.
		_fallback_code.call_deferred()

func _fallback_code() -> void:
	await Engine.get_main_loop().create_timer(4.0).timeout
	if is_host and lobby_code == 0:
		for a in IP.get_local_addresses():
			if a.count(".") == 3 and not a.begins_with("127.") and not a.begins_with("169.254."):
				public_ip = a
				public_port = local_port
				break
		lobby_code = my_code()
		print("[nx mp] no internet address found: LAN code %d" % lobby_code)
		lobby_ready.emit(lobby_code)

func join(code: int) -> bool:
	var a := parse_code(code)
	if a.is_empty() or not open():
		return false
	is_host = false
	joining_code = code
	join_started_ms = Time.get_ticks_msec()
	pending_host = Vector2i(ip_to_int(a[0]), a[1])
	_knock()
	return true

# A joining player knocks on the host's code address and, when the lobby was announced on this network, on its local
# address too: whichever answers first is used.
func _knock() -> void:
	_send_raw(int_to_ip(pending_host.x), pending_host.y, T_HELLO, _hello_payload())
	var l = lan_lobbies.get(joining_code)
	if l and Time.get_ticks_msec() - l.seen <= LAN_FRESH_MS:
		_send_raw(l.ip, l.port, T_HELLO, _hello_payload())

func leave() -> void:
	for id in peers.keys():
		var p = peers[id]
		_send_raw(p.ip, p.port, T_LEAVE, PackedByteArray())
	peers.clear()
	members.clear()
	punch_targets.clear()
	is_host = false
	host_id = 0
	lobby_code = 0
	joining_code = 0
	lobby_data.clear()

# Host: let in a player whose code was entered here (their router needs to see us send to them first).
func add_punch_target(code: int) -> bool:
	var a := parse_code(code)
	if a.is_empty():
		return false
	punch_targets.append({"ip": a[0], "port": a[1], "until": Time.get_ticks_msec() + 60000})
	return true

func set_lobby_data(key: String, value: String) -> void:
	lobby_data[key] = value
	if is_host:
		_broadcast_ctrl(T_LOBBYDATA, var_to_bytes(lobby_data))

# ---------------------------------------------------------------- messages for the game

func send(target: int, data: PackedByteArray) -> bool:
	if target == my_id:
		return false
	if not is_host and target != host_id:
		# guests reach other players through the host
		var w := PackedByteArray()
		w.resize(8)
		w.encode_s64(0, target)
		w.append_array(data)
		return _send_reliable(host_id, w, true)
	return _send_reliable(target, data, false)

func next_size() -> int:
	return inbox[0][1].size() if not inbox.is_empty() else 0

func pop() -> Array:
	return inbox.pop_front() if not inbox.is_empty() else []

# ---------------------------------------------------------------- wire format
# header: magic u32, version u8, type u8, sender i64 (14 bytes), then per type:
#   DATA: seq u32, flags u8 (1 = last piece, 2 = forwarded: payload starts with the final target i64), piece bytes
#   ACK: seq u32 (everything up to and including seq arrived)

func _header(type: int) -> PackedByteArray:
	var h := PackedByteArray()
	h.resize(14)
	h.encode_u32(0, MAGIC)
	h[4] = VERSION
	h[5] = type
	h.encode_s64(6, my_id)
	return h

func _send_raw(ip: String, port: int, type: int, payload: PackedByteArray) -> void:
	var b := _header(type)
	b.append_array(payload)
	_out(ip, port, b)

func _hello_payload() -> PackedByteArray:
	return var_to_bytes({"name": my_name, "v": VERSION})

func _add_peer(id: int, ip: String, port: int, name: String) -> Dictionary:
	if not peers.has(id):
		peers[id] = {"ip": ip, "port": port, "send_seq": 1, "recv_seq": 1, "out": {}, "in_buf": {}, "asm": PackedByteArray(),
				"heard": Time.get_ticks_msec(), "name": name, "pinged": 0}
	var p = peers[id]
	p.ip = ip
	p.port = port
	p.heard = Time.get_ticks_msec()
	if name != "":
		p.name = name
	return p

func _send_reliable(target: int, data: PackedByteArray, forwarded: bool) -> bool:
	if not peers.has(target):
		return false
	var p = peers[target]
	var off := 0
	while true:
		var n := mini(PIECE, data.size() - off)
		var last := off + n >= data.size()
		var body := PackedByteArray()
		body.resize(5)
		body.encode_u32(0, p.send_seq)
		body[4] = (1 if last else 0) | (2 if forwarded else 0)
		body.append_array(data.slice(off, off + n))
		var pkt := _header(T_DATA)
		pkt.append_array(body)
		p.out[p.send_seq] = [pkt, Time.get_ticks_msec()]
		_out(p.ip, p.port, pkt)
		p.send_seq += 1
		off += n
		if last:
			break
	return true

func _broadcast_ctrl(type: int, payload: PackedByteArray) -> void:
	# control messages travel as reliable data with a one-byte type prefix (0xFF marks them)
	var b := PackedByteArray([0xFF, type])
	b.append_array(payload)
	for id in peers.keys():
		_send_reliable(id, b, false)

func _members_payload() -> PackedByteArray:
	return var_to_bytes({"members": members, "host": host_id, "code": lobby_code, "data": lobby_data})

# ---------------------------------------------------------------- per frame

func poll() -> void:
	if not bound:
		return
	var now := Time.get_ticks_msec()
	# idle: no lobby or player, nothing searched, joined or punched, and the address lookup finished (or gave up)
	var idle := peers.is_empty() and not is_host and joining_code == 0 and punch_targets.is_empty() \
			and now >= discover_until_ms and (stun_done or stun_tries >= 3)
	io_mutex.lock()
	io_idle = idle
	var got := io_in
	io_in = []
	io_mutex.unlock()
	var lan_got := []
	for g in got:
		if g[0]:
			lan_got.append(g)
			continue
		var pkt: PackedByteArray = g[1]
		var ip: String = g[2]
		var port: int = g[3]
		if pkt.size() >= 20 and pkt[0] == 0x01 and pkt[1] == 0x01:
			_on_stun(pkt)
			continue
		if pkt.size() < 14 or pkt.decode_u32(0) != MAGIC or pkt[4] != VERSION:
			continue
		_on_packet(pkt[5], pkt.decode_s64(6), pkt.slice(14), ip, port)

	# local network: lobby announcements in, ours out
	for g in lan_got:
		var pkt: PackedByteArray = g[1]
		var ip: String = g[2]
		if pkt.size() < 14 or pkt.decode_u32(0) != MAGIC or pkt[4] != VERSION:
			continue
		if pkt[5] == T_DISCOVER:
			_answer_discover(pkt.decode_s64(6), g[3], ip)
		elif pkt[5] == T_BEACON:
			_on_beacon(pkt.decode_s64(6), pkt.slice(14), ip)
	if is_host and lobby_code != 0 and now - last_beacon_ms >= BEACON_MS:
		last_beacon_ms = now
		var b := _beacon()
		# the limited broadcast, and each local network's own broadcast address (some networks and network stacks drop
		# 255.255.255.255; /24 assumed, the usual home, hotspot and Switch network)
		for dest in _broadcast_addresses():
			_out(dest, LAN_PORT, b, true)
	if not is_host and now < discover_until_ms and now - last_discover_ms >= 1000:
		last_discover_ms = now
		var q := _header(T_DISCOVER)
		for dest in _broadcast_addresses():
			_out(dest, LAN_PORT, q)
	_stun_poll()
	if not stun_done and stun_tries < 3 and now - stun_sent_ms > 3000 and stun_lookups.is_empty():
		_stun()
	var knock := now - last_knock_ms >= 250
	if knock:
		last_knock_ms = now
	# joining: keep knocking until the host answers
	if joining_code != 0 and host_id == 0:
		if now - join_started_ms > JOIN_TIMEOUT_MS:
			var code := joining_code
			joining_code = 0
			join_result.emit(code, false)
		elif knock:
			_knock()
	# host: punch toward entered player codes
	for t in punch_targets.duplicate():
		if now > t.until:
			punch_targets.erase(t)
		elif knock:
			_send_raw(t.ip, t.port, T_PUNCH, PackedByteArray())
	# resends, pings, timeouts
	for id in peers.keys():
		var p = peers[id]
		for seq in p.out.keys():
			var e = p.out[seq]
			if now - e[1] >= RESEND_MS:
				_out(p.ip, p.port, e[0])
				e[1] = now
		if now - p.pinged >= PING_MS:
			p.pinged = now
			_send_raw(p.ip, p.port, T_PING, PackedByteArray())
		if now - p.heard > TIMEOUT_MS:
			_drop(id)

# A host's lobby announcement (broadcast, or its answer to our search).
func _on_beacon(sender: int, body: PackedByteArray, ip: String) -> void:
	var info = bytes_to_var(body)
	if info is Dictionary and info.has("code") and sender != my_id:
		lan_lobbies[int(info.code)] = {"ip": ip, "port": int(info.port), "seen": Time.get_ticks_msec(),
				"members": int(info.get("members", 1)), "limit": int(info.get("limit", 4))}

# Someone searches for lobbies: answer it directly, to the socket it asked from.
func _answer_discover(sender: int, port: int, ip: String) -> void:
	if is_host and lobby_code != 0 and sender != my_id:
		_out(ip, port, _beacon())

func _on_packet(type: int, sender: int, body: PackedByteArray, ip: String, port: int) -> void:
	if sender == my_id:
		return
	match type:
		T_BEACON:
			_on_beacon(sender, body, ip)
		T_DISCOVER:
			_answer_discover(sender, port, ip)
		T_PUNCH:
			pass # opens our router for the sender; nothing else to do
		T_PING:
			if peers.has(sender):
				peers[sender].heard = Time.get_ticks_msec()
		T_HELLO:
			if not is_host:
				return
			var info = bytes_to_var(body) if body.size() > 0 else {}
			var name: String = info.get("name", "Player") if info is Dictionary else "Player"
			var fresh := not peers.has(sender)
			_add_peer(sender, ip, port, name)
			if fresh:
				for t in punch_targets.duplicate():
					if t.ip == ip:
						punch_targets.erase(t)
				members.append({"id": sender, "name": name})
				print("[nx mp] %s joined from %s:%d" % [name, ip, port])
			_send_raw(ip, port, T_WELCOME, _members_payload())
			if fresh:
				_broadcast_ctrl(T_MEMBERS, _members_payload())
				member_entered.emit(sender)
		T_WELCOME:
			if is_host or joining_code == 0:
				return
			var info = bytes_to_var(body)
			if not info is Dictionary:
				return
			var first := host_id == 0
			host_id = sender
			_add_peer(sender, ip, port, "")
			_apply_members(info)
			if first:
				lobby_code = joining_code
				join_result.emit(joining_code, true)
		T_DATA:
			_on_data(sender, body, ip, port)
		T_ACK:
			if peers.has(sender) and body.size() >= 4:
				var upto := body.decode_u32(0)
				var p = peers[sender]
				p.heard = Time.get_ticks_msec()
				for seq in p.out.keys():
					if seq <= upto:
						p.out.erase(seq)
		T_LEAVE:
			_drop(sender)

func _on_data(sender: int, body: PackedByteArray, ip: String, port: int) -> void:
	if not peers.has(sender) or body.size() < 5:
		return
	var p = peers[sender]
	p.heard = Time.get_ticks_msec()
	var seq := body.decode_u32(0)
	if seq >= p.recv_seq and not p.in_buf.has(seq):
		p.in_buf[seq] = [body[4], body.slice(5)]
	# deliver in order
	while p.in_buf.has(p.recv_seq):
		var e = p.in_buf[p.recv_seq]
		p.in_buf.erase(p.recv_seq)
		p.recv_seq += 1
		p.asm.append_array(e[1])
		if e[0] & 1:
			_deliver(sender, p.asm, (e[0] & 2) != 0)
			p.asm = PackedByteArray()
	var ack := PackedByteArray()
	ack.resize(4)
	ack.encode_u32(0, p.recv_seq - 1)
	_send_raw(ip, port, T_ACK, ack)

func _deliver(sender: int, msg: PackedByteArray, forwarded: bool) -> void:
	if forwarded:
		if msg.size() < 8:
			return
		var other := msg.decode_s64(0)
		var data := msg.slice(8)
		if is_host:
			# a guest's message for another player: other = its final target
			if other == my_id:
				inbox.append([sender, data])
				message_ready.emit()
			elif peers.has(other):
				var w := PackedByteArray()
				w.resize(8)
				w.encode_s64(0, sender)
				w.append_array(data)
				_send_reliable(other, w, true)
		else:
			# passed on by the host: other = the player who sent it
			inbox.append([other, data])
			message_ready.emit()
		return
	if msg.size() >= 2 and msg[0] == 0xFF:
		var info = bytes_to_var(msg.slice(2))
		match msg[1]:
			T_MEMBERS:
				if info is Dictionary:
					_apply_members(info)
			T_LOBBYDATA:
				if info is Dictionary:
					lobby_data = info
		return
	inbox.append([sender, msg])
	message_ready.emit()

# A member list from the host: report who came and went.
func _apply_members(info: Dictionary) -> void:
	var before := members.map(func(m): return m.id)
	members = info.get("members", [])
	lobby_data = info.get("data", {})
	var after := members.map(func(m): return m.id)
	for id in after:
		if not id in before and id != my_id:
			member_entered.emit(id)
	for id in before:
		if not id in after and id != my_id:
			member_left.emit(id)

func _drop(id: int) -> void:
	if not peers.has(id):
		return
	peers.erase(id)
	if is_host:
		for m in members.duplicate():
			if m.id == id:
				members.erase(m)
		_broadcast_ctrl(T_MEMBERS, _members_payload())
		member_left.emit(id)
	elif id == host_id:
		member_left.emit(id) # the lobby is gone with its host
