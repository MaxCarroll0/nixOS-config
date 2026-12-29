-- Interview space: a named workspace entered on start and resume, left on pause, and emptied onto a new workspace at the end.

local model = require("wm.model")
local keep = require("wm.keep")

local M = { space = "name:interview" }

local function here() return model.ref(hl.get_active_workspace()) end

local function go(ws) hl.dispatch(hl.dsp.focus({ workspace = ws })) end

local function used()
    local set = {}
    for _, window in ipairs(hl.get_windows()) do
        if window.mapped and window.workspace then set[model.ref(window.workspace)] = true end
    end
    return set
end

local function first(wanted)
    local set = used()
    for id = 1, 99 do
        if (set[id] or false) == wanted then return id end
    end
    return 1
end

function M.enter()
    if here() == M.space then return end
    keep.set("home", here())
    go(M.space)
end

function M.leave()
    if here() ~= M.space then return end
    go(keep.get("home") or first(true))
end

function M.finish(backend)
    local inside = here() == M.space
    local layout, target = model.read(M.space), first(false)
    local moved = false
    keep.intend()
    for _, window in ipairs(hl.get_windows()) do
        if window.mapped and window.workspace and model.ref(window.workspace) == M.space then
            hl.dispatch(hl.dsp.window.move({ workspace = target, follow = false, window = window }))
            moved = true
        end
    end
    keep.set("home", nil)
    if not moved then
        if inside then go(first(true)) end
        return
    end
    local back = here()
    backend.apply(target, layout)
    go(inside and target or back)
end

return M
