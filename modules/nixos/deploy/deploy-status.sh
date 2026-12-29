flake="${REBUILD_FLAKE:-$REBUILD_DEFAULT_FLAKE}"
self="$REBUILD_HOST"
read -ra nodes <<<"$REBUILD_NODES"

usage() {
  cat <<'EOF'
usage: deploy-status [--no-fetch] [NODE ...]

One line per host for its system and one for its home: the revision it runs, how it relates to main, and any uncommitted
snapshot it was deployed from. Sleeping hosts are reported, never woken.
EOF
}

fetch=1
while [ $# -gt 0 ]; do
  case "$1" in
    --no-fetch) fetch=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] && nodes=("$@")

if [ "$fetch" = 1 ]; then
  timeout 15 git -C "$flake" fetch -q origin 'main' '+refs/deploys/*:refs/remotes/deploys/*' '+refs/snapshots/*:refs/snapshots/*' 2>/dev/null || true
fi
main=$(git -C "$flake" rev-parse -q --verify origin/main 2>/dev/null || git -C "$flake" rev-parse main)

online() {
  [ "$1" = "$self" ] && return 0
  tailscale status --json 2>/dev/null \
    | jq -e --arg h "$1" '.Peer[] | select(.HostName == $h) | .Online' >/dev/null 2>&1
}

runningRevisions() {
  local query="nixos-version --configuration-revision; cat ~/.local/state/nix/profiles/home-manager/configuration-revision || echo unrecorded"
  if [ "$1" = "$self" ]; then
    bash -c "$query" 2>/dev/null
  else
    timeout 10 ssh -o BatchMode=yes -o ConnectTimeout=5 "$1" "$query" 2>/dev/null
  fi
}

describe() {
  local rev=$1 subject
  if ! git -C "$flake" cat-file -e "$rev^{commit}" 2>/dev/null; then
    echo "unknown commit ${rev:0:7}: not in this clone"
    return
  fi
  subject=$(git -C "$flake" log -1 --format=%s "$rev")
  if git -C "$flake" merge-base --is-ancestor "$rev" "$main"; then
    local behind
    behind=$(git -C "$flake" rev-list --count "$rev..$main")
    if [ "$behind" = 0 ]; then echo "main (${rev:0:7})"; else echo "main~$behind (${rev:0:7})"; fi
    return
  fi
  case "$subject" in
    upgrade:*)
      echo "UPGRADE ${rev:0:7} ${subject#upgrade: } on $(describe "$(git -C "$flake" rev-parse "$rev^")")" ;;
    snapshot:*)
      local files
      files=$(git -C "$flake" diff --name-only "$main...$rev" | paste -sd, | cut -c1-80)
      echo "SNAPSHOT ${rev:0:7} ${subject#snapshot: }: differs from main in $files" ;;
    *)
      echo "UNLANDED ${rev:0:7} \"$subject\": not an ancestor of main" ;;
  esac
}

printRevision() {
  case "$2" in
    "") printf '%-12s %s\n' "$1" "unreachable" ;;
    unrecorded) printf '%-12s %s\n' "$1" "revision not recorded (deployed before homes carried one)" ;;
    *-dirty) printf '%-12s %s\n' "$1" "DIRTY build of $(describe "${2%-dirty}"); diff unknown (deployed before snapshots)" ;;
    *) printf '%-12s %s\n' "$1" "$(describe "$2")" ;;
  esac
}

printf '%-12s %s\n' host running
for node in "${nodes[@]}"; do
  if ! online "$node"; then
    printf '%-12s %s\n' "$node" "offline or asleep (not woken)"
    continue
  fi
  { read -r system; read -r home; } < <(runningRevisions "$node") || true
  printRevision "$node" "${system:-}"
  [ -z "${system:-}" ] || printRevision "  home" "${home:-unrecorded}"
done

echo
dirty=$(git -C "$flake" status --porcelain --untracked-files=normal -- . ':!CLAUDE.md' ':!AGENTS.md' | wc -l)
ahead=$(git -C "$flake" rev-list --count "$main..HEAD" 2>/dev/null || echo 0)
behind=$(git -C "$flake" rev-list --count "HEAD..$main" 2>/dev/null || echo 0)
echo "this clone: HEAD $(git -C "$flake" rev-parse --short HEAD), $ahead ahead / $behind behind origin/main, $dirty uncommitted paths"
flakeSyncState=/var/lib/flake-sync
if [ -s "$flakeSyncState/lag" ]; then echo "flake-sync: $(cat "$flakeSyncState/lag")"; fi
held=$(jq -r 'keys | join(", ")' "$flakeSyncState/held.json" 2>/dev/null || true)
if [ -n "$held" ]; then echo "held back on $self: $held"; fi
upgradeHeld=$(paste -sd' ' /var/lib/nixos-upgrade/held 2>/dev/null || true)
if [ -n "${upgradeHeld// /}" ]; then echo "auto-upgrade holds back on $self: $upgradeHeld"; fi
for ref in $(git -C "$flake" for-each-ref --format='%(refname:short)' refs/deploys/ 2>/dev/null); do
  r=$(git -C "$flake" rev-parse "$ref")
  [[ "$ref" == *.pending ]] && continue
  git -C "$flake" merge-base --is-ancestor "$r" "$main" && continue
  echo "  $ref: ${r:0:7} $(git -C "$flake" log -1 --format=%s "$r") [$(git -C "$flake" log -1 --format=%cr "$r")]"
done
if [ "$fetch" = 1 ]; then
  timeout 15 git -C "$flake" ls-remote origin 'refs/deploying/*' 2>/dev/null | while read -r claim ref; do
    git -C "$flake" fetch -q origin "+$ref:refs/remotes/deploying/${ref#refs/deploying/}" 2>/dev/null || continue
    echo "  in progress: $(git -C "$flake" log -1 --format='%s [%cr]' "$claim")"
  done
fi
sessions=$(git -C "$flake" for-each-ref --format='%(refname)' refs/sessions/ 2>/dev/null | cut -d/ -f3 | sort -u)
for s in $sessions; do
  open=$(land --status "$s" 2>/dev/null || true)
  [ -n "$open" ] || continue
  echo "  session ${s:0:8}:"
  printf '    %s\n' "${open//$'\n'/$'\n'    }"
done
