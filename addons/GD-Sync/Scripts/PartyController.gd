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

var GDSync
var request_processor
var connection_controller
var server_switch_controller
var data_controller
var logger

var code : String = ""
var leader : int = -1
var members : Array = []
var max_size : int = 0
var open : bool = true
var data : Dictionary = {}

var _pending_join_code : String = ""
var _rejoin_code : String = ""

func _ready() -> void:
	name = "PartyController"
	request_processor = GDSync._request_processor
	connection_controller = GDSync._connection_controller
	server_switch_controller = GDSync._server_switch_controller
	data_controller = GDSync._data_controller
	logger = GDSync._logger
	GDSync.disconnected.connect(disconnected)

func is_active() -> bool:
	return code != ""

func is_leader() -> bool:
	return is_active() and leader == GDSync.get_client_id()

func get_member_ids() -> Array:
	var ids : Array = []
	for member in members:
		ids.append(member["ID"])
	return ids

func to_dictionary() -> Dictionary:
	return {
		"Code" : code,
		"Leader" : leader,
		"Members" : members.duplicate(true),
		"MaxSize" : max_size,
		"Open" : open,
		"Data" : data.duplicate(true),
	}

func _can_request() -> bool:
	if !connection_controller.valid_connection():
		return false
	if connection_controller.is_local():
		logger.write_error("Parties are not available in local multiplayer.")
		GDSync.party_join_failed.emit(code, ENUMS.PARTY_ERROR.UNSUPPORTED_LOCAL)
		return false
	return true

func _require_leader() -> bool:
	if !is_active():
		logger.write_error("Not in a party.")
		return false
	if !is_leader():
		logger.write_error("Only the party leader can do this.")
		return false
	return true

func create(party_max_size : int, party_open : bool, party_data : Dictionary) -> void:
	if !_can_request(): return
	if is_active():
		GDSync.party_join_failed.emit(code, ENUMS.PARTY_ERROR.ALREADY_IN_PARTY)
		return
	request_processor.create_party_request(party_max_size, party_open, party_data)

func join(party_code : String) -> void:
	if !_can_request(): return
	var normalized : String = party_code.strip_edges().to_upper()
	if is_active() and normalized != code:
		GDSync.party_join_failed.emit(normalized, ENUMS.PARTY_ERROR.ALREADY_IN_PARTY)
		return
	request_processor.create_party_join_request(normalized)

func leave() -> void:
	if !is_active(): return
	if connection_controller.valid_connection() and !connection_controller.is_local():
		request_processor.create_party_leave_request()
	var left_code : String = code
	reset()
	logger.write_log("Left party. <"+left_code+">")
	GDSync.party_left.emit(ENUMS.PARTY_LEAVE_REASON.LEFT)

func kick(client_id : int) -> void:
	if !_require_leader(): return
	request_processor.create_party_kick_request(client_id)

func set_leader(client_id : int) -> void:
	if !_require_leader(): return
	request_processor.create_party_set_leader_request(client_id)

func invite(username : String) -> void:
	if !is_active():
		logger.write_error("Not in a party.")
		return
	request_processor.create_party_invite_request(username)
	if data_controller.logged_in:
		data_controller.invite_friend_to_party(username, code)

func set_open(party_open : bool) -> void:
	if !_require_leader(): return
	request_processor.create_party_set_open_request(party_open)

func set_data(key : String, value) -> void:
	if !_require_leader(): return
	request_processor.create_party_set_data_request(key, value)

func updated(party : Dictionary) -> void:
	var was_active : bool = is_active()
	code = str(party.get("Code", ""))
	leader = int(party.get("Leader", -1))
	members = party.get("Members", [])
	max_size = int(party.get("MaxSize", 0))
	open = bool(party.get("Open", true))
	data = party.get("Data", {})
	_rejoin_code = ""
	if !was_active:
		logger.write_log("Joined party. <"+code+">")
		server_switch_controller.party_joined()
		GDSync.party_joined.emit(code)
	GDSync.party_updated.emit(to_dictionary())

func join_failed(failed_code : String, error : int) -> void:
	logger.write_error("Party join failed. <"+failed_code+"><"+str(error)+">")
	_pending_join_code = ""
	_rejoin_code = ""
	if server_switch_controller.party_join_failed(error):
		return
	GDSync.party_join_failed.emit(failed_code, error)

func left(reason : int) -> void:
	if !is_active(): return
	reset()
	GDSync.party_left.emit(reason)

func switch_server(switch_data : Dictionary) -> void:
	var address : String = str(switch_data.get("Address", ""))
	var target_code : String = str(switch_data.get("Code", ""))
	if address.is_empty() or target_code.is_empty():
		GDSync.party_join_failed.emit(target_code, ENUMS.PARTY_ERROR.PARTY_DOES_NOT_EXIST)
		return
	_pending_join_code = target_code
	server_switch_controller.begin_party(address, target_code)

func prepare_rejoin(party_code : String) -> void:
	_rejoin_code = party_code

func lobby_switch_completed() -> void:
	if _rejoin_code.is_empty():
		return
	request_processor.create_party_join_request(_rejoin_code)

func send_pending_join() -> void:
	if _pending_join_code.is_empty():
		return
	request_processor.create_party_join_request(_pending_join_code)
	_pending_join_code = ""

func disconnected() -> void:
	if !is_active() and _pending_join_code.is_empty():
		return
	reset()
	GDSync.party_left.emit(ENUMS.PARTY_LEAVE_REASON.DISCONNECTED)

func reset() -> void:
	code = ""
	leader = -1
	members = []
	max_size = 0
	open = true
	data = {}
	_pending_join_code = ""
	_rejoin_code = ""
