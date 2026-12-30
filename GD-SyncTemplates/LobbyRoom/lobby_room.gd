extends Control

## A lobby room with a player list, ready button, kick and start.
## Shows itself when the player joins a lobby.

## Emitted on the host when Start is pressed while [member game_scene] is empty.
signal start_pressed()
## Emitted when the player is no longer in the lobby. [param reason] is empty when they left themselves.
signal lobby_left(reason : String)

const READY_KEY : String = "Ready"

var LABEL_SCENE : PackedScene = preload("res://GD-SyncTemplates/LobbyRoom/lobby_room_label.tscn")

## The scene that opens for everyone when the host presses Start. Leave empty to handle [signal start_pressed] yourself.
@export_file("*.tscn") var game_scene : String = ""
## The amount of players needed to start.
@export_range(1, 64, 1, "or_greater") var min_players : int = 1
## If true, the host can only start once every other player is ready.
@export var require_ready : bool = true
## If true, nobody can join after the game started. The lobby opens again when the host returns to this room.
@export var close_lobby_on_start : bool = true
## If true, the room shows itself when the player is in a lobby and hides itself otherwise.
@export var auto_show : bool = true

@onready var lobby_name_text : Label = %LobbyName
@onready var player_count_text : Label = %PlayerCount
@onready var player_list : Control = %PlayerList
@onready var status_text : Label = %StatusText
@onready var ready_button : Button = %ReadyButton
@onready var start_button : Button = %StartButton

var labels : Dictionary = {}
var starting : bool = false

func _ready() -> void:
	GDSync.lobby_joined.connect(enter_room.unbind(1))
	GDSync.lobby_name_changed.connect(update_room.unbind(1))
	GDSync.client_joined.connect(update_room.unbind(1))
	GDSync.client_left.connect(update_room.unbind(1))
	GDSync.player_data_changed.connect(update_room.unbind(3))
	GDSync.host_changed.connect(update_room.unbind(2))
	GDSync.change_scene_failed.connect(start_failed.unbind(1))
	GDSync.kicked.connect(kicked)
	GDSync.disconnected.connect(exit_room.bind("The connection was lost."))
	
	if auto_show: visible = is_in_lobby()
	if is_in_lobby(): enter_room()

func _process(_delta : float) -> void:
	if !is_in_lobby(): exit_room("")

func is_in_lobby() -> bool:
	return GDSync.lobby_get_name() != ""

func enter_room() -> void:
	starting = false
	set_ready(false)
	if auto_show: visible = true
	if close_lobby_on_start and GDSync.is_host(): GDSync.lobby_open()
	update_room()

func exit_room(reason : String) -> void:
	if labels.is_empty(): return
	for label in labels.values(): label.queue_free()
	labels.clear()
	set_ready(false)
	if auto_show: visible = false
	lobby_left.emit(reason)

func kicked(reason : String) -> void:
	exit_room("You were kicked from the lobby." if reason == "" else "You were kicked from the lobby: "+reason)

func update_room() -> void:
	if !is_in_lobby(): return
	
	var clients : Array = GDSync.lobby_get_all_clients()
	
	for client_id in labels.keys():
		if !clients.has(client_id):
			labels[client_id].queue_free()
			labels.erase(client_id)
	
	clients.sort_custom(sort_clients)
	
	for i in clients.size():
		var client_id : int = clients[i]
		if !labels.has(client_id):
			var label : Node = LABEL_SCENE.instantiate()
			label.kick_pressed.connect(kick_pressed)
			player_list.add_child(label)
			labels[client_id] = label
		player_list.move_child(labels[client_id], i)
		labels[client_id].set_player(client_id, is_ready(client_id))
	
	lobby_name_text.text = GDSync.lobby_get_name()
	player_count_text.text = str(clients.size())+"/"+str(GDSync.lobby_get_player_limit())
	
	var host : bool = GDSync.is_host()
	ready_button.visible = !host
	ready_button.set_pressed_no_signal(is_ready(GDSync.get_client_id()))
	ready_button.text = "CANCEL READY" if ready_button.button_pressed else "READY"
	start_button.visible = host
	
	var waiting_for : String = get_waiting_text(clients)
	start_button.disabled = starting or waiting_for != ""
	if waiting_for != "": status_text.text = waiting_for
	elif !host: status_text.text = "Waiting for the host to start."
	else: status_text.text = "Everyone is ready." if require_ready and clients.size() > 1 else ""

## Puts the host first and keeps the other players in the same order for everyone.
func sort_clients(a : int, b : int) -> bool:
	if a == GDSync.get_host() or b == GDSync.get_host(): return a == GDSync.get_host()
	return a < b

func get_waiting_text(clients : Array) -> String:
	if clients.size() < min_players:
		return "Waiting for players, "+str(min_players)+" needed."
	if require_ready:
		for client_id in clients:
			if client_id != GDSync.get_host() and !is_ready(client_id):
				return "Waiting for everyone to be ready."
	return ""

func is_ready(client_id : int) -> bool:
	return GDSync.player_get_data(client_id, READY_KEY, false)

func set_ready(player_ready : bool) -> void:
	if is_ready(GDSync.get_client_id()) != player_ready:
		GDSync.player_set_data(READY_KEY, player_ready)

func kick_pressed(client_id : int) -> void:
	GDSync.lobby_kick_client(client_id)

func start_failed() -> void:
	if !starting: return
	starting = false
	if close_lobby_on_start: GDSync.lobby_open()
	update_room()
	status_text.text = "The game could not be loaded for everyone."

func _on_ready_button_toggled(toggled_on : bool) -> void:
	set_ready(toggled_on)

func _on_start_button_pressed() -> void:
	if starting or !GDSync.is_host(): return
	if close_lobby_on_start: GDSync.lobby_close()
	
	if game_scene == "":
		start_pressed.emit()
		return
	
	starting = true
	update_room()
	status_text.text = "Starting..."
	GDSync.change_scene(game_scene)

func _on_leave_button_pressed() -> void:
	GDSync.lobby_leave()
	exit_room("")
