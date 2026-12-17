-- ksys-partner-ip: settings
return {
  name = "ksys-partner-ip",
  fields = {
    { config = {
        type = "record",
        fields = {
          -- Partner name => IP ranges it may call from (CIDR, IPv4 or IPv6).
          -- A partner that is not in this map is not restricted by IP.
          { partners = {
              type = "map",
              keys = { type = "string" },
              values = { type = "array", elements = { type = "string" } },
              default = {},
          } },
          -- Header with the caller's real IP, set by our CloudFront function
          { ip_header = { type = "string", default = "x-ksys-client-ip" } },
        },
    } },
  },
}
