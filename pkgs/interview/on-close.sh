# interview close hook: close the finished interview's interviewer window and its Emacs frame and buffers.
dir=${1:?session directory}
sleep 3
interview-emacs-close "$dir"
systemctl --user stop interview-claude.service 2>/dev/null || true
hyprctl clients -j | jq -r '.[] | select(.class == "interview-claude") | .pid' | xargs -r kill || true
