extends Node
## Stand-in for the GodotSteam singleton ("Steam") used by Buckshot Roulette.
## Registered as the autoload "Steam" so the game's scripts compile and run without Steam.
## Leaderboards and achievements are no-ops. Multiplayer lobbies and P2P messages run over SteamNet.gd (UDP between
## the players, codes instead of Steam lobby IDs); the game's own multiplayer code is unchanged.
## The same script is the PC crossplay mod's "NxSteam" (mods/pc_crossplay): there the real GodotSteam singleton exists,
## and this one takes the player's Steam ID and name from it and handles only the multiplayer calls.

signal avatar_loaded(avatar_id, size, data)
signal join_requested(lobby_id, steam_id)
signal leaderboard_find_result(handle, found)
signal leaderboard_score_uploaded(success, handle, score_details)
signal leaderboard_scores_downloaded(message, handle, result)
signal lobby_chat_update(lobby_id, changed_id, making_change_id, chat_state)
signal lobby_created(connect, lobby_id)
signal lobby_joined(lobby_id, permissions, locked, response)
signal lobby_match_list(lobbies)
signal p2p_session_connect_fail(steam_id, session_error)
signal p2p_session_request(remote_id)
signal persona_state_change(steam_id, flags)

const CHAT_MEMBER_STATE_CHANGE_ENTERED = 1
const CHAT_MEMBER_STATE_CHANGE_LEFT = 2
const CHAT_MEMBER_STATE_CHANGE_DISCONNECTED = 4
const CHAT_MEMBER_STATE_CHANGE_KICKED = 8
const CHAT_MEMBER_STATE_CHANGE_BANNED = 16

const CHAT_ROOM_ENTER_RESPONSE_SUCCESS = 1
const CHAT_ROOM_ENTER_RESPONSE_DOESNT_EXIST = 2
const CHAT_ROOM_ENTER_RESPONSE_NOT_ALLOWED = 3
const CHAT_ROOM_ENTER_RESPONSE_FULL = 4
const CHAT_ROOM_ENTER_RESPONSE_ERROR = 5
const CHAT_ROOM_ENTER_RESPONSE_BANNED = 6
const CHAT_ROOM_ENTER_RESPONSE_LIMITED = 7
const CHAT_ROOM_ENTER_RESPONSE_CLAN_DISABLED = 8
const CHAT_ROOM_ENTER_RESPONSE_COMMUNITY_BAN = 9
const CHAT_ROOM_ENTER_RESPONSE_MEMBER_BLOCKED_YOU = 10
const CHAT_ROOM_ENTER_RESPONSE_YOU_BLOCKED_MEMBER = 11

const LEADERBOARD_DATA_REQUEST_GLOBAL = 0
const LEADERBOARD_DATA_REQUEST_GLOBAL_AROUND_USER = 1
const LEADERBOARD_DATA_REQUEST_FRIENDS = 2

const LOBBY_TYPE_PRIVATE = 0
const LOBBY_TYPE_FRIENDS_ONLY = 1
const LOBBY_TYPE_PUBLIC = 2

const P2P_SEND_UNRELIABLE = 0
const P2P_SEND_RELIABLE = 2


var net: RefCounted
var real_steam: Object = null # GodotSteam, when this runs as the PC crossplay mod
var my_id := 0
var my_name := ""
var picked_name := ""
var hand_name := false # the name in nx_multiplayer.cfg was changed by hand: it stays
var lobby_id := 0
var forced_port := false

const LOBBY_DISTANCE_FILTER_CLOSE = 0
const LOBBY_DISTANCE_FILTER_DEFAULT = 1
const LOBBY_DISTANCE_FILTER_FAR = 2
const LOBBY_DISTANCE_FILTER_WORLDWIDE = 3

# In _init, not _ready: the game's own Steam script (autoload GlobalSteam) reads the id and name in its _ready, which
# runs before this autoload's.
func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if Engine.has_singleton("Steam"):
		real_steam = Engine.get_singleton("Steam")
	# a stable player id (Steam IDs are 64-bit; any unique positive number works for the game)
	var cfg := ConfigFile.new()
	var path := "user://nx_multiplayer.cfg"
	var changed := false
	if cfg.load(path) == OK:
		my_id = int(cfg.get_value("mp", "id", 0))
		my_name = String(cfg.get_value("mp", "name", ""))
		forced_port = bool(cfg.get_value("mp", "forced_port", false))
	if my_id <= 0:
		randomize()
		my_id = (randi() & 0x3FFFFFFF) * 1000003 + (randi() & 0xFFFFF) + 1
		cfg.set_value("mp", "id", my_id)
		changed = true
	if my_name == "":
		my_name = "Player %04d" % (my_id % 10000)
		cfg.set_value("mp", "name", my_name)
		changed = true
	if changed: # written once (first start), not on every start
		cfg.save(path)
	# On a Switch: the profile's nickname (read by the engine at start), unless the name in the file was changed by
	# hand. Not stored, so a different user or a renamed profile shows up as such.
	# A homebrew program is usually not told who started it: then the user picked in the Switch's user picker (stored)
	# is used. When the engine does know the user, that user comes first (another user may have picked before).
	picked_name = String(cfg.get_value("mp", "picked", ""))
	var profile := String(ProjectSettings.get_setting("nx/profile_name", "")).strip_edges()
	if profile == "":
		profile = picked_name
	hand_name = my_name != "Player %04d" % (my_id % 10000)
	if profile != "" and !hand_name:
		my_name = profile
	net = load((get_script() as Script).resource_path.get_base_dir().path_join("SteamNet.gd")).new(my_id, my_name)
	net.forced_port = forced_port
	net.lobby_ready.connect(_on_lobby_ready)
	net.join_result.connect(_on_join_result)
	net.member_entered.connect(_on_member_entered)
	net.member_left.connect(_on_member_left)

func _ready() -> void:
	pass

# Switch: the name still has to come from a profile (several users, none known): the multiplayer lobby asks once.
func nx_needs_user() -> bool:
	return OS.get_name() == "Switch" and picked_name == "" and my_name == "Player %04d" % (my_id % 10000)

# Switch: show the system's user picker and use that user's nickname from now on. False when cancelled.
func nx_pick_user() -> bool:
	if OS.get_name() != "Switch":
		return false
	var out := []
	if OS.execute("nx:select-user", [], out) != 0 or out.is_empty() or String(out[0]).strip_edges() == "":
		return false
	picked_name = String(out[0]).strip_edges()
	var cfg := ConfigFile.new()
	cfg.load("user://nx_multiplayer.cfg")
	cfg.set_value("mp", "picked", picked_name)
	cfg.save("user://nx_multiplayer.cfg")
	if hand_name:
		return true # stored for later; the hand-typed name stays in use
	my_name = picked_name
	net.my_name = picked_name
	var gs = get_node_or_null("/root/GlobalSteam")
	if gs:
		gs.set("STEAM_NAME", picked_name) # the game reads the name once at start
	return true

func _process(_delta: float) -> void:
	net.poll()

# PC crossplay mod: the real Steam ID and name (Steam is initialised by the game's own script after this one loads).
func _sync_ids() -> void:
	if real_steam and real_steam.loggedOn() and real_steam.getSteamID() > 0:
		my_id = real_steam.getSteamID()
		my_name = real_steam.getPersonaName()
		net.my_id = my_id
		net.my_name = my_name

func _on_lobby_ready(code: int) -> void:
	lobby_id = code
	lobby_created.emit(1, code)
	lobby_joined.emit(code, 0, false, CHAT_ROOM_ENTER_RESPONSE_SUCCESS)

func _on_join_result(code: int, ok: bool) -> void:
	if ok:
		lobby_id = code
	lobby_joined.emit(code, 0, false, CHAT_ROOM_ENTER_RESPONSE_SUCCESS if ok else CHAT_ROOM_ENTER_RESPONSE_DOESNT_EXIST)
	if not ok:
		var where := "+ > ONLINE" if OS.get_name() == "Switch" else "the guide, \"If someone can't join\""
		_show_join_error("The host didn't answer.\nCheck the code. If it's right, see %s." % where)

# The game says "lobby no longer exists" for every failed join; over our connection the reason is known, so the
# popup's text is replaced with it (the game fills the popup 0.1 s after the failure).
func _show_join_error(text: String) -> void:
	print("[nx mp] join failed: " + text.replace("\n", " "))
	await get_tree().create_timer(0.3, true, false, true).timeout
	var scene := get_tree().current_scene
	if scene == null:
		return
	for n in scene.find_children("*", "", true, false):
		var sc = n.get_script()
		if sc and sc.resource_path.ends_with("/MP_LobbyUI.gd"):
			if n.ui_parent_popup_window.visible:
				n.ui_label_popup.text = text
			return

func _on_member_entered(id: int) -> void:
	if lobby_id != 0:
		lobby_chat_update.emit(lobby_id, id, id, CHAT_MEMBER_STATE_CHANGE_ENTERED)

func _on_member_left(id: int) -> void:
	if lobby_id != 0:
		lobby_chat_update.emit(lobby_id, id, id, CHAT_MEMBER_STATE_CHANGE_LEFT)

# The Switch port's menu: this player's own code (for a host whose router needs it) and letting a player in by code.
func nx_my_code() -> int:
	return net.my_code()

func nx_add_player_code(code: int) -> bool:
	return net.add_punch_target(code)

func nx_open() -> void:
	net.open()

# "My router forwards port 41950" (a port forwarded by hand): codes always carry the game's own port.
func nx_forced_port() -> bool:
	return forced_port

func nx_set_forced_port(on: bool) -> void:
	if on == forced_port:
		return
	forced_port = on
	net.forced_port = on
	var cfg := ConfigFile.new()
	cfg.load("user://nx_multiplayer.cfg")
	cfg.set_value("mp", "forced_port", on)
	cfg.save("user://nx_multiplayer.cfg")

func steamInit(_retrieve_stats := true, _app_id := 0, _embed_callbacks := false) -> Dictionary:
	return {"status": 1, "verbal": "Steam stand-in (multiplayer over codes)"}

func run_callbacks() -> void: pass
func loggedOn() -> bool: return true
func getSteamID() -> int:
	_sync_ids()
	return my_id
func getPersonaName() -> String:
	_sync_ids()
	return my_name
func getFriendPersonaName(id = 0) -> String:
	if id == my_id:
		return my_name
	for m in net.members:
		if m.id == id:
			return m.name
	return real_steam.getFriendPersonaName(id) if real_steam else "Player"
func getPlayerAvatar(_size = 2, _id = 0) -> void: pass
func isSteamRunningOnSteamDeck() -> bool: return false
func activateGameOverlayInviteDialog(_lobby = 0) -> void: pass

func setAchievement(_name) -> bool: return false
func clearAchievement(_name) -> bool: return false
func storeStats() -> bool: return false

func findLeaderboard(_name) -> void: pass
func setLeaderboardDetailsMax(_m = 0) -> int: return 0
func uploadLeaderboardScore(_score = 0, _keep_best = true, _details = PackedInt32Array(), _handle = 0) -> void: pass
func downloadLeaderboardEntries(_start = 0, _end = 0, _type = 0, _handle = 0) -> void: pass
func getLeaderboardEntryCount(_handle = 0) -> int: return 0

func createLobby(_type = 0, _max = 2) -> void:
	_sync_ids()
	net.leave()
	lobby_id = 0
	if not net.open():
		call_deferred("emit_signal", "lobby_created", 2, 0) # no network: the game shows its own error
		return
	net.host()

func joinLobby(id = 0) -> void:
	_sync_ids()
	net.leave()
	lobby_id = 0
	if not net.join(int(id)):
		call_deferred("emit_signal", "lobby_joined", int(id), 0, false, CHAT_ROOM_ENTER_RESPONSE_DOESNT_EXIST)
		if net.parse_code(int(id)).is_empty():
			_show_join_error("That isn't a lobby code.\nCheck the 18 digits and try again.")
		else:
			_show_join_error("No network connection.\nCheck that you're online and try again.")

func leaveLobby(_id = 0) -> void:
	net.leave()
	lobby_id = 0
# Lobby search: the lobbies announced on the local network (LAN). Online lobbies are joined with their code.
func requestLobbyList() -> void:
	net.open()
	net.discover()
	await get_tree().create_timer(1.5, true, false, true).timeout # announcements come every second; asked hosts answer at once
	lobby_match_list.emit(net.lan_codes())
func addRequestLobbyListDistanceFilter(_f = 0) -> void: pass
func addRequestLobbyListResultCountFilter(_c = 0) -> void: pass
func getLobbyData(id = 0, key = "") -> String:
	var l = net.lan_lobbies.get(int(id))
	if l and int(id) != lobby_id:
		match String(key):
			"member_count": return str(l.members)
			"player_limit": return str(l.limit)
		return ""
	return String(net.lobby_data.get(key, ""))
func setLobbyData(_id = 0, key = "", value = "") -> bool:
	if not net.is_host:
		return false
	net.set_lobby_data(String(key), String(value))
	return true
func setLobbyJoinable(_id = 0, _j = true) -> bool: return true
func setLobbyType(_id = 0, _t = 0) -> bool: return true
func setLobbyMemberLimit(_id = 0, _l = 0) -> bool: return true
func getLobbyOwner(_id = 0) -> int: return net.host_id
func getNumLobbyMembers(_id = 0) -> int: return net.members.size()
func getLobbyMemberByIndex(_id = 0, i = 0) -> int: return int(net.members[i].id) if i >= 0 and i < net.members.size() else 0

func acceptP2PSessionWithUser(_id = 0) -> bool: return true
func allowP2PPacketRelay(_a = true) -> bool: return true
func closeP2PSessionWithUser(_id = 0) -> bool: return true
func getAvailableP2PPacketSize(_ch = 0) -> int: return net.next_size()
func readP2PPacket(_size = 0, _ch = 0) -> Dictionary:
	var m: Array = net.pop()
	if m.is_empty():
		return {}
	return {"data": m[1], "steam_id_remote": m[0], "remote_steam_id": m[0], "size": m[1].size()}
func sendP2PPacket(id = 0, data = PackedByteArray(), _type = 0, _ch = 0) -> bool: return net.send(int(id), data)
