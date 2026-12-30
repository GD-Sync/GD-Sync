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

signal scene_ready

var request_processor
var connection_controller
var logger
var GDSync

var current_client_id : int = -1
var sender_id : int = -1
var player_data : Dictionary = {}
var lobby_data : Dictionary = {}

var node_path_cache : Dictionary = {}
var node_path_index_cache : Dictionary = {}
var name_cache : Dictionary = {}
var name_index_cache : Dictionary = {}
var resource_reference_cache : Dictionary = {}
var reference_resource_cache : Dictionary = {}

var owner_cache : Dictionary = {}

var lobby_name : String = ""
var lobby_password : String = ""
var _previous_lobby_name : String = ""
var _previous_lobby_password : String = ""
var _own_visibility = null
var own_lobby : bool = false
var synced_time : float = 0.0
var multiplayer_clock_synced : bool = false
var _clock_offset_sec : float = 0.0
var _next_clock_sync_msec : int = 0
var _sync_host_sec : float = 0.0
var _sync_received_msec : int = 0
var _sync_generation : int = 0
var _sync_latency_sum : float = 0.0
var _sync_latency_count : int = 0
var events : Array[Dictionary] = []

const _CLOCK_SYNC_INTERVAL_MSEC : int = 30000

var current_scene : Node
var active_scene_change : String = ""
var scene_ready_list : Array[int] = []
var _scene_change_elapsed : float = 0.0
var _scene_change_resolved : bool = false
var _scene_swap_elapsed : float = 0.0

const _SCENE_CHANGE_TIMEOUT : float = 30.0
const _SCENE_CHANGE_CLIENT_TIMEOUT : float = 40.0
const _SCENE_SWAP_TIMEOUT : float = 1.0

var ping_sessions : Dictionary = {}

func _ready() -> void:
	name = "SessionController"
	GDSync = get_node("/root/GDSync")
	request_processor = GDSync._request_processor
	connection_controller = GDSync._connection_controller
	logger = GDSync._logger
	
	GDSync.expose_func(sync_timer, ENUMS.EXPOSE_PERMISSION.HOST)
	GDSync.expose_func(get_timer_latency)
	GDSync.expose_func(timer_latency_callback)
	GDSync.expose_func(register_event, ENUMS.EXPOSE_PERMISSION.HOST)
	GDSync.expose_func(load_scene, ENUMS.EXPOSE_PERMISSION.HOST)
	GDSync.expose_func(mark_scene_ready)
	GDSync.expose_func(switch_scene_success, ENUMS.EXPOSE_PERMISSION.HOST)
	GDSync.expose_func(switch_scene_failed)
	GDSync.expose_func(ping_send)
	GDSync.expose_func(ping_return)
	GDSync.expose_func(emit_signal_remote)
	
	GDSync.client_joined.connect(client_joined)
	GDSync.client_left.connect(client_left)
	GDSync.client_id_changed.connect(client_id_changed)
	GDSync.host_changed.connect(host_changed)
	
	get_tree().scene_changed.connect(_on_scene_change)
	_track_current_scene()
	
	randomize()
	_set_synced_time(randf_range(0, 1000))

func _get_ticks() -> float:
	return Time.get_ticks_msec() / 1000.0

func _set_synced_time(absolute_sec : float) -> void:
	_clock_offset_sec = absolute_sec - _get_ticks()
	synced_time = absolute_sec

func get_synced_time() -> float:
	synced_time = _get_ticks() + _clock_offset_sec
	return synced_time

func _process(delta):
	_process_scene_change(delta)
	_process_scene_swap(delta)
	if !GDSync.is_active(): return
	handle_events()

func handle_events() -> void:
	var now := get_synced_time()
	
	for event in events:
		if now >= event["Time"]:
			GDSync.synced_event_triggered.emit(event["Name"], event["Parameters"])
			events.erase(event)
	
	if !GDSync.is_active() || !GDSync.is_host(): return
	
	var now_msec := Time.get_ticks_msec()
	if now_msec >= _next_clock_sync_msec:
		_next_clock_sync_msec = now_msec + _CLOCK_SYNC_INTERVAL_MSEC
		GDSync.call_func(sync_timer, now)

func sync_timer(time : float) -> void:
	var sender := get_sender_id()
	if sender < 0 or sender != GDSync._connection_controller.host:
		return
	_sync_host_sec = time
	_sync_received_msec = Time.get_ticks_msec()
	_sync_latency_sum = 0.0
	_sync_latency_count = 0
	_sync_generation += 1
	multiplayer_clock_synced = true
	var generation := _sync_generation
	
	if abs(time - get_synced_time()) > 0.5:
		_set_synced_time(time)
	
	for i in range(5):
		await get_tree().process_frame
		if generation != _sync_generation:
			return
		GDSync.call_func_on(GDSync.get_host(), get_timer_latency, GDSync.get_client_id(), _get_ticks(), generation)

func get_timer_latency(client : int, timestamp : float, generation : int = -1) -> void:
	GDSync.call_func_on(client, timer_latency_callback, timestamp, generation)

func timer_latency_callback(timestamp : float, generation : int = -1) -> void:
	if generation >= 0 and generation != _sync_generation:
		return
	_sync_latency_count += 1
	_sync_latency_sum += (_get_ticks() - timestamp) / 2.0
	
	if _sync_latency_count >= 5:
		var elapsed_sec := (Time.get_ticks_msec() - _sync_received_msec) / 1000.0
		_set_synced_time(_sync_host_sec + elapsed_sec + _sync_latency_sum / _sync_latency_count)

func register_event(event_name : String, time : float, parameters : Array, local : bool = false) -> void:
	events.append({
		"Name" : event_name,
		"Time" : time,
		"Parameters" : parameters
	})
	
	if local:
		GDSync.call_func(register_event, event_name, time, parameters)

func client_id_changed(client_id : int) -> void:
	var own_data = null
	if player_data.has(current_client_id):
		own_data = player_data[current_client_id]
		player_data.erase(current_client_id)
	else:
		own_data = {
			"ID" : client_id,
			"Username" : ""
		}
	
	current_client_id = client_id
	player_data[client_id] = own_data

func broadcast_player_data() -> void:
	var own_id : int = GDSync.get_client_id()
	GDSync.player_set_username(get_player_data(own_id, "Username", ""))
	
	var own_data : Dictionary = GDSync.player_get_all_data(own_id)
	for key in own_data:
		if key != "Username":
			GDSync.player_set_data(key, own_data[key])

func set_lobby_data(name : String, password : String) -> void:
	_previous_lobby_name = lobby_name
	_previous_lobby_password = lobby_password
	_sync_generation += 1
	_set_synced_time(0.0)
	_next_clock_sync_msec = 0
	multiplayer_clock_synced = false
	lobby_name = name
	lobby_password = password
	request_processor.set_gameplay_sync_allowed(true)
	_own_visibility = null
	
	logger.register_profiler_data("lobby_name", lobby_name)
	logger.register_profiler_data("lobby_password", password)

func lobby_join_failed(name : String) -> void:
	if lobby_name != name:
		return
	lobby_name = _previous_lobby_name
	lobby_password = _previous_lobby_password
	if lobby_data.is_empty():
		request_processor.set_gameplay_sync_allowed(false)
	logger.register_profiler_data("lobby_name", lobby_name)
	logger.register_profiler_data("lobby_password", lobby_password)

func lobby_created() -> void:
	own_lobby = true

func lobby_left() -> void:
	request_processor.set_gameplay_sync_allowed(false)
	var own_id = GDSync.get_client_id()
	
	lobby_data.clear()
	node_path_cache.clear()
	node_path_index_cache.clear()
	name_cache.clear()
	name_index_cache.clear()
	owner_cache.clear()
	events.clear()
	sender_id = -1
	_incoming_caller_id = -1
	
	lobby_name = ""
	lobby_password = ""
	_own_visibility = null
	own_lobby = false
	
	_sync_generation += 1
	_set_synced_time(0.0)
	multiplayer_clock_synced = false
	request_processor.clear_unreliable_nonces()
	
	if active_scene_change != "":
		logger.write_error("Scene change aborted, the lobby was left. <"+active_scene_change+">")
		switch_scene_failed()
	
	for id in player_data.keys():
		if id != own_id:
			player_data.erase(id)

func client_joined(client_id : int) -> void:
	if client_id == GDSync.get_client_id(): return
	
	if GDSync.is_host():
		_next_clock_sync_msec = 0
		
		for event in events:
			GDSync.call_func_on(client_id, register_event,
				event["Name"],
				event["Time"],
				event["Parameters"]
			)
		
		if active_scene_change != "":
			GDSync.call_func(load_scene, active_scene_change)

func client_left(id : int) -> void:
	if player_data.has(id): player_data.erase(id)
	if scene_ready_list.has(id): scene_ready_list.erase(id)
	check_scene_ready()

func host_changed(is_host : bool, _new_host_id : int) -> void:
	if is_host:
		multiplayer_clock_synced = true
		check_scene_ready()
	else:
		_own_visibility = null

func get_all_clients() -> Array:
	return player_data.keys()

func set_sender_id(id : int) -> void:
	sender_id = id

func get_sender_id() -> int:
	return sender_id

var _incoming_caller_id : int = -1

func begin_incoming_request(caller_id : int) -> void:
	_incoming_caller_id = caller_id
	sender_id = caller_id

func end_incoming_request() -> void:
	_incoming_caller_id = -1

func is_caller_permitted(permission : int, caller_id : int = -1, node : Object = null) -> bool:
	if permission == ENUMS.EXPOSE_PERMISSION.ANYONE:
		return true
	if caller_id < 0:
		caller_id = _incoming_caller_id
	if caller_id < 0:
		return false
	var host_id : int = connection_controller.host
	match permission:
		ENUMS.EXPOSE_PERMISSION.HOST:
			return caller_id == host_id
		ENUMS.EXPOSE_PERMISSION.CLIENT:
			return host_id >= 0 and caller_id != host_id
		ENUMS.EXPOSE_PERMISSION.OWNER:
			return node is Node and caller_id == get_gdsync_owner(node)
	return true

func nodepath_is_cached(node_path : String) -> bool:
	return node_path_cache.has(node_path)

func name_is_cached(name : String) -> bool:
	return name_cache.has(name)

func get_nodepath_index(node_path : String) -> int:
	return node_path_cache[node_path]

func get_name_index(name : String) -> int:
	return name_cache[name]

func get_nodepath_from_index(index : int) -> String:
	return node_path_index_cache[index]

func get_name_from_index(index : int) -> String:
	return name_index_cache[index]

func has_nodepath_from_index(index : int) -> bool:
	return node_path_index_cache.has(index)

func has_name_from_index(index : int) -> bool:
	return name_index_cache.has(index)

func cache_nodepath(node_path : String, index : int) -> void:
	if node_path_index_cache.has(index):
		var oldCachePath : String = node_path_index_cache[index]
		node_path_cache.erase(oldCachePath)
	
	node_path_cache[node_path] = index
	node_path_index_cache[index] = node_path
	
	var node : Node = get_node_or_null(node_path)
	if node:
		var tree : SceneTree = get_tree()
		await node.tree_exiting
		
		if !is_instance_valid(tree) or !is_instance_valid(node):
			return
		
		await tree.process_frame
		await tree.process_frame
		request_processor.create_erase_nodepath_cache_request(index)

func erase_nodepath_cache(index : int) -> void:
	if node_path_index_cache.has(index):
		var node_path : String = node_path_index_cache[index]
		node_path_cache.erase(node_path)
		node_path_index_cache.erase(index)

func cache_name(name : String, index : int) -> void:
	if name_index_cache.has(index):
		var oldCachePath : String = name_index_cache[index]
		name_cache.erase(oldCachePath)
	
	name_cache[name] = index
	name_index_cache[index] = name

func erase_name_cache(index : int) -> void:
	if name_index_cache.has(index):
		var name : String = name_index_cache[index]
		name_cache.erase(name)
		name_index_cache.erase(index)

func create_resource_reference(resource : RefCounted, id : String) -> void:
	reference_resource_cache[id] = resource
	resource_reference_cache[resource] = id

func erase_resource_reference(resource : RefCounted) -> void:
	if resource_reference_cache.has(resource):
		var id : String = resource_reference_cache[resource]
		resource_reference_cache.erase(resource)
		reference_resource_cache.erase(id)

func has_resource_reference(resource : RefCounted) -> bool:
	return resource_reference_cache.has(resource)

func get_resource_reference(resource : RefCounted) -> String:
	return resource_reference_cache[resource]

func has_resource_by_reference(id : String) -> bool:
	return reference_resource_cache.has(id)

func get_resource_by_reference(id : String) -> RefCounted:
	return reference_resource_cache[id]

func set_player_data(key : String, value) -> void:
	player_data[GDSync.get_client_id()][key] = value
	player_data_changed(GDSync.get_client_id(), key)

func player_data_changed(client_id : int, key : String) -> void:
	if !player_data.has(client_id): return
	var data : Dictionary = player_data[client_id]
	if data.has(key):
		GDSync.player_data_changed.emit(client_id, key, data[key])
	else:
		GDSync.player_data_changed.emit(client_id, key, null)
	
	logger.register_profiler_data("player_data", player_data)

func erase_player_data(key : String) -> void:
	if player_data[GDSync.get_client_id()].has(key):
		player_data[GDSync.get_client_id()].erase(key)
		player_data_changed(GDSync.get_client_id(), key)

func get_player_data(client_id : int, key : String, default):
	if player_data.has(client_id):
		var data : Dictionary = player_data[client_id]
		if data.has(key):
			return data[key]
	return default

func has_player_data(client_id : int, key : String) -> bool:
	if player_data.has(client_id):
		var data : Dictionary = player_data[client_id]
		if data.has(key):
			return true
	return false

func get_all_player_data(client_id : int) -> Dictionary:
	if player_data.has(client_id):
		var data : Dictionary = player_data[client_id]
		return data
	return {}

func override_player_data(data : Dictionary) -> void:
	var id = data["ID"]
	data.erase(id)
	if player_data.has(id):
		player_data[id].clear()
	else:
		player_data[id] = {}
	
	for key in data:
		player_data[id][key] = data[key]

func override_lobby_data(data : Dictionary) -> void:
	lobby_data = data
	if _own_visibility != null:
		lobby_data["Public"] = _own_visibility
	logger.register_profiler_data("lobby_data", lobby_data)

func get_lobby_player_limit() -> int:
	if !lobby_data.has("PlayerLimit"): return 0
	return lobby_data["PlayerLimit"]

func set_lobby_visibility(public : bool) -> void:
	if !GDSync.is_host() or lobby_data.is_empty(): return
	_own_visibility = public
	lobby_data["Public"] = public

func set_lobby_password(password : String) -> void:
	if !GDSync.is_host() or lobby_name.is_empty(): return
	lobby_password = password
	logger.register_profiler_data("lobby_password", lobby_password)

func get_lobby_visibility() -> bool:
	if !lobby_data.has("Public"): return false
	return lobby_data["Public"]

func lobby_has_password() -> bool:
	if lobby_data.has("HasPassword"):
		return lobby_data["HasPassword"]
	return false

func lobby_data_changed(key : String) -> void:
	if !lobby_data.has("Data"): return
	var data : Dictionary = lobby_data["Data"]
	if !data.has(key):
		GDSync.lobby_data_changed.emit(key, null)
	else:
		GDSync.lobby_data_changed.emit(key, data[key])

func lobby_tags_changed(key : String) -> void:
	if !lobby_data.has("Tags"): return
	var tags : Dictionary = lobby_data["Tags"]
	if !tags.has(key):
		GDSync.lobby_tag_changed.emit(key, null)
	else:
		GDSync.lobby_tag_changed.emit(key, tags[key])

func has_lobby_data(key : String) -> bool:
	if !lobby_data.has("Data"): return false
	var data : Dictionary = lobby_data["Data"]
	return data.has(key)

func has_lobby_tag(key : String) -> bool:
	if !lobby_data.has("Tags"): return false
	var tags : Dictionary = lobby_data["Tags"]
	return tags.has(key)

func get_lobby_data(key : String, default):
	if !lobby_data.has("Data"): return
	var data : Dictionary = lobby_data["Data"]
	if !data.has(key):
		return default
	else:
		return data[key]

func get_lobby_tag(key : String, default):
	if !lobby_data.has("Tags"): return
	var tags : Dictionary = lobby_data["Tags"]
	if !tags.has(key):
		return default
	else:
		return tags[key]

func get_all_lobby_data() -> Dictionary:
	if lobby_data.has("Data"):
		return lobby_data["Data"]
	else:
		return {}

func get_all_lobby_tags() -> Dictionary:
	if lobby_data.has("Tags"):
		return lobby_data["Tags"]
	else:
		return {}

func expose_object(object : Object) -> void:
	object.set_meta("Exposed", true)

func hide_object(object : Object) -> void:
	object.set_meta("Exposed", false)

func object_is_exposed(object : Object) -> bool:
	return object.get_meta("Exposed", false)

func expose_func(function : Callable, permission : int = ENUMS.EXPOSE_PERMISSION.ANYONE) -> void:
	var object : Object = function.get_object()
	var functionName : String = function.get_method()
	var exposedArray : Array = object.get_meta("ExposedFunctions", [])
	if !exposedArray.has(functionName):
		exposedArray.append(functionName)
		object.set_meta("ExposedFunctions", exposedArray)
	
	var permissions : Dictionary = object.get_meta("ExposedFunctionPermissions", {})
	permissions[functionName] = permission
	object.set_meta("ExposedFunctionPermissions", permissions)
	
	if object is GDScript:
		create_resource_reference(object, object.resource_path)

func hide_func(function : Callable) -> void:
	var object : Object = function.get_object()
	var functionName : String = function.get_method()
	var exposedArray : Array = object.get_meta("ExposedFunctions", [])
	if exposedArray.has(functionName): exposedArray.erase(functionName)
	var permissions : Dictionary = object.get_meta("ExposedFunctionPermissions", {})
	if permissions.has(functionName): permissions.erase(functionName)

func function_is_exposed(object : Object, function_name : String) -> bool:
	var exposedArray : Array = object.get_meta("ExposedFunctions", [])
	return exposedArray.has(function_name)

func get_function_permission(object : Object, function_name : String) -> int:
	return object.get_meta("ExposedFunctionPermissions", {}).get(function_name, ENUMS.EXPOSE_PERMISSION.ANYONE)

func expose_signal(target_signal : Signal, permission : int = ENUMS.EXPOSE_PERMISSION.ANYONE) -> void:
	var object : Object = target_signal.get_object()
	var signal_name : StringName = target_signal.get_name()
	var exposedArray : Array = object.get_meta("ExposedSignals", [])
	if !exposedArray.has(signal_name):
		exposedArray.append(signal_name)
		object.set_meta("ExposedSignals", exposedArray)
	
	var permissions : Dictionary = object.get_meta("ExposedSignalPermissions", {})
	permissions[signal_name] = permission
	object.set_meta("ExposedSignalPermissions", permissions)

func signal_is_exposed(object : Object, signal_name : StringName) -> bool:
	var exposedArray : Array = object.get_meta("ExposedSignals", [])
	return exposedArray.has(signal_name)

func get_signal_permission(object : Object, signal_name : StringName) -> int:
	return object.get_meta("ExposedSignalPermissions", {}).get(signal_name, ENUMS.EXPOSE_PERMISSION.ANYONE)

func hide_signal(target_signal : Signal) -> void:
	var exposedArray : Array = target_signal.get_object().get_meta("ExposedSignals", [])
	var signal_name : StringName = target_signal.get_name()
	if exposedArray.has(signal_name): exposedArray.erase(signal_name)
	var permissions : Dictionary = target_signal.get_object().get_meta("ExposedSignalPermissions", {})
	if permissions.has(signal_name): permissions.erase(signal_name)

func expose_property(object : Object, property_name : String, permission : int = ENUMS.EXPOSE_PERMISSION.ANYONE) -> void:
	var exposedArray : Array = object.get_meta("ExposedProperties", [])
	if !exposedArray.has(property_name):
		exposedArray.append(property_name)
		object.set_meta("ExposedProperties", exposedArray)
	
	var permissions : Dictionary = object.get_meta("ExposedPropertyPermissions", {})
	permissions[property_name] = permission
	object.set_meta("ExposedPropertyPermissions", permissions)

func hide_property(object : Object, propertyName : String) -> void:
	var exposedArray : Array = object.get_meta("ExposedProperties", [])
	if exposedArray.has(propertyName): exposedArray.erase(propertyName)
	var permissions : Dictionary = object.get_meta("ExposedPropertyPermissions", {})
	if permissions.has(propertyName): permissions.erase(propertyName)

func property_is_exposed(object : Object, propertyName : String) -> bool:
	var exposedArray : Array = object.get_meta("ExposedProperties", [])
	return exposedArray.has(propertyName)

func get_property_permission(object : Object, property_name : String) -> int:
	return object.get_meta("ExposedPropertyPermissions", {}).get(property_name, ENUMS.EXPOSE_PERMISSION.ANYONE)

func set_gdsync_owner(node : Node, owner) -> void:
	if owner == null:
		owner = -1
	if node.get_meta("gdsyncOwner", -1) == owner:
		return
	set_gdsync_owner_remote(node, owner)
	request_processor.set_gdsync_owner(node, owner)

func set_gdsync_owner_remote(node : Node, owner) -> void:
	if owner == null:
		owner = -1
	var previous_owner = node.get_meta("gdsyncOwner", -1)
	if previous_owner == owner:
		return
	
	var path_string : String = str(node.get_path())
	if owner_cache.has(path_string): owner_cache.erase(path_string)
	
	node.set_meta("gdsyncOwner", owner)
	emit_gdsync_owner_changed(node, owner)

func set_gdsync_owner_delayed(node_path : String, owner) -> void:
	owner_cache[node_path] = owner
	
	await get_tree().process_frame
	
	set_from_owner_cache(node_path)

func apply_cached_owners(node : Node) -> void:
	var path : String = str(node.get_path())
	for node_path in owner_cache.keys():
		if node_path == path or node_path.begins_with(path + "/"):
			set_from_owner_cache(node_path)

func set_from_owner_cache(node_path : String) -> void:
	if !owner_cache.has(node_path): return
	var owner = owner_cache[node_path]
	var node : Node = get_node_or_null(node_path)
	owner_cache.erase(node_path)
	if node == null: return
	set_gdsync_owner_remote(node, owner)

func emit_gdsync_owner_changed(node : Node, owner) -> void:
	if node.has_user_signal("gdsync_owner_changed"): node.emit_signal("gdsync_owner_changed", owner)
	for child in node.get_children():
		emit_gdsync_owner_changed(child, owner)

func get_gdsync_owner(node : Node) -> int:
	if node.is_inside_tree():
		var path_string : String = str(node.get_path())
		if owner_cache.has(path_string):
			set_gdsync_owner_remote(node, owner_cache[path_string])
	
	var ownerID : int = -1
	var p : Node = node
	while p != null and ownerID < 0:
		if p.has_meta("gdsyncOwner"):
			var id = p.get_meta("gdsyncOwner", null)
			if id != null: ownerID = id
		p = p.get_parent()
	return ownerID

func is_gdsync_owner(node : Node) -> bool:
	return get_gdsync_owner(node) == GDSync.get_client_id()

func connect_gdsync_owner_changed(node : Node, callable : Callable) -> void:
	if !node.has_user_signal("gdsync_owner_changed"):
		node.add_user_signal("gdsync_owner_changed", ["owner"])
	node.connect("gdsync_owner_changed", callable)

func disconnect_gdsync_owner_changed(node : Node, callable : Callable) -> void:
	node.disconnect("gdsync_owner_changed", callable)

func _on_scene_change() -> void:
	request_processor.end_scene_swap()
	_track_current_scene()

func _track_current_scene() -> void:
	current_scene = get_tree().current_scene
	if current_scene == null: return
	if !current_scene.tree_exiting.is_connected(_on_old_scene_exiting):
		current_scene.tree_exiting.connect(_on_old_scene_exiting)

func _on_old_scene_exiting() -> void:
	current_scene.tree_exiting.disconnect(_on_old_scene_exiting)
	_scene_swap_elapsed = 0.0
	request_processor.begin_scene_swap()

func _process_scene_swap(delta : float) -> void:
	if active_scene_change != "" or !request_processor.is_scene_swapping(): return
	
	_scene_swap_elapsed += delta
	if get_tree().current_scene == null and _scene_swap_elapsed < _SCENE_SWAP_TIMEOUT: return
	_on_scene_change()

func change_scene(scene_path : String) -> void:
	GDSync.call_func(load_scene, scene_path)
	load_scene(scene_path)

func load_scene(scene_path : String) -> void:
	if active_scene_change != "":
		push_error("Another scene change is already in progress.")
		return
	
	scene_ready_list.clear()
	active_scene_change = scene_path
	_scene_change_elapsed = 0.0
	_scene_change_resolved = false
	GDSync.change_scene_called.emit(scene_path)
	
	var tree : SceneTree = get_tree()
	var packed_scene : PackedScene = await load_resource_threaded(tree, scene_path)
	var new_scene : Node = await instantiate_threaded(tree, packed_scene)
	
	if new_scene == null:
		GDSync.call_func(switch_scene_failed)
		switch_scene_failed()
		return
	
	if scene_path != active_scene_change:
		new_scene.queue_free()
		return
	
	var own_id : int = GDSync.get_client_id()
	GDSync.call_func(mark_scene_ready, own_id)
	mark_scene_ready(own_id)
	
	await scene_ready
	if scene_path != active_scene_change:
		new_scene.queue_free()
		return
	
	var old_scene : Node = tree.current_scene
	
	new_scene.tree_entered.connect(
		func set_current_scene() -> void:
			tree.current_scene = new_scene
	)
	
	tree.root.add_child(new_scene)
	if old_scene != null:
		tree.root.remove_child(old_scene)
		old_scene.free()
	
	tree.current_scene = new_scene
	
	active_scene_change = ""
	request_processor.end_scene_swap()

func _process_scene_change(delta : float) -> void:
	if active_scene_change == "" or _scene_change_resolved: return
	
	if !GDSync.is_active():
		logger.write_error("Scene change aborted, the connection was lost. <"+active_scene_change+">")
		switch_scene_failed()
		return
	
	_scene_change_elapsed += delta
	var timeout : float = _SCENE_CHANGE_TIMEOUT if GDSync.is_host() else _SCENE_CHANGE_CLIENT_TIMEOUT
	if _scene_change_elapsed < timeout: return
	
	logger.write_error("Scene change timed out, not all clients reported ready. <"+active_scene_change+">")
	if GDSync.is_host(): GDSync.call_func(switch_scene_failed)
	switch_scene_failed()

func mark_scene_ready(client_id : int) -> void:
	if active_scene_change == "": return
	if !scene_ready_list.has(client_id): scene_ready_list.append(client_id)
	check_scene_ready()

func check_scene_ready() -> void:
	if active_scene_change == "" or _scene_change_resolved: return
	if !GDSync.is_host(): return
	
	for client in get_all_clients():
		if !scene_ready_list.has(client): return
	
	GDSync.call_func(switch_scene_success)
	switch_scene_success()

func switch_scene_success() -> void:
	if active_scene_change == "": return
	_scene_change_resolved = true
	scene_ready_list.clear()
	GDSync.change_scene_success.emit(active_scene_change)
	request_processor.begin_scene_swap()
	scene_ready.emit.call_deferred()

func switch_scene_failed() -> void:
	if active_scene_change == "": return
	var scene_path : String = active_scene_change
	_scene_change_resolved = true
	scene_ready_list.clear()
	active_scene_change = ""
	request_processor.cancel_scene_swap()
	GDSync.change_scene_failed.emit(scene_path)
	scene_ready.emit.call_deferred()

func load_resource_threaded(tree : SceneTree, path : String) -> Resource:
	if connection_controller.is_web_export:
		return load(path)
	else:
		if ResourceLoader.load_threaded_request(path) == OK:
			while ResourceLoader.load_threaded_get_status(path) == ResourceLoader.ThreadLoadStatus.THREAD_LOAD_IN_PROGRESS:
				await tree.create_timer(0.05).timeout
			
			if ResourceLoader.load_threaded_get_status(path) == ResourceLoader.ThreadLoadStatus.THREAD_LOAD_LOADED:
				return ResourceLoader.load_threaded_get(path)
	
	return null

func instantiate_threaded(tree : SceneTree, packed_scene : PackedScene) -> Node:
	if packed_scene == null: return null
	
	if connection_controller.is_web_export:
		return packed_scene.instantiate()
	else:
		var thread : Thread = Thread.new()
		
		var callable : Callable = func instantiate(scene : PackedScene):
			return scene.instantiate()
		
		thread.start(
			callable.bind(packed_scene)
		)
		
		while thread.is_alive():
			await tree.create_timer(0.02).timeout
		
		return thread.wait_to_finish()

func emit_signal_on_clients(clients : Array, target_signal : Signal, params : Array) -> void:
	var id : String
	var object : Object = target_signal.get_object()
	var signal_name : StringName = target_signal.get_name()
	
	if object is Node:
		id = String(object.get_path())
		
		for i in range(10):
			if object.has_meta("PauseSync"):
				await get_tree().process_frame
	elif object is RefCounted:
		if !has_resource_reference(object):
			logger.write_error("Creating emit signal request failed, the Resource was not registered. <"+str(object)+"><"+signal_name+">")
			push_error("Resource must be registered using GDSync.register_resource()")
			return
	
	for client in clients:
		if client == GDSync.get_client_id():
			emit_signal_remote(id, signal_name, params)
		else:
			var permission : int = get_signal_permission(object, signal_name)
			request_processor.create_function_call_request(emit_signal_remote, [id, signal_name, params], client, true, permission)

func emit_signal_remote(id : String, signal_name : String, params : Array) -> void:
	var object : Object
	if has_resource_by_reference(id):
		object = get_resource_by_reference(id)
	else:
		object = get_node_or_null(id)
	
	if object == null:
		logger.write_error("Emit signal failed since the Node or Resource was not found. <"+String(id)+"><"+signal_name+">")
		push_error("Attempted to call nonexistent function \""+signal_name+"\" on "+String(id))
		return
	
	if connection_controller.PROTECTED:
		if !object_is_exposed(object) and !signal_is_exposed(object, signal_name):
			logger.write_error("Emit signal failed since the object or signal was not exposed. <"+id+"><"+signal_name+">")
			push_error("Attempted to emit a protected signal \""+signal_name+"\" on "+id+", please expose it using GDSync.expose_signal() or GDSync.expose_node()/GDSync.expose_resource().")
			return
	if !object_is_exposed(object):
		if !is_caller_permitted(get_signal_permission(object, signal_name), -1, object):
			return
	
	if !object.has_signal(signal_name):
		logger.write_error("Emit signal failed since the Node or Resource does not contain the specified signal. <"+String(id)+"><"+signal_name+">")
		push_error("Attempted to emit nonexistent signal \""+signal_name+"\" on "+String(id))
		return
	
	var signal_data : Array = [signal_name]
	signal_data.append_array(params)
	object.callv("emit_signal", signal_data)

func get_ping(client_id : int, remove_frame_latency : bool) -> float:
	var rng : RandomNumberGenerator = RandomNumberGenerator.new()
	rng.randomize()
	var session_id : int = rng.randi()
	
	var session_data : Dictionary = {"ping" : 0.0, "count" : 0}
	ping_sessions[session_id] = session_data
	
	for i in range(5):
		var time : float = Time.get_ticks_msec()/1000.0
		GDSync.call_func_on(client_id, ping_send, GDSync.get_client_id(), session_id, time+(1.0/Engine.get_frames_per_second()) if remove_frame_latency else time, remove_frame_latency)
		await get_tree().create_timer(0.02).timeout
	
	for i in range(5):
		await get_tree().create_timer(0.1).timeout
		if session_data["count"] == 5: break
	
	ping_sessions.erase(session_id)
	
	if session_data["count"] == 0:
		return -1
	else:
		return session_data["ping"]/float(session_data["count"])

func ping_send(origin_client : int, session_id : int, time : float, remove_frame_latency : bool) -> void:
	GDSync.call_func_on(origin_client, ping_return, session_id, time+(1.0/Engine.get_frames_per_second()) if remove_frame_latency else time, remove_frame_latency)

func ping_return(session_id : int, time : float, remove_frame_latency : bool) -> void:
	if !ping_sessions.has(session_id): return
	var ping : float = Time.get_ticks_msec()/1000.0 - (time+(1.0/Engine.get_frames_per_second())) if remove_frame_latency else Time.get_ticks_msec()/1000.0 - time
	var session_data : Dictionary = ping_sessions[session_id]
	session_data["count"] = session_data["count"] + 1
	session_data["ping"] = session_data["ping"] + ping
