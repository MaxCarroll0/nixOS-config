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
local cursor_at_start = {}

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

function M.clicked() M.key_typed(false) end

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
    selected[address()] = selected[address()] or true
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

local function to_sentence(text, back)
    if back then
        local body = text:match("^(.-)%s*$")
        local start = 1
        for finish in body:gmatch("[.?!]+[\"')%]]*%s+()") do start = finish end
        for finish in body:gmatch("\n[ \t]*\n%s*()") do start = math.max(start, finish) end
        return length(text:sub(start))
    end
    local lead = #text:match("^%s*")
    local _, stop = text:find("[.?!]+[\"')%]]*%f[%s\0]", lead + 1)
    local gap = text:find("%s*\n[ \t]*\n", lead + 1) or #text:match("^(.-)%s*$") + 1
    return length(text:sub(1, math.min(stop or #text, gap - 1)))
end

local function to_next_sentence(text, back)
    if back then return to_sentence(text, true) end
    local passed = to_sentence(text, false)
    local rest = text:sub(utf8.offset(text, passed + 1) or #text + 1)
    return passed + #rest:match("^%s*")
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

local measures = { sentence = to_sentence, next_sentence = to_next_sentence, paragraph = to_paragraph }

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
    sentence = measured("sentence", "SHIFT"),
}

local function in_normal()
    return (hl.get_current_submap() or ""):sub(1, 4) == "app:"
end

local backward_keys = { Left = true, Up = true, Home = true, Prior = true }

local function selecting(select, backwards)
    local keeps = select or selected[address()] == "sticks" and in_normal()
    cursor_at_start[address()] = keeps and backwards or nil
    selected[address()] = keeps and "sticks" or nil
    return keeps
end

function M.edge(unit, forward, select)
    return function(n, back)
        local towards = forward ~= back
        local keeps = selecting(select, not towards)
        local command = keeps and unit .. (towards and " on" or " back")
        if command then
            if followed(command) then n = n + previous.count end
            remember(command)
            current.count = n
        end
        in_turn(function(done) measured(unit, keeps and "SHIFT" or "")(n, not towards, done) end)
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
        local keeps = selecting(select, backward_keys[key[2]])
        in_turn(function(done)
            press(keeps and with_shift(key[1]) or key[1], key[2], n)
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
    char = function(n)
        if n > 0 then press("", "Right", n) end
        press("SHIFT", "Right")
    end,
    word = function(n)
        press("CTRL", "Right", n + 1)
        press("CTRL SHIFT", "Left")
    end,
}

function M.mark(unit)
    return function(n)
        local command = "mark " .. unit
        marks[unit](followed(command) and n or n - 1)
        cursor_at_start[address()] = unit == "word" or nil
        selected[address()] = true
        remember(command)
    end
end

function M.grow_line(n)
    cursor_at_start[address()] = nil
    local again = followed("grow line")
    if not again then
        press("", "Home")
        press("SHIFT", "End")
    end
    local more = again and n or n - 1
    if more > 0 then
        press("SHIFT", "Down", more)
        press("SHIFT", "End")
    end
    selected[address()] = true
    remember("grow line")
end

function M.grow(unit)
    local move, extend = measured(unit, ""), measured(unit, "SHIFT")
    local command = "grow " .. unit
    return function(n)
        local again = followed(command)
        local total = again and previous.count + n or n
        cursor_at_start[address()] = nil
        selected[address()] = true
        remember(command)
        current.count = total
        in_turn(function(done)
            if again then return extend(total, false, done) end
            move(1, false, function()
                move(1, true, function() extend(total, false, done) end)
            end)
        end)
    end
end

function M.outward(n)
    if followed("grow paragraph") then
        selected[address()] = true
        return in_turn(function(done)
            press("CTRL", "a")
            done()
        end)
    end
    M.grow("paragraph")(n)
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

function M.drop_selection() M.drop_selection_to(cursor_at_start[address()])() end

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
    cursor_at_start[closed] = nil
end

return M
