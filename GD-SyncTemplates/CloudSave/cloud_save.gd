extends Control

## Cloud save slots for logged in players.
## Fill [member save_data] when [signal saving] is emitted and read it when [signal loaded] is emitted.

## Emitted right before a slot is saved, so you can update [member save_data].
signal saving(slot : int)
## Emitted when a slot was saved.
signal saved(slot : int)
## Emitted when a slot was loaded. [param data] is the dictionary that was saved.
signal loaded(slot : int, data : Dictionary)

var LABEL_SCENE : PackedScene = preload("res://GD-SyncTemplates/CloudSave/save_slot_label.tscn")

## The amount of save slots.
@export_range(1, 20) var slot_count : int = 3
## The collection on the account the saves are stored in.
@export var collection : String = "saves"

@onready var slot_list : Control = %SlotList
@onready var status_text : Label = %StatusText
@onready var confirm_dialog : ConfirmationDialog = %ConfirmDialog

## The data that is saved. Updated when a slot is loaded.
var save_data : Dictionary = {}
var busy : bool = false
var confirmed_action : Callable

func _ready() -> void:
	GDSync.account_logged_in.connect(refresh.unbind(1))
	GDSync.account_logged_out.connect(refresh)
	
	for slot in range(1, slot_count+1):
		var label : Node = LABEL_SCENE.instantiate()
		label.save_pressed.connect(save_pressed)
		label.load_pressed.connect(load_slot)
		label.delete_pressed.connect(delete_pressed)
		slot_list.add_child(label)
		label.set_slot(slot, 0)
	
	refresh()

func get_path_of(slot : int) -> String:
	return collection+"/slot"+str(slot)

## Reads which slots are used from the account.
func refresh() -> void:
	if !GDSync.account_is_logged_in():
		for label in slot_list.get_children(): label.set_slot(label.slot, 0)
		set_busy(false)
		status_text.text = "Log in to use cloud saves."
		return
	
	set_busy(true)
	status_text.text = ""
	for label in slot_list.get_children():
		var response : Dictionary = await GDSync.account_get_document(get_path_of(label.slot))
		var response_code : int = response["Code"]
		if response_code == ENUMS.ACCOUNT_GET_DOCUMENT_RESPONSE_CODE.SUCCESS:
			label.set_slot(label.slot, int(response["Result"].get("SavedAt", 0)))
		elif response_code == ENUMS.ACCOUNT_GET_DOCUMENT_RESPONSE_CODE.DOESNT_EXIST:
			label.set_slot(label.slot, 0)
		else:
			set_error_text(response_code)
			break
	set_busy(false)

## Saves [member save_data] in a slot. Returns true if it was saved.
func save_slot(slot : int) -> bool:
	while busy: await get_tree().process_frame
	saving.emit(slot)
	set_busy(true)
	status_text.text = "Saving..."
	
	var saved_at : int = int(Time.get_unix_time_from_system())
	var response_code : int = await GDSync.account_document_set(get_path_of(slot), {"SavedAt" : saved_at, "Data" : save_data})
	
	var success : bool = response_code == ENUMS.ACCOUNT_DOCUMENT_SET_RESPONSE_CODE.SUCCESS
	if success:
		update_slot(slot, saved_at)
		status_text.text = "Saved."
	else:
		set_error_text(response_code)
	set_busy(false)
	if success: saved.emit(slot)
	return success

## Loads a slot into [member save_data]. Returns true if it was loaded.
func load_slot(slot : int) -> bool:
	while busy: await get_tree().process_frame
	set_busy(true)
	status_text.text = "Loading..."
	
	var response : Dictionary = await GDSync.account_get_document(get_path_of(slot))
	
	var response_code : int = response["Code"]
	var success : bool = response_code == ENUMS.ACCOUNT_GET_DOCUMENT_RESPONSE_CODE.SUCCESS
	if success:
		save_data = response["Result"].get("Data", {})
		status_text.text = "Loaded."
	elif response_code == ENUMS.ACCOUNT_GET_DOCUMENT_RESPONSE_CODE.DOESNT_EXIST:
		update_slot(slot, 0)
		status_text.text = "This slot is empty."
	else:
		set_error_text(response_code)
	set_busy(false)
	if success: loaded.emit(slot, save_data)
	return success

## Deletes the save in a slot. Returns true if it was deleted.
func delete_slot(slot : int) -> bool:
	while busy: await get_tree().process_frame
	set_busy(true)
	
	var response_code : int = await GDSync.account_delete_document(get_path_of(slot))
	
	var success : bool = response_code == ENUMS.ACCOUNT_DELETE_DOCUMENT_RESPONSE_CODE.SUCCESS\
		or response_code == ENUMS.ACCOUNT_DELETE_DOCUMENT_RESPONSE_CODE.DOESNT_EXIST
	if success:
		update_slot(slot, 0)
		status_text.text = "Deleted."
	else:
		set_error_text(response_code)
	set_busy(false)
	return success

func update_slot(slot : int, saved_at : int) -> void:
	for label in slot_list.get_children():
		if label.slot == slot: label.set_slot(slot, saved_at)

func set_busy(is_busy : bool) -> void:
	busy = is_busy
	for label in slot_list.get_children(): label.set_enabled(!busy and GDSync.account_is_logged_in())

func save_pressed(slot : int, used : bool) -> void:
	if used: confirm("Overwrite the save in slot "+str(slot)+"?", save_slot.bind(slot))
	else: save_slot(slot)

func delete_pressed(slot : int) -> void:
	confirm("Delete the save in slot "+str(slot)+"? This can't be undone.", delete_slot.bind(slot))

func confirm(text : String, action : Callable) -> void:
	confirmed_action = action
	confirm_dialog.dialog_text = text
	confirm_dialog.popup_centered()

func set_error_text(response_code : int) -> void:
	match(response_code):
		ENUMS.ACCOUNT_DOCUMENT_SET_RESPONSE_CODE.NO_RESPONSE_FROM_SERVER:
			status_text.text = "No response from server."
		ENUMS.ACCOUNT_DOCUMENT_SET_RESPONSE_CODE.DATA_CAP_REACHED:
			status_text.text = "Data transfer cap has been reached."
		ENUMS.ACCOUNT_DOCUMENT_SET_RESPONSE_CODE.RATE_LIMIT_EXCEEDED:
			status_text.text = "Rate limit exceeded, please wait and try again."
		ENUMS.ACCOUNT_DOCUMENT_SET_RESPONSE_CODE.NO_DATABASE:
			status_text.text = "API key has no linked database."
		ENUMS.ACCOUNT_DOCUMENT_SET_RESPONSE_CODE.NOT_LOGGED_IN:
			status_text.text = "Log in to use cloud saves."
		ENUMS.ACCOUNT_DOCUMENT_SET_RESPONSE_CODE.STORAGE_FULL:
			status_text.text = "The cloud storage is full."

func _on_confirm_dialog_confirmed() -> void:
	confirmed_action.call()
