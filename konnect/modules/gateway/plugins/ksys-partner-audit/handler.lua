-- ksys-partner-audit
-- Writes one JSON line per partner request to the Kong log (pod logs), for example:
--   ksys_audit {"ts":1765890000123,"request_id":"...","partner":"acme-insurance",
--               "consumer":"acme-insurance","auth":"api-key","cert_sha256":"4a72...",
--               "client_ip":"203.0.113.10","method":"GET","path":"/partner/v1/policies",
--               "status":200}
-- It answers the audit question "which partner read what, when, and was it allowed?".
-- Refused requests are logged too (status 401, 403, 429), with whatever was known by then.
-- It never logs the API key or the token.
--
-- partner and cert_sha256 come from the partner certificate check (pre-function), through
-- kong.ctx.shared. The same fields are also added to Kong's log record (set_serialize_value),
-- so any log plugin added later (http-log, file-log) carries them.

local Plugin = {
  PRIORITY = 5, -- log phase, after the other plugins
  VERSION = "1.0.0",
}

-- Minimal JSON writer for flat values (no require: Kong's sandbox blocks cjson)
local function json_string(s)
  s = string.gsub(tostring(s), '[%c"\\]', function(c)
    if c == '"' then return '\\"' end
    if c == "\\" then return "\\\\" end
    return string.format("\\u%04x", string.byte(c))
  end)
  return '"' .. s .. '"'
end

local ORDER = { "ts", "request_id", "partner", "consumer", "auth", "cert_sha256",
                "client_ip", "method", "path", "status" }

local function to_json(record)
  local parts = {}
  for _, key in ipairs(ORDER) do
    local v = record[key]
    if v ~= nil then
      local value = type(v) == "number" and tostring(v) or json_string(v)
      parts[#parts + 1] = json_string(key) .. ":" .. value
    end
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

-- Partner routes are named <api>-key and <api>-oauth (partners.tf)
local function auth_type(route)
  local name = route and route.name or ""
  if string.find(name, "%-oauth$") then return "oauth2" end
  if string.find(name, "%-key$") then return "api-key" end
  return nil
end

local function run(conf)
  local consumer = kong.client.get_consumer()
  local record = {
    ts = kong.request.get_start_time(),
    request_id = kong.response.get_header("X-Request-ID") or kong.request.get_header("X-Request-ID"),
    partner = kong.ctx.shared.ksys_cert_partner,
    consumer = consumer and consumer.username or nil,
    auth = auth_type(kong.router.get_route()),
    cert_sha256 = kong.ctx.shared.ksys_cert_sha256,
    client_ip = kong.request.get_header("x-ksys-client-ip"),
    method = kong.request.get_method(),
    path = kong.request.get_path(),
    status = kong.response.get_status(),
  }

  for _, key in ipairs(ORDER) do
    if record[key] ~= nil then
      kong.log.set_serialize_value("ksys." .. key, record[key])
    end
  end

  kong.log.notice(conf.tag or "ksys_audit", " ", to_json(record))
end

-- Fails open: an unexpected error is logged and the request carries on (the response has already been sent)
function Plugin:log(conf)
  local ok, err = pcall(run, conf)
  if not ok then
    kong.log.err("ksys-partner-audit failed: ", tostring(err))
  end
end

return Plugin
