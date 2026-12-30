# liana-notes: search my Liana notes and add to them, through the running Emacs.
usage() {
  cat >&2 <<'TEXT'
usage: liana-notes words TEXT       notes containing TEXT
       liana-notes meaning TEXT     notes about something close to TEXT
       liana-notes links ID         notes linked to or from ID
       liana-notes add [--from SOURCE] fleeting|task TITLE [- < BODY]
       liana-notes edit ID OLD < NEW     put NEW in place of OLD in a note, or at its end if OLD is ""
Notes are listed as ID, class, title and file, separated by tabs.
TEXT
  exit 2
}

ask() {
  if ! answer=$(timeout 30 emacsclient --eval "(liana-agent-act \"$(base64 -w0)\")" 2>&1); then
    echo "liana-notes: ${answer#\*ERROR\*: }" >&2
    exit 1
  fi
  tr -d '"' <<<"$answer" | base64 -d
  echo
}

case ${1:-} in
words | meaning | links)
  [ $# -eq 2 ] || usage
  jq -cn --arg kind "$1" --arg text "$2" '{do: $kind, text: $text}' | ask
  ;;
edit)
  [ $# -eq 3 ] || usage
  jq -cn --arg id "$2" --arg old "$3" --arg new "$(cat)" '{do: "edit", id: $id, old: $old, new: $new}' | ask
  ;;
add)
  shift
  from=
  if [ "${1:-}" = --from ]; then
    [ $# -ge 2 ] || usage
    from=$2
    shift 2
  fi
  body=
  case $#${3:-} in
  2) ;;
  3-) body=$(cat) ;;
  *) usage ;;
  esac
  jq -cn --arg class "$1" --arg title "$2" --arg body "$body" --arg from "$from" \
    --arg directory "${PWD/#$HOME/\~}" \
    '{do: "add", class: $class, title: $title, body: $body, from: $from, directory: $directory}' | ask
  ;;
*) usage ;;
esac
