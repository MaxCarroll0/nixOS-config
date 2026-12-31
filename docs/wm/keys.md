# Keymap specification

Why this exists: this desktop introduces two new keymaps at once (Hyprland's and an extended
Emacs one) and they must not drift apart. This document is the spec that
`modules/home/wm/keys.nix` encodes; the nix attrset generates the Hyprland `binds.conf`, the
Emacs `keys.el`, and both which-key panels from one source, so the help can never disagree with
the actual bindings.

Keyboard context: gb layout. Under Hyprland, Caps Lock is `caps:none` and bound by keycode as the NORMAL leader.
`SUPER` is the WM modifier throughout and is never used by Emacs, so no key is contested.

## 1. Structure

The WM keymap behaves like meow with which-key. There are two ways to reach every command, and
both are generated from the same attrset in `home/hyprland.nix`:

- **Chords, from anywhere:** flat `SUPER` chords for the hot path, plus `SUPER` + a letter for
  each prefix map. These work in apps and in NORMAL alike.
- **NORMAL state, like meow normal:** Caps Lock (or `s-ESC`) enters a sticky `normal` submap.
  The bar always shows the mode (`I` or `N`), and NORMAL lights the shell frame and the background of Emacs and kitty, and thickens
  window borders. Caps Lock on a focused Emacs goes to meow's NORMAL state,
  and from there to the desktop's. Going fullscreen leaves NORMAL, and
  Caps `F` toggles it back. Inside it, every plain
  `SUPER`/`SUPER SHIFT` chord also works with `SUPER` dropped (`h`, `H`, `1`, `q` ...), the
  prefix maps open on their bare letter (`w g m .`), and `SPC` opens the **keypad**: a leader
  holding the other prefix maps, a few keypad-only bindings (`SPC SPC` launcher, `SPC /` reference)
  and Emacs chords, where `w` and `m` mean `C-w` and `M-`.
  `i` or `ESC` goes back to the apps; Caps Lock inside a prefix map returns to NORMAL. Unbound keys are swallowed, as in meow; mouse
  input passes through, and `BKSP` steps out of a prefix map.

Hyprland `submap`s are the prefix maps, the direct analogue of `C-x` in Emacs. A prefix map runs
one command and exits, back to wherever it was entered from (the apps or NORMAL), unless it is
`sticky` (NORMAL and SELECT). Global binds are inactive inside a submap, so the
generator copies the global chords into `normal` and emits every prefix map twice: `NAME` for
the chord route and `normal:NAME` for the NORMAL route.

A binding marked `insert` hands the keyboard to an application (launcher, eshell, consult, ace,
project prompts). From NORMAL it returns to the apps after running, the way meow commands drop
into insert state; which-key marks these with ↩.

## 2. Flat hot path

| Key | Action | Owner |
|---|---|---|
| `SUPER h/j/k/l` | focus left/down/up/right, crossing the Emacs boundary | bridge |
| `SUPER H/J/K/L` | move the focused window in that direction | Hyprland |
| `SUPER 1-9` | workspace N **on this monitor** | Hyprland |
| `SUPER SHIFT 1-9` | move window to workspace N | Hyprland |
| `SUPER Tab` | last workspace | Hyprland |
| `SUPER o` | ace: jump to any visible window or Emacs split, all monitors | Hyprland |
| `SUPER SHIFT o` | ace: add or remove a labelled window from the selection | Hyprland |
| `SUPER b` | switch buffer, window or Chromium tab (one `consult-buffer`) | Emacs |
| `SUPER y` | kill-ring picker inside Emacs | Emacs |
| `SUPER [` | pop the unified mark ring (back) | Hyprland |
| `SUPER ]` | unpop the mark ring (forward) | Hyprland |
| `SUPER Return` | eshell at the focused window's cwd (`/proc/PID/cwd`) | bridge |
| `SUPER SHIFT Return` | ghostty at the focused window's cwd | bridge |
| `SUPER SPC` | application launcher | Hyprland |
| `SUPER q` | close focused window | Hyprland |
| `SUPER f` | fill the screen, again to restore | Hyprland |
| `SUPER SHIFT f` | toggle real fullscreen (`F` in NORMAL) | Hyprland |

`SUPER h/j/k/l` deliberately does **not** push the mark ring. See §6.

### Kill ring

Text is cut, copied and pasted with Emacs's keys in every app, and `C-c` and `C-v` do nothing there.

| Key | NORMAL | Action |
|---|---|---|
| `C-w` | `SPC w` | `kill-region`: cut the selected text |
| `M-w` | `SPC m w` | `kill-ring-save`: copy the selected text |
| `C-y` | `SPC y` | `yank`: paste the latest kill |
| `M-y` | `SPC m y` | `yank-pop`: replace the yank with the next older kill |

The system clipboard comes first: every kill, in Emacs too, goes to it and every yank takes what it
holds. When the app that owns it closes, `wm-kill-ring.service` puts the text back.

Its history is one ring, Emacs's own. The service puts text copied in other apps on it, except
text a password manager marks as sensitive, and `M-y` rotates it. `C-w`, `M-w` and `C-y` do not
need Emacs; `M-y` does nothing without it. `M-y` replaces the text with the app's own undo
(`C-z`) and only straight after a yank; after any other key it yanks the older kill at the cursor.

Emacs, terminals and games keep all six chords for themselves (`home/hypr/wm/kill.lua` lists them
by class), so `C-c` still interrupts a program. kitty copies with `M-w`; the NORMAL keys work there
too, except `SPC w` and `SPC m y`, which reach the shell as `C-w` and `M-y`.

### NORMAL-only editing

NORMAL edits the scrolling strip like meow edits text. Commands act on the **selection** when
there is one and on the focused window otherwise; focus and selection are separate and may
overlap. Selected windows get a dotted outline from the shell overlay, drawn in the focus colour
when the window is also focused.

| Key | Action |
|---|---|
| `s` | cut: evict the targets and remember their shape for paste |
| `p` | paste below the focused window, keeping the cut shape |
| `r` | replace: paste over the focused window, evicting it |
| `q` | evict to the nearer strip edge |
| `x` / `X` | select the row / the column |
| `Tab` | add or remove the focused window from the selection |
| `S-Tab` | SELECT state: hjkl move within the selection, `ESC` clears it |
| `o` / `O` | ace jump / ace select, labelling each Emacs split separately; `o` again or `ESC` cancels |
| `t` / `T` | rotate the targets clockwise / anticlockwise |
| `H/J/K/L` | move the targets, keeping their shape up to the strip edges; `H`/`L` evict a window into its own column at the width of the one it left, and a lone window joins the next column |
| `u` | undo, reopening closed apps in their slot; undos are recorded too, so after any other command `u` redoes them |
| `z` | scroll the focused column to the left edge without changing the layout |
| `C-h` / `C-l` | scroll the view a tenth of the screen left / right, free of columns; `z` snaps back |
| `-` / `=` | narrower / wider column (`=` continues past full width) |
| `S--` / `S-=` | shorter / taller row |
| `C--` / `C-=` | finer column steps; `C-S--` / `C-S-=` for rows |
| `` ` `` | last workspace |
| `[` / `]` | pop / unpop the mark ring |
| `.` | project map |
| `SPC x c` | close the targets |

A focused floating window takes the same keys: `H/J/K/L` move it by a twentieth of the work area up
to its edges, `-` / `=` and `S--` / `S-=` resize it about its centre with the same steps, `f` fills
and restores it, `u` undoes.

In NORMAL, dragging any window with the left button moves it and with the right button resizes it
from the nearest corner; `SUPER` does the same from the apps. A tiled window dropped near the side
of another becomes its own column there, and dropped on the middle joins that column. A press that
does not move is still a click for the app, sent on release.

The mouse wheel moves focus like hjkl in NORMAL, horizontally too, and an app's minimise
button cuts its window. In the window map, `r`, `c` and `f` fill the row, column or screen and
toggle back to the previous size. A lone column opens at half width and resizes like any other;
a lone window fills its column, so row resizing needs a second window in it.

The dashboard's keybinds page lists every binding once, under its group. Boxed keys are NORMAL
keys with no prefix; the rest show their full chord.
)
## 3. Submaps

Entered with a `SUPER` chord, exited with `Escape` or any unbound key.

### `SUPER w` — window and column

| Key | Action |
|---|---|
| `h` / `l` | move this window left/right: a new column first, then into the next one |
| `j` / `k` | move this window within its column stack |
| `s` | stack a new window into this column |
| `w` | cycle column width through presets (0.333, 0.5, 0.667, 1.0) |
| `+` / `-` | free-form column resize |
| `f` | fit visible columns to the screen |
| `d` | close window |
| `t` | toggle floating |

### `SUPER s` — session and system

| Key | Action |
|---|---|
| `l` | lock |
| `s` | suspend |
| `r` | restart the Emacs daemon |
| `R` | reload Hyprland config |
| `q` | log out |

### `SUPER p` — project

| Key | Action |
|---|---|
| `p` | switch project (workspace adopts its direnv environment) |
| `e` | eshell in project root |
| `d` | dired in project root |
| `g` | magit status for project |

### `SUPER g` — grab and share

| Key | Action |
|---|---|
| `r` | screenshot region |
| `w` | screenshot window |
| `o` | screenshot output |
| `s` | toggle share-safe mode (see [theme.md](theme.md) §7) |

### `SUPER m` — monitor and workspace surgery

| Key | Action |
|---|---|
| `j` | join this workspace with the adjacent monitor's into one strip |
| `s` | split a joined strip apart again, restoring home workspaces in order |
| `h` / `l` | move focus to the monitor left/right |
| `H` / `L` | move this window to the monitor left/right |

## 4. Discoverability

Learning two keymaps at once is the main usability risk, so feedback is a requirement rather
than polish.

- **Emacs:** `which-key-mode`, which is **built into Emacs 30+** — the config runs 30.2, so no
  new package is needed. Rendered as a child frame (tier 2) to match the WM panel visually.
  `meow-cheatsheet` already exists on `SPC ?`.
- **Hyprland:** entering the keypad or a prefix map raises a which-key panel drawn inside the
  **Caelestia** shell (`quickshell/caelestia/modules/whichkey/`), on the overlay layer with no
  keyboard focus, in Caelestia's colours and fonts. It shows a breadcrumb (`NORMAL` `SPC`
  `w`), `+prefix` entries, and ↩ on `insert` bindings.
- **Bar indicator:** an `N` pill under the bar's logo while in NORMAL or anything entered from it,
  so it is impossible to be in a mode without knowing.
- **Reference:** the dashboard's Keybinds tab (`s-/`, or `SPC /` in NORMAL) lists everything in
  Emacs key notation.

All three are **built**. The panel appears after a ~400 ms idle delay, so a fast chord never
flashes it, matching `which-key-idle-delay`; once visible it follows deeper prefixes without
waiting again. Caelestia learns the active submap from Hyprland's `submap` event (`WmState`
singleton) rather than the bindings pushing to it, so the keymap generator stays ignorant of the
UI and the two cannot desynchronise. Rows come from the `modes` in the generated
`~/.config/wm/help.json`, watched for changes.
- **Generated from the same attrset as the bindings**, so a panel can never describe a keymap
  that no longer exists.

```
SUPER+w  ->  +--------------------------+
             |  window                  |
             |  h / l   move in strip   |
             |  j / k   move in stack   |
             |  s stack     d close     |
             |  w cycle width           |
             |  ESC / any other: exit   |
             +--------------------------+
```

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
| `SUPER o` ace jump | `SUPER h/j/k/l` directional movement |
| `SUPER 1-9` workspace switch | `SUPER w` submap window moves |
| `SUPER b` buffer/tab switch | mouse click focus |
| `SUPER p p` project switch | |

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
