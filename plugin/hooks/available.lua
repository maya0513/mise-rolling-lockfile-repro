local channel = require("channel")

function PLUGIN:Available(ctx)
    local target = channel.current()
    return {
        { version = "nightly", rolling = true, checksum = target.sha256 },
    }
end
