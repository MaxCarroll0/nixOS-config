# liana-notes: search my Liana notes and add to them, through the running Emacs.
usage() {
  cat >&2 <<'TEXT'
usage: liana-notes words TEXT       notes containing TEXT
       liana-notes meaning TEXT     notes about something close to TEXT
       liana-notes links ID         notes linked to or from ID
       liana-notes add [--from SOURCE] fleeting|task TITLE [- < BODY]
       liana-notes plan PERIOD           my plan for week, month, year, five-year, 2027-W01, 2027-01 or 2027, and what bears on it
       liana-notes plan PERIOD - < LINES change it: + [DAY: ]TITLE, * [DAY: ]NEW TASK [| PROJECT], # NEW PROJECT [| GOAL], - TITLE, = THEME WEIGHT, > REMARK
       liana-notes edit ID OLD < NEW     put NEW in place of OLD in a note, or at its end if OLD is ""
       liana-notes suggestions [DAYS]    what sessions suggested, and what I took of it
Notes are listed as ID, class, title and file, separated by tabs.
TEXT
  exit 2
}

log=${XDG_STATE_HOME:-$HOME/.local/state}/liana/suggestions.jsonl

remember() {
  mkdir -p "${log%/*}"
  jq -c --arg session "$1" --arg directory "${2/#$HOME/\~}" \
    '{time: (now | floor), session: $session, directory: $directory} + .' >>"$log"
}

taken() {
  [ -n "${CLAUDE_CODE_SESSION_ID:-}" ] || return 0
  jq -Rn --arg kind "$1" 'input | split("\t") | {taken: {do: $kind, id: .[0], class: .[1], title: .[2]}}' |
    remember "$CLAUDE_CODE_SESSION_ID" "$PWD"
}

save() {
  local line
  line=$(ask)
  printf '%s\n' "$line"
  taken "$1" <<<"$line" || true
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
  jq -cn --arg id "$2" --arg old "$3" --arg new "$(cat)" '{do: "edit", id: $id, old: $old, new: $new}' | save edit
  ;;
plan)
  shift
  case "$*" in
  "week "[0-9]* | "month "[0-9]* | "year "[0-9]* | "five-year "[0-9]*) shift ;;
  esac
  case $#${2:-} in
  1) changes= ;;
  2-) changes=$(cat) ;;
  *) usage ;;
  esac
  jq -cn --arg period "$1" --arg changes "$changes" '{do: "plan", period: $period, changes: $changes}' | ask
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
    '{do: "add", class: $class, title: $title, body: $body, from: $from, directory: $directory}' | save add
  ;;
offered)
  input=$(cat)
  offered=$(jq -c '(.last_assistant_message // "") | split("\n")
    | (map(test("^[#* ]*Suggested notes[*: ]*$")) | rindex(true)) as $start
    | if $start == null then [] else .[$start + 1:] | map(select(test("^[-*] ")) | .[2:]) end' <<<"$input")
  [ "$offered" = "[]" ] ||
    jq -n --argjson offered "$offered" '{offered: $offered}' |
    remember "$(jq -r .session_id <<<"$input")" "$(jq -r .cwd <<<"$input")"
  ;;
suggestions)
  [ -e "$log" ] || exit 0
  jq -rs --argjson days "${2:-30}" 'map(select(.time > now - $days * 86400)) | group_by(.session) | sort_by(.[0].time)[]
    | "\(.[0].time | strflocaltime("%Y-%m-%d")) \(.[0].directory)",
      (map(.offered // empty | .[]) | reduce .[] as $line ([]; if index($line) then . else . + [$line] end) | .[] | "  suggested: \(.)"),
      (map(.taken // empty) | if . == [] then "  took nothing" else .[] | "  took: \(.do) \(.class) \(.title) [\(.id)]" end)' "$log"
  ;;
*) usage ;;
esac
