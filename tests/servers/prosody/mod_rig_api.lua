-- mod_rig_api: the Prosody rig's stand-in for the one ejabberd mod_http_api
-- command the suites call, kick_session (test_catchup_rooms.tcl,
-- test_catchup_history.tcl): POST /api/kick_session with
-- {"user":U,"host":H,"resource":R,"reason":T} ends that session on the
-- server, its XEP-0198 resumption revoked (mod_smacks' pre-session-close),
-- so the client's next stream is a fresh one that joins its rooms again
-- rather than a resumption. Answers 0 as ejabberd does, 404 for no such
-- session. Loaded on the rig's VirtualHost only; HTTP there listens on
-- the loopback alone (with_prosody.sh), and a request from anywhere else
-- is refused besides.
local json = require "util.json";

module:depends("http");

local function kick_session(event)
	local request, response = event.request, event.response;
	if request.ip ~= "127.0.0.1" and request.ip ~= "::1" then
		return 403;
	end
	local args = json.decode(request.body or "");
	if type(args) ~= "table" or type(args.user) ~= "string"
			or type(args.resource) ~= "string" then
		return 400;
	end
	local host = prosody.hosts[args.host or module.host];
	local user = host and host.sessions and host.sessions[args.user];
	local session = user and user.sessions[args.resource];
	if not session then
		local held = {};
		for resource in pairs(user and user.sessions or {}) do held[#held+1] = resource; end
		module:log("info", "kick_session %s@%s/%s: no such session (%s)", args.user,
			args.host or module.host, args.resource, table.concat(held, " "));
		response.status_code = 404;
		response.headers.content_type = "application/json";
		return json.encode({ status = "error"; code = 404;
			message = "no session " .. args.resource .. " (held: " .. table.concat(held, " ") .. ")" });
	end
	module:log("info", "kick_session %s@%s/%s: %s", args.user, args.host or module.host,
		args.resource, args.reason or "");
	session:close({ condition = "policy-violation", text = args.reason or "kicked" });
	response.headers.content_type = "application/json";
	return "0";
end

module:provides("http", {
	default_path = "/api";
	route = {
		["POST /kick_session"] = kick_session;
	};
});
