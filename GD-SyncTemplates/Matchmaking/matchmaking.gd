extends Control

## Searches for a match and joins its lobby.
## In a party only the leader can search.

## Emitted when a match was found and its lobby has been joined.
signal match_joined(lobby_name : String)
## Emitted when the search ended without a match. [param error] is an [constant ENUMS.MATCHMAKING_ERROR].
signal search_failed(error : int)

## The maximum amount of players in a match.
@export_range(1, 64, 1, "or_greater") var player_limit : int = 4
## The amount of players needed to create a match. Others can still join until the match is full.
@export_range(1, 64, 1, "or_greater") var min_players : int = 2
## Only players with the same tags are matched, for example a gamemode or map.
@export var required_tags : Dictionary = {}
## Where to look for players.
@export var search_mode : MatchmakingRequest.SearchMode = MatchmakingRequest.SearchMode.PUBLIC_THEN_MATCHMAKE
## The time in seconds before the search stops. Set to 0 to keep searching.
@export_range(0.0, 600.0, 1.0, "or_greater") var timeout : float = 60.0

@onready var status_text : Label = %StatusText
@onready var time_text : Label = %TimeText
@onready var error_text : Label = %ErrorText
@onready var find_button : Button = %FindButton
@onready var cancel_button : Button = %CancelButton

var searching : bool = false
var search_time : float = 0.0

func _ready() -> void:
	GDSync.matchmaking_started.connect(search_started)
	GDSync.matchmaking_status_changed.connect(status_changed)
	GDSync.matchmaking_failed.connect(failed)
	GDSync.matchmaking_cancelled.connect(stop_search)
	GDSync.lobby_joined.connect(lobby_joined)
	GDSync.disconnected.connect(disconnected)
	GDSync.party_updated.connect(update_buttons.unbind(1))
	GDSync.party_left.connect(update_buttons.unbind(1))
	
	if GDSync.matchmaking_is_active():
		search_started()
		status_changed(GDSync.matchmaking_get_status(), GDSync.matchmaking_get_status_details())
	else:
		stop_search()

func _process(delta : float) -> void:
	if !searching: return
	search_time += delta
	time_text.text = "%d:%02d" % [int(search_time) / 60, int(search_time) % 60]

## Creates the request that is sent when the search starts. Change this to add skill matching or lobby data.
func create_request() -> MatchmakingRequest:
	return MatchmakingRequest.new(player_limit)\
		.set_min_players(min_players)\
		.set_required_tags(required_tags)\
		.set_search_mode(search_mode)\
		.set_timeout(timeout)

func search_started() -> void:
	searching = true
	search_time = 0.0
	error_text.text = ""
	status_text.text = "Searching..."
	update_buttons()

func stop_search() -> void:
	searching = false
	status_text.text = "Find other players to play with."
	time_text.text = ""
	update_buttons()

func update_buttons() -> void:
	var is_member : bool = GDSync.party_is_active() and !GDSync.party_is_leader()
	find_button.visible = !searching
	find_button.disabled = is_member
	find_button.text = "ONLY THE PARTY LEADER CAN SEARCH" if is_member else "FIND MATCH"
	cancel_button.visible = searching
	cancel_button.disabled = is_member

func status_changed(status : int, details : Dictionary) -> void:
	if !searching: return
	if details.has("ElapsedSeconds"): search_time = details["ElapsedSeconds"]
	match(status):
		ENUMS.MATCHMAKING_STATUS.SEARCHING_PUBLIC:
			status_text.text = "Looking for an open lobby..."
		ENUMS.MATCHMAKING_STATUS.WAITING_FOR_PLAYERS:
			status_text.text = "Waiting for other players..."
		ENUMS.MATCHMAKING_STATUS.MATCH_FOUND:
			status_text.text = "Match found!"
		ENUMS.MATCHMAKING_STATUS.JOINING:
			status_text.text = "Joining the match..."

func lobby_joined(lobby_name : String) -> void:
	if !searching: return
	stop_search()
	match_joined.emit(lobby_name)

func failed(error : int) -> void:
	stop_search()
	set_error_text(error)
	search_failed.emit(error)

func disconnected() -> void:
	if !searching: return
	stop_search()
	error_text.text = "The connection was lost."

func set_error_text(error : int) -> void:
	match(error):
		ENUMS.MATCHMAKING_ERROR.INVALID_REQUEST:
			error_text.text = "The matchmaking settings are invalid."
		ENUMS.MATCHMAKING_ERROR.ALREADY_IN_LOBBY:
			error_text.text = "Leave your lobby before searching for a match."
		ENUMS.MATCHMAKING_ERROR.NO_MATCH, ENUMS.MATCHMAKING_ERROR.TIMEOUT:
			error_text.text = "No match found, please try again."
		ENUMS.MATCHMAKING_ERROR.UNSUPPORTED_LOCAL:
			error_text.text = "Matchmaking is not available in local multiplayer."
		ENUMS.MATCHMAKING_ERROR.JOIN_FAILED:
			error_text.text = "The match could not be joined, please try again."
		ENUMS.MATCHMAKING_ERROR.NOT_PARTY_LEADER:
			error_text.text = "Only the party leader can search for a match."
		ENUMS.MATCHMAKING_ERROR.PARTY_BUSY:
			error_text.text = "The party is busy, please try again."

func _on_find_button_pressed() -> void:
	if searching: return
	error_text.text = ""
	if !GDSync.is_active():
		error_text.text = "Not connected to the server."
		return
	GDSync.matchmaking_start(create_request())

func _on_cancel_button_pressed() -> void:
	GDSync.matchmaking_cancel()
