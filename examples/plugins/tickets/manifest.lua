return {
  id = "tickets",
  name = "Tickets",
  version = "1.0.0",
  author = "Opencord",
  description = "Open and track support tickets.",
  license = "MIT",
  api = 2,
  icon = "assets/icon.png",

  permissions = {
    "create_channel_types",
    "send_messages",
    "read_roles",
    "accept_uploads",
  },

  config = {
    { key = "support_role", label = "Support role", kind = "role" },
    { key = "log_channel", label = "Log channel", kind = "channel" },
  },

  server = { "server/main.luau" },
  web = { entry = "web/index.html" },
}
