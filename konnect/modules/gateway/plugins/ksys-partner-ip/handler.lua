-- ksys-partner-ip
-- Each partner may call only from its own office or data-centre IP ranges. Even with a valid
-- certificate and API key, a call from any other IP gets 403 "Partner IP not allowed".
--
-- The partner comes from the certificate check (pre-function, kong.ctx.shared), so this runs
-- before the API key or token is checked: a blocked IP never reaches Keycloak or the rate limit.
-- The IP comes from x-ksys-client-ip, which our CloudFront function sets from the real
-- connection (a client can't change it; the ALB only accepts requests from CloudFront).
-- No require(): Kong's sandbox blocks resty.ipmatcher, so IPv4/IPv6 matching is included.

local Plugin = {
  PRIORITY = 1300, -- access phase: after the certificate check, before key-auth (1250)
  VERSION = "1.0.0",
}

-- IP address => list of 16-bit numbers (IPv4: 2 numbers, IPv6: 8 numbers), or nil
local function parse_ipv4(ip)
  local a, b, c, d = string.match(ip, "^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if a > 255 or b > 255 or c > 255 or d > 255 then return nil end
  return { a * 256 + b, c * 256 + d }
end

local function parse_ipv6(ip)
  if string.find(ip, "[^%x:%.]") then return nil end
  -- an IPv4 tail (::ffff:1.2.3.4) becomes two groups
  local head, v4 = string.match(ip, "^(.*:)(%d+%.%d+%.%d+%.%d+)$")
  local tail = {}
  if head then
    local p = parse_ipv4(v4)
    if not p then return nil end
    ip = head
    tail = p
    if string.sub(ip, -2) ~= "::" then ip = string.sub(ip, 1, -2) end
  end

  local function groups(s)
    local out = {}
    if s == "" then return out end
    for g in string.gmatch(s .. ":", "([^:]*):") do
      if not string.match(g, "^%x%x?%x?%x?$") then return nil end
      out[#out + 1] = tonumber(g, 16)
    end
    return out
  end

  local left_s, right_s = string.match(ip, "^(.-)::(.*)$")
  local left, right
  if left_s then
    if string.find(right_s, "::", 1, true) then return nil end
    left, right = groups(left_s), groups(right_s)
  else
    left, right = groups(ip), {}
  end
  if not left or not right then return nil end
  for _, g in ipairs(tail) do right[#right + 1] = g end

  local missing = 8 - #left - #right
  if (left_s and missing < 1) or (not left_s and missing ~= 0) then return nil end
  local out = {}
  for _, g in ipairs(left) do out[#out + 1] = g end
  for _ = 1, missing do out[#out + 1] = 0 end
  for _, g in ipairs(right) do out[#out + 1] = g end
  return out
end

local function parse_ip(ip)
  if not ip then return nil end
  return parse_ipv4(ip) or parse_ipv6(ip)
end

-- Is ip (list of groups) inside cidr ("203.0.113.0/24", "2001:db8::/32", or one address)?
local function in_cidr(ip, cidr)
  local addr, bits = string.match(cidr, "^([^/]+)/(%d+)$")
  addr = addr or cidr
  local net = parse_ip(addr)
  if not net or #net ~= #ip then return false end -- different family or a bad entry
  bits = tonumber(bits) or (#net * 16)
  if bits > #net * 16 then return false end
  for i = 1, #net do
    local take = math.min(16, math.max(0, bits - (i - 1) * 16))
    if take == 0 then return true end
    local size = 2 ^ (16 - take)
    if math.floor(ip[i] / size) ~= math.floor(net[i] / size) then return false end
  end
  return true
end

function Plugin:access(conf)
  local partner = kong.ctx.shared.ksys_cert_partner
  local ranges = partner and conf.partners and conf.partners[partner]
  if not ranges or #ranges == 0 then
    return -- partner without an IP list: not restricted
  end

  local raw = kong.request.get_header(conf.ip_header or "x-ksys-client-ip")
  local ip = parse_ip(raw)
  if ip then
    for _, cidr in ipairs(ranges) do
      if in_cidr(ip, cidr) then return end
    end
  end

  kong.log.warn("partner IP not allowed: partner=", partner, " ip=", tostring(raw))
  return kong.response.exit(403, { message = "Partner IP not allowed" })
end

return Plugin
