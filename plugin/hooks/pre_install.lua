local channel = require("channel")

function PLUGIN:PreInstall(ctx)
    if ctx.version ~= "nightly" then
        error("unknown version: " .. ctx.version, 0)
    end
    local target = channel.current()
    return { version = ctx.version, url = target.url, sha256 = target.sha256 }
end
