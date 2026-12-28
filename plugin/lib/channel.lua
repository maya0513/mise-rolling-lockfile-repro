local M = {}

-- The two states the "nightly" channel can point at. In a real plugin these
-- come from the publisher; here plugin/channel.txt selects one so that
-- repro.sh can simulate the channel moving.
local targets = {
    ["1"] = {
        file = "repro-tool-1.tar.gz",
        sha256 = "d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae",
    },
    ["2"] = {
        file = "repro-tool-2.tar.gz",
        sha256 = "15bc8498d23f22e6025b6ec31200cb88ffd2317380bb0b92295a188fddc23ade",
    },
}

function M.current()
    local channel_file = os.getenv("MISE_REPRO_CHANNEL_FILE")
        or error("MISE_REPRO_CHANNEL_FILE is not set; run ./repro.sh", 0)
    local base_url = os.getenv("MISE_REPRO_ASSET_BASE_URL")
        or error("MISE_REPRO_ASSET_BASE_URL is not set; run ./repro.sh", 0)
    local handle = io.open(channel_file, "r")
        or error("cannot read " .. channel_file, 0)
    local value = handle:read("*l")
    handle:close()
    local target = targets[value]
        or error("channel.txt must contain 1 or 2, got: " .. tostring(value), 0)
    return { url = base_url .. "/" .. target.file, sha256 = target.sha256 }
end

return M
