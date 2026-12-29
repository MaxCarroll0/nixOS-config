-- Layout keeper: saves every workspace's columns and puts them back when the compositor flattens them unasked.

local model = require("wm.model")

local M = { quiet_seconds = 3, attempts = 4 }

local runtime = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr-wm-layout.lua"
local history = (os.getenv("XDG_STATE_HOME") or os.getenv("HOME") .. "/.local/state") .. "/hypr-wm-flattened.log"
local lock_flag = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/caelestia-locked"
local instance = os.getenv("HYPRLAND_INSTANCE_SIGNATURE") or ""

local state = { instance = instance, workspaces = {} }
local tries, intent, event, ticked, written = {}, 0, "config loaded", os.time(), nil

local function literal(value)
    if type(value) == "table" then
        local keys = {}
        for key in pairs(value) do keys[#keys + 1] = key end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local items = {}
        for _, key in ipairs(keys) do items[#items + 1] = "[" .. literal(key) .. "]=" .. literal(value[key]) end
        return "{" .. table.concat(items, ",") .. "}"
    elseif type(value) == "string" then
        return string.format("%q", value)
    end
    return tostring(value)
end

local function load_state()
    local chunk = loadfile(runtime, "t", {})
    local ok, saved = pcall(chunk or function() end)
    if ok and type(saved) == "table" and saved.instance == instance then state = saved end
end

local function save_state()
    local text = "return " .. literal(state)
    if text == written then return end
    local file = io.open(runtime .. ".tmp", "w")
    if not file then return end
    file:write(text)
    file:close()
    os.rename(runtime .. ".tmp", runtime)
    written = text
end

local function record(ws, old, new, gap)
    local file = io.open(history, "a")
    if not file then return end
    file:write(string.format("%s workspace=%s after=%q clock_gap=%ds was=%s now=%s\n",
        os.date("%F %T"), tostring(ws), event, gap, model.key(old), model.key(new)))
    file:close()
end

local function plain(layout)
    local width = hl.get_config("scrolling.column_width")
    for _, column in ipairs(layout.columns) do
        if #column.windows > 1 or math.abs(column.width - width) > 0.001 then return false end
    end
    return true
end

function M.flattened(old, new)
    if plain(old) or not plain(new) then return false end
    for _, address in ipairs(model.flat(old)) do
        if not model.find(new, address) then return false end
    end
    return #model.flat(old) > 1
end

function M.intend() intent = os.time() end

function M.get(key) return state[key] end

function M.set(key, value)
    state[key] = value
    save_state()
end

local function locked()
    local file = io.open(lock_flag, "r")
    if file then file:close() end
    return file ~= nil
end

local function occupied()
    local list = {}
    for _, window in ipairs(hl.get_windows()) do
        if window.mapped and window.workspace and not window.workspace.special then
            local ws = model.ref(window.workspace)
            if window.fullscreen ~= 0 then
                list[ws] = "fullscreen"
            else
                list[ws] = list[ws] or "tiled"
            end
        end
    end
    return list
end

local function put_back(backend, ws, old)
    local here, focused = model.ref(hl.get_active_workspace()), hl.get_active_window()
    local target = model.copy(old)
    target.focus = nil
    backend.apply(ws, target)
    hl.dispatch(hl.dsp.focus({ workspace = here }))
    if focused then hl.dispatch(hl.dsp.focus({ window = "address:" .. focused.address })) end
    return model.key(model.read(ws)) ~= model.key(old)
end

function M.tick(backend)
    local now = os.time()
    local gap = now - ticked
    ticked = now
    if backend.applying or locked() then return end
    local kinds = occupied()
    for ws, kind in pairs(kinds) do
        local current, old = model.read(ws), state.workspaces[ws]
        if kind == "tiled" and #current.columns > 0 then
            if old and now - intent > M.quiet_seconds and M.flattened(old, current) and (tries[ws] or 0) < M.attempts then
                if not tries[ws] then record(ws, old, current, gap) end
                tries[ws] = (tries[ws] or 0) + 1
                if not put_back(backend, ws, old) then tries[ws] = nil end
            else
                tries[ws] = nil
                current.focus = nil
                state.workspaces[ws] = current
            end
        end
    end
    for ws in pairs(state.workspaces) do
        if not kinds[ws] then state.workspaces[ws] = nil end
    end
    save_state()
end

for _, name in ipairs({ "monitor.added", "monitor.removed", "config.reloaded" }) do
    hl.on(name, function() event = name .. " " .. os.date("%T") end)
end

load_state()

return M
