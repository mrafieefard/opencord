-- A fifth of a second of tone, as a WAV file.
local function beep()
    local samples = {}
    for i = 1, 1600 do
        samples[i] = string.char(128 + math.floor(50 * math.sin(i / 3)))
    end
    local body = table.concat(samples)
    return "RIFF" .. string.pack("<I4", 36 + #body) .. "WAVEfmt "
        .. string.pack("<I4I2I2I4I4I2I2", 16, 1, 1, 8000, 8000, 1, 8)
        .. "data" .. string.pack("<I4", #body) .. body
end

opencord.on("start", function()
    ui.register_channel_type("webcheck", {
        name = "Web check",
        description = "Checks what a plugin's page can do",
    })
    files.put("beep.wav", beep(), { public = true })
    log.info("web check started")
end)

local function who(user)
    return (user and user.name) or "someone"
end

-- What the page found, into the plugin's log.
ui.on("report", function(view, data)
    log.info("webcheck " .. who(view.user) .. ": " .. tostring(data.text))
end)

ui.on("ping", function(view, data)
    view:send("pong", data)
end)

-- To every page open in the channel.
ui.on("wave", function(view, _data)
    ui.send_place(view.place, "wave", { from = who(view.user) })
end)

opencord.on("file_uploaded", function(event)
    log.info(string.format("webcheck %s: uploaded %s (%d bytes)",
        who(event.view.user), event.file.name, event.file.size))
end)
