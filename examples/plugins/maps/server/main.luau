--!strict
-- The map is Google's page in a frame, so the server only offers the
-- channel type.
opencord.on("start", function()
  ui.register_channel_type("map", {
    name = "Map",
    description = "Look up places on Google Maps.",
  })
end)
