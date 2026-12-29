# liana-window: open a Liana note window or a brainstorm with Claude, telling Emacs which window it was opened over.
usage() {
  echo "usage: liana-window note|scratch|chat [--resume SESSION [--beside BUFFER] | --skill SKILL]|focus BUFFER" >&2
  exit 2
}

notes=$HOME/org/roam
kind=${1:-}
window=$(hyprctl -j activewindow 2>/dev/null |
  jq -c '{class: (.class // ""), title: (.title // ""), workspace: (.workspace.name // "")}' |
  base64 -w0) || window=

elisp() { timeout "$1" emacsclient --eval "$2" 2>&1; }

need_emacs() {
  elisp 3 "(featurep 'liana)" | grep -qx t && return
  notify-send --expire-time=8000 "Liana" "Waiting for Emacs. The note window opens in a moment."
  systemctl --user start emacs.service || true
  for _ in $(seq 20); do
    elisp 3 "(featurep 'liana)" | grep -qx t && return
    sleep 0.5
  done
  notify-send --urgency=critical "Liana" "Emacs is not answering, so the note window did not open."
  exit 1
}

open_note() {
  need_emacs
  if ! answer=$(elisp 10 "(liana-open-window \"$1\" \"$window\")"); then
    notify-send --urgency=critical "Liana" "The note window did not open: $answer"
    exit 1
  fi
}

chat() {
  title=brainstorm
  class=liana-chat
  if [ "${1:-}" = --resume ]; then
    if [ $# -eq 4 ] && [ "$3" = --beside ]; then
      class=liana-chat-beside
      focus "$4" || true
    else
      [ $# -eq 2 ] || usage
    fi
    set -- --resume "$2"
  elif [ "${1:-}" = --skill ]; then
    [ $# -eq 2 ] || usage
    title=$2
    set -- "/$2"
  else
    [ $# -eq 0 ] || usage
    prompt=$(elisp 3 "(liana-chat-prompt \"$window\")" | tr -d '"' | base64 -d 2>/dev/null) || prompt=
    if [ -n "$prompt" ]; then
      set -- --append-system-prompt "$prompt"
    fi
  fi
  exec uwsm app -- kitty --class "$class" --title "$title" --directory "$notes" \
    env OTEL_RESOURCE_ATTRIBUTES="usage.category=liana/chat,usage.activity=research" claude "$@"
}

focus() {
  for _ in $(seq 20); do
    address=$(hyprctl -j clients | jq -r --arg buffer "$1" \
      '[.[] | select(.class == "emacs" and (.title | startswith($buffer)))] | min_by(.focusHistoryID).address // empty')
    if [ -n "$address" ]; then
      hyprctl dispatch "hl.dsp.focus({ window = \"address:$address\" })" >/dev/null
      return
    fi
    sleep 0.1
  done
  return 1
}

case $kind in
focus)
  [ $# -eq 2 ] || usage
  focus "$2"
  ;;
note) open_note fleeting ;;
scratch) open_note scratch ;;
chat)
  shift
  chat "$@"
  ;;
*) usage ;;
esac
