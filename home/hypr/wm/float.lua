-- Moves and resizes floating windows by shares of the monitor's work area.

local M = { step = 0.05, smallest = 80, filled = {} }

local along = { l = { "x", -1 }, r = { "x", 1 }, u = { "y", -1 }, d = { "y", 1 } }

local function round(value) return math.floor(value + 0.5) end

local function work_area(window)
    local monitor = window.monitor or hl.get_active_monitor()
    local gap, reserved = hl.get_config("general.gaps_out"), monitor.reserved
    local left, top = reserved.left + gap.left, reserved.top + gap.top
    return {
        at = { x = monitor.x + left, y = monitor.y + top },
        size = {
            x = monitor.width - left - reserved.right - gap.right,
            y = monitor.height - top - reserved.bottom - gap.bottom,
        },
    }
end

function M.box(window)
    return { at = { x = window.at.x, y = window.at.y }, size = { x = window.size.x, y = window.size.y } }
end

function M.place(window, box)
    hl.dispatch(hl.dsp.window.resize({ x = round(box.size.x), y = round(box.size.y), window = window }))
    hl.dispatch(hl.dsp.window.move({ x = round(box.at.x), y = round(box.at.y), window = window }))
end

local function place_inside(window, box, area)
    for _, axis in ipairs({ "x", "y" }) do
        box.size[axis] = math.max(M.smallest, math.min(box.size[axis], area.size[axis]))
        local last = area.at[axis] + area.size[axis] - box.size[axis]
        box.at[axis] = math.max(area.at[axis], math.min(box.at[axis], last))
    end
    M.place(window, box)
end

function M.move(window, direction)
    local axis, sign = table.unpack(along[direction])
    local area, box = work_area(window), M.box(window)
    box.at[axis] = box.at[axis] + sign * M.step * area.size[axis]
    place_inside(window, box, area)
end

function M.share(window, axis)
    return window.size[axis] / work_area(window).size[axis]
end

function M.resize(window, axis, share)
    local area, box = work_area(window), M.box(window)
    local size = math.max(M.smallest, share * area.size[axis])
    box.at[axis] = box.at[axis] + (box.size[axis] - size) / 2
    box.size[axis] = size
    place_inside(window, box, area)
end

function M.fill(window, axes)
    local area, box = work_area(window), M.box(window)
    local full = true
    for _, axis in ipairs(axes) do full = full and math.abs(box.size[axis] - area.size[axis]) <= 2 end
    local before = M.filled[window.address]
    M.filled[window.address] = nil
    if full and before then return M.place(window, before) end
    M.filled[window.address] = M.box(window)
    for _, axis in ipairs(axes) do box.at[axis], box.size[axis] = area.at[axis], area.size[axis] end
    place_inside(window, box, area)
end

function M.forget(address) M.filled[address] = nil end

function M.at_cursor()
    local cursor = hl.get_cursor_pos()
    local found
    for _, window in ipairs(hl.get_windows()) do
        if window.visible and cursor.x >= window.at.x and cursor.x < window.at.x + window.size.x
            and cursor.y >= window.at.y and cursor.y < window.at.y + window.size.y then
            if window.fullscreen ~= 0 then return nil end
            if window.floating then found = window end
        end
    end
    return found
end

return M
