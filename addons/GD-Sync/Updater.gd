@tool
class_name Updater
extends Node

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

const UpdateRecovery = preload("res://addons/GD-Sync/UpdateRecovery.gd")

const API_ROOT : String = "https://api.github.com/repos/GD-Sync/GD-Sync/"
const ARCHIVE_ROOT : String = "https://codeload.github.com/GD-Sync/GD-Sync/zip/"
const API_REF : String = "main"
const LOCAL_ROOT : String = "res://"
const PLUGIN_PATH : String = "addons/GD-Sync"
const CONFIG_FILE : String = PLUGIN_PATH+"/plugin.cfg"

const MAX_TRIES : int = 5
const RETRY_DELAY : float = 1.0
const REQUEST_TIMEOUT : float = 20.0
const ARCHIVE_TIMEOUT : float = 120.0

const API_HEADERS : Array = [
	"User-Agent: GD-Sync-Updater",
	"Accept: application/vnd.github+json"
]

const SHA_HEADERS : Array = [
	"User-Agent: GD-Sync-Updater",
	"Accept: application/vnd.github.sha"
]

const EXCLUDED_FILES : Array = [
	PLUGIN_PATH+"/GDSync.cs",
	PLUGIN_PATH+"/GDSync.cs.uid",
	PLUGIN_PATH+"/keys.cfg",
	PLUGIN_PATH+"/ActiveUpdateRecovery.gd",
	PLUGIN_PATH+"/ActiveUpdateRecovery.gd.uid",
]

var update_label : Label

var error : String = ""

func _set_status(text : String) -> void:
	if update_label:
		update_label.text = text

func _fail(reason : String) -> bool:
	error = reason
	push_error("GD-Sync failed to update. "+reason)
	return false

func update_repo() -> bool:
	error = ""
	_set_status("Connecting to GitHub...")
	
	var commit : String = (await _request(API_ROOT+"commits/"+API_REF, SHA_HEADERS)).get_string_from_utf8().strip_edges()
	if !error.is_empty(): return false
	if commit.length() != 40 or !commit.is_valid_hex_number():
		return _fail("GitHub sent an unexpected response.")
	
	var tree = await _request_json(API_ROOT+"git/trees/"+commit+"?recursive=1")
	if !error.is_empty(): return false
	if typeof(tree) != TYPE_DICTIONARY or typeof(tree.get("tree")) != TYPE_ARRAY or tree.get("truncated", false):
		return _fail("GitHub sent an unexpected response.")
	
	var files : Dictionary = {}
	var folders : Dictionary = {}
	for entry in tree["tree"]:
		if entry["type"] == "tree": folders[entry["path"]] = true
		if entry["type"] == "blob" and !_is_excluded(entry["path"]): files[entry["path"]] = entry["sha"]
	if !files.has(CONFIG_FILE):
		return _fail("The plugin was not found on GitHub.")
	
	_set_status("Downloading...")
	var work : String = UpdateRecovery.get_work_path()
	if !UpdateRecovery.remove_folder(work+"/new") or DirAccess.make_dir_recursive_absolute(work+"/new") != OK:
		return _fail("The folder "+work+" could not be prepared.")
	
	await _request(ARCHIVE_ROOT+commit, [], work+"/new.zip")
	if !error.is_empty(): return false
	if !_extract(work+"/new.zip", work+"/new", files): return false
	
	var removed : Array = await _find_removed_files(commit, files, folders)
	if !error.is_empty(): return false
	
	_set_status("Installing...")
	if !_install(work+"/new", files, removed): return false
	
	UpdateRecovery.remove_folder(work+"/new")
	UpdateRecovery.remove_file(work+"/new.zip")
	return true

func _is_excluded(path : String) -> bool:
	if !path.begins_with(PLUGIN_PATH+"/"): return true
	if EXCLUDED_FILES.has(path): return true
	return "template" in path.to_lower()

func _extract(archive : String, target : String, files : Dictionary) -> bool:
	var zip : ZIPReader = ZIPReader.new()
	if zip.open(archive) != OK:
		return _fail("The download is damaged. Please try again.")
	
	var entries : Dictionary = {}
	for entry in zip.get_files():
		entries[entry.substr(entry.find("/")+1)] = entry
	
	for path in files:
		if !entries.has(path):
			return _fail("The download is incomplete, "+path+" is missing. Please try again.")
		
		var destination : String = target+"/"+path
		DirAccess.make_dir_recursive_absolute(destination.get_base_dir())
		var file : FileAccess = FileAccess.open(destination, FileAccess.WRITE)
		if file == null:
			return _fail("Could not write to "+destination+".")
		file.store_buffer(zip.read_file(entries[path]))
		file.close()
		
		if UpdateRecovery.hash_file(destination) != files[path]:
			return _fail("The download is damaged, "+path+" does not match the version on GitHub. Please try again.")
	
	return true

func _find_removed_files(commit : String, files : Dictionary, folders : Dictionary) -> Array:
	var removed : Array = []
	var known : Dictionary = {}
	
	for path in _list_local_files(PLUGIN_PATH):
		var source : String = path.trim_suffix(".uid").trim_suffix(".import")
		if files.has(path) or files.has(source) or _is_excluded(path): continue
		
		var folder : String = source
		while !folders.has(folder.get_base_dir()) and folder != PLUGIN_PATH:
			folder = folder.get_base_dir()
		
		var from_plugin : bool = true
		for candidate in [folder, source]:
			if !known.has(candidate):
				var history = await _request_json(API_ROOT+"commits?sha="+commit+"&per_page=1&path="+candidate.uri_encode())
				if !error.is_empty(): return []
				known[candidate] = typeof(history) == TYPE_ARRAY and !history.is_empty()
			if !known[candidate]:
				from_plugin = false
				break
		
		if from_plugin: removed.append(path)
	
	return removed

func _list_local_files(folder : String) -> Array:
	var files : Array = []
	for file in DirAccess.get_files_at(LOCAL_ROOT+folder):
		files.append(folder+"/"+file)
	for child in DirAccess.get_directories_at(LOCAL_ROOT+folder):
		files.append_array(_list_local_files(folder+"/"+child))
	return files

func _install(source : String, files : Dictionary, removed : Array) -> bool:
	var outdated : Array = files.keys().filter(func(path : String) -> bool:
		return path != CONFIG_FILE and UpdateRecovery.hash_file(LOCAL_ROOT+path) != files[path])
	
	var problem : String = UpdateRecovery.begin(outdated+removed+[CONFIG_FILE])
	if !problem.is_empty():
		UpdateRecovery.cleanup()
		return _fail(_describe_locked(problem)+" Nothing was changed. Please try again.")
	
	problem = _replace_files(source, outdated, removed)
	if problem.is_empty(): problem = UpdateRecovery.finish(source+"/"+CONFIG_FILE)
	if problem.is_empty():
		for path in removed:
			DirAccess.remove_absolute(LOCAL_ROOT+path.get_base_dir())
		return true
	
	if UpdateRecovery.restore().is_empty():
		return _fail(_describe_locked(problem)+" Your previous version was put back. Please try again.")
	return _fail(_describe_locked(problem)+" Please restart the editor to restore your previous version.")

func _describe_locked(path : String) -> String:
	return path+" could not be replaced. Close any program that uses it and check that it is not read-only."

func _replace_files(source : String, outdated : Array, removed : Array) -> String:
	for path in removed:
		if !UpdateRecovery.remove_file(LOCAL_ROOT+path): return LOCAL_ROOT+path
	for path in outdated:
		if !UpdateRecovery.place(source+"/"+path, LOCAL_ROOT+path): return LOCAL_ROOT+path
	return ""

func _request_json(url : String):
	var body : PackedByteArray = await _request(url, API_HEADERS)
	return JSON.parse_string(body.get_string_from_utf8()) if error.is_empty() else null

func _request(url : String, headers : Array, download_path : String = "") -> PackedByteArray:
	var last_code : int = 0
	
	for attempt in range(MAX_TRIES):
		if attempt > 0:
			await get_tree().create_timer(RETRY_DELAY).timeout
		
		var http : HTTPRequest = HTTPRequest.new()
		http.timeout = REQUEST_TIMEOUT if download_path.is_empty() else ARCHIVE_TIMEOUT
		http.download_file = download_path
		add_child(http)
		
		var result : Array = [HTTPRequest.RESULT_CANT_CONNECT, 0, [], PackedByteArray()]
		if http.request(url, headers, HTTPClient.METHOD_GET) == OK:
			result = await http.request_completed
		http.queue_free()
		
		last_code = result[1]
		if result[0] == HTTPRequest.RESULT_SUCCESS and last_code == 200:
			return result[3]
		if last_code == 403 or last_code == 404 or last_code == 429:
			break
	
	if last_code == 403 or last_code == 429:
		_fail("The GitHub API rate limit was reached. Please try again later.")
	else:
		_fail("Could not download from GitHub (status "+str(last_code)+"). Please check your internet connection and try again.")
	return PackedByteArray()
