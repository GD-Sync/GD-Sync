extends HBoxContainer

signal accept_pressed(username : String)
signal remove_pressed(username : String)
signal join_pressed(lobby_name : String)
signal invite_lobby_pressed(username : String)
signal invite_party_pressed(username : String)

var username : String
var friend_status : int
var lobby_name : String
var has_password : bool

func set_friend(friend : Dictionary) -> void:
	username = friend["Username"]
	friend_status = friend["FriendStatus"]
	var lobby : Dictionary = friend.get("Lobby", {})
	lobby_name = lobby.get("Name", "")
	has_password = lobby.get("HasPassword", false)
	
	%Username.text = username
	match(friend_status):
		ENUMS.FRIEND_STATUS.INCOMING_REQUEST:
			%Status.text = "Wants to be your friend"
			%RemoveButton.text = "DECLINE"
		ENUMS.FRIEND_STATUS.WAITING_FOR_REPLY:
			%Status.text = "Request sent"
			%RemoveButton.text = "CANCEL"
		_:
			%Status.text = "In "+lobby_name if lobby_name != "" else get_online_text(friend)
			%RemoveButton.text = "REMOVE"
	
	update_buttons()

func get_online_text(friend : Dictionary) -> String:
	if !friend.has("Online"): return "Not in a lobby"
	return "Online" if friend["Online"] else "Offline"

func update_buttons() -> void:
	var is_friend : bool = friend_status == ENUMS.FRIEND_STATUS.FRIEND
	var own_lobby : String = GDSync.lobby_get_name()
	%AcceptButton.visible = friend_status == ENUMS.FRIEND_STATUS.INCOMING_REQUEST
	%JoinButton.visible = is_friend and lobby_name != "" and lobby_name != own_lobby
	%JoinButton.disabled = has_password
	%JoinButton.tooltip_text = "This lobby has a password, ask for an invitation." if has_password else ""
	%InviteLobbyButton.visible = is_friend and own_lobby != "" and lobby_name != own_lobby
	%InvitePartyButton.visible = is_friend and GDSync.party_is_active()

func _on_accept_button_pressed() -> void:
	accept_pressed.emit(username)

func _on_remove_button_pressed() -> void:
	remove_pressed.emit(username)

func _on_join_button_pressed() -> void:
	join_pressed.emit(lobby_name)

func _on_invite_lobby_button_pressed() -> void:
	invite_lobby_pressed.emit(username)

func _on_invite_party_button_pressed() -> void:
	invite_party_pressed.emit(username)
