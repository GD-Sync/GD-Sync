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

var GDSync
var connection_controller
var data_controller
var logger

var active_lb : String = ""

const _REQUEST_TIMEOUT_MS : int = 20000
const _KEEP_ALIVE_MS : int = 30000

const _READ_ENDPOINTS : PackedStringArray = [
	"isverified",
	"getplayerdocument",
	"browseplayercollection",
	"hasplayerdocument",
	"hasleaderboard",
	"getleaderboardstoken",
	"browseleaderboardtoken",
	"getleaderboardscore",
	"getfriendstatus",
	"getfriends",
	"getlobbyinvitations",
	"getpartyinvitations",
]

var _idle_connections : Array[Dictionary] = []

func _ready():
	GDSync = get_node("/root/GDSync")
	name = "HTTPSController"
	connection_controller = GDSync._connection_controller
	data_controller = GDSync._data_controller
	logger = GDSync._logger

func perform_https_request(endpoint : String, message : Dictionary) -> Dictionary:
	logger.write_log("Making HTTP request. <"+endpoint+"><"+str(message)+">", "[HTTP]")
	
	if !GDSync.is_active():
		logger.write_error("Failed HTTP request as the plugin is not active. <"+endpoint+">", "[HTTP]")
		push_error("You must first start the plugin using GDSync.start_multiplayer() before using any cloudstorage functions.")
		return {"Code" : 1}
	
	if active_lb.is_empty():
		logger.write_error("Failed HTTP request, no load balancer resolved. <"+endpoint+">", "[HTTP]")
		return {"Code" : 1}
	
	message["PublicKey"] = connection_controller._PUBLIC_KEY
	
	var result : Array = await _post(active_lb+"/"+endpoint, var_to_str(message), _READ_ENDPOINTS.has(endpoint))
	
	logger.write_log("Completed HTTP request. <"+endpoint+"><"+str(result[1])+">", "[HTTP]")
	
	if result[1] == 200:
		var text : String = result[3].get_string_from_utf8()
		var received_message : Variant = str_to_var(text)
		if typeof(received_message) != TYPE_DICTIONARY:
			logger.write_error("Malformed HTTP response. <"+endpoint+"><"+text.left(200)+">", "[HTTP]")
			return {"Code" : 1}
		logger.write_log("Successful HTTP request. <"+endpoint+"><"+text+">", "[HTTP]")
		return received_message
	else:
		logger.write_error("Failed HTTP request. <"+endpoint+"><"+str(result[1])+">", "[HTTP]")
		return {"Code" : 1 if result[1] != 503 else 3}

func _post(url : String, body : String, repeatable : bool = false) -> Array:
	if OS.has_feature("web"):
		return await _post_with_node(url, body)
	
	var scheme_end : int = url.find("://") + 3
	var path_start : int = url.find("/", scheme_end)
	var origin : String = url.left(path_start)
	var path : String = url.substr(path_start)
	var deadline : int = Time.get_ticks_msec() + _REQUEST_TIMEOUT_MS
	
	var client : HTTPClient = _take_idle_connection(origin) if repeatable else null
	if client != null:
		var reused : Array = await _exchange(client, origin, path, body, deadline)
		if reused[0] != HTTPRequest.RESULT_NO_RESPONSE:
			return reused
		logger.write_log("Reused connection was closed, reconnecting. <"+origin+">", "[HTTP]")
	
	client = HTTPClient.new()
	var secure : bool = origin.begins_with("https://")
	var host : String = origin.substr(scheme_end)
	var port : int = 443 if secure else 80
	if host.contains(":"):
		port = host.get_slice(":", 1).to_int()
		host = host.get_slice(":", 0)
	if client.connect_to_host(host, port, TLSOptions.client() if secure else null) != OK:
		return _failed_result(HTTPRequest.RESULT_CANT_CONNECT)
	while client.get_status() in [HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING]:
		if Time.get_ticks_msec() > deadline:
			return _failed_result(HTTPRequest.RESULT_TIMEOUT)
		client.poll()
		await get_tree().process_frame
	if client.get_status() != HTTPClient.STATUS_CONNECTED:
		return _failed_result(HTTPRequest.RESULT_CANT_CONNECT)
	return await _exchange(client, origin, path, body, deadline)

func _post_with_node(url : String, body : String) -> Array:
	var request : HTTPRequest = HTTPRequest.new()
	request.timeout = _REQUEST_TIMEOUT_MS / 1000.0
	add_child(request)
	var result : Array = _failed_result(HTTPRequest.RESULT_CANT_CONNECT)
	if request.request(url, ["Content-Type: text/plain"], HTTPClient.METHOD_POST, body) == OK:
		result = await request.request_completed
	request.queue_free()
	return result

func _exchange(client : HTTPClient, origin : String, path : String, body : String, deadline : int) -> Array:
	var headers : PackedStringArray = ["Content-Type: text/plain", "Accept-Encoding: gzip"]
	if client.request(HTTPClient.METHOD_POST, path, headers, body) != OK:
		return _failed_result(HTTPRequest.RESULT_NO_RESPONSE)
	
	var status : int = client.get_status()
	while status == HTTPClient.STATUS_REQUESTING:
		if Time.get_ticks_msec() > deadline:
			return _failed_result(HTTPRequest.RESULT_TIMEOUT)
		await get_tree().process_frame
		client.poll()
		status = client.get_status()
	if !client.has_response():
		return _failed_result(HTTPRequest.RESULT_NO_RESPONSE)
	
	var response_code : int = client.get_response_code()
	var body_length : int = client.get_response_body_length()
	var chunked : bool = client.is_response_chunked()
	var response_headers : Dictionary = {}
	var raw_headers : Dictionary = client.get_response_headers_as_dictionary()
	for header in raw_headers:
		response_headers[str(header).to_lower()] = raw_headers[header]
	
	var received : PackedByteArray = []
	while status == HTTPClient.STATUS_BODY:
		if Time.get_ticks_msec() > deadline:
			return _failed_result(HTTPRequest.RESULT_TIMEOUT)
		var chunk : PackedByteArray = client.read_response_body_chunk()
		received.append_array(chunk)
		status = client.get_status()
		if status == HTTPClient.STATUS_BODY and chunk.is_empty():
			await get_tree().process_frame
			client.poll()
			status = client.get_status()
	
	if status != HTTPClient.STATUS_CONNECTED:
		if status != HTTPClient.STATUS_DISCONNECTED or chunked or (body_length >= 0 and received.size() != body_length):
			return _failed_result(HTTPRequest.RESULT_CONNECTION_ERROR)
	elif str(response_headers.get("connection", "")).to_lower() != "close":
		_idle_connections.append({"Client" : client, "Origin" : origin, "Since" : Time.get_ticks_msec()})
	
	if str(response_headers.get("content-encoding", "")).to_lower() == "gzip":
		received = received.decompress_dynamic(-1, FileAccess.COMPRESSION_GZIP)
	return [HTTPRequest.RESULT_SUCCESS, response_code, response_headers, received]

func _take_idle_connection(origin : String) -> HTTPClient:
	while !_idle_connections.is_empty():
		var idle : Dictionary = _idle_connections.pop_back()
		var client : HTTPClient = idle["Client"]
		client.poll()
		if (
			idle["Origin"] == origin
			and Time.get_ticks_msec() - idle["Since"] < _KEEP_ALIVE_MS
			and client.get_status() == HTTPClient.STATUS_CONNECTED
		):
			return client
	return null

func _failed_result(result : int) -> Array:
	return [result, 0, {}, PackedByteArray()]

func ping_https(url : String, timeout_seconds : float = 3.0) -> float:
	logger.write_log("HTTPS ping. <"+url+">", "[HTTP]")
	var request : HTTPRequest = HTTPRequest.new()
	request.timeout = timeout_seconds
	add_child(request)
	
	var started_ms : int = Time.get_ticks_msec()
	var error : Error = request.request(url, [], HTTPClient.METHOD_GET)
	if error != OK:
		request.queue_free()
		logger.write_error("HTTPS ping failed to start. <"+url+"><"+str(error)+">", "[HTTP]")
		return -1.0
	
	var result = await request.request_completed
	var elapsed_ms : float = float(Time.get_ticks_msec() - started_ms)
	request.queue_free()
	
	var response_code : int = result[1]
	if response_code <= 0:
		logger.write_error("HTTPS ping failed. <"+url+"><"+str(response_code)+">", "[HTTP]")
		return -1.0
	
	logger.write_log("HTTPS ping complete. <"+url+"><"+str(elapsed_ms)+"ms><"+str(response_code)+">", "[HTTP]")
	return elapsed_ms
