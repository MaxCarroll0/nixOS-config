# interview reopen hook: go to the interview workspace and bring back the interviewer and Emacs on the session files.
if [ "$(interview status --json | jq -r .phase)" = idle ]; then
  notify-send --app-name=interview "No interview running" "Start one from the practice panel in the bar."
  exit 0
fi
hyprctl eval 'wm.interview_enter()' >/dev/null
if ! hyprctl clients -j | jq -e 'any(.[]; .class == "interview-claude")' >/dev/null &&
  ! systemctl --user is-active -q interview-claude.service; then
  systemd-run --user --collect --quiet --unit=interview-claude \
    --working-directory="$INTERVIEW_REPO" \
    kitty --class interview-claude --title interviewer \
      env OTEL_RESOURCE_ATTRIBUTES="usage.category=interview/tutor,usage.activity=practice" claude "/interview"
fi
interview-emacs-frame || true
