extends HBoxContainer

signal kick_pressed(client_id : int)
signal leader_pressed(client_id : int)

var client_id : int

func set_member(member : Dictionary) -> void:
	client_id = member["ID"]
	var own : bool = client_id == GDSync.get_client_id()
	
	var username : String = member["Username"]
	if username == "": username = "Player "+str(client_id)
	%Username.text = username+" (you)" if own else username
	%Role.text = "Leader" if client_id == GDSync.party_get_leader() else "Member"
	
	%LeaderButton.visible = GDSync.party_is_leader() and !own
	%KickButton.visible = GDSync.party_is_leader() and !own

func _on_leader_button_pressed() -> void:
	leader_pressed.emit(client_id)

func _on_kick_button_pressed() -> void:
	kick_pressed.emit(client_id)
