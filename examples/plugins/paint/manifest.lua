return {
  id = "paint",
  name = "Paint",
  version = "1.1.0",
  author = "Opencord",
  description = "A shared whiteboard for everyone in a call.",
  license = "MIT",
  api = 2,
  icon = "assets/paint.png",

  permissions = {
    "register_activities",
  },

  server = { "server/main.luau" },
  web = { entry = "web/index.html" },
}
