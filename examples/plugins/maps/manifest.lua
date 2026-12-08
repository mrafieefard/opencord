return {
  id = "maps",
  name = "Maps",
  version = "1.0.0",
  author = "Opencord",
  description = "Look up places on Google Maps in a channel.",
  license = "MIT",
  api = 2,

  permissions = {
    "create_channel_types",
  },

  server = { "server/main.luau" },
  web = {
    entry = "web/index.html",
    -- Google Maps is shown in a frame: it is Google's own page, running
    -- Google's code, so Opencord asks the viewer before opening it.
    frames = { "www.google.com" },
  },
}
