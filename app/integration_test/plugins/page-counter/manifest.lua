return {
  id = "page-counter",
  name = "Page Counter",
  version = "1.0.0",
  author = "Opencord",
  description = "Counts the server's ticks, for the live check of plugin pages.",
  license = "MIT",
  api = 2,

  permissions = {
    "create_channel_types",
  },

  server = { "server/main.luau" },
  web = { entry = "web/index.html" },
}
