-- Mouse drags on any window: a move or resize past the threshold, else a click for the app.

local model = require("wm.model")
local undo = require("wm.undo")
local keep = require("wm.keep")

local M = { threshold = 8, settle_ms = 60 }

local click_through = {
    ["caelestia-drawers"] = true,
    ["caelestia-veil"] = true,
    ["caelestia-whichkey"] = true,
    ["caelestia-wmoverlay"] = true,
}
local panels, held, clickable = {}, nil, false

hl.config({ ["binds.drag_threshold"] = M.threshold })

function M.over_panel(screen, inside) panels[screen] = inside or nil end

local function inside(box, cursor)
    return cursor.x >= box.x and cursor.x < box.x + box.w and cursor.y >= box.y and cursor.y < box.y + box.h
end

local function over_layer()
    if next(panels) then return true end
    local cursor = hl.get_cursor_pos()
    for _, layer in ipairs(hl.get_layers()) do
        if layer.mapped and layer.layer >= 2 and not click_through[layer.namespace] and inside(layer, cursor) then
            return true
        end
    end
    return false
end

local function alone(window)
    local column = window.layout.column
    for _, other in pairs(model.live(model.ref(window.workspace))) do
        if other.address ~= window.address and other.layout.column.index == column.index then return false end
    end
    return true
end

local function keep_width(grabbed)
    local window = hl.get_window("address:" .. grabbed.address)
    if not window or not window.workspace or not model.live(model.ref(window.workspace))[window.address] then return end
    if alone(window) and math.abs(window.layout.column.width - grabbed.width) > 0.001 then
        hl.dispatch(hl.dsp.focus({ window = window }))
        hl.dispatch(hl.dsp.layout(string.format("colresize %.4f", grabbed.width)))
    end
end

local function release(dispatcher)
    local grabbed = held
    held = nil
    local result = hl.dispatch(dispatcher)
    hl.timer(function()
        keep.intend()
        if grabbed.width then keep_width(grabbed) end
        undo.commit(grabbed.before)
    end, { timeout = M.settle_ms, type = "oneshot" })
    return result
end

local function grab(dispatcher, moves)
    return function()
        if held then return release(dispatcher) end
        clickable = false
        local fullscreen = hl.get_active_window()
        if (fullscreen and fullscreen.fullscreen ~= 0) or over_layer() then return { pass_event = true } end
        local before = undo.snapshot()
        local result = hl.dispatch(dispatcher)
        if type(result) == "table" and result.pass_event then return result end
        local window = hl.get_active_window()
        held = { before = before, address = window and window.address }
        if moves and window and not window.floating and type(window.layout) == "table" and window.layout.column then
            held.width = window.layout.column.width
        end
        keep.intend()
        clickable = true
        return result
    end
end

function M.holding() return held ~= nil end

function M.bind(mods, click)
    for button, action in pairs({
        ["mouse:272"] = { run = grab(hl.dsp.window.drag(), true), description = "drag window" },
        ["mouse:273"] = { run = grab(hl.dsp.window.resize(), false), description = "resize window" },
    }) do
        hl.bind(mods .. button, action.run, { description = action.description, submap_universal = not click })
        if click then
            hl.bind(button, function()
                if not clickable then return end
                clickable = false
                for _, state in ipairs({ "down", "up" }) do
                    hl.dispatch(hl.dsp.send_key_state({ mods = "", key = button, state = state }))
                end
            end, { click = true, non_consuming = true })
        end
    end
end

hl.on("layer.closed", function(layer)
    if layer and layer.namespace == "caelestia-drawers" then panels = {} end
end)

return M
