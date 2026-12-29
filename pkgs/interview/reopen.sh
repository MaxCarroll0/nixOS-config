# interview reopen hook: bring back the tutor while paused, otherwise the interviewer and Emacs on the session files.
phase=$(interview status --json | jq -r .phase)
if [ "$phase" = paused ]; then
  exec interview-on-tutor
fi
if [ "$phase" != idle ]; then
  if hyprctl clients -j | jq -e 'any(.[]; .class == "interview-claude")' >/dev/null; then
    hyprctl dispatch 'hl.dsp.focus({ window = "class:^(interview-claude)$" })' >/dev/null
  elif ! systemctl --user is-active -q interview-claude.service; then
    systemd-run --user --collect --quiet --unit=interview-claude \
      --working-directory="$INTERVIEW_REPO" \
      kitty --class interview-claude --title interviewer claude "/interview"
  fi
fi
interview-emacs-frame --reuse || true
