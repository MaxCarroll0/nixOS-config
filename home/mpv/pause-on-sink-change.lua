-- Pauses playback when the default PipeWire sink changes.
local known_sink = ""
local retry_seconds = 2

local function follows_default_sink()
  return mp.get_property("audio-device") == "auto" and mp.get_property("current-ao") ~= nil
end

local function watch()
  mp.command_native_async({
    name = "subprocess",
    args = { "@awaitDefaultSinkChange@", known_sink },
    playback_only = false,
    capture_stdout = true,
  }, function(success, result)
    if not success or result.killed_by_us then
      return
    end
    if result.status ~= 0 then
      mp.add_timeout(retry_seconds, watch)
      return
    end
    if known_sink ~= "" and follows_default_sink() and not mp.get_property_bool("pause") then
      mp.set_property_bool("pause", true)
      mp.osd_message("Paused: audio device changed")
    end
    known_sink = result.stdout
    watch()
  end)
end

watch()
