-- Emacs windows across a restart of its daemon: parked as they open, then returned to their workspace and column.

local model = require("wm.model")
local keep = require("wm.keep")
local float = require("wm.float")

local M = { title = "^wm%-reopen:(0x%x+)$", settle_ms = 250 }

local settling

local function windows()
    local by = {}
    for _, window in ipairs(hl.get_windows()) do
        if window.mapped and window.workspace then by[window.address] = window end
    end
    return by
end

function M.save()
    local saved = { windows = {}, workspaces = {} }
    for address, window in pairs(windows()) do
        if window.class == "emacs" then
            local ws = model.ref(window.workspace)
            saved.windows[address] = {
                ws = ws,
                box = window.floating and window.fullscreen == 0 and float.box(window) or nil,
            }
            saved.workspaces[ws] = saved.workspaces[ws] or model.read(ws)
        end
    end
    keep.set("reopen", saved)
end

local function settle(backend)
    settling = nil
    local saved = keep.get("reopen")
    if not saved then return end
    local here, focused = model.ref(hl.get_active_workspace()), hl.get_active_window()
    keep.intend()
    for ws in pairs(saved.touched or {}) do
        local target = model.copy(saved.workspaces[ws])
        target.focus = nil
        backend.apply(ws, target)
    end
    saved.touched = nil
    keep.set("reopen", saved)
    hl.dispatch(hl.dsp.focus({ workspace = here }))
    if focused and windows()[focused.address] then
        hl.dispatch(hl.dsp.focus({ window = "address:" .. focused.address }))
    end
end

function M.claim(window, backend)
    local old = string.match(window.title or "", M.title)
    local saved = old and keep.get("reopen")
    local place = saved and saved.windows[old]
    if not old then return false end
    keep.intend()
    local ws = place and place.ws or model.ref(hl.get_active_workspace())
    hl.dispatch(hl.dsp.window.move({ workspace = ws, follow = false, window = window }))
    if not place then return true end
    if place.box then
        hl.dispatch(hl.dsp.window.float({ window = window }))
        float.place(window, place.box)
    end
    saved.windows[old] = nil
    for _, layout in pairs(saved.workspaces) do model.rename(layout, old, window.address) end
    saved.touched = saved.touched or {}
    saved.touched[ws] = true
    keep.set("reopen", saved)
    if settling then settling:set_enabled(false) end
    settling = hl.timer(function() settle(backend) end, { timeout = M.settle_ms, type = "oneshot" })
    return true
end

return M
