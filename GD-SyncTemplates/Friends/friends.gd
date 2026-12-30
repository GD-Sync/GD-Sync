extends Control

## A friends list with requests and invitations. The player has to be logged in.

## The time in seconds between two refreshes while the list is visible.
@export_range(5.0, 300.0, 1.0, "or_greater") var refresh_interval : float = 15.0

var LABEL_SCENE : PackedScene = preload("res://GD-SyncTemplates/Friends/friend_label.tscn")
var INVITATION_SCENE : PackedScene = preload("res://GD-SyncTemplates/Friends/invitation_label.tscn")

## Invitations that were already accepted or declined.
static var handled_invitations : Array = []

@onready var username_input : LineEdit = %UsernameInput
@onready var add_button : Button = %AddButton
@onready var invitation_list : Control = %InvitationList
@onready var friend_list : Control = %FriendList
@onready var status_text : Label = %StatusText
@onready var refresh_timer : Timer = %RefreshTimer

var refreshing : bool = false
var refresh_again : bool = false
var joining_lobby : String = ""
var joining_party : String = ""

func _ready() -> void:
	GDSync.account_logged_in.connect(logged_in.unbind(1))
	GDSync.account_logged_out.connect(logged_out)
	GDSync.account_friend_request_received.connect(refresh.unbind(1))
	GDSync.account_friend_request_accepted.connect(refresh.unbind(1))
	GDSync.account_lobby_invite_received.connect(lobby_invite_received)
	GDSync.account_party_invite_received.connect(party_invite_received)
	GDSync.lobby_joined.connect(lobby_joined)
	GDSync.lobby_join_failed.connect(lobby_join_failed)
	GDSync.party_joined.connect(party_joined)
	GDSync.party_join_failed.connect(party_join_failed)
	GDSync.party_left.connect(update_buttons.unbind(1))
	visibility_changed.connect(refresh)
	
	refresh_timer.start(refresh_interval)
	if GDSync.account_is_logged_in(): logged_in()
	else: logged_out()

func logged_in() -> void:
	add_button.disabled = false
	status_text.text = ""
	refresh()
	load_invitations()

func logged_out() -> void:
	add_button.disabled = true
	status_text.text = "Log in to see your friends."
	for label in friend_list.get_children(): label.queue_free()
	for label in invitation_list.get_children(): label.queue_free()

func refresh() -> void:
	if !is_visible_in_tree() or !GDSync.account_is_logged_in(): return
	if refreshing:
		refresh_again = true
		return
	
	refreshing = true
	var response : Dictionary = await GDSync.account_get_friends()
	refreshing = false
	
	if refresh_again:
		refresh_again = false
		refresh()
	elif response["Code"] == ENUMS.ACCOUNT_GET_FRIENDS_RESPONSE_CODE.SUCCESS:
		if GDSync.account_is_logged_in(): show_friends(response["Result"])
	else:
		set_error_text(response["Code"])

func show_friends(friends : Array) -> void:
	var labels : Dictionary = {}
	for label in friend_list.get_children(): labels[label.username] = label
	
	friends.sort_custom(sort_friends)
	
	for i in friends.size():
		var username : String = friends[i]["Username"]
		var label : Node = labels.get(username)
		labels.erase(username)
		if label == null:
			label = LABEL_SCENE.instantiate()
			label.accept_pressed.connect(accept_friend)
			label.remove_pressed.connect(remove_friend)
			label.join_pressed.connect(join_lobby)
			label.invite_lobby_pressed.connect(invite_to_lobby)
			label.invite_party_pressed.connect(invite_to_party)
			friend_list.add_child(label)
		friend_list.move_child(label, i)
		label.set_friend(friends[i])
	
	for label in labels.values(): label.queue_free()

## Puts incoming requests first, then friends in a lobby, then online friends, then other friends, then sent requests.
func sort_friends(a : Dictionary, b : Dictionary) -> bool:
	var order_a : int = get_sort_order(a)
	var order_b : int = get_sort_order(b)
	if order_a == order_b: return a["Username"].naturalnocasecmp_to(b["Username"]) < 0
	return order_a < order_b

func get_sort_order(friend : Dictionary) -> int:
	match(int(friend["FriendStatus"])):
		ENUMS.FRIEND_STATUS.INCOMING_REQUEST: return 0
		ENUMS.FRIEND_STATUS.FRIEND: return 1 if friend["Lobby"]["Name"] != "" else (2 if friend.get("Online", false) else 3)
	return 4

func update_buttons() -> void:
	for label in friend_list.get_children(): label.update_buttons()

func accept_friend(username : String) -> void:
	show_result(await GDSync.account_accept_friend_request(username), username+" is now your friend.")

func remove_friend(username : String) -> void:
	show_result(await GDSync.account_remove_friend(username), "")

func invite_to_lobby(username : String) -> void:
	var response_code : int = await GDSync.account_invite_friend_to_lobby(username)
	if response_code == ENUMS.ACCOUNT_INVITE_FRIEND_TO_LOBBY_RESPONSE_CODE.NOT_IN_LOBBY:
		status_text.text = "Join a lobby before inviting friends."
		update_buttons()
	else:
		show_result(response_code, "Invited "+username+" to your lobby.")

func invite_to_party(username : String) -> void:
	GDSync.party_invite(username)
	status_text.text = "Invited "+username+" to your party."

func join_lobby(lobby_name : String, password : String = "") -> void:
	if GDSync.lobby_get_name() == lobby_name: return
	if GDSync.lobby_get_name() != "": GDSync.lobby_leave()
	joining_lobby = lobby_name
	status_text.text = "Joining..."
	GDSync.lobby_join(lobby_name, password)

func join_party(code : String) -> void:
	if GDSync.party_get_code() == code: return
	if GDSync.party_is_active(): GDSync.party_leave()
	joining_party = code
	status_text.text = "Joining..."
	GDSync.party_join(code)

func lobby_joined(lobby_name : String) -> void:
	if lobby_name == joining_lobby:
		joining_lobby = ""
		status_text.text = ""
	update_buttons()

func party_joined(code : String) -> void:
	if code == joining_party:
		joining_party = ""
		status_text.text = ""
	update_buttons()

func load_invitations() -> void:
	var lobbies : Dictionary = await GDSync.account_get_lobby_invitations()
	if lobbies["Code"] == ENUMS.ACCOUNT_GET_LOBBY_INVITATIONS_RESPONSE_CODE.SUCCESS:
		for invitation in lobbies["Result"]:
			add_invitation(invitation["Username"], invitation["LobbyName"], invitation["Password"], "")
	
	var parties : Dictionary = await GDSync.account_get_party_invitations()
	if parties["Code"] == ENUMS.ACCOUNT_GET_PARTY_INVITATIONS_RESPONSE_CODE.SUCCESS:
		for invitation in parties["Result"]:
			add_invitation(invitation["Username"], "", "", invitation["PartyCode"])

func lobby_invite_received(from_username : String, lobby_name : String, password : String) -> void:
	handled_invitations.erase([from_username, lobby_name, ""])
	add_invitation(from_username, lobby_name, password, "")

func party_invite_received(from_username : String, party_code : String) -> void:
	handled_invitations.erase([from_username, "", party_code])
	add_invitation(from_username, "", "", party_code)

func add_invitation(from_username : String, lobby_name : String, password : String, party_code : String) -> void:
	var id : Array = [from_username, lobby_name, party_code]
	if handled_invitations.has(id) or !GDSync.account_is_logged_in(): return
	for label in invitation_list.get_children():
		if label.id == id: label.queue_free()
	
	var label : Node = INVITATION_SCENE.instantiate()
	label.answered.connect(invitation_answered.bind(id, password))
	invitation_list.add_child(label)
	label.set_invitation(id)

func invitation_answered(accepted : bool, id : Array, password : String) -> void:
	handled_invitations.append(id)
	if !accepted: return
	if id[2] != "": join_party(id[2])
	else: join_lobby(id[1], password)

func lobby_join_failed(lobby_name : String, error : int) -> void:
	if lobby_name != joining_lobby: return
	joining_lobby = ""
	match(error):
		ENUMS.LOBBY_JOIN_ERROR.LOBBY_DOES_NOT_EXIST:
			status_text.text = "The lobby no longer exists."
		ENUMS.LOBBY_JOIN_ERROR.LOBBY_IS_CLOSED:
			status_text.text = "The lobby is closed."
		ENUMS.LOBBY_JOIN_ERROR.LOBBY_IS_FULL:
			status_text.text = "The lobby is full."
		ENUMS.LOBBY_JOIN_ERROR.NOT_PARTY_LEADER:
			status_text.text = "Only the party leader can join a lobby."
		_:
			status_text.text = "The lobby could not be joined."

func party_join_failed(code : String, error : int) -> void:
	if code != joining_party: return
	joining_party = ""
	match(error):
		ENUMS.PARTY_ERROR.PARTY_DOES_NOT_EXIST:
			status_text.text = "The party no longer exists."
		ENUMS.PARTY_ERROR.PARTY_IS_FULL:
			status_text.text = "The party is full."
		_:
			status_text.text = "The party could not be joined."

## Shows the result of a friend action. The first response codes are the same for every action.
func show_result(response_code : int, success_text : String) -> void:
	if response_code == ENUMS.ACCOUNT_SEND_FRIEND_REQUEST_RESPONSE_CODE.SUCCESS:
		status_text.text = success_text
	else:
		set_error_text(response_code)
	refresh()

func set_error_text(response_code : int) -> void:
	match(response_code):
		ENUMS.ACCOUNT_GET_FRIENDS_RESPONSE_CODE.NO_RESPONSE_FROM_SERVER:
			status_text.text = "No response from server."
		ENUMS.ACCOUNT_GET_FRIENDS_RESPONSE_CODE.DATA_CAP_REACHED:
			status_text.text = "Data transfer cap has been reached."
		ENUMS.ACCOUNT_GET_FRIENDS_RESPONSE_CODE.RATE_LIMIT_EXCEEDED:
			status_text.text = "Rate limit exceeded, please wait and try again."
		ENUMS.ACCOUNT_GET_FRIENDS_RESPONSE_CODE.NO_DATABASE:
			status_text.text = "API key has no linked database."
		ENUMS.ACCOUNT_GET_FRIENDS_RESPONSE_CODE.NOT_LOGGED_IN:
			status_text.text = "Log in to see your friends."
		_:
			status_text.text = "Something went wrong, please try again."

func _on_add_button_pressed() -> void:
	var username : String = username_input.text.strip_edges()
	if username == "": return
	
	add_button.disabled = true
	var response_code : int = await GDSync.account_send_friend_request(username)
	add_button.disabled = !GDSync.account_is_logged_in()
	
	match(response_code):
		ENUMS.ACCOUNT_SEND_FRIEND_REQUEST_RESPONSE_CODE.USER_DOESNT_EXIST:
			status_text.text = "There is no player with this name."
		ENUMS.ACCOUNT_SEND_FRIEND_REQUEST_RESPONSE_CODE.FRIEND_ALREADY_ADDED:
			status_text.text = username+" is already in your list."
		ENUMS.ACCOUNT_SEND_FRIEND_REQUEST_RESPONSE_CODE.FRIENDS_LIST_FULL:
			status_text.text = "Your friends list is full."
		_:
			show_result(response_code, "Sent a friend request to "+username+".")
			if response_code == ENUMS.ACCOUNT_SEND_FRIEND_REQUEST_RESPONSE_CODE.SUCCESS: username_input.text = ""
