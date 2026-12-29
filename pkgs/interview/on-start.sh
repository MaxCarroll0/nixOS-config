# interview start hook: enter the interview workspace, start a fresh interviewer and open the new session's files in Emacs.
hyprctl eval 'wm.interview_enter()' >/dev/null
hyprctl clients -j | jq -r '.[] | select(.class == "interview-claude") | .pid' | xargs -r kill || true
systemctl --user stop interview-claude.service 2>/dev/null || true
systemd-run --user --collect --quiet --unit=interview-claude \
  --working-directory="$INTERVIEW_REPO" \
  kitty --class interview-claude --title interviewer \
  env OTEL_RESOURCE_ATTRIBUTES="usage.category=interview/tutor,usage.activity=practice" claude "/interview"
interview-emacs-frame "$@" || true
