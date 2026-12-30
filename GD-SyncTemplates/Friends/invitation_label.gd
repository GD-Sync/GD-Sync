extends HBoxContainer

signal answered(accepted : bool)

## The username of the sender, the lobby name and the party code. One of the last two is empty.
var id : Array

func set_invitation(invitation_id : Array) -> void:
	id = invitation_id
	%Text.text = id[0]+" invites you to "+("their party" if id[2] != "" else id[1])

func _on_accept_button_pressed() -> void:
	answered.emit(true)
	queue_free()

func _on_decline_button_pressed() -> void:
	answered.emit(false)
	queue_free()
