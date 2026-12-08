return {
  id = "webcheck",
  name = "Web check",
  version = "1.0.0",
  author = "Opencord",
  description = "Tries what a plugin's page may and may not do. For checking Opencord by hand.",
  license = "MIT",
  api = 2,

  permissions = { "create_channel_types", "accept_uploads" },

  server = { "server/main.luau" },
  web = {
    entry = "web/index.html",
    -- google.com redirects to www.google.com, which is not listed.
    domains = { "example.com", "google.com" },
  },
}
