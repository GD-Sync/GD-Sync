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
var connection_controller
var data_controller
var session_controller
var logger

var steam_integration_enabled : bool = false
var steam

var steam_lobby_id : int = 0

var _in_lobby : bool = false
var _creating_lobby : bool = false
var _launch_checked : bool = false
var _join_request : Dictionary = {}

func _ready() -> void:
	name = "Steam"
	GDSync = get_node("/root/GDSync")
	connection_controller = GDSync._connection_controller
	data_controller = GDSync._data_controller
	session_controller = GDSync._session_controller
	logger = GDSync._logger
	
	steam_integration_enabled = Engine.has_singleton("Steam")
	if steam_integration_enabled: init_steam()

func init_steam() -> void:
	steam = Engine.get_singleton("Steam")
	
	steam.join_requested.connect(_on_lobby_join_requested)
	steam.lobby_created.connect(_on_steam_lobby_created)
	
	GDSync.connected.connect(_check_launch_request)
	GDSync.disconnected.connect(leave_steam_lobby)
	GDSync.lobby_joined.connect(lobby_joined)
	GDSync.lobby_name_changed.connect(_on_lobby_name_changed)

func steam_initialized() -> bool:
	return steam_integration_enabled and steam.loggedOn()

func _process(delta: float) -> void:
	if steam_integration_enabled:
		steam.run_callbacks()
		_deliver_join_request()

func _request_ticket() -> Array:
	if !steam_initialized(): return []
	
	var ticket_code : int = steam.getAuthTicketForWebApi("gdsync")
	if ticket_code == 0: return []
	
	var ticket : Array = await steam.get_ticket_for_web_api
	while ticket[0] != ticket_code:
		ticket = await steam.get_ticket_for_web_api
	
	if ticket[1] != 1:
		steam.cancelAuthTicket(ticket_code)
		return []
	
	return [ticket_code, ticket[3]]

func link_steam_account() -> int:
	var ticket : Array = await _request_ticket()
	if ticket.is_empty():
		return ENUMS.LINK_STEAM_ACCOUNT_RESPONSE_CODE.STEAM_ERROR
	
	var result : int = await data_controller.link_steam_account(ticket[1], steam.getAppID())
	steam.cancelAuthTicket(ticket[0])
	
	return result

func unlink_steam_account() -> int:
	if !steam_initialized():
		return ENUMS.UNLINK_STEAM_ACCOUNT_RESPONSE_CODE.STEAM_ERROR
	
	return await data_controller.unlink_steam_account()

func steam_login(valid_time : float) -> Dictionary:
	var ticket : Array = await _request_ticket()
	if ticket.is_empty():
		return {"Code" : ENUMS.STEAM_LOGIN_RESPONSE_CODE.STEAM_ERROR}
	
	var result : Dictionary = await data_controller.steam_login(ticket[1], steam.getAppID(), valid_time)
	steam.cancelAuthTicket(ticket[0])
	
	return result

func create_steam_account(username : String, valid_time : float) -> Dictionary:
	var ticket : Array = await _request_ticket()
	if ticket.is_empty():
		return {"Code" : ENUMS.ACCOUNT_CREATE_WITH_STEAM_RESPONSE_CODE.STEAM_ERROR}
	
	if username.is_empty():
		username = str(steam.getPersonaName())
	
	var result : Dictionary = await data_controller.create_account_with_steam(ticket[1], steam.getAppID(), username, valid_time)
	steam.cancelAuthTicket(ticket[0])
	
	return result

func create_steam_lobby() -> void:
	if _creating_lobby or !steam_initialized(): return
	_creating_lobby = true
	steam.createLobby(steam.LOBBY_TYPE_FRIENDS_ONLY, 250)

func _on_steam_lobby_created(result : int, lobby_id : int) -> void:
	if !_creating_lobby: return
	_creating_lobby = false
	
	if result != 1:
		logger.write_error("Unable to create a Steam lobby, friends can not join through Steam. <"+str(result)+">", "[Steam]")
		return
	
	steam_lobby_id = lobby_id
	if !_in_lobby:
		leave_steam_lobby()
		return
	
	steam.setLobbyJoinable(steam_lobby_id, true)
	update_steam_lobby()

func update_steam_lobby() -> void:
	if steam_lobby_id == 0: return
	steam.setLobbyData(steam_lobby_id, "gdsyncid", session_controller.lobby_name)
	steam.setLobbyData(steam_lobby_id, "haspassword", str(session_controller.lobby_has_password()))

func leave_steam_lobby() -> void:
	_in_lobby = false
	if steam_lobby_id == 0: return
	steam.leaveLobby(steam_lobby_id)
	steam_lobby_id = 0

func lobby_joined(lobby_name : String) -> void:
	_in_lobby = true
	if steam_lobby_id == 0:
		create_steam_lobby()
	else:
		update_steam_lobby()

func _on_lobby_name_changed(lobby_name : String) -> void:
	update_steam_lobby()

func _on_lobby_join_requested(lobby_id : int, friend_id : int) -> void:
	_request_join(lobby_id, false)

func _check_launch_request() -> void:
	if _launch_checked: return
	_launch_checked = true
	
	var lobby_id : int = _find_launch_lobby(OS.get_cmdline_args())
	while lobby_id != 0 and !steam_initialized():
		await get_tree().create_timer(1.0).timeout
	
	if lobby_id == 0 and steam_initialized():
		lobby_id = _find_launch_lobby(steam.getLaunchCommandLine().split(" ", false))
	
	if lobby_id != 0:
		_request_join(lobby_id, true)

func _find_launch_lobby(arguments : PackedStringArray) -> int:
	var index : int = arguments.find("+connect_lobby")
	if index < 0 or index + 1 >= arguments.size(): return 0
	return arguments[index + 1].to_int()

func _request_join(lobby_id : int, from_launch : bool) -> void:
	if !steam.requestLobbyData(lobby_id): return
	
	var update : Array = await steam.lobby_data_update
	while update[1] != lobby_id:
		update = await steam.lobby_data_update
	
	var lobby_name : String = steam.getLobbyData(lobby_id, "gdsyncid")
	if !update[0] or lobby_name.is_empty():
		logger.write_error("The Steam lobby does not exist anymore or does not belong to a GD-Sync lobby.", "[Steam]")
		return
	
	_join_request = {
		"Name" : lobby_name,
		"HasPassword" : steam.getLobbyData(lobby_id, "haspassword") == "true",
		"FromLaunch" : from_launch
	}

func _deliver_join_request() -> void:
	if _join_request.is_empty(): return
	
	var status : int = connection_controller.status
	var online : bool = status == ENUMS.CONNECTION_STATUS.CONNECTION_SECURED or status == ENUMS.CONNECTION_STATUS.LOCAL_CONNECTION
	
	if _join_request["FromLaunch"]:
		if !online or GDSync.steam_join_request.get_connections().is_empty(): return
	elif !online and status != ENUMS.CONNECTION_STATUS.DISABLED:
		return
	
	var request : Dictionary = _join_request
	_join_request = {}
	GDSync.steam_join_request.emit(request["Name"], request["HasPassword"])
