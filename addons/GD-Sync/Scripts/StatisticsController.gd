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

const FLUSH_INTERVAL : float = 5.0
const MAX_PENDING_ENTRIES : int = 100
const MAX_BINS : int = 64
const MAX_REFUSED : int = 20
const MAX_BIN_INDEX : int = 1710

var GDSync
var request_processor
var connection_controller
var logger

var _pending : Dictionary = {}
var _refused : Dictionary = {}
var _flush_timer : float = FLUSH_INTERVAL
var _name_pattern : RegEx = RegEx.new()
var _bucket_pattern : RegEx = RegEx.new()

func _ready() -> void:
	name = "StatisticsController"
	request_processor = GDSync._request_processor
	connection_controller = GDSync._connection_controller
	logger = GDSync._logger
	_name_pattern.compile("^[A-Za-z0-9_.-]{1,32}$")
	_bucket_pattern.compile("^[A-Za-z0-9_.: -]{0,32}$")
	GDSync.disconnected.connect(disconnected)

func _process(delta : float) -> void:
	if _pending.is_empty() and _refused.is_empty():
		return
	_flush_timer -= delta
	if _flush_timer <= 0.0 or _pending.size() >= MAX_PENDING_ENTRIES:
		flush()

func record(statistic : String, value : float, bucket : String = "") -> void:
	if !_name_pattern.search(statistic):
		logger.write_error("Invalid statistic name. <"+statistic+">")
		GDSync.statistic_rejected.emit(statistic, ENUMS.STATISTIC_ERROR.INVALID_NAME)
		return
	if !_bucket_pattern.search(bucket):
		logger.write_error("Invalid statistic bucket. <"+bucket+">")
		_refuse(statistic, bucket)
		GDSync.statistic_rejected.emit(statistic, ENUMS.STATISTIC_ERROR.INVALID_NAME)
		return
	if !is_finite(value):
		GDSync.statistic_rejected.emit(statistic, ENUMS.STATISTIC_ERROR.INVALID_VALUE)
		return
	if connection_controller.is_local():
		return

	var key : String = statistic+"\n"+bucket
	if _pending.has(key):
		var entry : Array = _pending[key]
		if entry[6] == null and value != entry[4]:
			entry[6] = {bin_index(entry[4]): entry[2]}
		if entry[6] != null:
			_add_to_bins(entry[6], bin_index(value))
		entry[2] += 1
		entry[3] += value
		entry[4] = minf(entry[4], value)
		entry[5] = maxf(entry[5], value)
	else:
		_pending[key] = [statistic, bucket, 1, value, value, value, null]

static func bin_index(value : float) -> int:
	var size : float = absf(value)
	if size < 0.001:
		return 0
	var exponent : int = floori(log(size) / log(10.0))
	var digits : int = _digits(size, exponent)
	if digits < 10:
		exponent -= 1
		digits = _digits(size, exponent)
	elif digits > 99:
		exponent += 1
		digits = _digits(size, exponent)
	var index : int = clampi(1 + (exponent + 3) * 90 + digits - 10, 1, MAX_BIN_INDEX)
	return -index if value < 0.0 else index

static func _digits(size : float, exponent : int) -> int:
	return floori(size / pow(10.0, exponent - 1) + 1e-9)

func _add_to_bins(bins : Dictionary, index : int) -> void:
	if !bins.has(index) and bins.size() >= MAX_BINS:
		var nearest : int = bins.keys()[0]
		for other in bins:
			if absi(other - index) < absi(nearest - index):
				nearest = other
		index = nearest
	bins[index] = bins.get(index, 0) + 1

func _refuse(statistic : String, bucket : String) -> void:
	if connection_controller.is_local():
		return
	bucket = bucket.left(48)
	var key : String = statistic+"\n"+bucket
	if _refused.has(key):
		_refused[key][2] += 1
	elif _refused.size() < MAX_REFUSED:
		_refused[key] = [statistic, bucket, 1]

func flush() -> void:
	_flush_timer = FLUSH_INTERVAL
	if _pending.is_empty() and _refused.is_empty():
		return
	if !connection_controller.valid_connection() or connection_controller.is_local():
		_pending.clear()
		_refused.clear()
		return
	if connection_controller.status != ENUMS.CONNECTION_STATUS.CONNECTION_SECURED:
		return
	var entries : Array = _pending.values()
	var refused : Array = _refused.values()
	_pending.clear()
	_refused.clear()
	for entry in entries:
		var bins = entry.pop_back()
		if bins != null:
			var packed : PackedInt32Array = []
			for index in bins:
				packed.append(index)
				packed.append(bins[index])
			entry.append(packed)
	for start in range(0, entries.size(), MAX_PENDING_ENTRIES):
		request_processor.create_record_statistics_request(entries.slice(start, start + MAX_PENDING_ENTRIES))
	if !refused.is_empty():
		request_processor.create_record_statistics_request([], refused)

func rejected(statistic : String, error : int) -> void:
	logger.write_error("Statistic rejected. <"+statistic+"><"+str(error)+">")
	GDSync.statistic_rejected.emit(statistic, error)

func disconnected() -> void:
	_pending.clear()
	_refused.clear()
	_flush_timer = FLUSH_INTERVAL
