# The window-manager Lua on a real Hyprland: flattened layouts come back, and the interview space opens, pauses and empties.

{ pkgs, hyprland }:

let
  config = pkgs.writeText "hyprland.lua" ''
    hl.monitor({ output = "", scale = 1 })
    hl.config({
      ["general.layout"] = FAULTY and "dwindle" or "scrolling",
      ["scrolling.column_width"] = 0.5,
      ["scrolling.fullscreen_on_one_column"] = false,
      ["animations.enabled"] = false,
      ["misc.disable_hyprland_logo"] = true,
    })
    package.path = "${../home/hypr}/?.lua;${../home/hypr}/?/init.lua;" .. package.path
    for name in pairs(package.loaded) do
      if name == "wm" or name:sub(1, 3) == "wm." then package.loaded[name] = nil end
    end
    require("wm")
  '';
in
pkgs.testers.runNixOSTest {
  name = "wm-layout";
  node.pkgsReadOnly = false;
  nodes.machine = {
    virtualisation = {
      memorySize = 2048;
      cores = 4;
      qemu.options = [
        "-vga none"
        "-device virtio-vga,xres=1920,yres=1080"
      ];
    };
    users.users.max = {
      isNormalUser = true;
      uid = 1000;
      extraGroups = [ "video" ];
    };
    programs.hyprland = {
      enable = true;
      package = hyprland;
    };
    fonts.packages = [ pkgs.dejavu_fonts ];
    services.greetd = {
      enable = true;
      settings.default_session = {
        user = "max";
        command = "${hyprland}/bin/Hyprland --config /home/max/hyprland.lua";
      };
    };
    systemd.tmpfiles.rules = [
      "C /home/max/hyprland.lua 0644 max users - ${config}"
      "d /home/max/.local 0755 max users"
      "d /home/max/.local/state 0755 max users"
    ];
    environment.systemPackages = [
      pkgs.foot
      pkgs.jq
      pkgs.kbd
    ];
  };
  skipTypeCheck = true;
  testScript = ''
    import json, shlex, time

    def user(command):
        env = "export XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=$(ls -t /run/user/1000/hypr | head -1); "
        return machine.execute("su max -c " + shlex.quote(env + command))[1]

    def lua(code):
        out = user("hyprctl eval " + shlex.quote(code)).strip()
        assert out == "ok", f"{code}: {out}"

    def layout():
        for _ in range(60):
            out = user("hyprctl clients -j").strip()
            if out.startswith("["):
                break
            time.sleep(0.5)
        else:
            raise Exception(f"no window list: {out!r}")
        found = json.loads(out)
        return sorted((c["workspace"]["name"], *c["at"], *c["size"], c["title"]) for c in found)

    def shape(entries):
        return [(ws, x - min(e[1] for e in entries if e[0] == ws), y, w, h, title) for ws, x, y, w, h, title in entries]

    def active():
        return json.loads(user("hyprctl activeworkspace -j"))["name"]

    def term(title):
        user(f"setsid foot --title {title} sh -c 'sleep 99999' >/dev/null 2>&1 &")
        for _ in range(240):
            if any(entry[-1] == title for entry in layout()):
                return
            time.sleep(0.25)
        raise Exception(f"{title} never opened")

    def settle(want, label):
        for _ in range(60):
            time.sleep(0.5)
            if shape(layout()) == shape(want):
                print(f"PASS {label}")
                return
        raise Exception(f"{label}\nwant {want}\ngot  {layout()}")

    def flatten():
        lua('hl.config({ ["general.layout"] = "dwindle" })')
        lua('hl.config({ ["general.layout"] = "scrolling" })')

    machine.wait_until_succeeds("ls /run/user/1000/hypr/*/.socket.sock", timeout=400)
    machine.wait_until_succeeds("ls /run/user/1000/wayland-1", timeout=120)
    time.sleep(2)

    for title in "abc":
        term(title)
    lua('wm.checkpoint(); hl.dispatch(hl.dsp.focus({ window = "title:^b$" })); hl.dispatch(hl.dsp.window.move({ direction = "l" }))')
    lua('hl.dispatch(hl.dsp.focus({ window = "title:^c$" })); hl.dispatch(hl.dsp.layout("colresize 0.667"))')
    time.sleep(5)
    stacked = layout()
    assert stacked[0][1] == stacked[1][1], f"a and b should share a column: {stacked}"

    flatten()
    machine.wait_until_succeeds("grep -q workspace=1 /home/max/.local/state/hypr-wm-flattened.log", timeout=60)
    settle(stacked, "a flattened layout comes back")

    user("touch $XDG_RUNTIME_DIR/caelestia-locked")
    flatten()
    time.sleep(5)
    assert shape(layout()) != shape(stacked), "restored behind the lock"
    user("rm $XDG_RUNTIME_DIR/caelestia-locked")
    settle(stacked, "a layout flattened behind the lock comes back on unlock")

    machine.succeed("sed -i '1i FAULTY = true' /home/max/hyprland.lua && echo 'error(1)' >> /home/max/hyprland.lua")
    machine.succeed("sed -i 's/^require(\"wm\")$/error(1)/; s/^    require(\"wm\")$/error(1)/' /home/max/hyprland.lua")
    user("hyprctl reload")
    time.sleep(2)
    print("DURING", layout())
    machine.succeed("cp ${config} /home/max/hyprland.lua && chmod 644 /home/max/hyprland.lua")
    user("hyprctl reload")
    settle(stacked, "a failed reload is undone by the next good one")

    machine.succeed("chvt 2; sleep 2; chvt 1")
    settle(stacked, "a console switch keeps the layout")

    lua('hl.dispatch(hl.dsp.dpms({ action = "disable" }))')
    time.sleep(1)
    lua('hl.dispatch(hl.dsp.dpms({ action = "enable" }))')
    settle(stacked, "panel off and on keeps the layout")

    lua('hl.monitor({ output = "Virtual-1", disabled = true })')
    time.sleep(2)
    lua('hl.monitor({ output = "Virtual-1", disabled = false, scale = 1 })')
    settle(stacked, "losing the monitor keeps the layout")
    lua('hl.dispatch(hl.dsp.focus({ workspace = 1 }))')

    lua('wm.checkpoint(); hl.dispatch(hl.dsp.focus({ window = "title:^b$" })); hl.dispatch(hl.dsp.layout("promote"))')
    time.sleep(6)
    mine = layout()
    assert len({entry[1] for entry in mine}) == 3, f"a split the user asked for was undone: {mine}"
    print("PASS a split the user asked for stays")

    lua("wm.interview_enter()")
    assert active() == "interview", active()
    for title in "xyz":
        term(title)
    lua('wm.checkpoint(); hl.dispatch(hl.dsp.focus({ window = "title:^y$" })); hl.dispatch(hl.dsp.window.move({ direction = "l" }))')
    time.sleep(2)
    lua("wm.interview_leave()")
    assert active() == "1", active()
    lua("wm.interview_enter()")
    assert active() == "interview", active()
    user("hyprctl reload")
    time.sleep(1)
    lua("wm.interview_leave()")
    assert active() == "1", "home was lost over a reload"
    lua("wm.interview_enter()")
    print("PASS pause and resume switch workspaces")
    inside = [entry for entry in layout() if entry[0] == "interview"]
    lua("wm.interview_finish()")
    time.sleep(1)
    assert active() == "2", active()
    moved = [("2", *entry[1:]) for entry in inside]
    settle([entry for entry in mine] + moved, "ending moves the space to a new workspace, layout kept")

    lua("wm.interview_enter()")
    lua("wm.interview_leave()")
    assert active() == "2", active()
    lua("wm.interview_finish()")
    assert active() == "2", active()
    print("PASS an empty space ends quietly")
    resets = user("cat ~/.local/state/hypr-wm-flattened.log").strip().splitlines()
    print("\n".join(resets))
    assert all("," in line.split("was=")[1].split(" now=")[0] for line in resets), "a new window was taken for a reset"
    print("PASS opening windows is not taken for a reset")
  '';
}
