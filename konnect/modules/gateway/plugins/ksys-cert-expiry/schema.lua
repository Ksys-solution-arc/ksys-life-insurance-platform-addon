-- ksys-cert-expiry: settings
return {
  name = "ksys-cert-expiry",
  fields = {
    { config = {
        type = "record",
        fields = {
          -- Warn when the partner's certificate expires within this many days
          { warn_days = { type = "integer", default = 30, between = { 1, 365 } } },
          -- Header with CloudFront's validity ("NotBefore=...;NotAfter=2027-03-16T12:08:28Z"),
          -- renamed by our CloudFront function
          { validity_header = { type = "string", default = "x-ksys-client-cert-validity" } },
        },
    } },
  },
}
