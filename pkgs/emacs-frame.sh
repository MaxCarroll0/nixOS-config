frame=(--create-frame)
if [ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; then
  frame=(--tty)
fi

files=()
for arg in "$@"; do
  case $arg in
  -nw | --no-window-system) frame=(--tty) ;;
  -*) exec "$EMACS_PACKAGE/bin/emacs" "$@" ;;
  *) files+=("$arg") ;;
  esac
done

systemctl --user start emacs.service
exec "$EMACS_PACKAGE/bin/emacsclient" "${frame[@]}" "${files[@]}"
