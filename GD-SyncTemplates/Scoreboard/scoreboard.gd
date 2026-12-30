extends Control

## Shows the score and ping of all players.
## Use GDSync.player_set_data("Score", score) to set your score.

const PING_KEY : String = "Ping"

var LABEL_SCENE : PackedScene = preload("res://GD-SyncTemplates/Scoreboard/scoreboard_label.tscn")

## The player data key that holds the score.
@export var score_key : String = "Score"
## If true, the highest score is on top. Turn this off for golf or lap times.
@export var highest_first : bool = true
## The input action that shows the scoreboard while held, such as Tab. Leave empty to always show it.
@export var show_action : String = ""
## The time in seconds between two ping measurements.
@export_range(1.0, 60.0, 0.5, "or_greater") var ping_interval : float = 5.0

@onready var player_list : Control = %PlayerList
@onready var ping_timer : Timer = %PingTimer

var labels : Dictionary = {}
var update_queued : bool = false
var measuring : bool = false

func _ready() -> void:
	GDSync.lobby_joined.connect(queue_update.unbind(1))
	GDSync.client_joined.connect(queue_update.unbind(1))
	GDSync.client_left.connect(queue_update.unbind(1))
	GDSync.player_data_changed.connect(queue_update.unbind(3))
	GDSync.host_changed.connect(queue_update.unbind(2))
	
	if show_action != "": visible = false
	ping_timer.start(ping_interval)
	measure_ping()
	queue_update()

func _process(_delta : float) -> void:
	if show_action != "": visible = Input.is_action_pressed(show_action)

func queue_update() -> void:
	if update_queued: return
	update_queued = true
	update_scoreboard.call_deferred()

func update_scoreboard() -> void:
	update_queued = false
	var clients : Array = GDSync.lobby_get_all_clients() if GDSync.lobby_get_name() != "" else []
	
	for client_id in labels.keys():
		if !clients.has(client_id):
			labels[client_id].queue_free()
			labels.erase(client_id)
	
	clients.sort_custom(sort_clients)
	
	for i in clients.size():
		var client_id : int = clients[i]
		if !labels.has(client_id):
			var label : Node = LABEL_SCENE.instantiate()
			player_list.add_child(label)
			labels[client_id] = label
		player_list.move_child(labels[client_id], i)
		labels[client_id].set_player(client_id, get_score(client_id), GDSync.player_get_data(client_id, PING_KEY, -1))

func get_score(client_id : int) -> Variant:
	return GDSync.player_get_data(client_id, score_key, 0)

func sort_clients(a : int, b : int) -> bool:
	var score_a : Variant = get_score(a)
	var score_b : Variant = get_score(b)
	if score_a == score_b: return a < b
	return score_a > score_b if highest_first else score_a < score_b

func measure_ping() -> void:
	if measuring or GDSync.lobby_get_name() == "" or GDSync.is_host(): return
	measuring = true
	var ping : float = await GDSync.get_client_ping(GDSync.get_host())
	measuring = false
	if ping != -1.0: GDSync.player_set_data(PING_KEY, roundi(maxf(ping, 0.0)*1000.0))
