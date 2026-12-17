-- ksys-pii-mask: settings
return {
  name = "ksys-pii-mask",
  fields = {
    { config = {
        type = "record",
        fields = {
          -- JSON field name => how many characters to leave visible at the end (0 = hide all).
          -- Matches the field at any depth, e.g. "name" also inside nominees[].
          { fields = {
              type = "map",
              keys = { type = "string" },
              values = { type = "integer", between = { 0, 8 } },
              default = {},
          } },
          -- Text put in place of the hidden characters
          { mask = { type = "string", default = "****" } },
        },
    } },
  },
}
