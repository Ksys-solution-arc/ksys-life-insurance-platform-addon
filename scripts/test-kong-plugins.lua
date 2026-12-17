-- Unit tests for the KSYS custom Kong plugins (konnect/modules/gateway/plugins/*) and the
-- partner certificate check Lua. Run: python3 scripts/test-kong-plugins.py
--
-- Each plugin is loaded in a sandbox like Kong's "strict" untrusted_lua mode: only string,
-- math, table and a few base functions, plus a fake kong PDK. No require, setmetatable, os, io
-- or ngx: if a plugin used them, it would fail here as it would fail on the data plane.

local PLUGINS = PLUGINS_DIR -- set by the Python runner
local read_file = READ_FILE -- set by the Python runner

local passed, failed = 0, 0
local function check(name, cond, detail)
  if cond then
    passed = passed + 1
    print("PASS " .. name)
  else
    failed = failed + 1
    print("FAIL " .. name .. (detail and ("  -> " .. tostring(detail)) or ""))
  end
end

-- Fake kong PDK for one request --------------------------------------------------------------
local function lower_keys(t)
  local out = {}
  for k, v in pairs(t or {}) do out[string.lower(k)] = v end
  return out
end

local function fake_kong(req)
  local headers = lower_keys(req.headers)
  local st = {
    upstream_cleared = {}, upstream_set = {}, response_headers = {}, logs = {}, serialized = {},
    exit = nil, body = nil,
  }
  local resp_headers = lower_keys(req.response_headers)
  local kong = {
    ctx = { shared = req.ctx or {} },
    request = {
      get_headers = function() return req.headers or {} end,
      get_header = function(n) return headers[string.lower(n)] end,
      get_method = function() return req.method or "GET" end,
      get_path = function() return req.path or "/" end,
      get_start_time = function() return req.start_ms or 1765880000000 end,
    },
    service = {
      request = {
        -- Like Kong: clearing a header changes the request itself, so later plugins no longer see it
        clear_header = function(n)
          st.upstream_cleared[#st.upstream_cleared + 1] = n
          headers[string.lower(n)] = nil
          for k, _ in pairs(req.headers or {}) do
            if string.lower(k) == string.lower(n) then req.headers[k] = nil end
          end
        end,
        set_header = function(n, v) st.upstream_set[n] = v end,
      },
      response = {
        get_header = function(n) return resp_headers[string.lower(n)] end,
        get_raw_body = function() return req.body end,
      },
    },
    response = {
      exit = function(status, body) st.exit = { status = status, body = body } end,
      set_raw_body = function(b) st.body = b end,
      set_header = function(n, v) st.response_headers[n] = v end,
      get_header = function(n) return resp_headers[string.lower(n)] end,
      get_status = function() return req.status or 200 end,
    },
    client = { get_consumer = function() return req.consumer end },
    router = { get_route = function() return req.route end },
    log = {
      set_serialize_value = function(k, v) st.serialized[k] = v end,
    },
  }
  for _, level in ipairs({ "debug", "info", "notice", "warn", "err" }) do
    kong.log[level] = function(...)
      local parts = { ... }
      for i = 1, select("#", ...) do parts[i] = tostring(parts[i]) end
      st.logs[#st.logs + 1] = level .. ": " .. table.concat(parts)
    end
  end
  return kong, st
end

-- Sandbox like Kong's strict mode ------------------------------------------------------------
local function sandbox(kong)
  return {
    kong = kong, string = string, math = math, table = table,
    pairs = pairs, ipairs = ipairs, next = next, select = select, type = type,
    tostring = tostring, tonumber = tonumber, error = error, pcall = pcall, unpack = unpack,
  }
end

local function load_in_sandbox(code, name, env)
  local fn, err = loadstring(code, "=" .. name)
  if not fn then error(name .. ": " .. err) end
  setfenv(fn, env)
  return fn()
end

-- Defaults from schema.lua, overridden by conf
local function config_with_defaults(schema, conf)
  local out = {}
  for _, f in ipairs(schema.fields) do
    if f.config then
      for _, field in ipairs(f.config.fields) do
        for k, def in pairs(field) do out[k] = def.default end
      end
    end
  end
  for k, v in pairs(conf or {}) do out[k] = v end
  return out
end

local function run(plugin, phase, req, conf)
  local kong, st = fake_kong(req)
  local env = sandbox(kong)
  local schema = load_in_sandbox(read_file(PLUGINS .. "/" .. plugin .. "/schema.lua"), plugin .. "/schema.lua", sandbox(nil))
  local handler = load_in_sandbox(read_file(PLUGINS .. "/" .. plugin .. "/handler.lua"), plugin .. "/handler.lua", env)
  assert(schema.name == plugin, "schema name must be " .. plugin)
  assert(type(handler.PRIORITY) == "number" and handler.VERSION, "PRIORITY and VERSION")
  assert(handler[phase], plugin .. " has no " .. phase .. " phase")
  handler[phase](handler, config_with_defaults(schema, conf))
  return st, kong
end

local function has(list, v)
  for _, x in ipairs(list) do if x == v then return true end end
  return false
end

-- 1. ksys-strip-internal-headers --------------------------------------------------------------
do
  local st = run("ksys-strip-internal-headers", "access", { headers = {
    ["X-Ksys-Partner"] = "acme-insurance", ["x-ksys-client-ip"] = "1.2.3.4",
    ["X-Ksys-Client-Cert-Sha256"] = "abc", ["X-Origin-Verify"] = "secret",
    ["Authorization"] = "Bearer x", ["X-Request-ID"] = "r1",
  } })
  check("strip: removes a faked X-Ksys-Partner", has(st.upstream_cleared, "x-ksys-partner"))
  check("strip: removes other X-Ksys-* (cert fingerprint)", has(st.upstream_cleared, "x-ksys-client-cert-sha256"))
  check("strip: removes the X-Origin-Verify secret", has(st.upstream_cleared, "x-origin-verify"))
  check("strip: keeps x-ksys-client-ip", not has(st.upstream_cleared, "x-ksys-client-ip"))
  check("strip: leaves Authorization and X-Request-ID", #st.upstream_cleared == 3, #st.upstream_cleared)
  local st2 = run("ksys-strip-internal-headers", "access", { headers = { Accept = "json" } })
  check("strip: nothing to do on a normal request", #st2.upstream_cleared == 0)

  -- Fails open: a PDK error is logged, the request is not broken
  local kong, st3 = fake_kong({})
  kong.request.get_headers = function() error("boom") end
  local h = load_in_sandbox(read_file(PLUGINS .. "/ksys-strip-internal-headers/handler.lua"), "strip", sandbox(kong))
  local ok = pcall(h.access, h, { prefixes = { "x-ksys-" } })
  check("strip: unexpected error -> logged, request continues", ok and string.find(st3.logs[1] or "", "^err: ksys%-strip%-internal%-headers failed"), st3.logs[1])
end

-- 2. ksys-partner-audit ------------------------------------------------------------------------
do
  local st = run("ksys-partner-audit", "log", {
    headers = { ["x-ksys-client-ip"] = "203.0.113.10", ["x-api-key"] = "SECRET-KEY" },
    response_headers = { ["X-Request-ID"] = "req-1" },
    ctx = { ksys_cert_partner = "acme-insurance", ksys_cert_sha256 = "4a72" },
    consumer = { username = "acme-insurance" }, route = { name = "partner-policies-key" },
    method = "GET", path = "/partner/v1/policies", status = 200, start_ms = 1765890000123,
  })
  local line = st.logs[1] or ""
  check("audit: one notice line", #st.logs == 1 and string.find(line, "^notice: ksys_audit {"), line)
  check("audit: partner, auth and status", string.find(line, '"partner":"acme-insurance"', 1, true)
    and string.find(line, '"auth":"api-key"', 1, true) and string.find(line, '"status":200', 1, true), line)
  check("audit: request id, IP, path", string.find(line, '"request_id":"req-1"', 1, true)
    and string.find(line, '"client_ip":"203.0.113.10"', 1, true)
    and string.find(line, '"path":"/partner/v1/policies"', 1, true), line)
  check("audit: never logs the API key", not string.find(line, "SECRET-KEY", 1, true))
  check("audit: fields for log plugins", st.serialized["ksys.partner"] == "acme-insurance")

  local st2 = run("ksys-partner-audit", "log", {
    ctx = { ksys_cert_sha256 = "ffff" }, route = { name = "partner-claims-oauth" },
    path = '/partner/v1/claims"x', status = 403,
  })
  local l2 = st2.logs[1] or ""
  check("audit: refused request logged without partner", string.find(l2, '"status":403', 1, true)
    and not string.find(l2, '"partner"', 1, true) and string.find(l2, '"auth":"oauth2"', 1, true), l2)
  check("audit: quotes in values are escaped", string.find(l2, '/claims\\"x', 1, true), l2)
end

-- 3. ksys-pii-mask --------------------------------------------------------------------------
do
  local body = '{"id":"POL-1","customerId":"CUST-102938","sumAssured":500000,' ..
    '"nominees":[{"name":"Priya Sharma","relationship":"Spouse","sharePercent":100}],' ..
    '"note":"name: \\"x\\"","phone":9876543210,"description":null,"tags":{"name":"ok \\" y"}}'
  local conf = { fields = { customerId = 4, name = 0, phone = 2, description = 0 } }
  local st = run("ksys-pii-mask", "response", {
    response_headers = { ["Content-Type"] = "application/json; charset=utf-8" }, body = body,
  }, conf)
  local out = st.body or ""
  check("mask: customerId keeps last 4", string.find(out, '"customerId":"****2938"', 1, true), out)
  check("mask: nominee name hidden (inside array)", string.find(out, '"name":"****","relationship":"Spouse"', 1, true), out)
  check("mask: number becomes masked string", string.find(out, '"phone":"****10"', 1, true), out)
  check("mask: null left as it is", string.find(out, '"description":null', 1, true), out)
  check("mask: text that only looks like a key is untouched", string.find(out, '"note":"name: \\"x\\""', 1, true), out)
  check("mask: value with an escaped quote masked cleanly", string.find(out, '"tags":{"name":"****"}', 1, true), out)
  check("mask: other fields unchanged", string.find(out, '"id":"POL-1","customerId"', 1, true)
    and string.find(out, '"sumAssured":500000', 1, true), out)
  check("mask: count header", st.response_headers["X-Ksys-Masked-Fields"] == "4", st.response_headers["X-Ksys-Masked-Fields"])

  local st2 = run("ksys-pii-mask", "response", {
    response_headers = { ["Content-Type"] = "text/html" }, body = '{"name":"x"}' }, conf)
  check("mask: non-JSON responses untouched", st2.body == nil)

  local st3 = run("ksys-pii-mask", "response", {
    response_headers = { ["Content-Type"] = "application/json" }, body = '{"customerId":"ab\\\\cd\\\\"}' },
    { fields = { customerId = 2 } })
  check("mask: never keeps half an escape", st3.body == '{"customerId":"****"}', st3.body)

  local st4 = run("ksys-pii-mask", "response", {
    response_headers = { ["Content-Type"] = "application/json" }, body = '[{"customerId":"C-1"}' }, conf)
  check("mask: broken JSON does not crash", st4.body == nil or type(st4.body) == "string")
end

-- 4. ksys-partner-ip --------------------------------------------------------------------------
do
  local conf = { partners = { ["acme-insurance"] = { "203.0.113.0/24", "2001:db8:abcd::/48", "198.51.100.7" } } }
  local function call(ip, partner)
    return run("ksys-partner-ip", "access", {
      headers = { ["x-ksys-client-ip"] = ip }, ctx = { ksys_cert_partner = partner or "acme-insurance" },
    }, conf)
  end
  check("ip: IPv4 inside the range allowed", call("203.0.113.45").exit == nil)
  check("ip: IPv4 outside the range -> 403", (call("203.0.114.1").exit or {}).status == 403)
  check("ip: single address entry allowed", call("198.51.100.7").exit == nil)
  check("ip: next address refused", (call("198.51.100.8").exit or {}).status == 403)
  check("ip: IPv6 inside the range allowed", call("2001:db8:abcd:12::1").exit == nil)
  check("ip: IPv6 outside the range -> 403", (call("2001:db8:abce::1").exit or {}).status == 403)
  check("ip: garbage IP -> 403", (call("not-an-ip").exit or {}).status == 403)
  check("ip: missing IP -> 403", (call(nil).exit or {}).status == 403)
  check("ip: partner without a list is not restricted", call("8.8.8.8", "other-partner").exit == nil)
  local st = call("8.8.8.8")
  check("ip: 403 message and log", st.exit and st.exit.body.message == "Partner IP not allowed"
    and string.find(st.logs[1] or "", "partner=acme-insurance ip=8.8.8.8", 1, true), st.logs[1])
  local st2 = run("ksys-partner-ip", "access", { headers = { ["x-ksys-client-ip"] = "10.0.0.1" }, ctx = {} }, conf)
  check("ip: no certificate partner -> no IP check (cert check handles it)", st2.exit == nil)
  local st3 = run("ksys-partner-ip", "access", { headers = { ["x-ksys-client-ip"] = "::ffff:203.0.113.9" },
    ctx = { ksys_cert_partner = "p" } }, { partners = { p = { "::ffff:203.0.113.0/120" } } })
  check("ip: IPv4-mapped IPv6 address", st3.exit == nil)
end

-- 5. ksys-cert-expiry -------------------------------------------------------------------------
do
  -- 2025-12-16T10:13:20Z = 1765880000 (fake "now")
  local function call(validity, warn)
    local ctx = { ksys_cert_partner = "acme-insurance", ksys_cert_sha256 = "4a72" }
    -- access saves the header (before the strip plugin removes it), header_filter uses it
    run("ksys-cert-expiry", "access", {
      headers = { ["x-ksys-client-cert-validity"] = validity }, ctx = ctx,
    }, warn and { warn_days = warn } or nil)
    return run("ksys-cert-expiry", "header_filter", {
      headers = {}, start_ms = 1765880000000, ctx = ctx,
    }, warn and { warn_days = warn } or nil)
  end
  local st = call("NotBefore=2025-01-01T00:00:00Z;NotAfter=2026-01-10T10:13:20Z")
  check("expiry: 25 days left -> header", st.response_headers["X-Ksys-Cert-Expires-In-Days"] == "25",
    st.response_headers["X-Ksys-Cert-Expires-In-Days"])
  check("expiry: warning logged", string.find(st.logs[1] or "", "expires in 25 days", 1, true), st.logs[1])
  local st2 = call("NotBefore=2025-01-01T00:00:00Z;NotAfter=2027-03-16T12:08:28Z")
  check("expiry: far away -> no header", st2.response_headers["X-Ksys-Cert-Expires-In-Days"] == nil)
  local st3 = call("NotBefore=2025-01-01T00:00:00Z;NotAfter=2026-03-01T00:00:00Z", 90)
  check("expiry: warn_days setting used", st3.response_headers["X-Ksys-Cert-Expires-In-Days"] == "74",
    st3.response_headers["X-Ksys-Cert-Expires-In-Days"])
  local st4 = call(nil)
  check("expiry: no header from CloudFront -> nothing", next(st4.response_headers) == nil)
  local st5 = call("NotBefore=2025-01-01T00:00:00Z;NotAfter=2024-02-29T00:00:00Z")
  check("expiry: leap day date maths (already expired = negative)",
    tonumber(st5.response_headers["X-Ksys-Cert-Expires-In-Days"]) == -657, st5.response_headers["X-Ksys-Cert-Expires-In-Days"])
end

-- Partner certificate check (pre-function in partners.tf) saves the fingerprint for the audit -
do
  local code = CERT_CHECK_LUA -- set by the Python runner from partners.tf
  if code then
    local kong, st = fake_kong({ headers = { ["x-ksys-client-cert-sha256"] = "SnJwWhliEdMUM3_Tx2g_8Z8hqwfWMMvDtankt9F00hA=" } })
    load_in_sandbox(code, "partner_cert_check", sandbox(kong))
    check("cert check: known certificate -> partner and fingerprint saved",
      kong.ctx.shared.ksys_cert_partner == "acme-insurance"
      and kong.ctx.shared.ksys_cert_sha256 == "4a72705a196211d314337fd3c7683ff19f21ab07d630cbc3b5a9e4b7d174d210", kong.ctx.shared.ksys_cert_sha256)
    local kong2, st2 = fake_kong({ headers = { ["x-ksys-client-cert-sha256"] = string.rep("ab", 32) } })
    load_in_sandbox(code, "partner_cert_check", sandbox(kong2))
    check("cert check: unknown certificate -> 403, fingerprint saved for the audit",
      st2.exit and st2.exit.status == 403 and kong2.ctx.shared.ksys_cert_sha256 == string.rep("ab", 32))
  end
end

-- Kong's real order on a partner request (higher PRIORITY runs first in the access phase) ------
do
  local code = CERT_CHECK_LUA
  if code then
    local headers = {
      ["x-ksys-client-cert-sha256"] = "SnJwWhliEdMUM3_Tx2g_8Z8hqwfWMMvDtankt9F00hA=",
      ["x-ksys-client-cert-validity"] = "NotBefore=2025-01-01T00:00:00Z;NotAfter=2026-01-10T10:13:20Z",
      ["x-ksys-client-ip"] = "203.0.113.10", ["X-Ksys-Partner"] = "fake",
    }
    local kong, st = fake_kong({ headers = headers, start_ms = 1765880000000 })
    local function handler(name)
      return load_in_sandbox(read_file(PLUGINS .. "/" .. name .. "/handler.lua"), name, sandbox(kong))
    end
    local strip, ip, expiry = handler("ksys-strip-internal-headers"), handler("ksys-partner-ip"), handler("ksys-cert-expiry")
    local steps = {
      { p = 1000000, f = function() load_in_sandbox(code, "partner_cert_check", sandbox(kong)) end },
      { p = ip.PRIORITY, f = function() ip:access({ partners = { ["acme-insurance"] = { "203.0.113.0/24" } } }) end },
      { p = expiry.PRIORITY, f = function() expiry:access({}) end },
      { p = strip.PRIORITY, f = function() strip:access({ prefixes = { "x-ksys-" }, keep = { "x-ksys-client-ip" }, also_remove = { "x-origin-verify" } }) end },
      { p = -1000, f = function() kong.service.request.set_header("X-Ksys-Partner", kong.ctx.shared.ksys_cert_partner) end },
    }
    table.sort(steps, function(a, b) return a.p > b.p end)
    for _, s in ipairs(steps) do
      if st.exit then break end
      s.f()
    end
    check("order: strip runs after the certificate check (partner found, no 403)",
      st.exit == nil and kong.ctx.shared.ksys_cert_partner == "acme-insurance", st.exit and st.exit.body.message)
    check("order: strip runs after the IP check and before the partner match",
      strip.PRIORITY < ip.PRIORITY and strip.PRIORITY < 1000000 and strip.PRIORITY > -1000)
    check("order: fingerprint and fake partner header removed before the service",
      kong.request.get_header("x-ksys-client-cert-sha256") == nil and st.upstream_set["X-Ksys-Partner"] == "acme-insurance")
    expiry:header_filter({ warn_days = 30 })
    check("order: expiry warning still works after the strip (saved in access)",
      st.response_headers["X-Ksys-Cert-Expires-In-Days"] == "25", st.response_headers["X-Ksys-Cert-Expires-In-Days"])
  end
end

print(string.format("\n%d passed, %d failed", passed, failed))
return failed
