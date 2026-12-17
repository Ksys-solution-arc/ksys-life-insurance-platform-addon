-- ksys-cert-expiry
-- Partners forget to renew certificates; when one expires, CloudFront refuses every call and
-- the partner is down. This plugin warns them early, on every response, while it still works:
--   X-Ksys-Cert-Expires-In-Days: 25
-- once the certificate has warn_days (default 30) or fewer left. It also writes a warning to the
-- Kong log, so we can alert on it.
--
-- CloudFront puts the certificate's dates in CloudFront-Viewer-Cert-Validity; our CloudFront
-- function renames it to X-Ksys-Client-Cert-Validity (and removes any copy a client sends).
-- The access phase saves it before ksys-strip-internal-headers removes it from the request.
-- No require() and no os.time(): Kong's sandbox blocks them, so the date maths is included.

local Plugin = {
  PRIORITY = 780, -- header_filter phase, after the other response plugins
  VERSION = "1.0.0",
}

-- Days since 1970-01-01 for a calendar date (Howard Hinnant's days_from_civil)
local function days_from_civil(y, m, d)
  if m <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local mp = (m + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

-- "NotBefore=...;NotAfter=2027-03-16T12:08:28Z" => seconds since 1970 of NotAfter, or nil
local function not_after(validity)
  if not validity then return nil end
  local y, mo, d, h, mi, s = string.match(validity,
    "NotAfter=(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
  if not y then return nil end
  local days = days_from_civil(tonumber(y), tonumber(mo), tonumber(d))
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

local function run(conf)
  local expiry = not_after(kong.ctx.shared.ksys_cert_validity)
  if not expiry then return end

  local now = math.floor(kong.request.get_start_time() / 1000)
  local days_left = math.floor((expiry - now) / 86400)
  if days_left > (conf.warn_days or 30) then return end

  kong.response.set_header("X-Ksys-Cert-Expires-In-Days", tostring(days_left))
  kong.log.warn("partner certificate expires in ", days_left, " days: partner=",
    tostring(kong.ctx.shared.ksys_cert_partner), " sha256=", tostring(kong.ctx.shared.ksys_cert_sha256))
end

-- Fails open: an unexpected error is logged and the request carries on (the warning is only a courtesy)
-- Save the validity while the header is still on the request
function Plugin:access(conf)
  kong.ctx.shared.ksys_cert_validity = kong.request.get_header(conf.validity_header or "x-ksys-client-cert-validity")
end

function Plugin:header_filter(conf)
  local ok, err = pcall(run, conf)
  if not ok then
    kong.log.err("ksys-cert-expiry failed: ", tostring(err))
  end
end

return Plugin
