-- ksys-strip-internal-headers
-- Our services will trust headers such as X-Ksys-Partner, which only Kong may set. A caller could
-- send them itself (for example X-Ksys-Partner: acme-insurance to the customer portal API), so
-- this plugin removes every X-Ksys-* header from the request that goes to the service, except the
-- ones our CloudFront functions set. It also removes the X-Origin-Verify secret, which only the
-- ALB needs.
--
-- Only the copy sent to the service changes. Kong's own checks (route matching, the partner
-- certificate check, rate limiting) still read the original request. Kong plugins that run later
-- (the partner match post-function) set X-Ksys-Partner again, so the service only ever sees
-- Kong's value.

local Plugin = {
  PRIORITY = 1000001, -- first in the access phase, before every other plugin
  VERSION = "1.0.0",
}

local function to_set(list)
  local set = {}
  for _, name in ipairs(list or {}) do
    set[string.lower(name)] = true
  end
  return set
end

-- Returns the names of the headers that must be removed (lower case)
local function headers_to_remove(headers, conf)
  local keep = to_set(conf.keep)
  local also = to_set(conf.also_remove)
  local remove = {}
  for name, _ in pairs(headers) do
    local lname = string.lower(name)
    local hit = also[lname] == true
    if not hit and not keep[lname] then
      for _, prefix in ipairs(conf.prefixes or {}) do
        local p = string.lower(prefix)
        if string.sub(lname, 1, #p) == p then
          hit = true
          break
        end
      end
    end
    if hit then
      remove[#remove + 1] = lname
    end
  end
  table.sort(remove)
  return remove
end

local function run(conf)
  local removed = headers_to_remove(kong.request.get_headers(200), conf)
  for _, name in ipairs(removed) do
    kong.service.request.clear_header(name)
  end
  if #removed > 0 then
    kong.log.debug("removed internal headers: ", table.concat(removed, ","))
  end
end

-- Fails open: an unexpected error is logged and the request carries on (the services do not rely on these headers yet)
function Plugin:access(conf)
  local ok, err = pcall(run, conf)
  if not ok then
    kong.log.err("ksys-strip-internal-headers failed: ", tostring(err))
  end
end

return Plugin
