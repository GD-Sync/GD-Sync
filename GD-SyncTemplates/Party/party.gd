extends Control

## Create or join a party and manage its members.

## The maximum amount of members.
@export_range(2, 64, 1, "or_greater") var max_size : int = 4
## If true, anyone with the code can join a new party. If false, only invited players can.
@export var open : bool = true

var LABEL_SCENE : PackedScene = preload("res://GD-SyncTemplates/Party/party_label.tscn")

@onready var no_party : Control = %NoParty
@onready var in_party : Control = %InParty
@onready var code_input : LineEdit = %CodeInput
@onready var code_text : Label = %Code
@onready var member_count_text : Label = %MemberCount
@onready var member_list : Control = %MemberList
@onready var invite_input : LineEdit = %InviteInput
@onready var open_button : CheckButton = %OpenButton
@onready var status_text : Label = %StatusText

func _ready() -> void:
	GDSync.party_joined.connect(party_joined)
	GDSync.party_join_failed.connect(party_join_failed)
	GDSync.party_updated.connect(update_party.unbind(1))
	GDSync.party_left.connect(party_left)
	update_party()

func update_party() -> void:
	var active : bool = GDSync.party_is_active()
	no_party.visible = !active
	in_party.visible = active
	if !active: return
	
	var party : Dictionary = GDSync.party_get()
	code_text.text = party["Code"]
	member_count_text.text = str(party["Members"].size())+"/"+str(party["MaxSize"])
	open_button.set_pressed_no_signal(party["Open"])
	open_button.disabled = !GDSync.party_is_leader()
	
	for label in member_list.get_children(): label.queue_free()
	for member in party["Members"]:
		var label : Node = LABEL_SCENE.instantiate()
		label.kick_pressed.connect(GDSync.party_kick)
		label.leader_pressed.connect(GDSync.party_set_leader)
		member_list.add_child(label)
		label.set_member(member)

func party_joined(_code : String) -> void:
	status_text.text = ""
	code_input.text = ""

func party_left(reason : int) -> void:
	update_party()
	match(reason):
		ENUMS.PARTY_LEAVE_REASON.LEFT:
			status_text.text = ""
		ENUMS.PARTY_LEAVE_REASON.KICKED:
			status_text.text = "You were removed from the party."
		ENUMS.PARTY_LEAVE_REASON.DISBANDED:
			status_text.text = "The party was disbanded."
		ENUMS.PARTY_LEAVE_REASON.DISCONNECTED:
			status_text.text = "The connection was lost."

func party_join_failed(_code : String, error : int) -> void:
	match(error):
		ENUMS.PARTY_ERROR.PARTY_DOES_NOT_EXIST:
			status_text.text = "There is no party with this code."
		ENUMS.PARTY_ERROR.PARTY_IS_FULL:
			status_text.text = "The party is full."
		ENUMS.PARTY_ERROR.PARTY_IS_CLOSED:
			status_text.text = "You need an invitation for this party."
		ENUMS.PARTY_ERROR.PARTY_IS_BUSY:
			status_text.text = "The party is busy, please try again."
		ENUMS.PARTY_ERROR.ALREADY_IN_PARTY:
			status_text.text = "You are already in a party."
		ENUMS.PARTY_ERROR.INVALID_REQUEST:
			status_text.text = "The party settings are invalid."
		ENUMS.PARTY_ERROR.UNSUPPORTED_LOCAL:
			status_text.text = "Parties are not available in local multiplayer."
		_:
			status_text.text = "The party could not be joined, please try again."

func is_connected_to_server() -> bool:
	if GDSync.is_active(): return true
	status_text.text = "Not connected to the server."
	return false

func _on_create_button_pressed() -> void:
	if is_connected_to_server(): GDSync.party_create(max_size, open)

func _on_join_button_pressed() -> void:
	if code_input.text.strip_edges() == "":
		status_text.text = "Enter a party code."
	elif is_connected_to_server():
		status_text.text = "Joining..."
		GDSync.party_join(code_input.text)

func _on_copy_button_pressed() -> void:
	DisplayServer.clipboard_set(GDSync.party_get_code())
	status_text.text = "Code copied."

func _on_invite_button_pressed() -> void:
	var username : String = invite_input.text.strip_edges()
	if username == "": return
	GDSync.party_invite(username)
	invite_input.text = ""
	status_text.text = username+" can now join."

func _on_open_button_toggled(toggled_on : bool) -> void:
	GDSync.party_set_open(toggled_on)

func _on_leave_button_pressed() -> void:
	GDSync.party_leave()
