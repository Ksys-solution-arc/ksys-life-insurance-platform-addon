-- ksys-pii-mask
-- Partners need policy and claim data, not every personal detail of our customers. This plugin
-- hides the configured JSON fields in the response before it leaves Kong, for example with
-- fields = { name = 0, customerId = 4, description = 0 }:
--   "customerId": "CUST-102938"           ->  "customerId": "****2938"
--   "nominees": [{"name": "Priya Sharma"}] ->  "nominees": [{"name": "****"}]
-- String and number values are masked; objects, arrays, true/false/null are left as they are.
-- Only JSON responses are changed. The rest of the body stays byte for byte the same (no
-- re-ordering), because the plugin edits the text instead of decoding and re-encoding it.
-- No require(): Kong's sandbox blocks cjson, so a small JSON scanner is included.

local Plugin = {
  PRIORITY = 790, -- response phase, after Kong's own response plugins
  VERSION = "1.0.0",
}

local function masked(value, keep, mask)
  if keep > 0 and #value > keep then
    local tail = string.sub(value, -keep)
    -- Never keep half of an escape (\n, \u00e9) or half of a multi-byte letter
    if string.find(tail, "\\", 1, true) then return mask end
    tail = string.gsub(tail, "^[\128-\191]+", "")
    return mask .. tail
  end
  return mask
end

-- Reads a JSON string that starts at position i (the opening quote).
-- Returns the position of the closing quote.
local function string_end(body, i)
  local j = i + 1
  local n = #body
  while j <= n do
    local c = string.sub(body, j, j)
    if c == "\\" then
      j = j + 2
    elseif c == '"' then
      return j
    else
      j = j + 1
    end
  end
  return nil
end

local function skip_space(body, i)
  local _, e = string.find(body, "^[ \t\r\n]*", i)
  return e + 1
end

-- Returns the masked body, and how many values were masked
local function mask_json(body, fields, mask)
  local out, count = {}, 0
  local i, last, n = 1, 1, #body
  while i <= n do
    local q = string.find(body, '"', i, true)
    if not q then break end
    local qe = string_end(body, q)
    if not qe then break end -- broken JSON: leave the rest as it is
    local key = string.sub(body, q + 1, qe - 1)
    local after = skip_space(body, qe + 1)
    if string.sub(body, after, after) == ":" and fields[key] ~= nil then
      -- It is an object key we must mask: look at its value
      local v = skip_space(body, after + 1)
      local first = string.sub(body, v, v)
      if first == '"' then
        local ve = string_end(body, v)
        if not ve then break end
        out[#out + 1] = string.sub(body, last, v)
        out[#out + 1] = masked(string.sub(body, v + 1, ve - 1), fields[key], mask)
        last, i = ve, ve + 1
        count = count + 1
      elseif string.find(first, "[%-%d]") then
        local _, ve = string.find(body, "^%-?[%d%.eE%+%-]+", v)
        out[#out + 1] = string.sub(body, last, v - 1)
        out[#out + 1] = '"' .. masked(string.sub(body, v, ve), fields[key], mask) .. '"'
        last, i = ve + 1, ve + 1
        count = count + 1
      else
        i = qe + 1 -- object, array, true, false or null: not masked
      end
    else
      i = qe + 1
    end
  end
  out[#out + 1] = string.sub(body, last)
  return table.concat(out), count
end

function Plugin:response(conf)
  local fields = conf.fields or {}
  if next(fields) == nil then return end

  local content_type = kong.service.response.get_header("Content-Type") or ""
  if not string.find(string.lower(content_type), "json", 1, true) then return end

  local body = kong.service.response.get_raw_body()
  if not body or body == "" then return end

  local new_body, count = mask_json(body, fields, conf.mask or "****")
  if count > 0 then
    kong.response.set_raw_body(new_body)
    kong.response.set_header("X-Ksys-Masked-Fields", tostring(count))
  end
end

return Plugin
