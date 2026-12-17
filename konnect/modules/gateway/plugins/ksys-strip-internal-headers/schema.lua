-- ksys-strip-internal-headers: settings
-- Streamed from Konnect, so no require() (Kong's sandbox blocks it); everything is inline.
return {
  name = "ksys-strip-internal-headers",
  fields = {
    { config = {
        type = "record",
        fields = {
          -- Headers that start with one of these are removed before the request reaches a service
          { prefixes = { type = "array", elements = { type = "string" }, default = { "x-ksys-" } } },
          -- Exceptions: set by our own CloudFront functions, which overwrite any client value
          { keep = { type = "array", elements = { type = "string" }, default = { "x-ksys-client-ip" } } },
          -- Exact header names that are also removed (the CloudFront -> ALB secret)
          { also_remove = { type = "array", elements = { type = "string" }, default = { "x-origin-verify" } } },
        },
    } },
  },
}
