-- Text commands for apps in Emacs's terms: movement, kills and yanks, sent as the app's own keys.

local M = { read_ms = 2000 }

local runtime = os.getenv("XDG_RUNTIME_DIR") or "/tmp"
local join_file = runtime .. "/wm-kill-join"
local latest_file = runtime .. "/wm-clipboard"
local probe_file = runtime .. "/wm-clipboard-probe"
local probed_file = runtime .. "/wm-clipboard-probed"

local previous, current = nil, nil
local append_next = false
local waiting, rotating
local busy, queue = false, {}
local searching = {}
local selected = {}
local selected_before_key

local function address()
    local window = hl.get_active_window()
    return window and window.address or "none"
end

function M.press(mods, key, times)
    for _ = 1, times or 1 do
        for _, state in ipairs({ "down", "up" }) do
            hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = state }))
        end
    end
end
local press = M.press

function M.next_command()
    previous, current = current, nil
end

function M.key_typed(selects)
    M.next_command()
    local here = address()
    selected_before_key, selected[here] = selected[here], selects or nil
end

function M.key_was_command()
    selected[address()] = selected_before_key
end

local function remember(kind, line_ended)
    current = { kind = kind, window = address(), line_ended = line_ended }
end

local function followed(kind)
    return previous ~= nil and previous.kind == kind and previous.window == address()
end

local function with_shift(mods)
    return mods == "" and "SHIFT" or mods .. " SHIFT"
end

local function in_turn(operation)
    if busy then
        if #queue < 32 then queue[#queue + 1] = operation end
        return
    end
    busy = true
    operation(function()
        busy = false
        local following = table.remove(queue, 1)
        if following then in_turn(following) end
    end)
end

local function uptime_ms()
    local file = io.open("/proc/uptime")
    if not file then return 0 end
    local seconds = file:read("n")
    file:close()
    return seconds * 1000
end

local slowest_answer = 150

local function expect_clipboard(answer)
    local request = { answer = answer, asked = uptime_ms() }
    waiting = request
    local function give_up()
        if waiting ~= request then return end
        waiting = nil
        answer(false)
    end
    hl.timer(function()
        if request.noticed then
            hl.timer(give_up, { timeout = M.read_ms, type = "oneshot" })
        else
            give_up()
        end
    end, { timeout = math.floor(math.min(math.max(slowest_answer * 3, 200), 700)), type = "oneshot" })
end

function M.clipboard_noticed()
    if not waiting or waiting.noticed then return end
    waiting.noticed = true
    slowest_answer = math.max(uptime_ms() - waiting.asked, slowest_answer * 0.9)
end

function M.selection_noticed()
    selected[address()] = true
end

function M.clipboard_changed()
    local request = waiting
    waiting = nil
    if request then request.answer(true) end
end

local function join(direction)
    if not direction then
        os.remove(join_file)
        return
    end
    local file = io.open(join_file, "w")
    if not file then return end
    file:write(direction)
    file:close()
end

local function read_text(back, use)
    local probe = io.open(probe_file, "w")
    if not probe then return use("") end
    probe:close()
    press("CTRL SHIFT", back and "Home" or "End")
    press("CTRL", "c")
    expect_clipboard(function(got)
        os.remove(probe_file)
        local file = got and io.open(probed_file)
        local text = file and file:read("a") or ""
        if file then file:close() end
        if got then press("", back and "Right" or "Left") end
        use(text)
    end)
end

local function length(text)
    return utf8.len(text) or #text
end

local closers = { [")"] = "(", ["]"] = "[", ["}"] = "{" }
local openers = { ["("] = ")", ["["] = "]", ["{"] = "}" }

local function to_bracket(text, back)
    local first, last, step = 1, #text, 1
    if back then first, last, step = #text, 1, -1 end
    local inward, outward = back and closers or openers, back and openers or closers
    local depth = 0
    for i = first, last, step do
        local c = text:sub(i, i)
        if inward[c] then depth = depth + 1
        elseif outward[c] then
            if depth == 0 then return length(back and text:sub(i + 1) or text:sub(1, i - 1)) end
            depth = depth - 1
        end
    end
    return length(text)
end

local function to_paragraph(text, back)
    if back then
        local body = text:match("^(.-)%s*$")
        local start = 1
        for finish in body:gmatch("\n[ \t]*\n()") do start = finish end
        return length(text:sub(start))
    end
    local lead = #text:match("^%s*")
    local stop = text:find("%s*\n[ \t]*\n", lead + 1) or #text:match("^(.-)%s*$") + 1
    return length(text:sub(1, stop - 1))
end

local measures = { paragraph = to_paragraph, expression = to_bracket }

local function measured(unit, mods)
    return function(n, back, ready)
        read_text(back, function(text)
            local total = 0
            for _ = 1, n do
                local step = measures[unit](text, back)
                if step == 0 then break end
                total = total + step
                local at = utf8.offset(text, back and -step or step + 1)
                if not at then break end
                text = back and text:sub(1, at - 1) or text:sub(at)
            end
            press(mods, back and "Left" or "Right", math.min(total, 5000))
            ready()
        end)
    end
end

local function keys(forward, backward)
    return function(n, back, ready)
        local pick = back and backward or forward
        pick(n)
        ready()
    end
end

local reaches = {
    word = keys(
        function(n) press("CTRL SHIFT", "Right", n) end,
        function(n) press("CTRL SHIFT", "Left", n) end
    ),
    line = keys(
        function(n)
            if n == 1 then return press("SHIFT", "End") end
            press("SHIFT", "Down", n)
            press("SHIFT", "Home")
        end,
        function(n)
            press("SHIFT", "Up", n - 1)
            press("SHIFT", "Home")
        end
    ),
    paragraph = measured("paragraph", "SHIFT"),
    expression = measured("expression", "SHIFT"),
}

function M.edge(unit, forward, select)
    local go = measured(unit, select and "SHIFT" or "")
    return function(n, back)
        selected[address()] = select or nil
        in_turn(function(done) go(n, forward == back, done) end)
    end
end

local function take(key, reach, n, back, collapse)
    local again = followed("kill")
    local joined = again or append_next
    local whole_lines = reach == "line" and not back and not collapse and n == 1
    local at_line_end = again and whole_lines and previous.line_ended
    append_next = false
    remember("kill", whole_lines and not at_line_end)
    local has_selection = selected[address()]
    if not collapse then selected[address()] = nil end
    in_turn(function(done)
        local function finish()
            join(nil)
            done()
        end
        local function cut(answer)
            join(joined and (back and "prepend" or "append"))
            press("CTRL", key)
            expect_clipboard(answer)
        end
        local function cut_newline()
            press("SHIFT", "Right")
            cut(finish)
        end
        local function by_distance()
            reaches[reach](n, back, function()
                cut(function(got)
                    if got and collapse then press("", back and "Right" or "Left") end
                    if got or not whole_lines then return finish() end
                    cut_newline()
                end)
            end)
        end
        if at_line_end then return cut_newline() end
        if not has_selection then return by_distance() end
        cut(function(got)
            if got then
                finish()
            else
                join(nil)
                by_distance()
            end
        end)
    end)
end

function M.kill(reach)
    return function(n, back) take("x", reach, n, back, false) end
end

function M.copy(reach)
    return function(n, back) take("c", reach, n, back, true) end
end

function M.kill_back(reach)
    return function(n, back) take("x", reach, n, not back, false) end
end

function M.append_next()
    append_next = true
    remember("kill")
end

function M.send(...)
    local keys = { ... }
    return function(n)
        in_turn(function(done)
            for _ = 1, n do
                for _, key in ipairs(keys) do press(key[1], key[2]) end
            end
            done()
        end)
    end
end

function M.motion(forward, backward, select)
    return function(n, back)
        local key = back and backward or forward
        selected[address()] = select or nil
        in_turn(function(done)
            press(select and with_shift(key[1]) or key[1], key[2], n)
            done()
        end)
    end
end

function M.scroll(direction)
    return function(n, back)
        press("", (direction > 0) ~= back and "Down" or "Up", 5 * n)
    end
end

local marks = {
    char = function() press("SHIFT", "Right") end,
    word = function()
        press("CTRL", "Right")
        press("CTRL SHIFT", "Left")
    end,
    text = function() press("CTRL", "a") end,
}

function M.mark(unit)
    return function()
        selected[address()] = true
        marks[unit]()
    end
end

local growth = {
    line = { { "", "Home" }, { "SHIFT", "End" }, { "SHIFT", "Down" } },
    paragraph = { { "CTRL", "Up" }, { "CTRL SHIFT", "Down" }, { "CTRL SHIFT", "Down" } },
}

function M.grow(unit)
    return function(n)
        local start, finish, further = table.unpack(growth[unit])
        local more = followed(unit) and n or n - 1
        if not followed(unit) then
            press(start[1], start[2])
            press(finish[1], finish[2])
        end
        if more > 0 then
            press(further[1], further[2], more)
            press(finish[1], unit == "line" and finish[2] or "Shift_L")
        end
        selected[address()] = true
        remember(unit)
    end
end

function M.selection_edge(at_start)
    return function(_, back)
        local start = at_start ~= back
        if selected[address()] then
            selected[address()] = nil
            press("", start and "Left" or "Right")
        else
            press("", start and "Home" or "End")
        end
    end
end

function M.drop_selection_to(at_start)
    return function()
        if not selected[address()] then return end
        selected[address()] = nil
        press("", at_start and "Left" or "Right")
    end
end

function M.drop_selection() M.drop_selection_to(false)() end

function M.change()
    selected[address()] = nil
    press("", "Delete")
end

local function yank_with(mods)
    selected[address()] = nil
    remember("yank")
    in_turn(function(done)
        press(mods, "v")
        done()
    end)
end

function M.yank() yank_with("CTRL") end

function M.yank_terminal() yank_with("CTRL SHIFT") end

local function yanked_length()
    local file = io.open(latest_file)
    if not file then return 0 end
    local text = file:read("a") or ""
    file:close()
    return length(text)
end

local function pop(paste, erase)
    rotating = { window = address(), paste = paste, erase = followed("yank") and erase or nil }
    remember("yank")
    hl.dispatch(hl.dsp.exec_cmd("timeout 2 emacsclient -a false --eval '(wm-kill-ring-pop)'"))
end

function M.yank_pop()
    pop("CTRL", function() press("CTRL", "z") end)
end

function M.yank_pop_terminal()
    local length = yanked_length()
    pop("CTRL SHIFT", function() press("", "BackSpace", math.min(length, 2000)) end)
end

function M.rotated()
    local request = rotating
    rotating = nil
    if not request or request.window ~= address() then return end
    if request.erase then request.erase() end
    press(request.paste, "v")
end

function M.search(open, next_match, previous_match)
    return function(_, back)
        if searching[address()] then
            local key = back and previous_match or next_match
            return press(key[1], key[2])
        end
        searching[address()] = true
        press(open[1], open[2])
    end
end

function M.search_back(open, previous_match, next_match)
    return M.search(open, previous_match, next_match)
end

function M.quit()
    searching[address()] = nil
    press("", "Escape")
end

function M.forget(closed)
    searching[closed] = nil
    selected[closed] = nil
end

return M
