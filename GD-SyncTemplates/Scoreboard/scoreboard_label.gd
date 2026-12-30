extends HBoxContainer

func set_player(client_id : int, score : Variant, ping : int) -> void:
	var username : String = GDSync.player_get_username(client_id)
	if username == "": username = "Player "+str(client_id)
	%Username.text = username+" (you)" if client_id == GDSync.get_client_id() else username
	
	%Score.text = str(score)
	
	if client_id == GDSync.get_host(): %Ping.text = "Host"
	else: %Ping.text = str(ping)+" ms" if ping >= 0 else "-"
