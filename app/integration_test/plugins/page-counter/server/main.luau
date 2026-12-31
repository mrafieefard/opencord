--!strict
-- Sends every open page a tick each second; the page counts them.
local n = 0
opencord.on("start", function()
  ui.register_channel_type("counter", {
    name = "Counter",
    description = "Counts the server's ticks.",
  })
  timer.every(1, function()
    n += 1
    ui.send_all("tick", { n = n })
  end)
end)
