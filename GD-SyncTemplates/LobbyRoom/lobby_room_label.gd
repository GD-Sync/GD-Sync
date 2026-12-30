extends HBoxContainer

signal kick_pressed(client_id : int)

var client_id : int

func set_player(id : int, player_ready : bool) -> void:
	client_id = id
	var own : bool = client_id == GDSync.get_client_id()
	var host : bool = client_id == GDSync.get_host()
	
	var username : String = GDSync.player_get_username(client_id)
	if username == "": username = "Player "+str(client_id)
	%Username.text = username+" (you)" if own else username
	
	if host: %Status.text = "Host"
	else: %Status.text = "Ready" if player_ready else "Not ready"
	
	%KickButton.visible = GDSync.is_host() and !own

func _on_kick_button_pressed() -> void:
	kick_pressed.emit(client_id)
