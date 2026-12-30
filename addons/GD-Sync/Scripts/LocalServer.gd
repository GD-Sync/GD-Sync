extends Node

#Copyright (c) 2023-present GD-Sync.
#All rights reserved.
#
#Redistribution and use in source and binary forms, with or without modification,
#are permitted provided that the following conditions are met:
#
#1. Redistributions of source code must retain the above copyright notice,
#   this list of conditions and the following disclaimer.
#
#2. Redistributions in binary form must reproduce the above copyright notice,
#   this list of conditions and the following disclaimer in the documentation
#   and/or other materials provided with the distribution.
#
#3. Neither the name of the copyright holder nor the names of its contributors may
#   be used to endorse or promote products derived from this software without
#   specific prior written permission.
#
#THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY
#EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
#OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT
#SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
#INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
#TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR
#BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
#CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN
#ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
#SUCH DAMAGE.

var min_port_range : int = 42354
var max_port_range : int = min_port_range + 20
var min_game_port : int = 42400
var max_game_port : int = min_game_port + 20

var GDSync
var connection_controller
var request_processor
var session_controller
var logger

var local_lobby_name : String = ""
var local_lobby_password : String = ""
var local_lobby_public : bool = false
var local_lobby_open : bool = true
var local_lobby_player_limit : int = 0
var local_lobby_port : int = -1

var local_lobby_data : Dictionary = {}
var local_lobby_tags : Dictionary = {}
var local_owner_cache : Dictionary = {}

const _UNRELIABLE_WIRE_LIMIT : int = 1200

var local_server : ENetMultiplayerPeer = ENetMultiplayerPeer.new()
var local_peer : PacketPeerUDP = PacketPeerUDP.new()
var local_lobby_timer : Timer = Timer.new()

var found_lobbies : Dictionary = {}

var peer_client_table : Dictionary = {}
var lobby_client_table : Dictionary = {}
var banned_usernames : Dictionary = {}
var banned_client_ids : Dictionary = {}
var _lobby_host_id : int = -1
var _creating_local_lobby : bool = false
var _lobby_generation : int = 0
var _broadcast_cursor : int = 0
var _broadcast_failures : Dictionary = {}

const _LOBBY_TTL_SEC : float = 3.0
const _NAME_PROBE_SEC : float = 1.25

class Client extends RefCounted:
	var valid : bool = false
	var client_id : int = -1
	var peer_id : int = -1
	var peer : ENetPacketPeer
	var username : String
	var player_data : Dictionary = {}
	
	var requests_RUDP : Array = []
	var requests_UDP : Array = []
	var lobby_targets : Array = []
	
	func construct_lobby_targets(clients : Dictionary) -> void:
		lobby_targets = clients.values()
		lobby_targets.erase(self)
	
	func collect_player_data() -> Dictionary:
		var data : Dictionary = player_data.duplicate()
		data["ID"] = client_id
		data["Username"] = username
		return data

func _ready() -> void:
	GDSync = get_node("/root/GDSync")
	name = "LocalServer"
	connection_controller = GDSync._connection_controller
	request_processor = GDSync._request_processor
	session_controller = GDSync._session_controller
	logger = GDSync._logger
	
	_bind_local_server_signals()
	
	local_lobby_timer.wait_time = 0.5
	local_lobby_timer.timeout.connect(perform_local_scan)
	add_child(local_lobby_timer)
	
	set_process(false)

func reset_multiplayer() -> void:
	logger.write_log("Closing local multiplayer.", "[LocalServer]")
	_lobby_generation += 1
	_creating_local_lobby = false
	_broadcast_cursor = 0
	_broadcast_failures.clear()
	local_peer.close()
	local_lobby_timer.stop()
	set_process(false)
	
	found_lobbies.clear()
	
	clear_lobby_data()

func clear_lobby_data() -> void:
	logger.write_log("Clear lobby data.", "[LocalServer]")
	_clear_lobby_state()
	local_server.close()

func _clear_lobby_state() -> void:
	local_lobby_name = ""
	local_lobby_password = ""
	local_lobby_public = false
	local_lobby_open = true
	local_lobby_player_limit = 0
	local_lobby_port = -1
	local_lobby_data.clear()
	local_lobby_tags.clear()
	local_owner_cache.clear()
	peer_client_table.clear()
	lobby_client_table.clear()
	banned_usernames.clear()
	banned_client_ids.clear()
	_lobby_host_id = -1

func _bind_local_server_signals() -> void:
	if !local_server.peer_connected.is_connected(peer_connected):
		local_server.peer_connected.connect(peer_connected)
	if !local_server.peer_disconnected.is_connected(peer_disconnected):
		local_server.peer_disconnected.connect(peer_disconnected)

func _close_lobby_server() -> void:
	logger.write_log("Closing local lobby server.", "[LocalServer]")
	set_process(false)
	if local_lobby_name != "":
		found_lobbies.erase(local_lobby_name)
	_clear_lobby_state()
	local_server.close()
	local_server = ENetMultiplayerPeer.new()
	_bind_local_server_signals()

func leave_local_lobby() -> void:
	if local_lobby_name == "":
		return
	logger.write_log("Leaving hosted local lobby.", "[LocalServer]")
	for client_id in lobby_client_table:
		var other_client : Client = lobby_client_table[client_id]
		if other_client.client_id != GDSync.get_client_id():
			send_message(ENUMS.MESSAGE_TYPE.KICKED, other_client)
	_flush_outgoing_requests()
	_close_lobby_server()

func start_local_peer() -> bool:
	logger.write_log("Starting local peer.", "[LocalServer]")
	local_peer.close()
	local_peer = PacketPeerUDP.new()
	local_peer.set_broadcast_enabled(true)
	for port in range(min_port_range, max_port_range):
		var bind_error : int = local_peer.bind(port, "0.0.0.0")
		if bind_error == OK:
			logger.write_log("Local peer binded to port. <"+str(port)+">", "[LocalServer]")
			local_lobby_timer.start()
			return true
	
	logger.write_error("Local peer was unable to bind to a port.", "[LocalServer]")
	return false

func _bind_game_server() -> int:
	for port in range(min_game_port, max_game_port):
		local_server.close()
		local_server = ENetMultiplayerPeer.new()
		if local_server.create_server(port) == OK:
			_bind_local_server_signals()
			logger.write_log("Local lobby server binded to port. <"+str(port)+">", "[LocalServer]")
			return port
	_bind_local_server_signals()
	return -1

func create_local_lobby(name : String, password : String = "", public : bool = true, player_limit : int = 0, tags : Dictionary = {}, data : Dictionary = {}) -> void:
	logger.write_log("Creating local lobby.", "[LocalServer]")
	var result : int = -1
	
	if name.length() < 3: result = ENUMS.LOBBY_CREATION_ERROR.NAME_TOO_SHORT
	elif name.length() > 32: result = ENUMS.LOBBY_CREATION_ERROR.NAME_TOO_LONG
	elif password.length() > 16: result = ENUMS.LOBBY_CREATION_ERROR.PASSWORD_TOO_LONG
	elif var_to_bytes(tags).size() > 2048: result = ENUMS.LOBBY_CREATION_ERROR.TAGS_TOO_LARGE
	elif var_to_bytes(data).size() > 2048: result = ENUMS.LOBBY_CREATION_ERROR.DATA_TOO_LARGE
	
	if result != -1:
		GDSync.lobby_creation_failed.emit.call_deferred(name, result)
		return
	if _creating_local_lobby or local_lobby_name != "":
		GDSync.lobby_creation_failed.emit.call_deferred(name, ENUMS.LOBBY_CREATION_ERROR.LOBBY_ALREADY_EXISTS)
		return
	if !local_peer.is_bound():
		GDSync.lobby_creation_failed.emit.call_deferred(name, ENUMS.LOBBY_CREATION_ERROR.LOCAL_PORT_ERROR)
		return
	
	_creating_local_lobby = true
	var generation : int = _lobby_generation
	var probe_deadline : int = Time.get_ticks_msec() + int(_NAME_PROBE_SEC * 1000.0)
	while true:
		if generation != _lobby_generation:
			_creating_local_lobby = false
			return
		_ingest_local_broadcasts()
		if _network_name_taken(name) or Time.get_ticks_msec() >= probe_deadline:
			break
		await get_tree().create_timer(0.25).timeout
	_creating_local_lobby = false
	if generation != _lobby_generation:
		return
	if !local_peer.is_bound():
		GDSync.lobby_creation_failed.emit.call_deferred(name, ENUMS.LOBBY_CREATION_ERROR.LOCAL_PORT_ERROR)
		return
	if _network_name_taken(name) or local_lobby_name != "":
		GDSync.lobby_creation_failed.emit.call_deferred(name, ENUMS.LOBBY_CREATION_ERROR.LOBBY_ALREADY_EXISTS)
		return
	
	var bound_port : int = _bind_game_server()
	if bound_port < 0:
		GDSync.lobby_creation_failed.emit.call_deferred(name, ENUMS.LOBBY_CREATION_ERROR.LOCAL_PORT_ERROR)
		return
	
	local_lobby_name = name
	local_lobby_password = password
	local_lobby_public = public
	local_lobby_player_limit = player_limit
	local_lobby_port = bound_port
	local_lobby_tags = tags
	local_lobby_data = data
	
	_store_local_lobby()
	_send_local_broadcast()
	
	_lobby_host_id = GDSync.get_client_id()
	connection_controller.set_host(_lobby_host_id)
	session_controller.lobby_created()
	
	set_process(true)
	GDSync.lobby_created.emit.call_deferred(name)

func join_lobby(name : String, password : String) -> void:
	logger.write_log("Joining local lobby. <"+name+">", "[LocalServer]")
	
	var tries : int = 0
	while tries < 10:
		_ingest_local_broadcasts()
		_remove_lost_lobbies()
		if found_lobbies.has(name):
			var lobby_data : Dictionary = found_lobbies[name]
			var lobby_ip : String = str(lobby_data.get("IP", ""))
			var lobby_port : int = int(lobby_data.get("Port", -1))
			if lobby_ip.is_empty() or lobby_port <= 0:
				found_lobbies.erase(name)
			else:
				var connect_err : int = connection_controller.connect_to_local_server(lobby_ip, lobby_port)
				if connect_err == OK:
					logger.write_log("Connected to local lobby host.", "[LocalServer]")
					request_processor.send_client_id()
					session_controller.broadcast_player_data()
					request_processor.create_join_lobby_request(name, password)
					return
				logger.write_error("Unable to connect to discovered lobby. <"+lobby_ip+">", "[LocalServer]")
				found_lobbies.erase(name)
		else:
			logger.write_error("Local lobby not found. <"+name+">", "[LocalServer]")
		tries += 1
		if tries >= 10:
			break
		await get_tree().create_timer(0.5).timeout
	
	session_controller.lobby_join_failed(name)
	GDSync.lobby_join_failed.emit.call_deferred(name, ENUMS.LOBBY_JOIN_ERROR.LOBBY_DOES_NOT_EXIST)

func get_public_lobbies(tags : Dictionary = {}) -> void:
	_update_found_lobbies()
	var lobbies : Array = []
	for lobby_data in found_lobbies.values():
		if bool(lobby_data.get("Public", false)) and _lobby_matches_tags(lobby_data, tags):
			lobbies.append(lobby_data.duplicate(true))
	
	GDSync.lobbies_received.emit.call_deferred(lobbies)

func _lobby_matches_tags(lobby_data : Dictionary, tags : Dictionary) -> bool:
	if tags.is_empty():
		return true
	var lobby_tags = lobby_data.get("Tags", {})
	if typeof(lobby_tags) != TYPE_DICTIONARY:
		return false
	for key in tags:
		if !lobby_tags.has(key) or lobby_tags[key] != tags[key]:
			return false
	return true

func get_public_lobby(lobby_name : String) -> void:
	_update_found_lobbies()
	for lobby_data in found_lobbies.values():
		if bool(lobby_data.get("Public", false)) and str(lobby_data.get("Name", "")) == lobby_name:
			GDSync.lobby_received.emit.call_deferred(lobby_data.duplicate(true))
			return
	
	GDSync.lobby_received.emit.call_deferred({})

func _update_found_lobbies() -> void:
	_ingest_local_broadcasts()
	_remove_lost_lobbies()
	_store_local_lobby()

func _network_name_taken(lobby_name : String) -> bool:
	if lobby_name == local_lobby_name or !found_lobbies.has(lobby_name):
		return false
	var lobby_data : Dictionary = found_lobbies[lobby_name]
	if !lobby_data.has("DetectionTime"):
		return true
	return Time.get_unix_time_from_system() - float(lobby_data["DetectionTime"]) <= _LOBBY_TTL_SEC

func _as_ipv4(ip : String) -> String:
	var text : String = ip.strip_edges()
	if text.begins_with("::ffff:"):
		var mapped : String = text.substr(7)
		if _is_ipv4(mapped):
			return mapped
	return text

func _is_ipv4(ip : String) -> bool:
	if ip.contains(":"):
		return false
	var parts : PackedStringArray = ip.split(".")
	if parts.size() != 4:
		return false
	for part in parts:
		if !part.is_valid_int():
			return false
		var value : int = int(part)
		if value < 0 or value > 255:
			return false
	return true

func _is_local_address(ip : String) -> bool:
	var normalized : String = _as_ipv4(ip)
	if normalized == "127.0.0.1" or normalized == "::1" or normalized == "0.0.0.0":
		return true
	for address in IP.get_local_addresses():
		if _as_ipv4(str(address)) == normalized:
			return true
	return false

func _is_own_broadcast(lobby_data : Dictionary, server_ip : String) -> bool:
	if local_lobby_name == "" or local_lobby_port < 0:
		return false
	if str(lobby_data.get("Name", "")) != local_lobby_name:
		return false
	if int(lobby_data.get("Port", -1)) != local_lobby_port:
		return false
	return _is_local_address(server_ip)

func _is_lan_address(ip : String) -> bool:
	if !_is_ipv4(ip):
		return false
	var parts : PackedStringArray = ip.split(".")
	var first : int = int(parts[0])
	var second : int = int(parts[1])
	if first == 10:
		return true
	if first == 192 and second == 168:
		return true
	if first == 172 and second >= 16 and second <= 31:
		return true
	return false

func _get_broadcast_addresses() -> PackedStringArray:
	var targets : PackedStringArray = PackedStringArray()
	targets.append("127.0.0.1")
	for address in IP.get_local_addresses():
		var ip : String = _as_ipv4(str(address))
		if !_is_lan_address(ip):
			continue
		var parts : PackedStringArray = ip.split(".")
		parts[3] = "255"
		var directed : String = ".".join(parts)
		if !targets.has(directed):
			targets.append(directed)
	targets.append("255.255.255.255")
	return targets

func _store_local_lobby() -> void:
	if local_lobby_name == "":
		return
	var lobby_dict : Dictionary = get_lobby_dictionary()
	var previous : Dictionary = found_lobbies.get(local_lobby_name, {})
	var ip : String = str(previous.get("IP", "127.0.0.1"))
	if ip.is_empty():
		ip = "127.0.0.1"
	lobby_dict["IP"] = ip
	lobby_dict["DetectionTime"] = Time.get_unix_time_from_system()
	found_lobbies[local_lobby_name] = lobby_dict

func _remove_lost_lobbies() -> void:
	var now : float = Time.get_unix_time_from_system()
	var expired : Array = []
	for lobby_name in found_lobbies:
		if str(lobby_name) == local_lobby_name:
			continue
		var lobby_data : Dictionary = found_lobbies[lobby_name]
		if !lobby_data.has("DetectionTime") or now - float(lobby_data["DetectionTime"]) > _LOBBY_TTL_SEC:
			expired.append(lobby_name)
	for lobby_name in expired:
		found_lobbies.erase(lobby_name)
		logger.write_log("Local lobby lost. <"+str(lobby_name)+">", "[LocalServer]")

func _ingest_local_broadcasts() -> void:
	if !local_peer.is_bound():
		return
	var now : float = Time.get_unix_time_from_system()
	while local_peer.get_available_packet_count() > 0:
		var bytes : PackedByteArray = local_peer.get_packet()
		var server_ip : String = _as_ipv4(local_peer.get_packet_ip())
		var source_port : int = local_peer.get_packet_port()
		if bytes.is_empty() or server_ip.is_empty() or source_port <= 0:
			continue
		var parsed = bytes_to_var(bytes)
		if typeof(parsed) != TYPE_DICTIONARY or !parsed.has("Name"):
			continue
		var lobby_data : Dictionary = parsed
		var heard_name : String = str(lobby_data["Name"])
		if heard_name.is_empty():
			continue
		if _is_own_broadcast(lobby_data, server_ip):
			if found_lobbies.has(heard_name):
				found_lobbies[heard_name]["DetectionTime"] = now
			continue
		if local_lobby_name != "" and heard_name == local_lobby_name:
			continue
		var game_port : int = int(lobby_data.get("Port", -1))
		if game_port <= 0:
			continue
		lobby_data["Name"] = heard_name
		lobby_data["IP"] = server_ip
		lobby_data["Port"] = game_port
		lobby_data["DetectionTime"] = now
		if !found_lobbies.has(heard_name):
			logger.write_log("Discovered local lobby. <"+server_ip+"><"+heard_name+">", "[LocalServer]")
		found_lobbies[heard_name] = lobby_data

func _send_local_broadcast() -> void:
	if local_lobby_name == "" or !local_peer.is_bound():
		return
	var payload : PackedByteArray = var_to_bytes(get_lobby_dictionary())
	var span : int = max_port_range - min_port_range
	if span <= 0:
		return
	var start : int = _broadcast_cursor % span
	_broadcast_cursor = (_broadcast_cursor + 1) % span
	var socket_busy : bool = false
	for address in _get_broadcast_addresses():
		if socket_busy:
			break
		for offset in span:
			var port : int = min_port_range + ((start + offset) % span)
			if local_peer.set_dest_address(address, port) != OK:
				continue
			var send_error : int = local_peer.put_packet(payload)
			if send_error == OK:
				_broadcast_failures.erase(address)
				continue
			if send_error == ERR_BUSY:
				socket_busy = true
				break
			if !_broadcast_failures.has(address):
				_broadcast_failures[address] = true
				logger.write_error("Local lobby broadcast failed. <"+address+"><"+str(send_error)+">", "[LocalServer]")

func perform_local_scan() -> void:
	local_lobby_timer.start()
	_ingest_local_broadcasts()
	_remove_lost_lobbies()
	_store_local_lobby()
	_send_local_broadcast()

func is_local_server() -> bool:
	return local_lobby_name != ""

func peer_connected(id : int) -> void:
	logger.write_log("Peer connected.", "[LocalServer]")
	var client : Client = Client.new()
	client.peer = local_server.get_peer(id)
	client.peer_id = id
	if client.peer != null:
		client.peer.throttle_configure(5000, 2, 0)
	peer_client_table[id] = client

func peer_disconnected(id : int) -> void:
	logger.write_log("Peer disconnected.", "[LocalServer]")
	if peer_client_table.has(id):
		var client : Client = peer_client_table[id]
		leave_lobby_request(client)

func _take_unreliable_batch(requests : Array) -> Array:
	var fit : int = 1
	var lo : int = 1
	var hi : int = requests.size()
	while lo <= hi:
		var mid : int = (lo + hi) >> 1
		if var_to_bytes(requests.slice(0, mid)).size() <= _UNRELIABLE_WIRE_LIMIT:
			fit = mid
			lo = mid + 1
		else:
			hi = mid - 1
	var batch : Array = []
	for i in fit:
		batch.append(requests[i])
	for i in fit:
		requests.pop_front()
	return batch

func _flush_outgoing_requests() -> void:
	if local_server.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	for peer in peer_client_table:
		var client : Client = peer_client_table[peer]
		if client.requests_RUDP.size() > 0:
			local_server.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
			local_server.set_target_peer(client.peer_id)
			local_server.put_packet(var_to_bytes(client.requests_RUDP))
			client.requests_RUDP.clear()
		if client.requests_UDP.size() > 0:
			local_server.transfer_mode = MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED
			local_server.set_target_peer(client.peer_id)
			var unreliable_packets : int = 8
			while unreliable_packets > 0 and client.requests_UDP.size() > 0:
				unreliable_packets -= 1
				local_server.put_packet(var_to_bytes(_take_unreliable_batch(client.requests_UDP)))
	local_server.poll()

func _process(delta: float) -> void:
	match(local_server.get_connection_status()):
		MultiplayerPeer.CONNECTION_DISCONNECTED:
			return
		MultiplayerPeer.CONNECTION_CONNECTING:
			local_server.poll()
		MultiplayerPeer.CONNECTION_CONNECTED:
			local_server.poll()
			_flush_outgoing_requests()
			
			while local_server.get_available_packet_count() > 0:
				var channel : int = local_server.get_packet_channel()
				var peer_id : int = local_server.get_packet_peer()
				var bytes : PackedByteArray = local_server.get_packet()
				
				if !peer_client_table.has(peer_id):
					continue
				
				var from : Client = peer_client_table[peer_id]
				var message : Dictionary = bytes_to_var(bytes)
				
				if message.has(ENUMS.PACKET_VALUE.SERVER_REQUESTS):
					for request in message[ENUMS.PACKET_VALUE.SERVER_REQUESTS]:
						var request_type : int = request[ENUMS.DATA.REQUEST_TYPE]
						logger.write_log("Received server request. <"+str(from.client_id)+"><"+str(ENUMS.REQUEST_TYPE.keys()[request_type])+"><"+str(request)+">", "[LocalServer]")
						match(request_type):
							ENUMS.REQUEST_TYPE.SET_CLIENT_ID:
								from.client_id = request[ENUMS.DATA.NAME]
							ENUMS.REQUEST_TYPE.JOIN_LOBBY:
								join_lobby_request(from, request)
							ENUMS.REQUEST_TYPE.LEAVE_LOBBY:
								leave_lobby_request(from)
							ENUMS.REQUEST_TYPE.OPEN_LOBBY:
								open_lobby_request(from, request)
							ENUMS.REQUEST_TYPE.CLOSE_LOBBY:
								close_lobby_request(from, request)
							ENUMS.REQUEST_TYPE.SET_GDSYNC_OWNER:
								set_owner_request(from, request)
							ENUMS.REQUEST_TYPE.SET_LOBBY_TAG:
								set_lobby_tag_request(from, request)
							ENUMS.REQUEST_TYPE.ERASE_LOBBY_TAG:
								erase_lobby_tag_request(from, request)
							ENUMS.REQUEST_TYPE.SET_LOBBY_DATA:
								set_lobby_data_request(from, request)
							ENUMS.REQUEST_TYPE.ERASE_LOBBY_DATA:
								erase_lobby_data_request(from, request)
							ENUMS.REQUEST_TYPE.SET_LOBBY_VISIBILITY:
								set_lobby_visibility_request(from, request)
							ENUMS.REQUEST_TYPE.SET_PLAYER_USERNAME:
								set_player_username_request(from, request)
							ENUMS.REQUEST_TYPE.SET_PLAYER_DATA:
								set_player_data_request(from, request)
							ENUMS.REQUEST_TYPE.ERASE_PLAYER_DATA:
								erase_player_data_request(from, request)
							ENUMS.REQUEST_TYPE.KICK_PLAYER:
								kick_player(from, request)
							ENUMS.REQUEST_TYPE.BAN_PLAYER:
								ban_player(from, request)
							ENUMS.REQUEST_TYPE.CHANGE_PASSWORD:
								change_password(from, request)
							ENUMS.REQUEST_TYPE.CHANGE_LOBBY_NAME:
								change_lobby_name(from, request)
				
				if message.has(ENUMS.PACKET_VALUE.CLIENT_REQUESTS):
					for request in message[ENUMS.PACKET_VALUE.CLIENT_REQUESTS]:
						broadcast_request(request, from, channel == 0)

const _TARGET_CLIENT_ID_MASK : int = 0x3FFFFFFF
const _TARGET_PERMISSION_SHIFT : int = 30

func _decode_target_client(encoded : int) -> int:
	var id_part : int = encoded & _TARGET_CLIENT_ID_MASK
	return -1 if id_part == _TARGET_CLIENT_ID_MASK else id_part

func broadcast_request(request : Array, from : Client, reliable : bool) -> void:
	if !from.valid: return
	
	request = request_processor.stamp_caller_id(request, from.client_id)
	var peers : Array = get_target_peers(request, from)
	for client in peers:
		put_request(request, client, reliable)

func get_target_peers(request : Array, from : Client) -> Array:
	var targets : Array = []
	if from.valid:
		var encoded_target : int = int(request[int(ENUMS.DATA.TARGET_CLIENT)])
		var target_client : int = _decode_target_client(encoded_target)
		if target_client >= 0:
			if lobby_client_table.has(target_client):
				targets.append(lobby_client_table[target_client])
		else:
			return from.lobby_targets
	return targets

func send_message(message : int, client : Client, value = null, value2 = null, value3 = null) -> void:
	if client == null:
		return
	if message == ENUMS.MESSAGE_TYPE.LOBBY_CREATION_FAILED or message == ENUMS.MESSAGE_TYPE.LOBBY_JOIN_FAILED:
		_send_message_later(message, client, value, value2, value3)
		return
	_send_message_now(message, client, value, value2, value3)

func _send_message_later(message : int, client : Client, value = null, value2 = null, value3 = null) -> void:
	await get_tree().create_timer(0.5).timeout
	if client == null or !is_instance_valid(client):
		return
	_send_message_now(message, client, value, value2, value3)

func _send_message_now(message : int, client : Client, value = null, value2 = null, value3 = null) -> void:
	if client == null:
		return
	if value3 != null:
		put_request([
			int(ENUMS.REQUEST_TYPE.MESSAGE),
			message,
			value,
			value2,
			value3
		], client, true)
	elif value2 != null:
		put_request([
			int(ENUMS.REQUEST_TYPE.MESSAGE),
			message,
			value,
			value2
		], client, true)
	elif value != null:
		put_request([
			int(ENUMS.REQUEST_TYPE.MESSAGE),
			message,
			value
		], client, true)
	else:
		put_request([
			int(ENUMS.REQUEST_TYPE.MESSAGE),
			message
		], client, true)

func put_request(request : Array, client : Client, reliable : bool) -> void:
	if reliable:
		client.requests_RUDP.append(request)
	else:
		client.requests_UDP.append(request)

func join_lobby_request(from : Client, request : Array) -> void:
	if local_lobby_name == "": return
	
	if !local_lobby_open:
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_JOIN_FAILED, from, local_lobby_name, ENUMS.LOBBY_JOIN_ERROR.LOBBY_IS_CLOSED)
		return
	if local_lobby_player_limit > 0 and lobby_client_table.size() >= local_lobby_player_limit:
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_JOIN_FAILED, from, local_lobby_name, ENUMS.LOBBY_JOIN_ERROR.LOBBY_IS_FULL)
		return
	
	var password : String = request[ENUMS.LOBBY_DATA.PASSWORD]
	if local_lobby_password != "" and password != local_lobby_password:
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_JOIN_FAILED, from, local_lobby_name, ENUMS.LOBBY_JOIN_ERROR.INCORRECT_PASSWORD)
		return
	
	if connection_controller.UNIQUE_USERNAMES:
		for client in lobby_client_table.values():
			if client.username == from.username:
				send_message(ENUMS.MESSAGE_TYPE.LOBBY_JOIN_FAILED, from, local_lobby_name, ENUMS.LOBBY_JOIN_ERROR.DUPLICATE_USERNAME)
				return
	if banned_client_ids.has(from.client_id) or (!from.username.is_empty() and banned_usernames.has(from.username)):
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_JOIN_FAILED, from, local_lobby_name, ENUMS.LOBBY_JOIN_ERROR.BANNED)
		return
	
	from.valid = true
	lobby_client_table[from.client_id] = from
	
	send_message(ENUMS.MESSAGE_TYPE.LOBBY_JOINED, from, local_lobby_name)
	send_message(ENUMS.MESSAGE_TYPE.HOST_CHANGED, from, GDSync.get_client_id())
	send_message(ENUMS.MESSAGE_TYPE.LOBBY_DATA_RECEIVED, from, get_lobby_dictionary(true))
	
	for client_id in lobby_client_table:
		var client : Client = lobby_client_table[client_id]
		client.construct_lobby_targets(lobby_client_table)
		
		if client != from:
			send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_RECEIVED, client, from.collect_player_data())
			send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_RECEIVED, from, client.collect_player_data())
			send_message(ENUMS.MESSAGE_TYPE.CLIENT_JOINED, client, from.client_id)
		
		send_message(ENUMS.MESSAGE_TYPE.CLIENT_JOINED, from, client.client_id)
	
	for node_path in local_owner_cache:
		send_message(ENUMS.MESSAGE_TYPE.SET_GDSYNC_OWNER, from, node_path, local_owner_cache[node_path])

func leave_lobby_request(from : Client) -> void:
	logger.write_log(" <"+str(from.client_id)+">", "[LocalServer]")
	if lobby_client_table.has(from.client_id):
		lobby_client_table.erase(from.client_id)
		
		if from.client_id != GDSync.get_client_id():
			for client_id in lobby_client_table:
				var other_client : Client = lobby_client_table[client_id]
				other_client.construct_lobby_targets(lobby_client_table)
				
				if other_client != from:
					send_message(ENUMS.MESSAGE_TYPE.CLIENT_LEFT, other_client, from.client_id)
		else:
			for client_id in lobby_client_table:
				var other_client : Client = lobby_client_table[client_id]
				if other_client != from:
					send_message(ENUMS.MESSAGE_TYPE.KICKED, other_client, "The host left")
			_flush_outgoing_requests()
			_close_lobby_server()
			return
	
	if peer_client_table.has(from.peer_id):
		peer_client_table.erase(from.peer_id)
	
	var enet_peer : ENetPacketPeer = local_server.get_peer(from.peer_id)
	if enet_peer != null and enet_peer.get_state() != ENetPacketPeer.STATE_DISCONNECTED:
		local_server.disconnect_peer(from.peer_id)

func open_lobby_request(from : Client, request : Array) -> void:
	if !from.valid: return
	local_lobby_open = true

func close_lobby_request(from : Client, request : Array) -> void:
	if !from.valid: return
	local_lobby_open = false

func set_owner_request(from : Client, request : Array) -> void:
	if !from.valid: return
	
	var node_path = request[ENUMS.DATA.NAME]
	var owner = request[ENUMS.DATA.VALUE]
	if owner == null or owner == -1:
		if local_owner_cache.has(node_path):
			local_owner_cache.erase(node_path)
	else:
		local_owner_cache[node_path] = owner
	
	for client_id in lobby_client_table:
		send_message(ENUMS.MESSAGE_TYPE.SET_GDSYNC_OWNER, lobby_client_table[client_id], node_path, owner)

func set_lobby_tag_request(from : Client, request : Array) -> void:
	var key = request[ENUMS.LOBBY_DATA.NAME]
	var value = request[ENUMS.LOBBY_DATA.VALUE]
	
	local_lobby_tags[key] = value
	
	for client in lobby_client_table.values():
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_DATA_RECEIVED, client, get_lobby_dictionary(true))
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_TAGS_CHANGED, client, key)

func erase_lobby_tag_request(from : Client, request : Array) -> void:
	var key = request[ENUMS.LOBBY_DATA.NAME]
	
	if local_lobby_tags.has(key):
		local_lobby_tags.erase(key)
		for client in lobby_client_table.values():
			send_message(ENUMS.MESSAGE_TYPE.LOBBY_DATA_RECEIVED, client, get_lobby_dictionary(true))
			send_message(ENUMS.MESSAGE_TYPE.LOBBY_TAGS_CHANGED, client, key)

func set_lobby_data_request(from : Client, request : Array) -> void:
	var key = request[ENUMS.LOBBY_DATA.NAME]
	var value = request[ENUMS.LOBBY_DATA.VALUE]
	
	local_lobby_data[key] = value
	
	for client in lobby_client_table.values():
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_DATA_RECEIVED, client, get_lobby_dictionary(true))
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_DATA_CHANGED, client, key)

func erase_lobby_data_request(from : Client, request : Array) -> void:
	var key = request[ENUMS.LOBBY_DATA.NAME]
	
	if local_lobby_data.has(key):
		local_lobby_data.erase(key)
		for client in lobby_client_table.values():
			send_message(ENUMS.MESSAGE_TYPE.LOBBY_DATA_RECEIVED, client, get_lobby_dictionary(true))
			send_message(ENUMS.MESSAGE_TYPE.LOBBY_DATA_CHANGED, client, key)

func set_lobby_visibility_request(from : Client, request : Array) -> void:
	local_lobby_public = request[ENUMS.LOBBY_DATA.VISIBILITY]

func set_player_username_request(from : Client, request : Array) -> void:
	from.username = request[ENUMS.DATA.NAME]
	
	for client in from.lobby_targets:
		send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_RECEIVED, client, from.collect_player_data())
		send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_CHANGED, client, from.client_id, "Username")

func set_player_data_request(from : Client, request : Array) -> void:
	var key = request[ENUMS.DATA.NAME]
	from.player_data[key] = request[ENUMS.DATA.VALUE]
	
	for client in from.lobby_targets:
		send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_RECEIVED, client, from.collect_player_data())
		send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_CHANGED, client, from.client_id, key)

func erase_player_data_request(from : Client, request : Array) -> void:
	var key = request[ENUMS.DATA.NAME]
	
	if from.player_data.has(key):
		from.player_data.erase(key)
		
		for client in from.lobby_targets:
			send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_RECEIVED, client, from.collect_player_data())
			send_message(ENUMS.MESSAGE_TYPE.PLAYER_DATA_CHANGED, client, from.client_id, key)

func ban_player(from : Client, request : Array) -> void:
	var client_id : int = request[ENUMS.DATA.NAME]
	if from.client_id != GDSync.get_client_id(): return
	if client_id == from.client_id: return
	var banned_client : Client = lobby_client_table.get(client_id, null)
	if banned_client == null: return
	banned_client_ids[client_id] = true
	if !banned_client.username.is_empty():
		banned_usernames[banned_client.username] = true
	if request.size() < 3 or str(request[ENUMS.DATA.VALUE]).is_empty():
		request = [request[0], client_id, "Banned"]
	kick_player(from, request)

func kick_player(from : Client, request : Array) -> void:
	var client_id : int = request[ENUMS.DATA.NAME]
	var reason : String = ""
	if request.size() >= 3:
		reason = str(request[ENUMS.DATA.VALUE])
	
	if(from.client_id != GDSync.get_client_id()): return
	
	var kicked_client : Client = lobby_client_table.get(client_id, null)
	if kicked_client == null: return
	
	lobby_client_table.erase(client_id)
	if reason.is_empty():
		send_message(ENUMS.MESSAGE_TYPE.KICKED, kicked_client)
	else:
		send_message(ENUMS.MESSAGE_TYPE.KICKED, kicked_client, reason)
	await get_tree().process_frame
	await get_tree().process_frame
	kicked_client.peer.peer_disconnect()

func change_password(from : Client, request : Array) -> void:
	if(from.client_id != GDSync.get_client_id()): return
	var password : String = request[ENUMS.DATA.NAME]
	local_lobby_password = password

func change_lobby_name(from : Client, request : Array) -> void:
	if(from.client_id != GDSync.get_client_id()): return
	var name : String = request[ENUMS.DATA.NAME]
	if name == local_lobby_name:
		return
	if local_lobby_name != "":
		found_lobbies.erase(local_lobby_name)
	local_lobby_name = name
	for client in lobby_client_table.values():
		send_message(ENUMS.MESSAGE_TYPE.LOBBY_NAME_CHANGED, client, name)
	if local_lobby_port < 0:
		return
	_store_local_lobby()
	_send_local_broadcast()

func _get_lobby_player_count() -> int:
	var count : int = lobby_client_table.size()
	var host_id : int = GDSync.get_client_id()
	if host_id >= 0 and !lobby_client_table.has(host_id):
		count += 1
	return count

func get_lobby_dictionary(with_data : bool = false) -> Dictionary:
	var dict : Dictionary = {
		"Name" : local_lobby_name,
		"PlayerCount" : _get_lobby_player_count(),
		"PlayerLimit" : local_lobby_player_limit,
		"Public" : local_lobby_public,
		"Open" : local_lobby_open,
		"Tags" : local_lobby_tags,
		"HasPassword" : local_lobby_password != "",
		"Host" : GDSync.player_get_data(GDSync.get_client_id(), "Username", ""),
		"Port" : local_lobby_port
	}
	
	if with_data:
		dict["Data"] = local_lobby_data
	
	return dict
