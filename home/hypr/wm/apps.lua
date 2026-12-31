-- Emacs layers for apps: which keys the focused window gets, and whether it is in its own NORMAL state.

local text = require("wm.kill")

local M = { layers = {}, states = {}, maps = {} }

local modifier_codes = {
    [37] = true, [50] = true, [62] = true, [64] = true, [66] = true,
    [105] = true, [108] = true, [133] = true, [134] = true,
}

local chords, order = {}, {}
local count, reversed = nil, false
local emacs_normal = false

local function matches(name, patterns)
    for _, pattern in ipairs(patterns or {}) do
        if name:find(pattern) then return true end
    end
    return false
end

local function program_of(window)
    local file = window.pid and io.open("/proc/" .. window.pid .. "/comm")
    if not file then return "" end
    local name = file:read("l") or ""
    file:close()
    return name:lower()
end

local function layer_of(window)
    if not window then return M.layers.default end
    local class = (window.class or ""):lower()
    local program = program_of(window)
    for _, name in ipairs(order) do
        local layer = M.layers[name]
        if matches(class, layer.classes) or matches(program, layer.programs) then return layer end
    end
    return M.layers.default
end

local function panel_has_keyboard()
    for _, layer in ipairs(hl.get_layers()) do
        if layer.mapped and layer.keyboard_interactivity ~= 0 then return true end
    end
    return false
end

local function focused_layer()
    if panel_has_keyboard() then return M.layers.default end
    return layer_of(hl.get_active_window())
end

function M.in_app(submap)
    submap = submap or hl.get_current_submap()
    return submap == nil or submap == "" or submap == "default" or submap == "reset" or submap:sub(1, 4) == "app:"
end

local function typing()
    local submap = hl.get_current_submap()
    return M.in_app(submap) and (submap or ""):sub(1, 4) ~= "app:"
end

local shift_codes = { [50] = true, [62] = true }
local cursor_codes = {
    [110] = true, [111] = true, [112] = true, [113] = true, [114] = true,
    [115] = true, [116] = true, [117] = true,
}
local editing_codes = { [22] = true, [23] = true, [36] = true, [104] = true, [119] = true }
local command_codes = { [37] = true, [64] = true, [105] = true, [108] = true }
local shift_held = false
local command_held = {}

local function reaches_app(code)
    if typing() then return true end
    if (hl.get_current_submap() or ""):find("^app:[^:]*$") == nil then return false end
    return cursor_codes[code] or editing_codes[code] and next(command_held) == nil
end

hl.on("input.keyboard.key", function(code, _, state)
    if shift_codes[code] then shift_held = state == 1 end
    if command_codes[code] then command_held[code] = state == 1 or nil end
    if state == 1 and not modifier_codes[code] and reaches_app(code) then
        text.key_typed(shift_held and cursor_codes[code])
    end
end)

local function is_emacs(window)
    return window ~= nil and (window.class or ""):lower() == "emacs"
end

local function show_state()
    M.show_state()
    wm.publish()
end

function M.focused_name() return layer_of(hl.get_active_window()).name end

function M.is_normal()
    local window = hl.get_active_window()
    if not window then return false end
    if is_emacs(window) then return emacs_normal end
    return M.states[window.address] == "normal" and layer_of(window).normal ~= nil
end

function M.enter()
    local window = hl.get_active_window()
    local layer = layer_of(window)
    local normal = window and layer.normal and M.states[window.address] == "normal"
    hl.dispatch(hl.dsp.submap(normal and layer.normal or "reset"))
    show_state()
end

function M.insert()
    local window = hl.get_active_window()
    if window then M.states[window.address] = nil end
    M.enter()
end

function M.normal()
    local window = hl.get_active_window()
    if not window or not layer_of(window).normal then return false end
    M.states[window.address] = "normal"
    M.enter()
    return true
end

function M.leader()
    if panel_has_keyboard() or M.is_normal() or not M.normal() then
        hl.dispatch(hl.dsp.submap("normal"))
    end
end

function M.report(normal)
    emacs_normal = normal
    show_state()
end

local function ask_emacs(call)
    hl.dispatch(hl.dsp.exec_cmd("timeout 1 emacsclient -a false --eval \"(" .. call .. ")\""))
end

function M.pick(normal)
    wm.leave_view("reset")
    wm.leave_select("reset")
    if is_emacs(hl.get_active_window()) then
        ask_emacs(normal and "wm-enter-state 'normal" or "wm-enter-state 'insert")
    elseif normal then
        M.normal()
    else
        M.insert()
    end
end

function M.escape()
    if panel_has_keyboard() or not M.normal() then text.press("", "Escape") end
end

local sent_to_emacs = { ["C-k"] = { "CTRL", "k" }, ["C-w"] = { "CTRL", "w" }, ["C-y"] = { "CTRL", "y" }, ["M-y"] = { "ALT", "y" } }
local specs = { ["C-k"] = "CTRL+k", ["C-w"] = "CTRL+w", ["C-y"] = "CTRL+y", ["M-y"] = "ALT+y" }

function M.text(name)
    local bound = chords[specs[name]]
    local target = bound and bound[focused_layer().name]
    if target then return target() end
    local key = sent_to_emacs[name]
    text.press(key[1], key[2])
end

function M.sheet()
    if is_emacs(hl.get_active_window()) then return ask_emacs("wm-keys-sheet") end
    hl.dispatch(hl.dsp.global("caelestia:app-keybinds"))
end

function M.digit(digit)
    return function() count = math.min((count or 0) * 10 + digit, 999) end
end

function M.reverse() reversed = not reversed end

function M.command(run)
    return function()
        if not typing() then text.next_command() end
        local n, back = count or 1, reversed
        count, reversed = nil, false
        run(n, back)
    end
end

function M.repeated(target, reverse)
    local n, back = count or 1, reversed
    count, reversed = nil, false
    if back and reverse then target = reverse end
    for _ = 1, math.min(n, 50) do wm.run(target) end
end

local function target_of(entry)
    if entry.go then
        return function() hl.dispatch(hl.dsp.submap(entry.go)) end
    end
    return entry.keeps_count and entry.run or M.command(entry.run)
end

local function options(entry)
    return { description = entry.desc, repeating = entry.repeating or nil }
end

-- send_key_state leaves the app with no modifiers held; pass sends the real ones again.
local function resend_modifiers()
    local window = hl.get_active_window()
    if window and not panel_has_keyboard() then hl.dispatch(hl.dsp.pass({ window = window })) end
end

local function bind_chord(chord, repeating)
    local bound = {}
    chords[chord] = bound
    bound.press = hl.bind(chord, function()
        local target = bound[focused_layer().name] or bound[layer_of(hl.get_active_window()).name]
        if not target then return end
        text.key_was_command()
        target()
    end, { repeating = repeating or nil })
    if chord:find("+", 1, true) then
        bound.release = hl.bind(chord, resend_modifiers, { release = true })
    end
    return bound
end

local function update(window)
    local layer = layer_of(window)
    for _, bound in pairs(chords) do
        local on = bound[layer.name] ~= nil
        bound.press:set_enabled(on)
        if bound.release then bound.release:set_enabled(on) end
    end
end

local text_keys = {
    "minus", "equal", "bracketleft", "bracketright", "semicolon", "apostrophe", "grave", "backslash",
    "numbersign", "less", "comma", "period", "slash", "space",
}
for c in ("abcdefghijklmnopqrstuvwxyz0123456789"):gmatch(".") do text_keys[#text_keys + 1] = c end

local function swallow_text(entries)
    local taken = {}
    for _, entry in ipairs(entries) do taken[entry.key] = true end
    for _, key in ipairs(text_keys) do
        for _, chord in ipairs({ key, "SHIFT+" .. key }) do
            if not taken[chord] then hl.bind(chord, hl.dsp.no_op()) end
        end
    end
end

local function watch_clicks(clicked)
    for button = 272, 274 do
        hl.bind("mouse:" .. button, clicked, { non_consuming = true, ignore_mods = true })
    end
end

local function define_map(name, entries, leave, extra)
    hl.define_submap(name, function()
        for _, entry in ipairs(entries) do
            local target = target_of(entry)
            hl.bind(entry.key, entry.stays and target or function()
                if not entry.go then leave() end
                target()
            end, options(entry))
        end
        extra()
    end)
end

function M.setup(layers, names, shared_binds)
    order = names
    for name, layer in pairs(layers) do
        layer.name = name
        M.layers[name] = layer
    end
    local repeating = {}
    for _, layer in pairs(layers) do
        for _, entry in ipairs(layer.insert) do
            repeating[entry.key] = repeating[entry.key] or entry.repeating
        end
    end
    for name, layer in pairs(layers) do
        for _, entry in ipairs(layer.insert) do
            local bound = chords[entry.key] or bind_chord(entry.key, repeating[entry.key])
            bound[name] = target_of(entry)
        end
        for map, entries in pairs(layer.maps) do
            define_map(map, entries, M.enter, function()
                for _, key in ipairs({ "escape", "CTRL+g", "BackSpace", "catchall" }) do hl.bind(key, M.enter) end
                watch_clicks(M.enter)
                hl.bind("code:66", function() hl.dispatch(hl.dsp.submap("normal")) end)
            end)
        end
        if layer.normal then
            define_map(layer.normal, layer.normal_keys, M.enter, function()
                shared_binds()
                hl.bind("escape", M.command(text.quit), { description = "Escape" })
                hl.bind("code:66", function() hl.dispatch(hl.dsp.submap("normal")) end, { description = "desktop NORMAL" })
                swallow_text(layer.normal_keys)
                watch_clicks(text.clicked)
            end)
        end
    end
    watch_clicks(text.clicked)
    update(hl.get_active_window())
    if is_emacs(hl.get_active_window()) then ask_emacs("wm-report-state t") end
end

hl.on("window.active", function(window)
    count, reversed = nil, false
    update(window)
    if M.in_app() then M.enter() else show_state() end
end)
hl.on("window.class", function() update(hl.get_active_window()) end)
hl.on("window.destroy", function(window)
    if not window or not window.address then return end
    M.states[window.address] = nil
    text.forget(window.address)
end)

return M
