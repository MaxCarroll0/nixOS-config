-- Emacs's kill, copy and yank in every app, over the clipboard and Emacs's kill ring.

local M = {}

local own_keys = {
    "^emacs$", "^minecraft", "^steam_app_", "^gamescope$", "^virt%-", "^remote%-viewer$",
}
local terminals = { "^%.?kitty", "^%.?foot", "^%.?ghostty" }

local modifier_codes = {
    [37] = true, [50] = true, [62] = true, [64] = true, [66] = true,
    [105] = true, [108] = true, [133] = true, [134] = true,
}

local app_binds = {}
local previous_yank, latest_yank, rotating

local function matches(class, patterns)
    for _, pattern in ipairs(patterns) do
        if class:find(pattern) then return true end
    end
    return false
end

local function panel_has_keyboard()
    for _, layer in ipairs(hl.get_layers()) do
        if layer.mapped and layer.keyboard_interactivity ~= 0 then return true end
    end
    return false
end

local function program_of(window)
    local file = window.pid and io.open("/proc/" .. window.pid .. "/comm")
    if not file then return "" end
    local name = file:read("l") or ""
    file:close()
    return name
end

local function kind_of(window)
    if not window then return "app" end
    if matches((window.class or ""):lower(), own_keys) then return "own" end
    if matches(program_of(window), terminals) then return "terminal" end
    return "app"
end

local function focused_kind()
    if panel_has_keyboard() then return "app" end
    return kind_of(hl.get_active_window())
end

local function press(mods, key)
    for _, state in ipairs({ "down", "up" }) do
        hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = state }))
    end
end

local function typing_in_apps()
    local submap = hl.get_current_submap()
    return submap == nil or submap == "" or submap == "default" or submap == "reset"
end

hl.on("input.keyboard.key", function(code, _, state)
    if state ~= 1 or modifier_codes[code] or not typing_in_apps() then return end
    previous_yank, latest_yank, rotating = latest_yank, nil, nil
end)

local function address()
    local window = hl.get_active_window()
    return window and window.address or "none"
end

local function follows_yank()
    return (typing_in_apps() and previous_yank or latest_yank) == address()
end

function M.kill()
    press("CTRL", ({ app = "x", own = "k", terminal = "w" })[focused_kind()])
end

function M.copy()
    local kind = focused_kind()
    if kind == "own" then
        press("ALT", "w")
    else
        press(kind == "terminal" and "CTRL SHIFT" or "CTRL", "c")
    end
end

function M.yank()
    local kind = focused_kind()
    if kind == "own" then return press("CTRL", "y") end
    press(kind == "terminal" and "CTRL SHIFT" or "CTRL", "v")
    latest_yank = address()
end

function M.yank_pop()
    if focused_kind() ~= "app" then return press("ALT", "y") end
    rotating = { window = address(), replace = follows_yank() }
    latest_yank = rotating.window
    hl.dispatch(hl.dsp.exec_cmd("timeout 2 emacsclient -a false --eval '(wm-kill-ring-pop)'"))
end

function M.rotated()
    local request = rotating
    rotating = nil
    if not request or request.window ~= address() then return end
    if request.replace then press("CTRL", "z") end
    press("CTRL", "v")
end

local function update(window)
    local on = kind_of(window) == "app"
    for _, bind in ipairs(app_binds) do bind:set_enabled(on) end
end

function M.in_apps_only(bind)
    app_binds[#app_binds + 1] = bind
    bind:set_enabled(kind_of(hl.get_active_window()) == "app")
end

-- send_key_state leaves the app with no modifiers held; pass sends the real ones again.
local function resend_modifiers()
    local window = hl.get_active_window()
    if window and not panel_has_keyboard() then hl.dispatch(hl.dsp.pass({ window = window })) end
end

for _, chord in ipairs({ "CTRL+w", "ALT+w", "CTRL+y", "ALT+y" }) do
    M.in_apps_only(hl.bind(chord, resend_modifiers, { release = true }))
end
for _, chord in ipairs({ "CTRL+c", "CTRL+v" }) do
    M.in_apps_only(hl.bind(chord, hl.dsp.no_op()))
end

hl.on("window.active", update)
hl.on("window.class", function() update(hl.get_active_window()) end)

return M
