extends HBoxContainer

signal save_pressed(slot : int, used : bool)
signal load_pressed(slot : int)
signal delete_pressed(slot : int)

var slot : int
var used : bool = false
var enabled : bool = false

func set_slot(slot_number : int, saved_at : int) -> void:
	slot = slot_number
	used = saved_at > 0
	%SlotName.text = "Slot "+str(slot)
	%SavedAt.text = get_local_time(saved_at) if used else "Empty"
	set_enabled(enabled)

func set_enabled(is_enabled : bool) -> void:
	enabled = is_enabled
	%SaveButton.disabled = !enabled
	%LoadButton.disabled = !enabled or !used
	%DeleteButton.disabled = !enabled or !used

func get_local_time(unix_time : int) -> String:
	var offset : int = Time.get_time_zone_from_system()["bias"]*60
	return Time.get_datetime_string_from_unix_time(unix_time+offset, true).left(16)

func _on_save_button_pressed() -> void:
	save_pressed.emit(slot, used)

func _on_load_button_pressed() -> void:
	load_pressed.emit(slot)

func _on_delete_button_pressed() -> void:
	delete_pressed.emit(slot)
