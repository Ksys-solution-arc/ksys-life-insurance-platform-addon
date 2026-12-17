-- ksys-partner-audit: settings
return {
  name = "ksys-partner-audit",
  fields = {
    { config = {
        type = "record",
        fields = {
          -- Word at the start of every audit line, to search for it in the logs
          { tag = { type = "string", default = "ksys_audit" } },
        },
    } },
  },
}
