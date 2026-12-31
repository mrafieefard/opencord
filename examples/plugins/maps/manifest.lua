return {
  id = "maps",
  name = "Maps",
  version = "1.0.0",
  author = "Opencord",
  description = "Look up places on Google Maps in a channel.",
  license = "MIT",
  api = 2,
  icon = "assets/icon.png",

  permissions = {
    "create_channel_types",
  },

  server = { "server/main.luau" },
  web = {
    entry = "web/index.html",
  },
}
