@icon("res://addons/GD-Sync/UI/Icons/SynchronizedAudioStreamPlayer.png")
extends AudioStreamPlayer3D
class_name SynchronizedAudioStreamPlayer3D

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

func play_synced(from_position : float = 0.0) -> void:
	GDSync.sync_var_relevant(self, "volume_db")
	GDSync.sync_var_relevant(self, "unit_size")
	GDSync.sync_var_relevant(self, "max_db")
	GDSync.sync_var_relevant(self, "pitch_scale")
	GDSync.sync_var_relevant(self, "max_distance")
	GDSync.sync_var_relevant(self, "attenuation")
	GDSync.call_func_all_relevant(_play_remote, from_position)

func stop_synced() -> void:
	GDSync.call_func_all_relevant(_stop_remote)

#Private functions ----------------------------------------------------------------------

var GDSync

func _ready() -> void:
	GDSync = get_node("/root/GDSync")
	
	GDSync.expose_var(self, "volume_db")
	GDSync.expose_var(self, "unit_size")
	GDSync.expose_var(self, "max_db")
	GDSync.expose_var(self, "pitch_scale")
	GDSync.expose_var(self, "max_distance")
	GDSync.expose_var(self, "attenuation")
	
	GDSync.expose_func(_play_remote)
	GDSync.expose_func(_stop_remote)

func _play_remote(from_position : float) -> void:
	play(from_position)

func _stop_remote() -> void:
	stop()

func _interest_object_client_entered(client_id : int) -> void:
	if !playing:
		return
	for property_name in ["volume_db", "unit_size", "max_db", "pitch_scale", "max_distance", "attenuation"]:
		GDSync.sync_var_on(client_id, self, property_name)
	GDSync.call_func_on(client_id, _play_remote, get_playback_position())
