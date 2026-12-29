# interview Emacs close: delete a session's frame and buffers on the main daemon.
dir=${1:?session directory}
elisp() { printf '"%s"' "$(printf %s "$1" | sed 's/[\\"]/\\&/g')"; }
timeout 10 emacsclient --eval "(progn (load $(elisp "$INTERVIEW_EL") nil t) (interview-close-session $(elisp "$dir")))" >/dev/null 2>&1 || true
