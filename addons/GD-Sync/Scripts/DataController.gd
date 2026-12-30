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

var https_controller
var connection_controller
var session_controller
var GDSync

var login_email : String
var login_token : String
var previous_token : String
var account_database : String = ""
var account_key : String = ""
var logged_in : bool = false
var safe_quit : bool = false
var quitting : bool = false

var status_ping_timer : float = 0.0

func _ready() -> void:
	name = "DataController"
	GDSync = get_node("/root/GDSync")
	https_controller = GDSync._https_controller
	connection_controller = GDSync._connection_controller
	session_controller = GDSync._session_controller
	
	if !DirAccess.dir_exists_absolute("user://GD-Sync"):
		DirAccess.make_dir_absolute("user://GD-Sync")
	
	load_config()
	GDSync.connected.connect(_on_connected)

func _process(delta: float) -> void:
	if logged_in:
		status_ping_timer -= delta
		
		if status_ping_timer <= 0.0:
			status_ping_timer = 300
			set_friend_status()

func _notification(what : int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit()

func quit() -> void:
	if logged_in:
		quitting = true
		GDSync.lobby_leave()
		await set_friend_status()
	
	safe_quit = true
	save_config()
	get_tree().quit()

func log_in(username : String = "") -> void:
	logged_in = true
	safe_quit = false
	status_ping_timer = 0.0
	get_tree().set_auto_accept_quit(false)
	_bind_account()
	GDSync.account_logged_in.emit.call_deferred(username)

func _store_account(result : Dictionary, fallback_key : String) -> void:
	account_database = str(result.get("Database", ""))
	account_key = str(result.get("Account", fallback_key))

func _bind_account() -> void:
	if !connection_controller.valid_connection() or connection_controller.is_local():
		return
	if account_database.is_empty() or account_key.is_empty():
		return
	GDSync._request_processor.create_set_account_request(account_database, account_key)

func _unbind_account() -> void:
	account_database = ""
	account_key = ""
	if connection_controller.valid_connection() and !connection_controller.is_local():
		GDSync._request_processor.create_set_account_request("", "")

func _on_connected() -> void:
	if logged_in:
		_bind_account()

func invite_friend_to_party(friend : String, code : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"invitefriendtoparty",
		{
			"Token" : login_token,
			"Friend" : friend,
			"Code" : code
		}
	)

	return result["Code"]

func get_party_invitations() -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"getpartyinvitations",
		{
			"Token" : login_token
		}
	)

	return {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else []
	}

func create_account_with_steam(auth_ticket : PackedByteArray, app_id : int, username : String, valid_time : float) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"createsteamaccount",
		{
			"AuthTicket" : auth_ticket,
			"AppID" : app_id,
			"Username" : username,
			"ValidTime" : valid_time
		}
	)

	var data : Dictionary = {
		"Code" : result["Code"]
	}

	if result["Code"] == ENUMS.ACCOUNT_CREATE_WITH_STEAM_RESPONSE_CODE.SUCCESS:
		login_token = result["Result"]
		login_email = str(result.get("Account", ""))
		_store_account(result, login_email)
		data["Username"] = result["Username"]
		log_in(result["Username"])
		save_config()
		GDSync.player_set_username(result["Username"])

	return data

const _CONFIG_PATH := "user://GD-Sync/DataController.conf"
const _CONFIG_KEY_PATH := "user://GD-Sync/DataController.key"

func _config_key_id() -> String:
	return connection_controller._PRIVATE_KEY.md5_text()

func _read_config_key_id() -> String:
	if !FileAccess.file_exists(_CONFIG_KEY_PATH):
		return ""
	var key_file = FileAccess.open(_CONFIG_KEY_PATH, FileAccess.READ)
	if key_file == null:
		return ""
	var key_id := key_file.get_as_text().strip_edges()
	key_file.close()
	return key_id

func _write_config_key_id() -> void:
	var key_file = FileAccess.open(_CONFIG_KEY_PATH, FileAccess.WRITE)
	if key_file == null:
		return
	key_file.store_string(_config_key_id())
	key_file.close()

func _reset_config_for_new_key() -> void:
	login_email = ""
	login_token = ""
	previous_token = ""
	safe_quit = true
	save_config()

func load_config() -> void:
	if !FileAccess.file_exists(_CONFIG_PATH):
		return
	
	var stored_key := _read_config_key_id()
	if stored_key != "" and stored_key != _config_key_id():
		_reset_config_for_new_key()
		return
	
	var file = FileAccess.open_encrypted_with_pass(_CONFIG_PATH, FileAccess.READ, connection_controller._PRIVATE_KEY)
	if file == null:
		_reset_config_for_new_key()
		return
	var data : Dictionary = bytes_to_var(file.get_buffer(file.get_length()))
	file.close()
	
	if data.has("LoginEmail"): login_email = data["LoginEmail"]
	if data.has("LoginToken"): previous_token = data["LoginToken"]
	
	safe_quit = true
	if data.has("SafeQuit"):
		if !data["SafeQuit"]:
			push_error("GD-Sync did not close correctly. Please use GD-Sync.quit() instead of get_tree().quit().")
	
	save_config()

func save_config() -> void:
	var file = FileAccess.open_encrypted_with_pass(_CONFIG_PATH, FileAccess.WRITE, connection_controller._PRIVATE_KEY)
	if file == null:
		return
	file.store_buffer(var_to_bytes({
		"LoginEmail" : login_email,
		"LoginToken" : login_token,
		"SafeQuit" : safe_quit
	}))
	file.close()
	_write_config_key_id()

func set_friend_status() -> int:
	if !logged_in: return 0
	
	var result : Dictionary = await https_controller.perform_https_request(
		"setfriendstatus",
		{
			"Token" : login_token,
			"Data" : 
				{
					"LobbyName" : session_controller.lobby_name,
					"HasPassword" : session_controller.lobby_password != "",
					"Online" : !quitting
				}
		}
	)
	
	return result["Code"]

func create_account(email : String, username : String, password : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"createaccount",
		{
			"Email" : email,
			"Username" : username,
			"Password" : password
		}
	)
	
	return result["Code"]

func delete_account(email : String, password : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"deleteaccount",
		{
			"Email" : email,
			"Password" : password
		}
	)
	
	return result["Code"]

func verify_account(email : String, code : String, valid_time : float) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"verifyaccount",
		{
			"Email" : email,
			"Code" : code,
			"ValidTime" : valid_time
		}
	)
	
	login_email = email
	
	if result["Code"] == ENUMS.ACCOUNT_VERIFICATION_RESPONSE_CODE.SUCCESS:
		login_token = result["Result"]
		previous_token = login_token
		save_config()
		if result.has("Username"):
			_store_account(result, email.to_lower())
			log_in(result["Username"])
			GDSync.player_set_username(result["Username"])
	
	return result["Code"]

func login(email : String, password : String, valid_time : float) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"login",
		{
			"Email" : email,
			"Password" : password,
			"ValidTime" : valid_time
		}
	)
	
	login_email = email
	
	var data : Dictionary = {
		"Code" : result["Code"]
	}
	
	if result["Code"] == ENUMS.ACCOUNT_LOGIN_RESPONSE_CODE.SUCCESS:
		login_token = result["Result"]
		previous_token = login_token
		_store_account(result, email.to_lower())
		log_in(result["Username"])
		save_config()
		GDSync.player_set_username(result["Username"])
	elif result["Code"] == ENUMS.ACCOUNT_LOGIN_RESPONSE_CODE.BANNED:
		var ban_time : float = result["BanTime"]
		if ban_time-Time.get_unix_time_from_system() >= 86400000:
			ban_time = -1
		data["BanTime"] = ban_time
	
	return data

func login_from_session(valid_time : int) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"loginfromsession",
		{
			"Email" : login_email,
			"Token" : previous_token,
			"ValidTime" : valid_time
		}
	)
	
	if result["Code"] == ENUMS.ACCOUNT_LOGIN_RESPONSE_CODE.SUCCESS:
		login_token = result["Result"]
		previous_token = login_token
		_store_account(result, login_email.to_lower())
		log_in(result["Username"])
		GDSync.player_set_username(result["Username"])
	else:
		login_token = ""
	save_config()
	
	return result["Code"]

func resend_verification_code(email : String, password : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"resendverificationcode",
		{
			"Email" : email,
			"Password" : password
		}
	)
	
	return result["Code"]

func is_verified(username : String) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"isverified",
		{
			"Token" : login_token,
			"Username" : username
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else false
	}
	return data

func logout() -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"logout",
		{
			"Email" : login_email,
			"Token" : login_token
		}
	)
	
	var was_logged_in : bool = logged_in
	login_token = ""
	previous_token = ""
	login_email = ""
	logged_in = false
	_unbind_account()
	save_config()
	
	if was_logged_in:
		GDSync.account_logged_out.emit.call_deferred()
	
	return result["Code"]

func change_username(new_username : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"changeusername",
		{
			"Token" : login_token,
			"Username" : new_username
		}
	)
	
	return result["Code"]

func change_password(email : String, password : String, new_password : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"changepassword",
		{
			"Email" : email,
			"Password" : password,
			"NewPassword" : new_password
		}
	)
	
	return result["Code"]

func request_password_reset(email : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"requestpasswordreset",
		{
			"Email" : email
		}
	)
	
	return result["Code"]

func reset_password(email : String, reset_code : String, new_password : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"resetpassword",
		{
			"Email" : email,
			"ResetCode" : reset_code,
			"NewPassword" : new_password
		}
	)
	
	return result["Code"]

func set_player_document(path : String, data : Dictionary, externally_visible : bool) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"setplayerdocument",
		{
			"Token" : login_token,
			"Path" : path,
			"Data" : data,
			"ExternallyVisible" : externally_visible
		}
	)
	
	return result["Code"]

func set_external_visible(path : String, externally_visible : bool) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"setexternalvisible",
		{
			"Token" : login_token,
			"Path" : path,
			"ExternallyVisible" : externally_visible
		}
	)
	
	return result["Code"]

func get_player_document(path : String, external_username : String) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"getplayerdocument",
		{
			"Token" : login_token,
			"Path" : path,
			"ExternalUsername" : external_username
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else {}
	}
	return data

func browse_player_collection(path : String, external_username : String) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"browseplayercollection",
		{
			"Token" : login_token,
			"Path" : path,
			"ExternalUsername" : external_username
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 and result["Result"] != null else []
	}
	return data

func has_player_document(path : String, external_username : String) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"hasplayerdocument",
		{
			"Token" : login_token,
			"Path" : path,
			"ExternalUsername" : external_username
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else false
	}
	return data

func delete_player_document(path : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"deleteplayerdocument",
		{
			"Token" : login_token,
			"Path" : path
		}
	)
	
	return result["Code"]

func report_user(user : String, report : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"createreport",
		{
			"Token" : login_token,
			"Against" : user,
			"Report" : report
		}
	)
	
	return result["Code"]

func has_leaderboard(leaderboard : String) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"hasleaderboard",
		{
			"Token" : login_token,
			"Leaderboard" : leaderboard
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else false
	}
	return data

func get_leaderboards() -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"getleaderboardstoken",
		{
			"Token" : login_token
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else []
	}
	return data

func browse_leaderboard(leaderboard : String, page_size : int, page : int) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"browseleaderboardtoken",
		{
			"Token" : login_token,
			"Leaderboard" : leaderboard,
			"Page" : page,
			"PageSize" : page_size
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"FinalPage" : result["FinalPage"] if result.has("FinalPage") else 0,
		"Result" : result["Result"] if result.has("Result") else []
	}
	return data

func get_leaderboard_score(leaderboard : String, username : String) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"getleaderboardscore",
		{
			"Token" : login_token,
			"Leaderboard" : leaderboard,
			"Username" : username
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else {"Rank" : -1, "Score" : 0, "Data" : {}}
	}
	return data

func submit_score(leaderboard : String, score : int, data : Dictionary) -> int:
	if var_to_bytes(data).size() > 2048:
		return ENUMS.LEADERBOARD_SUBMIT_SCORE_RESPONSE_CODE.DATA_TOO_LAGE
	
	var result : Dictionary = await https_controller.perform_https_request(
		"submitscore",
		{
			"Token" : login_token,
			"Leaderboard" : leaderboard,
			"Score" : score,
			"Data" : data
		}
	)
	
	return result["Code"]

func delete_score(leaderboard : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"deletescore",
		{
			"Token" : login_token,
			"Leaderboard" : leaderboard
		}
	)
	
	return result["Code"]

func send_friend_request(friend : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"sendfriendrequest",
		{
			"Token" : login_token,
			"Friend" : friend
		}
	)
	
	return result["Code"]

func get_friend_status(friend : String) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"getfriendstatus",
		{
			"Token" : login_token,
			"Friend" : friend
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else {}
	}
	return data

func get_friends() -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"getfriends",
		{
			"Token" : login_token
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else 0
	}
	return data

func accept_friend_request(friend : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"acceptfriendrequest",
		{
			"Token" : login_token,
			"Friend" : friend
		}
	)
	
	return result["Code"]

func remove_friend(friend : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"removefriend",
		{
			"Token" : login_token,
			"Friend" : friend
		}
	)
	
	return result["Code"]

func invite_friend_to_lobby(friend : String) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"invitefriendtolobby",
		{
			"Token" : login_token,
			"Friend" : friend,
			"Data" : {
				"LobbyName" : session_controller.lobby_name,
				"Password" : session_controller.lobby_password
			}
		}
	)
	
	return result["Code"]

func get_lobby_invitations() -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"getlobbyinvitations",
		{
			"Token" : login_token
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"],
		"Result" : result["Result"] if result.size() > 1 else []
	}
	return data

func link_steam_account(auth_ticket : PackedByteArray, app_id : int) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"linksteamaccount",
		{
			"Token" : login_token,
			"AuthTicket" : auth_ticket,
			"AppID" : app_id
		}
	)
	
	return result["Code"]

func unlink_steam_account() -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"unlinksteamaccount",
		{
			"Token" : login_token
		}
	)
	
	return result["Code"]

func steam_login(auth_ticket : PackedByteArray, app_id : int, valid_time : float) -> Dictionary:
	var result : Dictionary = await https_controller.perform_https_request(
		"steamlogin",
		{
			"AuthTicket" : auth_ticket,
			"AppID" : app_id,
			"ValidTime" : valid_time
		}
	)
	
	var data : Dictionary = {
		"Code" : result["Code"]
	}
	
	if result["Code"] == ENUMS.ACCOUNT_LOGIN_RESPONSE_CODE.SUCCESS:
		login_token = result["Result"]
		login_email = str(result.get("Account", ""))
		_store_account(result, login_email)
		log_in(result["Username"])
		save_config()
		GDSync.player_set_username(result["Username"])
	elif result["Code"] == ENUMS.ACCOUNT_LOGIN_RESPONSE_CODE.BANNED:
		var ban_time : float = result["BanTime"]
		if ban_time-Time.get_unix_time_from_system() >= 86400000:
			ban_time = -1
		data["BanTime"] = ban_time
	
	return data

func ban_account(ban_time : float) -> int:
	var result : Dictionary = await https_controller.perform_https_request(
		"banaccount",
		{
			"Token" : login_token,
			"BanTime" : ban_time
		}
	)
	
	return result["Code"]
