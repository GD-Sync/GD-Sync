@tool
extends EditorPlugin

#Copyright (c) 2023-present GD-Sync.
#All rights reserved.
#
#Redistribution and use in source and binary forms, with or without modification,
#are permitted provided that the following conditions are met:
#
#1. Redistributions of source code must retain the above copyright notice,
#   this list of conditions and the following disclaimer.
#
#2. Redistributions in binary form must reproduce the above copyright notice,
#   this list of conditions and the following disclaimer in the documentation
#   and/or other materials provided with the distribution.
#
#3. Neither the name of the copyright holder nor the names of its contributors may
#   be used to endorse or promote products derived from this software without
#   specific prior written permission.
#
#THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY
#EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
#OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT
#SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
#INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
#TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR
#BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
#CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN
#ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
#SUCH DAMAGE.

const LOCAL_ROOT : String = "res://"
const PLUGIN_PATH : String = "addons/GD-Sync"
const CONFIG_FILE : String = PLUGIN_PATH+"/plugin.cfg"
const RECOVERY_PATH : String = LOCAL_ROOT+PLUGIN_PATH+"/UpdateRecovery.gd"
const ACTIVE_PATH : String = LOCAL_ROOT+PLUGIN_PATH+"/ActiveUpdateRecovery.gd"

const BACKUP_MISSING : String = "backup missing"

func _enter_tree() -> void:
	var problem : String = restore()
	var message : String
	
	if problem.is_empty():
		message = "A GD-Sync update did not finish. Your previous version has been restored.\n\nPlease restart the editor to load it."
	elif problem == BACKUP_MISSING:
		message = "A GD-Sync update did not finish and its backup is no longer available.\n\nPlease install GD-Sync again from the Godot Asset Library. Your API keys are kept."
	else:
		message = "A GD-Sync update did not finish. Your previous version could not be restored, because this file is in use or read-only:\n"+problem+"\n\nPlease close the program that uses it and restart the editor to try again."
	
	push_warning(message)
	_show_dialog.call_deferred(message, problem != BACKUP_MISSING)

func _show_dialog(message : String, can_restart : bool) -> void:
	var dialog : AcceptDialog = ConfirmationDialog.new() if can_restart else AcceptDialog.new()
	dialog.title = "GD-Sync"
	dialog.dialog_text = message
	if can_restart:
		dialog.ok_button_text = "Restart"
		dialog.confirmed.connect(EditorInterface.restart_editor.bind(true))
	
	add_child(dialog)
	dialog.popup_centered()

static func get_work_path() -> String:
	var hidden : bool = ProjectSettings.get_setting("application/config/use_hidden_project_data_directory", true)
	return LOCAL_ROOT+(".godot" if hidden else "godot")+"/gd-sync-update"

static func get_backup_path() -> String:
	return get_work_path()+"/previous"

static func begin(changed : Array) -> String:
	var backup : String = get_backup_path()
	if !remove_folder(backup): return backup
	
	var existing : Dictionary = {}
	var added : Array = []
	for path in changed:
		if !FileAccess.file_exists(LOCAL_ROOT+path):
			added.append(path)
			continue
		
		existing[path] = hash_file(LOCAL_ROOT+path)
		if !_copy(LOCAL_ROOT+path, backup+"/"+path) or hash_file(backup+"/"+path) != existing[path]:
			return LOCAL_ROOT+path
	
	var journal : String = JSON.stringify({"existing" : existing, "added" : added})
	if !_write(_get_journal_path(), journal.to_utf8_buffer()): return _get_journal_path()
	if !place(RECOVERY_PATH, ACTIVE_PATH): return ACTIVE_PATH
	
	var config : ConfigFile = ConfigFile.new()
	if config.load(LOCAL_ROOT+CONFIG_FILE) != OK: return LOCAL_ROOT+CONFIG_FILE
	config.set_value("plugin", "script", ACTIVE_PATH.get_file())
	if !_write(LOCAL_ROOT+CONFIG_FILE, config.encode_to_text().to_utf8_buffer()): return LOCAL_ROOT+CONFIG_FILE
	
	return ""

static func finish(config_path : String) -> String:
	if !_write(LOCAL_ROOT+CONFIG_FILE, FileAccess.get_file_as_bytes(config_path)): return LOCAL_ROOT+CONFIG_FILE
	cleanup()
	return ""

static func restore() -> String:
	var backup : String = get_backup_path()
	if !FileAccess.file_exists(_get_journal_path()): return BACKUP_MISSING
	
	var journal = JSON.parse_string(FileAccess.get_file_as_string(_get_journal_path()))
	if typeof(journal) != TYPE_DICTIONARY: return BACKUP_MISSING
	
	for path in journal["existing"]:
		if hash_file(backup+"/"+path) != journal["existing"][path]: return BACKUP_MISSING
	
	for path in journal["added"]:
		if !remove_file(LOCAL_ROOT+path): return LOCAL_ROOT+path
	
	for path in journal["existing"]:
		if path == CONFIG_FILE or hash_file(LOCAL_ROOT+path) == journal["existing"][path]: continue
		if !place(backup+"/"+path, LOCAL_ROOT+path): return LOCAL_ROOT+path
	
	return finish(backup+"/"+CONFIG_FILE)

static func cleanup() -> void:
	remove_file(ACTIVE_PATH)
	remove_file(ACTIVE_PATH+".uid")
	remove_file(_get_journal_path())
	_remove_temporary_files(LOCAL_ROOT+CONFIG_FILE)

static func place(source : String, target : String) -> bool:
	var temporary : String = get_work_path()+"/placing"
	if !_copy(source, temporary) or hash_file(temporary) != hash_file(source): return false
	if DirAccess.make_dir_recursive_absolute(target.get_base_dir()) != OK: return false
	return DirAccess.rename_absolute(temporary, target) == OK

static func remove_file(path : String) -> bool:
	return !FileAccess.file_exists(path) or DirAccess.remove_absolute(path) == OK

static func remove_folder(path : String) -> bool:
	if !DirAccess.dir_exists_absolute(path): return true
	
	var directory : DirAccess = DirAccess.open(path)
	if directory == null: return false
	directory.include_hidden = true
	for folder in directory.get_directories():
		if !remove_folder(path+"/"+folder): return false
	for file in directory.get_files():
		if !remove_file(path+"/"+file): return false
	return DirAccess.remove_absolute(path) == OK

static func hash_file(path : String) -> String:
	if !FileAccess.file_exists(path): return ""
	
	var content : PackedByteArray = FileAccess.get_file_as_bytes(path)
	var data : PackedByteArray = ("blob "+str(content.size())).to_utf8_buffer()
	data.append(0)
	data.append_array(content)
	
	var context : HashingContext = HashingContext.new()
	context.start(HashingContext.HASH_SHA1)
	context.update(data)
	return context.finish().hex_encode()

static func _get_journal_path() -> String:
	return get_work_path()+"/journal.json"

static func _copy(source : String, target : String) -> bool:
	if DirAccess.make_dir_recursive_absolute(target.get_base_dir()) != OK: return false
	return DirAccess.copy_absolute(source, target) == OK

static func _write(path : String, content : PackedByteArray) -> bool:
	var file : FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_buffer(content)
		file.close()
	
	if FileAccess.get_file_as_bytes(path) == content: return true
	_remove_temporary_files(path)
	return false

static func _remove_temporary_files(path : String) -> void:
	for file in DirAccess.get_files_at(path.get_base_dir()):
		if !file.begins_with(path.get_file()) or !file.ends_with(".tmp"): continue
		if file.trim_prefix(path.get_file()).trim_suffix(".tmp").is_valid_int():
			remove_file(path.get_base_dir()+"/"+file)
