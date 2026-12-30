@tool
@icon("res://addons/GD-Sync/UI/Icons/SynchronizeIcon.png")
extends Node
class_name PropertySynchronizer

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

## Allows you to manually synchronize a property. This function will only synchronize if the 
## property has actually changed.
## [br][br]If [param forced] is true, it will synchronize regardless of if the property has changed.
func synchronize(forced : bool = true, force_reliable : bool = false) -> void:
	for property_index in range(_property_paths.size()):
		var property_name : String = _property_paths[property_index]
		if !_property_lookup.has(property_name): continue
		
		var property_data : Dictionary = _property_lookup[property_name]
		var new_property = _get_sync_value(property_name)
		if forced or _check_property_changed(property_data, new_property):
			var parameters : Array = [
				_sync_received,
				property_index,
				new_property,
				_stamp_send(property_data),
			]
			if force_reliable or reliable:
				property_data["Unconfirmed"] = false
				GDSync.call_func_relevant.callv(parameters)
			else:
				property_data["Unconfirmed"] = true
				GDSync.call_func_relevant_unreliable.callv(parameters)
		elif property_data["Unconfirmed"]:
			_confirm_settled_value(property_index, property_data, new_property)

## Temporarily pauses interpolation for [param seconds]. Useful when teleporting a Node from one spot to another to prevent it from gliding there.
func pause_interpolation(seconds : float) -> void:
	_pause_interpolation_remote(seconds)
	GDSync.call_func_relevant(_pause_interpolation_remote, seconds)





#Private functions ----------------------------------------------------------------------

enum BROADCAST_MODE {
	## Broadcast when you are the host of this lobby.
	WHEN_HOST,
	## Broadcast when you are the not host of this lobby.
	WHEN_CLIENT,
	## Broadcast when you are the owner of this Node or any parent Node.
	WHEN_OWNER,
	## Broadcast on the last valid owner this Node had. If the last valid owner leaves or if no owner was ever assigned, it broadcasts on the host.
	WHEN_HOST_OR_LAST_VALID_OWNER,
	## Broadcast when you are the host of this lobby and this Node has no owner. If it does have an owner, only the owner broadcasts.
	## [br]Useful for scenario's like picking up and holding objects, where you want the owner to broadcast 
	## when the item is picked up. When it is dropped and the owner is removed, the lobby 
	## host goes back to broadcasting it.
	WHEN_HOST_AND_NO_OWNER_OR_OWNER,
	## Always broadcast. Never recommended.
	ALWAYS,
	## Never broadcast.
	NEVER,
}

signal value_changed(property_name : String, new_value)

enum PROCESS_MODE {
	## Broadcast during _process().
	PROCESS,
	## Broadcast during _physics_process().
	PHYSICS_PROCESS,
}

## Decides when to broadcast the properties to other clients.
@export var broadcast: BROADCAST_MODE : set = _set_broadcast
## Whether the properties should synchronize during [method _process] or [method _physics_process].
@export var process : PROCESS_MODE
## How many times per second the properties should be synchronized.
@export var refresh_rate : int = 30
## The Node on which you want to synchronize properties.
@export var node_path : NodePath :
	set(value):
		node_path = value
		node = get_node_or_null(node_path)
		_refresh_property_list()
		update_configuration_warnings()

## If reliable is enabled, packets that are lost will be 
## resend. We never recommend turning this on unless 
## the synchronized properties are crucial. 
## Enabling this can induce extra latency and data usage.
@export var reliable : bool = false

## A list of properties you want to synchronize.
## Supports indexed component paths such as [code]rotation:y[/code] and [code]position:x[/code].
## Property indices sent over the network are derived from this list's order.
@export var properties : PackedStringArray = [] : set = _set_properties

## If enabled, properties will be interpolated. This will smooth out the synchronization. 
## Interpolation is only applied to types that support interpolation.
## [br][br]
## Interpolation may be temporarily paused with [method pause_interpolation]. 
## Useful when teleporting a Node from one spot to another to prevent it from gliding there.
var interpolated : bool = false :
	set(value):
		interpolated = value
		notify_property_list_changed()

## How fast the chosen property is interpolated. 
## [br][br]It is recommended to keep 
## this number the same or slightly higher than the [member refresh_rate].
## [br][br]The smoothing looks the same at every frame rate.
## At 60 or higher the property snaps to the received value.
var interpolation_speed : float = 1.0

## If enabled, properties will be extrapolated. This will attempt to slightly mask latency by predicting the next value of the synchronized properties. 
## Extrapolation is applied to floats, Vector2, Vector3, Vector4 and rotation properties.
var extrapolated : bool = false :
	set(value):
		extrapolated = value
		notify_property_list_changed()

## The maximum amount of time in seconds that extrapolation may predict.
## Prediction also ends shortly after an expected update did not arrive.
var max_extrapolation_time : float = 0.2

var GDSync

var node : Node

var _cooldown : float = 0.0
var _current_cooldown : float = 0.0
var _interval_cooldown : float = 0.0
var _should_broadcast : bool = false
var _last_owner : int = -1
var _user_wants_interpolation : bool = false
var _interest_reentry_restore_token : int = 0
var _interpolation_pauses : int = 0

var _property_lookup : Dictionary = {}
var _property_paths : PackedStringArray = []

const _INTERPOLATION_REFERENCE_FPS : float = 60.0
const _EXTRAPOLATION_GROWTH_INTERVALS : float = 1.25
const _EXTRAPOLATION_REST_INTERVALS : float = 3.0
const _EXTRAPOLATION_RESTART_INTERVALS : float = 4.0
const _EXTRAPOLATION_MAX_ACCELERATION : float = 2.0

const _SETTLE_MSEC : int = 200
const _OUTDATED_WINDOW : float = 0.5

const _VECTOR2_COMPONENTS : Array[String] = ["x", "y"]
const _VECTOR3_COMPONENTS : Array[String] = ["x", "y", "z"]
const _VECTOR4_COMPONENTS : Array[String] = ["x", "y", "z", "w"]
const _COLOR_COMPONENTS : Array[String] = ["r", "g", "b", "a", "h", "s", "v"]

func _ready() -> void:
	node = get_node_or_null(node_path)
	if Engine.is_editor_hint():
		set_process(false)
		set_physics_process(false)
		_refresh_property_lookup()
		_refresh_property_list()
	else:
		assert(node != null, "PropertySynchronizer Node is null")
		
		GDSync = get_node("/root/GDSync")
		
		_cooldown = 1.0/refresh_rate
		_last_owner = GDSync.get_gdsync_owner(self)
		
		GDSync.expose_func(_sync_received)
		GDSync.expose_func(_pause_interpolation_remote)
		GDSync.host_changed.connect(_host_changed)
		GDSync.client_joined.connect(_client_joined)
		GDSync.client_left.connect(_client_left)
		GDSync.connect_gdsync_owner_changed(self, _owner_changed)
		
		_refresh_property_lookup()
		_clean_property_lookup()
		_update_sync_mode()
		set_process(process == PROCESS_MODE.PROCESS)
		set_physics_process(process == PROCESS_MODE.PHYSICS_PROCESS)
		
		if interpolated:
			interpolated = false
			await value_changed
			interpolated = true
			_user_wants_interpolation = true
		else:
			extrapolated = false
			_user_wants_interpolation = false

func _pause_interpolation_remote(seconds : float) -> void:
	_interpolation_pauses += 1
	await get_tree().create_timer(seconds).timeout
	_interpolation_pauses -= 1

func _is_interpolating() -> bool:
	return interpolated and _interpolation_pauses == 0

func _set_properties(p : PackedStringArray) -> void:
	properties = p
	_refresh_property_lookup()
	update_configuration_warnings()

func _set_broadcast(mode : int) -> void:
	broadcast = mode
	_update_sync_mode()

func _owner_changed(owner) -> void:
	if owner >= 0: _last_owner = owner
	_update_sync_mode()

func _host_changed(is_host : bool, new_host_id : int) -> void:
	_update_sync_mode()

func _update_sync_mode() -> void:
	if Engine.is_editor_hint() || GDSync == null: return
	var was_broadcasting : bool = _should_broadcast
	var is_host : bool = GDSync.is_host()
	var is_owner : bool = GDSync.is_gdsync_owner(self)
	match (broadcast):
		BROADCAST_MODE.WHEN_HOST:
			_should_broadcast = is_host
		BROADCAST_MODE.WHEN_CLIENT:
			_should_broadcast = !is_host
		BROADCAST_MODE.WHEN_OWNER:
			_should_broadcast = is_owner
		BROADCAST_MODE.WHEN_HOST_OR_LAST_VALID_OWNER:
			var valid_owner : bool = GDSync.lobby_get_all_clients().has(_last_owner)
			_should_broadcast = (is_host and !valid_owner) || (valid_owner and _last_owner == GDSync.get_client_id())
		BROADCAST_MODE.WHEN_HOST_AND_NO_OWNER_OR_OWNER:
			_should_broadcast = (is_host and GDSync.get_gdsync_owner(self) < 0) || is_owner
		BROADCAST_MODE.ALWAYS:
			_should_broadcast = true
		BROADCAST_MODE.NEVER:
			_should_broadcast = false
	
	if _should_broadcast and !was_broadcasting:
		for property_data in _property_lookup.values():
			if property_data["TargetValue"] != null:
				property_data["Unconfirmed"] = true
				_stamp_send(property_data)

func _process(delta : float) -> void:
	_check_property_states(delta)

func _physics_process(delta : float) -> void:
	_check_property_states(delta)

func _check_property_states(delta : float) -> void:
	if !GDSync.is_active(): return
	if _should_broadcast:
		if _may_synchronize(delta):
			synchronize(false)
	else:
		if extrapolated: _extrapolate(delta)
		if _is_interpolating(): _interpolate(delta)

func _check_property_changed(property_data : Dictionary, new_property) -> bool:
	if property_data["Type"] == TYPE_DICTIONARY:
		if property_data["TargetValue"] == null or !new_property.recursive_equal(property_data["TargetValue"], 5):
			property_data["TargetValue"] = new_property.duplicate(true)
			return true
	
	if property_data["Type"] == TYPE_ARRAY:
		if new_property != property_data["TargetValue"]:
			property_data["TargetValue"] = new_property.duplicate(true)
			return true
	
	if new_property != property_data["TargetValue"]:
		property_data["TargetValue"] = new_property
		return true
	
	return false

func _may_synchronize(delta : float) -> bool:
	_current_cooldown -= delta
	if _current_cooldown <= 0:
		_current_cooldown += _cooldown
		return true
	return false

func _stamp_send(property_data : Dictionary) -> float:
	var send_time : float = GDSync.get_multiplayer_time()
	var last_send_time : float = property_data["SendTime"]
	if send_time < last_send_time and last_send_time - send_time < _OUTDATED_WINDOW:
		send_time = last_send_time + 0.001
	property_data["SendTime"] = send_time
	property_data["SendMsec"] = Time.get_ticks_msec()
	return send_time

func _confirm_settled_value(property_index : int, property_data : Dictionary, value) -> void:
	var elapsed : int = Time.get_ticks_msec() - property_data["SendMsec"]
	if elapsed < _SETTLE_MSEC:
		return
	property_data["Unconfirmed"] = false
	var send_time : float = property_data["SendTime"] if elapsed < _SETTLE_MSEC * 10 else _stamp_send(property_data)
	GDSync.call_func_relevant(_sync_received, property_index, value, send_time)

func _is_outdated(property_data : Dictionary, new_value, send_time : float) -> bool:
	var sender : int = GDSync.get_sender_id()
	if property_data["Sender"] != sender:
		property_data["Sender"] = sender
		property_data["SenderRepeats"] = false
		return false
	
	var age : float = property_data["LastSyncTime"] - send_time
	if age == 0.0:
		var received = property_data["ReceivedValue"]
		if typeof(received) == typeof(new_value) and received == new_value:
			property_data["SenderRepeats"] = true
			return true
	return property_data["SenderRepeats"] and age > 0.0 and age < _OUTDATED_WINDOW

func _client_joined(client_id : int) -> void:
	if GDSync._interest_manager.has_interest_object(self):
		return
	if _should_broadcast:
		synchronize(true, true)

func _interest_object_local_entered(_client_id : int) -> void:
	if _should_broadcast or !_user_wants_interpolation:
		return
	_interest_reentry_restore_token += 1
	var token := _interest_reentry_restore_token
	interpolated = false
	await get_tree().create_timer(0.5).timeout
	if token != _interest_reentry_restore_token:
		return
	if !_should_broadcast and _user_wants_interpolation:
		interpolated = true


func _interest_object_client_entered(client_id : int) -> void:
	if !_should_broadcast:
		return
	for property_index in range(_property_paths.size()):
		var property_name : String = _property_paths[property_index]
		if !_property_lookup.has(property_name):
			continue
		GDSync.call_func_on(
			client_id,
			_sync_received,
			property_index,
			_get_sync_value(property_name),
			_stamp_send(_property_lookup[property_name]),
			true
		)

func _client_left(client_id : int) -> void:
	_update_sync_mode()

func _sync_received(property_index : int, new_value, send_time : float, force_snap : bool = false) -> void:
	if property_index < 0 or property_index >= _property_paths.size(): return
	
	var property_name : String = _property_paths[property_index]
	if !_property_lookup.has(property_name): return
	
	var property_data : Dictionary = _property_lookup[property_name]
	if _is_outdated(property_data, new_value, send_time) and !force_snap: return
	if extrapolated:
		_update_velocity(property_name, property_data, new_value, send_time, force_snap or _interpolation_pauses > 0)
	property_data["TargetValue"] = new_value
	property_data["ReceivedValue"] = new_value
	property_data["LastSyncTime"] = send_time
	
	if force_snap:
		_interest_reentry_restore_token += 1
		_set_sync_value(property_name, new_value)
		value_changed.emit(property_name, new_value)
		call_deferred("_restore_interpolation_after_interest_reentry")
		return
	
	if !_is_interpolating() || !property_data["IsFloating"]:
		_set_sync_value(property_name, new_value)
		value_changed.emit(property_name, new_value)


func _restore_interpolation_after_interest_reentry() -> void:
	if _should_broadcast or !_user_wants_interpolation:
		return
	interpolated = true

func _is_indexed_property_path(property_path : String) -> bool:
	return property_path.contains(":")

func _parse_indexed_property_path(property_path : String) -> Dictionary:
	var parts : PackedStringArray = property_path.split(":", false, 1)
	return {
		"BaseName" : parts[0],
		"Component" : parts[1],
	}

func _find_property_type(property_name : String, property_list : Array) -> int:
	for node_property in property_list:
		if node_property["name"] == property_name:
			return node_property["type"]
	return -1

func _is_valid_indexed_component(base_type : int, component : String) -> bool:
	match base_type:
		TYPE_VECTOR2:
			return component in _VECTOR2_COMPONENTS
		TYPE_VECTOR3:
			return component in _VECTOR3_COMPONENTS
		TYPE_VECTOR4:
			return component in _VECTOR4_COMPONENTS
		TYPE_COLOR:
			return component in _COLOR_COMPONENTS
	return false

func _property_type_is_floating(property_type : int) -> bool:
	return (
		property_type == TYPE_INT
		or property_type == TYPE_FLOAT
		or property_type == TYPE_VECTOR2
		or property_type == TYPE_VECTOR3
		or property_type == TYPE_VECTOR4
		or property_type == TYPE_COLOR
		or property_type == TYPE_QUATERNION
		or property_type == TYPE_BASIS
	)

func _create_property_metadata(property_path : String, property_list : Array) -> Dictionary:
	var property_data : Dictionary = {
		"TargetValue" : null,
		"ReceivedValue" : null,
		"SmoothedValue" : 0.0,
		"Velocity" : null,
		"Speed" : 0.0,
		"LastSyncTime" : 0.0,
		"Sender" : -1,
		"SenderRepeats" : false,
		"SendTime" : 0.0,
		"SendMsec" : 0,
		"Unconfirmed" : false,
		"LastReceivedMsec" : 0,
		"Type" : -1,
		"IsFloating" : false,
		"Exists" : false,
		"Indexed" : false,
	}
	
	if !_is_indexed_property_path(property_path):
		var property_type : int = _find_property_type(property_path, property_list)
		if property_type == -1:
			return property_data
		
		property_data["Exists"] = true
		property_data["Type"] = property_type
		property_data["IsFloating"] = _property_type_is_floating(property_type)
		return property_data
	
	var parsed : Dictionary = _parse_indexed_property_path(property_path)
	var base_type : int = _find_property_type(parsed["BaseName"], property_list)
	if base_type == -1 or !_is_valid_indexed_component(base_type, parsed["Component"]):
		return property_data
	
	property_data["Indexed"] = true
	property_data["Exists"] = true
	property_data["Type"] = TYPE_FLOAT
	property_data["IsFloating"] = true
	return property_data

func _get_sync_value(property_path : String):
	if _is_indexed_property_path(property_path):
		return node.get_indexed(property_path)
	return node.get(property_path)

func _set_sync_value(property_path : String, value) -> void:
	if _is_indexed_property_path(property_path):
		node.set_indexed(property_path, value)
	else:
		node.set(property_path, value)

func _rotation_base_name(property_name : String) -> String:
	if _is_indexed_property_path(property_name):
		return _parse_indexed_property_path(property_name)["BaseName"].to_lower()
	return property_name.to_lower()

func _is_angle_rotation_property(property_name : String, type : int) -> bool:
	var name : String = _rotation_base_name(property_name)
	if "degrees" in property_name.to_lower():
		return false
	if "velocity" in name or "speed" in name:
		return false
	match type:
		TYPE_FLOAT, TYPE_VECTOR2, TYPE_VECTOR3:
			return (
				name == "rotation"
				or name == "global_rotation"
				or name.ends_with("_rotation")
				or name.ends_with("rotation")
			)
	return false

func _lerp_rotation_value(current, target, weight : float, type : int):
	match type:
		TYPE_FLOAT:
			return lerp_angle(current, target, weight)
		TYPE_VECTOR2:
			return Vector2(
				lerp_angle(current.x, target.x, weight),
				lerp_angle(current.y, target.y, weight)
			)
		TYPE_VECTOR3:
			return Vector3(
				lerp_angle(current.x, target.x, weight),
				lerp_angle(current.y, target.y, weight),
				lerp_angle(current.z, target.z, weight)
			)
	return lerp(current, target, weight)

func _rotation_delta(last, target, type : int):
	match type:
		TYPE_FLOAT:
			return angle_difference(last, target)
		TYPE_VECTOR2:
			return Vector2(
				angle_difference(last.x, target.x),
				angle_difference(last.y, target.y)
			)
		TYPE_VECTOR3:
			return Vector3(
				angle_difference(last.x, target.x),
				angle_difference(last.y, target.y),
				angle_difference(last.z, target.z)
			)
	return target - last

func _interpolation_weight(delta : float) -> float:
	var remaining : float = 1.0 - clampf(interpolation_speed / _INTERPOLATION_REFERENCE_FPS, 0.0, 1.0)
	return 1.0 - pow(remaining, delta * _INTERPOLATION_REFERENCE_FPS)

func _interpolate(delta : float) -> void:
	for property_name in _property_lookup:
		var property_data : Dictionary = _property_lookup[property_name]
		if !property_data["IsFloating"]: continue
		
		var current_value = _get_sync_value(property_name)
		var target_value = property_data.get("TargetValue", current_value)
		
		if current_value == null || target_value == null: continue
		
		var weight : float = _interpolation_weight(delta)
		var property_type : int = property_data["Type"]
		var lerped_value
		
		if property_type == TYPE_BASIS:
			current_value = current_value.orthonormalized()
			target_value = target_value.orthonormalized()
			
			var scale : Vector3 = node.scale
			
			lerped_value = lerp(current_value, target_value, weight)
			_set_sync_value(property_name, lerped_value)
			
			node.scale = scale
		elif property_type == TYPE_INT:
			if roundi(property_data["SmoothedValue"]) != current_value:
				property_data["SmoothedValue"] = float(current_value)
			property_data["SmoothedValue"] = lerpf(property_data["SmoothedValue"], target_value, weight)
			lerped_value = roundi(property_data["SmoothedValue"])
			_set_sync_value(property_name, lerped_value)
		elif _is_angle_rotation_property(property_name, property_type):
			lerped_value = _lerp_rotation_value(current_value, target_value, weight, property_type)
			_set_sync_value(property_name, lerped_value)
		else:
			lerped_value = lerp(current_value, target_value, weight)
			_set_sync_value(property_name, lerped_value)
		
		value_changed.emit(property_name, lerped_value)

func _can_extrapolate(property_type : int) -> bool:
	return (
		property_type == TYPE_FLOAT
		or property_type == TYPE_VECTOR2
		or property_type == TYPE_VECTOR3
		or property_type == TYPE_VECTOR4
	)

func _update_velocity(property_name : String, property_data : Dictionary, new_value, send_time : float, jumped : bool) -> void:
	var last_value = property_data["ReceivedValue"]
	var elapsed : float = send_time - property_data["LastSyncTime"]
	property_data["LastReceivedMsec"] = Time.get_ticks_msec()
	property_data["Velocity"] = null
	
	var property_type : int = property_data["Type"]
	if jumped or last_value == null or elapsed <= 0.0 or !_can_extrapolate(property_type):
		return
	
	var change
	if _is_angle_rotation_property(property_name, property_type):
		change = _rotation_delta(last_value, new_value, property_type)
	else:
		change = new_value - last_value
	
	var was_at_rest : bool = elapsed > _cooldown * _EXTRAPOLATION_RESTART_INTERVALS
	var velocity = change / (_cooldown if was_at_rest else maxf(elapsed, _cooldown * 0.5))
	var speed : float = absf(velocity) if property_type == TYPE_FLOAT else velocity.length()
	var speed_limit : float = property_data["Speed"] * _EXTRAPOLATION_MAX_ACCELERATION
	property_data["Speed"] = speed
	if was_at_rest:
		return
	property_data["Velocity"] = velocity * (speed_limit / speed) if speed > speed_limit else velocity

func _extrapolate(delta : float) -> void:
	for property_name in _property_lookup:
		var property_data : Dictionary = _property_lookup[property_name]
		var velocity = property_data["Velocity"]
		if velocity == null: continue
		
		var waited : float = (Time.get_ticks_msec() - property_data["LastReceivedMsec"]) / 1000.0
		if waited > _cooldown * _EXTRAPOLATION_REST_INTERVALS:
			property_data["TargetValue"] = property_data["ReceivedValue"]
			continue
		
		var overdue : float = maxf(waited - _cooldown * _EXTRAPOLATION_GROWTH_INTERVALS, 0.0)
		var age : float = GDSync.get_multiplayer_time() - property_data["LastSyncTime"] - overdue
		property_data["TargetValue"] = property_data["ReceivedValue"] + velocity * clampf(age, 0.0, max_extrapolation_time)

func _refresh_property_lookup() -> void:
	if node == null: return
	_property_lookup.clear()
	_property_paths = properties.duplicate()
	
	var property_list : Array = node.get_property_list()
	if node.get_script() != null:
		var script : Script = node.get_script()
		if script.get_class() != "CSharpScript":
			property_list.append_array(script.get_script_property_list())
		elif Engine.is_editor_hint():
			property_list.append_array(_parse_csharp_properties(script))
		else:
			property_list.append_array(script.get_script_property_list())
			property_list.append_array(_parse_csharp_properties(script))
	
	for property_name in properties:
		var property_data : Dictionary = _create_property_metadata(property_name, property_list)
		if !property_data["Exists"] and !Engine.is_editor_hint():
			property_data = _create_runtime_property_metadata(property_name)
		_property_lookup[property_name] = property_data

func _parse_csharp_properties(script : Script) -> Array[Dictionary]:
	var csharp_code : String = FileAccess.get_file_as_string(script.resource_path)
	var lines : PackedStringArray = csharp_code.split("\n")
	
	var variables : Array[Dictionary] = []
	var inside_method : bool = false
	var brace_level : int = 0
	var method_regex : RegEx = RegEx.new()
	var var_regex : RegEx = RegEx.new()
	method_regex.compile(r"^(?:public|private|protected|internal|static|virtual|override|sealed|async|new|\s)*\s*\w+\s+\w+\s*\(.*\)\s*\{?$")
	var_regex.compile(r"^(?:public|private|protected|internal|static|const|readonly|\s)*\s*(\w+)\s+(\w+)\s*(=.*)?;")
	
	var type_mapping : Dictionary = {
		"float": TYPE_FLOAT,
		"Vector2": TYPE_VECTOR2,
		"Vector3": TYPE_VECTOR3,
		"Vector4": TYPE_VECTOR4,
		"Color": TYPE_COLOR,
		"Quaternion": TYPE_QUATERNION,
		"Basis": TYPE_BASIS,
	}
	
	for line in lines:
		line = line.strip_edges()
		if line == "" or line.begins_with("//"):
			continue
		brace_level += line.count("{") - line.count("}")
		if not inside_method:
			if method_regex.search(line):
				inside_method = true
				continue
			var var_match : RegExMatch = var_regex.search(line)
			if var_match:
				var type_name : String = var_match.get_string(1)
				var var_name : String = var_match.get_string(2)
				if type_name in type_mapping:
					variables.append({"name" : var_name, "type" : type_mapping[type_name]})
		else:
			if brace_level == 0:
				inside_method = false
	return variables

func _create_runtime_property_metadata(property_path : String) -> Dictionary:
	var property_data : Dictionary = _create_property_metadata(property_path, [])
	if _is_indexed_property_path(property_path):
		var parsed : Dictionary = _parse_indexed_property_path(property_path)
		if !(parsed["BaseName"] in node):
			return property_data
		var base_type : int = typeof(node.get(parsed["BaseName"]))
		if base_type == TYPE_NIL or !_is_valid_indexed_component(base_type, parsed["Component"]):
			return property_data
		property_data["Indexed"] = true
		property_data["Exists"] = true
		property_data["Type"] = TYPE_FLOAT
		property_data["IsFloating"] = true
		return property_data
	if !(property_path in node):
		return property_data
	var value = node.get(property_path)
	var property_type : int = typeof(value)
	if property_type == TYPE_NIL:
		return property_data
	property_data["Exists"] = true
	property_data["Type"] = property_type
	property_data["IsFloating"] = _property_type_is_floating(property_type)
	return property_data

func _clean_property_lookup() -> void:
	for property_name in _property_lookup:
		var property_data : Dictionary = _property_lookup[property_name]
		if !property_data["Exists"]: _property_lookup.erase(property_name)

func _get_configuration_warnings() -> PackedStringArray:
	var node : Node = get_node_or_null(node_path)
	if node == null:
		return ["No NodePath is specified."]
	
	var warnings : PackedStringArray = []
	
	_refresh_property_lookup()
	for property_name in _property_lookup:
		var property_data : Dictionary = _property_lookup[property_name]
		if !property_data["Exists"]:
			warnings.append("The selected Node does not have the property \""+property_name+"\"")
	
	return warnings

func _refresh_property_list() -> void:
	notify_property_list_changed()

func _get_property_list() -> Array[Dictionary]:
	var properties : Array[Dictionary] = []
	
	properties.append({
		"name" : "interpolation",
		"type" : TYPE_BOOL,
		"usage" : PROPERTY_USAGE_GROUP 
	})
	
	properties.append({
		"name" : "interpolated",
		"type" : TYPE_BOOL,
		"usage" : PROPERTY_USAGE_DEFAULT 
	})
	
	properties.append({
		"name" : "interpolation_speed",
		"type" : TYPE_FLOAT,
		"usage" : PROPERTY_USAGE_DEFAULT if interpolated else PROPERTY_USAGE_NO_EDITOR
	})
	
	properties.append({
		"name" : "extrapolation",
		"type" : TYPE_BOOL,
		"usage" : PROPERTY_USAGE_GROUP if interpolated else PROPERTY_USAGE_NO_EDITOR
	})
	
	properties.append({
		"name" : "extrapolated",
		"type" : TYPE_BOOL,
		"usage" : PROPERTY_USAGE_DEFAULT if interpolated else PROPERTY_USAGE_NO_EDITOR
	})
	
	properties.append({
		"name" : "max_extrapolation_time",
		"type" : TYPE_FLOAT,
		"usage" : PROPERTY_USAGE_DEFAULT if interpolated and extrapolated else PROPERTY_USAGE_NO_EDITOR 
	})
	
	return properties
