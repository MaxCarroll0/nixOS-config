# Keymap specification

Why this exists: this desktop introduces two new keymaps at once (Hyprland's and an extended
Emacs one) and they must not drift apart. This document is the spec that
`home/hyprland.nix` and `home/wm-app-layers.nix` encode; they generate the Hyprland `binds.lua`, the
Emacs `wm-keys.el`, the hint panels and the reference sheets from one source, so the help can never disagree with
the actual bindings.

Keyboard context: gb layout. Under Hyprland, Caps Lock is `caps:none` and bound by keycode as the way into NORMAL.
`SUPER` is the WM modifier throughout and is never used by Emacs, so no key is contested.

## 1. Structure

Emacs keys come first everywhere: on the desktop and in every common app. An app's own shortcut for
something Emacs has a key for stops working, so the Emacs one gets learnt. Only shortcuts
that type a character with a modifier are taken: arrows, `Home`, `End`, paging, `Tab`, `RET`, function keys
and the mouse work as usual in both `I` and `M`, with any modifier.

The grid is the same in Emacs, in apps and on the desktop: `C-` is small, `M-` is large, `C-M-` is
semantic. A capital letter is the related form of its command: movement becomes selecting in text and
moving windows on the desktop. `C-x` holds global commands and `C-c` the user's own.

There are three states, and the bar shows which one is on:

| Mark | State | Enter | Leave |
|---|---|---|---|
| `I` | typing in the app | `i` | |
| `M` | the app's own meow NORMAL | Caps Lock or `ESC` | `i` to type, Caps Lock to `N` |
| `N` | the desktop's NORMAL | Caps Lock again, or `s-ESC` | `i` or `ESC`, back to the window's own state |

Each window remembers whether it was in `I` or `M`. Emacs reports its own state
(`wm-report-state`), so `M` covers it too. Terminals and games have no `M`: Caps Lock goes straight to
`N` and `ESC` stays theirs. `M` colours the window border. `N` lights the shell frame and the
background of Emacs and kitty, and `M` lights them half as much.

Every desktop command has two routes, generated from one attrset in `home/hyprland.nix`: a `SUPER`
chord from anywhere, and the same key without `SUPER` in `N`. `SPC` in `N` opens the keypad, where `x`
and `c` are `C-x` and `C-c`; those two chords work directly there too. Unbound keys are swallowed and
mouse input passes through.

A binding marked `insert` hands the
keyboard to an app (launcher, eshell, project prompts) and returns to typing after running; the hint
panel marks these with ↩.

`C-1` to `C-9` give the next command a count and `C--` reverses it, in apps and in `N`. In `M` the bare
digits and `-` do.

## 2. The desktop

Commands act on the **selection** when there is one and on the focused window otherwise. Selected
windows get a dotted outline from the shell overlay. All keys also work with `SUPER` from the apps.

| Small | Large (`M-`) | Semantic (`C-M-`) | Action |
|---|---|---|---|
| `h` `l` `n` `p` | `M-n` `M-p` | `C-M-h` `C-M-l` | focus a window; the next or previous workspace; a monitor |
| `H` `L` `N` `P` | `M-N` `M-P` | `C-M-H` `C-M-L` | move the targets there |
| `a` `e` | | | first and last window of the strip |
| `v` `b` | `M-v` `M-b` | | scroll the view a little, or a screen |
| `m` | `M-m` | `C-M-m` | select the window, its column, the workspace |
| `f` | `M-f` | | jump to a labelled window or Emacs split, or select it |

| Key | Action |
|---|---|
| `k` | cut: evict the targets and remember their shape |
| `y` / `r` | paste below the focused window / replace it |
| `d` / `q` | close / evict to the nearer strip edge |
| `x` / `X` | select the row / the column |
| `g`, `Tab`, `S-Tab` | drop the selection, toggle this window in it, SELECT state |
| `u` or `C-/`, `M-/` | undo, reopening closed apps in their slot; redo |
| `t` / `T` | rotate the targets clockwise / anticlockwise |
| `z` | scroll the focused column to the left edge |
| `F` | fullscreen |
| `-` / `=`, `S--` / `S-=` | column width, row height; with `C-` in finer steps |
| `1`-`9`, `` ` `` | workspace on this monitor, the last one; `S-1`-`S-9` send the window |
| `[` / `]` | pop / unpop the mark ring |
| `o`, `RET`, `S-RET` | launcher, eshell, terminal here |
| `?` / `/` | keys of the focused app / of the desktop |

`C-x` and `C-c`, or `SPC x` and `SPC c`:

| Key | Action |
|---|---|
| `C-x 0`, `C-x k` | close the window |
| `C-x 1` | fill the screen, again to restore |
| `C-x o`, `C-x b` | other window; switch buffer, window or Chromium tab |
| `C-x c`, `C-x u` | quit the app, undo |
| `C-x +` `^` `{` `}` | balance, taller, narrower, wider |
| `C-x w r/c/a/f` | fill the row or column, fit the column, float |
| `C-x p p/e/d/g` | project: switch, eshell, dired, magit |
| `C-c n/N/c` | Liana note, scratch note, chat |
| `C-c e/b/d/i` | Emacs, browser, dashboard, sidebar |
| `C-c v/V` | view the wallpaper, next wallpaper |
| `C-c g r/f/o` | screenshot a region, a frozen region, the output |
| `C-c s l/s/r/c/R/q/x` | lock, suspend, restart Emacs, restart the shell, reload Hyprland, log out, session menu |

`SPC k`, `SPC w`, `SPC y` and `SPC m y` kill, copy, yank and pop in the focused app's text.

A focused floating window takes the same keys: capitals move it, `-` and `=` resize it about its
centre. In `N`, dragging with the left button moves a window and with the right resizes it; `SUPER`
does the same from the apps. A tiled window dropped near the side of another becomes its own column,
and on the middle joins that column. The wheel moves focus. An app's minimise button cuts its window.

## 3. App layers

`home/wm-app-layers.nix` holds one layer per app, written in Emacs notation and compiled by
`home/wm-apps.nix`; `home/hypr/wm/apps.lua` enables the right keys on every focus change. An app that
no layer claims gets `default`: the kill ring and scrolling only. `null` gives a key back to the app.

An app shortcut that a layer sends is dead unless the layer binds it to something else, so `C-t` in
Chromium does nothing and `C-x t 2` opens the tab. More dead keys go in `dead`.

| Layer | What it adds |
|---|---|
| `chromium` | text, tabs on `C-x t` and `C-M-h/l`, windows on `C-x 5`, `M-g h/l` history |
| `discord` | text, conversations on `C-x b`, servers on `C-M-h/l`, channels on `M-g n/p` |
| `okular`, `dolphin` | reading, `C-s`, files with `C-k` `C-w` `C-y` |
| `terminal` | `C-w` or `M-w` copy, `C-y` and `M-y` yank; `C-S-c` and `C-S-v` are dead, `C-c` reaches the program |
| `emacs`, `games` | nothing, they keep every key |

Text layers move with `h l` by character and `M-` word, and with `n p a e` by line, `M-` sentence and
`C-M-` paragraph, as Emacs does in prose; with Shift they select. In `M` the bare letters do the small
commands. A capital movement starts a selection that sticks: lowercase then extends it and `g` drops it.
`m` and `M-m` select a character or word, again for the next one; `x`, `M-x` and `C-M-x` select the line,
sentence or paragraph, again for more. `c`, `r`, `o`, `O`, `j`, `s`, `S` and `SPC` are meow's.

### Kill ring

| Small | Large | Semantic | Action |
|---|---|---|---|
| `C-k` | `M-k` | `C-M-k` | kill the selection, or to the end of the line, sentence or paragraph |
| `C-w` | `M-w` | `C-M-w` | copy the same |
| `C-y` | `M-y` | | yank the latest kill, then older ones |
| | `M-d` `M-DEL` | | kill a word forwards, backwards |

Kills in a row join into one entry, as in Emacs. Any other key, a click or a focus change ends the run,
and `M-+` lets the next kill join anyway.

The system clipboard comes first: every kill, in Emacs too, goes to it and every yank takes what it
holds. When the app that owns it closes, `wm-kill-ring.service` puts the text back. Its history is one
ring, Emacs's own. The service puts text copied in other apps on it, except text a password manager
marks as sensitive. Only `M-y` needs Emacs. It replaces the yank with the app's own undo, and only
straight after a yank.

Finding the end of a sentence or paragraph needs the text itself, so the layer copies it through
the clipboard and restores what was there. `wm-selection.service` tells it when text is selected.

## 4. Discoverability

- **Reference sheets:** `?` in `M` or `N`, or `C-?`, lists the focused app's keys, its boxed `M` keys and
  the crossed-out shortcut each one replaces. In Emacs it opens `meow-cheatsheet`. Without a layer, and
  on `/`, it lists the desktop's keys. Both are one dashboard tab with a switch.
- **Hint panel:** a prefix, `SPC` included, raises a panel inside the **Caelestia** shell
  (`quickshell/caelestia/modules/whichkey/`) after 400 ms, with no keyboard focus. In Emacs
  `which-key-mode` does the same.
- **Bar indicator:** the pill under the logo shows `I`, `M`, `N`, `S` or `V`. Hovering shows all of them and
  a click enters one.

Rows come from the generated `~/.config/wm/help.json`, so a sheet can never describe a key that no
longer exists. Caelestia learns the submap from Hyprland's `submap` event and the app and its state
from the `wm>>` event (`WmState`).

## 5. Escape hatches

These must work with Emacs wedged, and therefore must be pure Hyprland dispatchers with no
bridge involvement. Deliberately awkward chords, because they are emergencies and must never
fire by accident.

| Key | Action |
|---|---|
| `SUPER CTRL ALT r` | `systemctl --user restart emacs.service` |
| `SUPER CTRL ALT e` | spawn ghostty (guaranteed terminal, no Emacs dependency) |
| `SUPER CTRL ALT p` | panic: make every bridge key dispatch directly, skipping Emacs |

Panic is a **flag file**, not a rebind. `wm-panic` touches
`$XDG_RUNTIME_DIR/wm-bridge/panic`; `wm-dispatch` checks for it first and, when present, goes
straight to the declared Hyprland fallback without contacting Emacs at all. `wm-panic off`
clears it. This is simpler than rebinding, needs no keyword system (which 0.56 does not have —
README §3a), and is directly testable. Verified live: with the flag set, a bridge key dispatched
in 28 ms and Emacs's own window did not move; cleared, Emacs handled it again.

Note this is belt-and-braces: per README §5 rule 1, every bridge binding *already* degrades to
its Hyprland fallback on timeout. The panic bind exists for the case where the bridge is
responding but wrong.

## 6. What pushes the mark ring

The mechanism is easy; the design question is what counts as a push. If every focus change
pushed, the ring would fill with alt-tab noise and popping would be unpredictable. Emacs
already solved this: **jumps push, motion does not** — the same distinction as `C-SPC` versus
`C-f`.

| Pushes | Does not push |
|---|---|
| `SUPER f` ace jump | `SUPER h/l/n/p` directional movement |
| `SUPER 1-9` workspace switch | `SUPER H/L/N/P` window moves |
| `C-x b` buffer/tab switch | mouse click focus |
| `C-x p p` project switch | |

A push records the focused window. `[` focuses the newest recorded window that is still open and
is not the focused one, and `]` retraces those pops. Once the window ring is empty, `[` and `]`
in a focused Emacs fall through to its global mark ring (`wm-mark-pop`, `wm-mark-unpop`).

## 7. Ownership

Every binding is dispatched by exactly one of three parties, and the attrset records which.

- **Hyprland** — pure dispatcher, no Emacs involvement, works when Emacs is dead.
- **Emacs** — sent to the daemon; meaningless if Emacs is dead, which is acceptable for these.
- **bridge** — consults `state.json`, acts via Emacs *or* `hyprctl`, and **must declare a
  pure-Hyprland fallback**. A bridge binding without a declared fallback is a spec violation and
  should fail nix evaluation.

The `dispatch` field holds a **Lua dispatcher expression**, e.g.
`hl.dsp.focus({ direction = "l" })`, used verbatim both as the bind target and as the argument
to `hyprctl dispatch` in the fallback. It is not a legacy dispatcher string: 0.56 has no such
thing (README §3a). Key specs join modifiers with `+`, as `SUPER+SHIFT+Return`.
