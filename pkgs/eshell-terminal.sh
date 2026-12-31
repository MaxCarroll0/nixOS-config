if [ "${1:-}" = -e ]; then
  shift
fi

if timeout 5 "$EMACS_PACKAGE/bin/emacsclient" --alternate-editor=false --eval -- '(my/eshell-terminal)' "$PWD" "$@" >/dev/null; then
  exit 0
fi
exec kitty "$@"
