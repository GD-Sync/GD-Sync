@tool
@icon("res://addons/GD-Sync/UI/Icons/SynchronizedAnimationTree.png")
extends AnimationTree
class_name SynchronizedAnimationTree
## An [AnimationTree] that replicates its state to other clients.
##
## Parameters, requests and state machine states are all synchronized automatically.
## Changes made locally on a client that is receiving are ignored, and advance expressions are not evaluated there.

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

enum BROADCAST_MODE {
	## Broadcast when you are the host of this lobby.
	WHEN_HOST,
	## Broadcast when you are the not host of this lobby.
	WHEN_CLIENT,
	## Broadcast when you are the owner of this Node or any parent Node.
	WHEN_OWNER,
	## Broadcast on the last valid owner this Node had. If the last valid owner leaves or if no owner was ever assigned, it broadcasts on the host.
	WHEN_HOST_OR_LAST_VALID_OWNER,
	## Broadcast when you are the host of this lobby and this Node has no owner.
	## If it does have an owner, only the owner broadcasts.
	## [br]Useful for scenario's like picking up and holding objects, where you want the owner to broadcast
	## when the item is picked up. When it is dropped and the owner is removed, the lobby
	## host goes back to broadcasting it.
	WHEN_HOST_AND_NO_OWNER_OR_OWNER,
	## Always broadcast. Never recommended.
	ALWAYS,
	## Never broadcast.
	NEVER,
}

const _CORRECTION_DELAY : float = 0.5
const _LEGACY_DELAY : float = 1.0
const _LEGACY_VARIABLES : PackedStringArray = ["add_amount", "blend_amount", "blend_position", "scale"]
const _KIND_STATE_MACHINE : int = 0
const _KIND_TRANSITION : int = 1
const _KIND_ONE_SHOT : int = 2
const _CONTINUOUS_TYPES : Array[int] = [TYPE_FLOAT, TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4, TYPE_COLOR, TYPE_QUATERNION]

## Decides when to broadcast animation changes to other clients.
@export var broadcast: BROADCAST_MODE : set = _set_broadcast
## How many times per second continuous parameters (blend amounts, blend positions, time scales) are sent.
## Conditions, requests and state changes are always sent immediately.
@export var refresh_rate : int = 15

var last_owner : int = -1

var GDSync

var _parameters : Dictionary = {}
var _continuous : Dictionary = {}
var _requests : Dictionary = {}
var _state_kinds : Dictionary = {}
var _state_bases : Dictionary = {}
var _machines : Dictionary = {}
var _states : Dictionary = {}
var _targets : Dictionary = {}
var _mismatch_time : Dictionary = {}
var _forced_one_shots : Dictionary = {}
var _one_shots : Dictionary = {}
var _restart_cancelled : Dictionary = {}
var _interpolations : Dictionary = {}
var _pending_requests : Array = []
var _confirmed_clients : Dictionary = {}
var _unconfirmed_clients : Dictionary = {}
var _legacy_clients : Dictionary = {}

var _current_cooldown : float = 0.0
var _should_broadcast : bool = false
var _layout_dirty : bool = false
var _applying : bool = false
var _driven : bool = false
var _driver_id : int = -1
var _expression_base : NodePath
var _expression_blocker : Node

func _ready() -> void:
	if Engine.is_editor_hint():
		set_process(false)
		return

	GDSync = get_node("/root/GDSync")
	GDSync.expose_func(_receive_sync)
	GDSync.expose_func(_request_snapshot)
	GDSync.expose_func(_confirm_sync)
	GDSync.expose_func(_travel_remote)
	GDSync.expose_func(_set_remote)
	set_meta("RenamedFunctions", {"set": "_set_remote"})
	GDSync.connect_gdsync_owner_changed(self, _owner_changed)
	GDSync.host_changed.connect(_host_changed)
	GDSync.client_joined.connect(_client_joined)
	GDSync.client_left.connect(_client_left)
	GDSync.disconnected.connect(_disconnected)
	property_list_changed.connect(_mark_layout_dirty)
	mixer_applied.connect(_suppress_autorestart)

	_rebuild_layout()
	_update_sync_mode()

	if GDSync.is_active() and !_should_broadcast:
		GDSync.call_func(_request_snapshot)

func _process(delta : float) -> void:
	if !GDSync.is_active():
		return
	if _layout_dirty:
		_rebuild_layout()

	if _should_broadcast:
		_broadcast_changes.call_deferred(delta)
	elif _driven:
		_follow(delta)

func _set(property : StringName, value) -> bool:
	if _applying or GDSync == null or !GDSync.is_active():
		return false
	var name : String = String(property)
	if _should_broadcast:
		if _requests.has(name):
			_pending_requests.append([name, value])
		return false
	if !_driven or !(_parameters.has(name) or _requests.has(name)):
		return false
	var caller_id : int = GDSync._session_controller._incoming_caller_id
	if caller_id >= 0 and _LEGACY_VARIABLES.has(name.get_file()) and !_confirmed_clients.has(caller_id):
		_set_driven(false)
		return false
	return true

func _mark_layout_dirty() -> void:
	_layout_dirty = true

func _rebuild_layout() -> void:
	_parameters.clear()
	_continuous.clear()
	_requests.clear()
	_state_kinds.clear()
	_state_bases.clear()
	_machines.clear()
	_states.clear()
	_targets.clear()
	_mismatch_time.clear()
	_forced_one_shots.clear()
	_one_shots.clear()
	_restart_cancelled.clear()
	_interpolations.clear()

	if tree_root != null:
		for property in get_property_list():
			_register_property(property)
		for key in _state_kinds:
			_states[key] = _read_state(key)

	_layout_dirty = false

func _register_property(property : Dictionary) -> void:
	var name : String = property["name"]
	if !name.begins_with("parameters/"):
		return

	var base : String = name.substr(0, name.rfind("/") + 1)
	var leaf : String = name.substr(base.length())
	var node_path : String = base.trim_prefix("parameters/").trim_suffix("/")
	var node = _find_animation_node(node_path)

	if property["type"] == TYPE_OBJECT:
		if leaf == "playback" and node is AnimationNodeStateMachine and !_is_grouped(node_path):
			_machines[name] = node
			_state_kinds[name] = _KIND_STATE_MACHINE
			_state_bases[name] = base
		return

	if leaf == "current_state" and node is AnimationNodeTransition:
		_state_kinds[name] = _KIND_TRANSITION
		_state_bases[name] = base
	elif leaf == "active" and node is AnimationNodeOneShot:
		_state_kinds[name] = _KIND_ONE_SHOT
		_state_bases[name] = base
		_one_shots[name] = node

	var usage : int = property["usage"]
	if usage == PROPERTY_USAGE_NONE or usage & PROPERTY_USAGE_READ_ONLY:
		return

	if (leaf == "request" and node is AnimationNodeOneShot) \
	or (leaf == "transition_request" and node is AnimationNodeTransition) \
	or (leaf == "seek_request" and node is AnimationNodeTimeSeek):
		_requests[name] = true
		return

	_parameters[name] = get(name)
	if _LEGACY_VARIABLES.has(leaf):
		GDSync.expose_var(self, name)
	if _CONTINUOUS_TYPES.has(property["type"]):
		var is_blend_space : bool = node is AnimationNodeBlendSpace1D or node is AnimationNodeBlendSpace2D
		_continuous[name] = node if leaf == "blend_position" and is_blend_space else null

func _interpolates(name : String) -> bool:
	if !_continuous.has(name):
		return false
	var blend_space = _continuous[name]
	return blend_space == null or blend_space.blend_mode == AnimationNodeBlendSpace1D.BLEND_MODE_INTERPOLATED

func _find_animation_node(path : String) -> AnimationNode:
	var node = tree_root
	if path.is_empty():
		return node

	for segment in path.split("/"):
		if node == null:
			return null
		if node is AnimationNodeBlendTree or node is AnimationNodeStateMachine:
			node = node.get_node(segment) if node.has_node(segment) else null
		elif node is AnimationNodeBlendSpace1D or node is AnimationNodeBlendSpace2D:
			var index : int = node.find_blend_point_by_name(segment) if node.has_method("find_blend_point_by_name") else -1
			if index < 0 and segment.is_valid_int():
				index = int(segment)
			if index < 0 or index >= node.get_blend_point_count():
				return null
			node = node.get_blend_point_node(index)
		elif node.get_script() != null and node.has_method("_get_child_by_name"):
			node = node._get_child_by_name(segment)
		else:
			return null
	return node

func _is_grouped(path : String) -> bool:
	if path.is_empty():
		return false
	var node = _find_animation_node(path)
	if !(node is AnimationNodeStateMachine) or node.state_machine_type != AnimationNodeStateMachine.STATE_MACHINE_TYPE_GROUPED:
		return false
	var parent_path : String = path.substr(0, path.rfind("/")) if path.contains("/") else ""
	return _find_animation_node(parent_path) is AnimationNodeStateMachine

func _read_state(key : String):
	match _state_kinds[key]:
		_KIND_STATE_MACHINE:
			return _read_machine_state(key)
		_KIND_TRANSITION:
			return String(get(key))
		_KIND_ONE_SHOT:
			return bool(get(key))
	return null

func _read_machine_state(key : String) -> String:
	var playback : AnimationNodeStateMachinePlayback = get(key)
	if playback == null or !playback.is_playing():
		return ""

	var machine : AnimationNodeStateMachine = _machines[key]
	var base : String = _state_bases[key]
	var current : String = String(playback.get_current_node())
	var state : String = current

	while machine.has_node(current):
		var child = machine.get_node(current)
		if !(child is AnimationNodeStateMachine) or child.state_machine_type != AnimationNodeStateMachine.STATE_MACHINE_TYPE_GROUPED:
			break
		base += current + "/"
		var child_playback : AnimationNodeStateMachinePlayback = get(base + "playback")
		if child_playback == null:
			break
		current = String(child_playback.get_current_node())
		if current.is_empty() or current == "Start" or current == "End":
			break
		state += "/" + current
		machine = child

	return state

func _same(a, b) -> bool:
	return typeof(a) == typeof(b) and a == b

func _broadcast_changes(delta : float) -> void:
	if !_should_broadcast or !GDSync.is_active():
		return
	_detect_legacy_clients(delta)
	_current_cooldown -= delta
	var send_continuous : bool = _current_cooldown <= 0.0
	if send_continuous:
		_current_cooldown = maxf(_current_cooldown + 1.0 / maxi(refresh_rate, 1), 0.0)

	var changed_parameters : Dictionary = {}
	for name in _parameters:
		if !send_continuous and _interpolates(name):
			continue
		var value = get(name)
		if !_same(value, _parameters[name]):
			_parameters[name] = value
			changed_parameters[name] = value

	var changed_states : Dictionary = {}
	for key in _state_kinds:
		var state = _read_state(key)
		if !_same(state, _states[key]):
			_states[key] = state
			changed_states[key] = state

	if changed_parameters.is_empty() and changed_states.is_empty() and _pending_requests.is_empty():
		return

	_send_sync(changed_parameters, _pending_requests, changed_states, false)
	_pending_requests = []

func _send_sync(parameters : Dictionary, requests : Array, states : Dictionary, teleport : bool) -> void:
	var clients : Array = GDSync._interest_manager.get_relevant_clients(self)
	for client_id in clients:
		_await_confirmation(client_id)

	if _legacy_clients.is_empty():
		GDSync.call_func_relevant(_receive_sync, parameters, requests, states, teleport)
		return
	for client_id in clients:
		if _legacy_clients.has(client_id):
			_send_legacy_sync(client_id, parameters, requests, states)
		else:
			GDSync.call_func_on(client_id, _receive_sync, parameters, requests, states, teleport)

func _await_confirmation(client_id : int) -> void:
	if !_confirmed_clients.has(client_id) and !_legacy_clients.has(client_id) and !_unconfirmed_clients.has(client_id):
		_unconfirmed_clients[client_id] = 0.0

func _detect_legacy_clients(delta : float) -> void:
	for client_id in _unconfirmed_clients.keys():
		_unconfirmed_clients[client_id] += delta
		if _unconfirmed_clients[client_id] < _LEGACY_DELAY:
			continue
		_unconfirmed_clients.erase(client_id)
		_legacy_clients[client_id] = true
		_send_legacy_snapshot(client_id)

func _confirm_client(client_id : int) -> void:
	_confirmed_clients[client_id] = true
	_unconfirmed_clients.erase(client_id)
	_legacy_clients.erase(client_id)

func _confirm_sync() -> void:
	_confirm_client(GDSync.get_sender_id())

func _send_legacy_sync(client_id : int, parameters : Dictionary, requests : Array, states : Dictionary) -> void:
	for name in parameters:
		GDSync.call_func_on(client_id, set, name, parameters[name])
	for request in requests:
		if request[0].get_file() == "seek_request":
			GDSync.call_func_on(client_id, set, request[0], request[1])
	for key in states:
		match _state_kinds[key]:
			_KIND_STATE_MACHINE:
				if !states[key].is_empty():
					GDSync.call_func_on(client_id, _travel_remote, key, states[key])
			_KIND_TRANSITION:
				if !states[key].is_empty():
					GDSync.call_func_on(client_id, set, _state_bases[key] + "transition_request", states[key])
			_KIND_ONE_SHOT:
				GDSync.call_func_on(client_id, set, _state_bases[key] + "request",
					AnimationNodeOneShot.ONE_SHOT_REQUEST_FIRE if states[key] else AnimationNodeOneShot.ONE_SHOT_REQUEST_ABORT)

func _send_legacy_snapshot(client_id : int) -> void:
	_send_legacy_sync(client_id, _read_parameters(), [], _read_states())

func _is_legacy_sender() -> bool:
	var client_id : int = GDSync.get_sender_id()
	if _confirmed_clients.has(client_id):
		GDSync.call_func_on(client_id, _confirm_sync)
		return false
	return true

func _travel_remote(state_machine_path : String, node_name : String) -> void:
	if _should_broadcast or !_is_legacy_sender():
		return
	_set_driven(false)
	var state_machine = get(state_machine_path)
	if state_machine is AnimationNodeStateMachinePlayback and !node_name.is_empty():
		state_machine.travel(node_name)

func _set_remote(property : StringName, value : Variant) -> void:
	if _should_broadcast or !_is_legacy_sender():
		return
	_set_driven(false)
	if _requests.has(String(property)) or _parameters.has(String(property)):
		set(property, value)

func _follow(delta : float) -> void:
	_applying = true

	var step : float = delta * maxi(refresh_rate, 1)
	for name in _interpolations.keys():
		var interpolation : Array = _interpolations[name]
		interpolation[2] = minf(interpolation[2] + step, 1.0)
		if interpolation[2] >= 1.0:
			set(name, interpolation[1])
			_interpolations.erase(name)
		else:
			set(name, lerp(interpolation[0], interpolation[1], interpolation[2]))

	for key in _targets:
		if _same(_read_state(key), _targets[key]):
			_mismatch_time[key] = 0.0
			continue
		_mismatch_time[key] += delta
		if _mismatch_time[key] >= _CORRECTION_DELAY:
			_mismatch_time[key] = 0.0
			_apply_state(key, true)

	_applying = false

func _receive_sync(parameters : Dictionary, requests : Array, states : Dictionary, teleport : bool) -> void:
	if !_confirmed_clients.has(GDSync.get_sender_id()):
		_confirm_client(GDSync.get_sender_id())
		GDSync.call_func_on(GDSync.get_sender_id(), _confirm_sync)
	if _should_broadcast:
		return
	if _layout_dirty:
		_rebuild_layout()

	_driver_id = GDSync.get_sender_id()
	_set_driven(true)
	_applying = true

	for name in parameters:
		if !_parameters.has(name):
			continue
		var value = parameters[name]
		var current = get(name)
		_parameters[name] = value
		if !teleport and _interpolates(name) and typeof(value) == typeof(current):
			_interpolations[name] = [current, value, 0.0]
		else:
			_interpolations.erase(name)
			set(name, value)

	var requested_bases : Dictionary = {}
	for request in requests:
		if request is Array and request.size() == 2 and _requests.has(request[0]):
			set(request[0], request[1])
			var request_base : String = String(request[0]).substr(0, String(request[0]).rfind("/") + 1)
			requested_bases[request_base] = true
			_forced_one_shots.erase(request_base + "active")
			if _one_shots.has(request_base + "active"):
				if request[1] == AnimationNodeOneShot.ONE_SHOT_REQUEST_ABORT:
					_restart_cancelled[request_base + "active"] = true
				elif request[1] == AnimationNodeOneShot.ONE_SHOT_REQUEST_FIRE:
					_restart_cancelled.erase(request_base + "active")

	for key in states:
		if !_state_kinds.has(key):
			continue
		_targets[key] = states[key]
		_mismatch_time[key] = 0.0
		match _state_kinds[key]:
			_KIND_STATE_MACHINE:
				_apply_state(key, teleport)
			_KIND_TRANSITION:
				if teleport or !requested_bases.has(_state_bases[key]):
					_apply_state(key, teleport)
			_KIND_ONE_SHOT:
				if teleport:
					_apply_state(key, true)
				elif !requested_bases.has(_state_bases[key]) and (states[key] or _forced_one_shots.has(key)):
					_apply_state(key, false)
				if states[key]:
					_restart_cancelled.erase(key)
				else:
					_forced_one_shots.erase(key)

	_applying = false

func _apply_state(key : String, teleport : bool) -> void:
	var target = _targets[key]
	var base : String = _state_bases[key]
	match _state_kinds[key]:
		_KIND_STATE_MACHINE:
			_apply_machine_state(key, String(target), teleport)
		_KIND_TRANSITION:
			if !String(target).is_empty() and String(get(key)) != String(target):
				set(base + "transition_request", target)
		_KIND_ONE_SHOT:
			if target and !get(base + "internal_active"):
				set(base + "request", AnimationNodeOneShot.ONE_SHOT_REQUEST_FIRE)
				if teleport:
					_forced_one_shots[key] = true
			elif !target and get(base + "internal_active"):
				set(base + "request", AnimationNodeOneShot.ONE_SHOT_REQUEST_FADE_OUT)

func _apply_machine_state(key : String, target : String, teleport : bool) -> void:
	var playback : AnimationNodeStateMachinePlayback = get(key)
	if playback == null:
		return
	if target.is_empty():
		if playback.is_playing():
			playback.stop()
		return
	if _read_machine_state(key) == target:
		return

	var machine : AnimationNodeStateMachine = _machines[key]
	var top : String = target.get_slice("/", 0)
	if !machine.has_node(top):
		return

	var current : String = String(playback.get_current_node())
	if teleport or !playback.is_playing() or (current != top and !machine.has_transition(current, top)):
		playback.start(target)
	else:
		playback.travel(target)

func _set_driven(driven : bool) -> void:
	if _driven == driven:
		return
	_driven = driven

	if driven:
		if _expression_blocker == null:
			_expression_blocker = Node.new()
			_expression_blocker.name = "GDSyncExpressionBlocker"
			add_child(_expression_blocker, false, Node.INTERNAL_MODE_BACK)
		_expression_base = advance_expression_base_node
		advance_expression_base_node = get_path_to(_expression_blocker)
	else:
		if _expression_blocker != null and advance_expression_base_node == get_path_to(_expression_blocker):
			advance_expression_base_node = _expression_base
		_driver_id = -1
		_targets.clear()
		_mismatch_time.clear()
		_forced_one_shots.clear()
		_interpolations.clear()
		_resume_autorestart()

func _suppress_autorestart() -> void:
	if !_driven:
		return
	var was_applying : bool = _applying
	_applying = true
	for key in _one_shots:
		var restart_key : String = _state_bases[key] + "time_to_restart"
		if _one_shots[key].autorestart and get(restart_key) >= 0.0:
			set(restart_key, -1.0)
	_applying = was_applying

func _resume_autorestart() -> void:
	_applying = true
	for key in _one_shots:
		var one_shot : AnimationNodeOneShot = _one_shots[key]
		var restart_key : String = _state_bases[key] + "time_to_restart"
		if one_shot.autorestart and !_restart_cancelled.has(key) and !get(key) and get(restart_key) < 0.0:
			set(restart_key, one_shot.autorestart_delay + randf() * one_shot.autorestart_random_delay)
	_restart_cancelled.clear()
	_applying = false

func _send_snapshot(client_id : int, teleport : bool) -> void:
	if _layout_dirty:
		_rebuild_layout()

	if client_id < 0:
		_send_sync(_read_parameters(), [], _read_states(), teleport)
	elif _legacy_clients.has(client_id):
		_send_legacy_snapshot(client_id)
	else:
		_await_confirmation(client_id)
		GDSync.call_func_on(client_id, _receive_sync, _read_parameters(), [], _read_states(), teleport)

func _read_parameters() -> Dictionary:
	var parameters : Dictionary = {}
	for name in _parameters:
		parameters[name] = get(name)
	return parameters

func _read_states() -> Dictionary:
	var states : Dictionary = {}
	for key in _state_kinds:
		states[key] = _read_state(key)
	return states

func _request_snapshot() -> void:
	_confirm_client(GDSync.get_sender_id())
	if _should_broadcast:
		_send_snapshot(GDSync.get_sender_id(), true)

func _client_joined(client_id : int) -> void:
	if !_should_broadcast or GDSync._interest_manager.has_interest_object(self):
		return
	_send_snapshot(client_id, true)

func _disconnected() -> void:
	_set_driven(false)
	_confirmed_clients.clear()
	_unconfirmed_clients.clear()
	_legacy_clients.clear()

func _client_left(client_id : int) -> void:
	_confirmed_clients.erase(client_id)
	_unconfirmed_clients.erase(client_id)
	_legacy_clients.erase(client_id)
	if client_id == _driver_id:
		_set_driven(false)
	_update_sync_mode()

func _interest_object_client_entered(client_id : int) -> void:
	if _should_broadcast:
		_send_snapshot(client_id, true)

func _interest_object_local_entered(_client_id : int) -> void:
	if !_should_broadcast and GDSync.is_active():
		GDSync.call_func(_request_snapshot)

func _host_changed(is_host : bool, new_host_id : int) -> void:
	_update_sync_mode()

func _owner_changed(owner) -> void:
	if owner >= 0: last_owner = owner
	_update_sync_mode()

func _set_broadcast(mode : int) -> void:
	broadcast = mode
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
			var valid_owner : bool = GDSync.lobby_get_all_clients().has(last_owner)
			_should_broadcast = (is_host and !valid_owner) || (valid_owner and last_owner == GDSync.get_client_id())
		BROADCAST_MODE.WHEN_HOST_AND_NO_OWNER_OR_OWNER:
			_should_broadcast = (is_host and GDSync.get_gdsync_owner(self) < 0) || is_owner
		BROADCAST_MODE.ALWAYS:
			_should_broadcast = true
		BROADCAST_MODE.NEVER:
			_should_broadcast = false

	if _should_broadcast and !was_broadcasting:
		_set_driven(false)
		if _layout_dirty:
			_rebuild_layout()
		for name in _parameters:
			_parameters[name] = get(name)
		for key in _state_kinds:
			_states[key] = _read_state(key)
		_current_cooldown = 0.0
		if GDSync.is_active():
			_send_snapshot(-1, false)
	elif !_should_broadcast and was_broadcasting:
		_pending_requests = []
