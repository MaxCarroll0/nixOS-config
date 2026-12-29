host="$REBUILD_HOST"
flake="${REBUILD_FLAKE:-$REBUILD_DEFAULT_FLAKE}"
stateDir="${XDG_STATE_HOME:-$HOME/.local/state}/rebuild"
opts=()
rebuildStarted=$SECONDS
rebuildKind=rebuild
rebuildTarget="$host"
rebuildAction=switch

logRebuildCompletion() {
  rebuildExit=$?
  trap - EXIT
  release_deploy
  if [ "$rebuildExit" -eq 0 ]; then
    rebuildStatus=success
  else
    rebuildStatus=failed
  fi
  logger -t nix-observer-summary -- "{\"event\":\"nix_rebuild\",\"status\":\"$rebuildStatus\",\"exit_code\":$rebuildExit,\"duration_seconds\":$((SECONDS - rebuildStarted)),\"host\":\"$host\",\"project\":\"nix\",\"kind\":\"$rebuildKind\",\"target\":\"$rebuildTarget\",\"action\":\"$rebuildAction\",\"alert_eligible\":true}"
  echo "EXIT=$rebuildExit"
  exit "$rebuildExit"
}
trap logRebuildCompletion EXIT

usage() {
  cat <<'EOF'
usage: rebuild [--local|--mixed] [--host NODE] [--profile system|home]
               [--note TEXT] [--supersede] [--log PATH] [--only PATH]... [--base REV]
               [ACTION] [nixos-rebuild args]

--local builds everything here, on this host or for --host. Without it, a build that needs a
remote builder wakes one, and stops with EXIT=69 naming what waits when none answers.

ACTION defaults to switch. Local: switch boot test dry-activate build dry-build repl home.
Remote (--host): switch boot test dry-activate. --profile home switches this host's home too.
A home deploy follows the same rules as a system one: claimed, checked against what runs, published,
verified and recorded, as refs/deploys/NODE-home.

Without --only, rebuild builds HEAD exactly, or origin/main when this clone is behind it, or
--base REV; it refuses a commit that lacks anything landed on origin/main. Uncommitted work is
listed and left out.
With --only, it builds the revision the target's system or home profile runs (or --base REV, or
the same commit as without --only when that revision is unknown) plus the uncommitted changes
under each PATH, as a snapshot commit pushed to origin as refs/snapshots/NODE/REV before
activation, so every revision a host runs is fetchable everywhere. --note labels that snapshot.
--supersede deploys over a revision deployed from another machine.
EOF
}

target=""
profile=""
note=""
supersede=0
logPath=""
onlyPaths=()
baseArg=""
while true; do
  case "${1:-}" in
    --local) opts+=(--option builders ""); shift ;;
    --mixed) opts+=(--option builders "@/etc/nix/machines"); shift ;;
    --host) target="${2:?--host needs a node name}"; shift 2 ;;
    --profile) profile="${2:?--profile needs system or home}"; shift 2 ;;
    --note) note="${2:?--note needs text}"; shift 2 ;;
    --supersede) supersede=1; shift ;;
    --only) onlyPaths+=("${2:?--only needs a path}"); shift 2 ;;
    --base) baseArg="${2:?--base needs a revision}"; shift 2 ;;
    --log) logPath="${2:?--log needs a path}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) break ;;
  esac
done

action="${1:-switch}"
[ $# -gt 0 ] && shift
if [ -z "$target" ] && [ "$profile" = home ]; then
  [ "$action" = switch ] || [ "$action" = home ] || { echo "error: --profile home only switches on this host" >&2; exit 2; }
  action=home
fi
extraArgs=("$@")

export NIX_OBSERVER_KIND=rebuild
export NIX_OBSERVER_TARGET="${target:-$host}"
rebuildTarget="$NIX_OBSERVER_TARGET"
rebuildAction="$action"

mkdir -p "$stateDir"
if [ ! -t 1 ]; then
  export NIX_OBSERVER_PLAIN="${NIX_OBSERVER_PLAIN:-1}"
  [ -n "$logPath" ] || logPath="$stateDir/$rebuildTarget-$(date +%s).log"
fi
if [ -n "$logPath" ]; then
  echo "log: $logPath"
  exec > >(tee -a "$logPath") 2>&1
fi

activating() {
  case "$action" in switch|boot|test) return 0 ;; *) return 1 ;; esac
}

homeProfile() { [ "$profile" = home ] || [ "$action" = home ]; }

if homeProfile; then
  profiles=(home)
elif [ -n "$target" ] && [ -z "$profile" ]; then
  profiles=(system home)
else
  profiles=(system)
fi

deployName() {
  if [ "$1" = home ]; then echo "$rebuildTarget-home"; else echo "$rebuildTarget"; fi
}

homeRevision() {
  local file=.local/state/nix/profiles/home-manager/configuration-revision running
  if [ -z "$target" ]; then
    running=$(cat "$HOME/$file" 2>/dev/null || true)
  else
    running=$(timeout 20 ssh -o BatchMode=yes "$target" cat "$file" 2>/dev/null || true)
  fi
  [ "$running" = unknown ] || echo "$running"
}

activeRevision() {
  if [ "$1" = home ]; then
    homeRevision
  elif [ -z "$target" ]; then
    nixos-version --configuration-revision 2>/dev/null || true
  else
    onTarget 30 nixos-version --configuration-revision 2>/dev/null || true
  fi
}

runningRevision() {
  local running
  if homeProfile; then
    running=$(homeRevision)
    running=${running%-dirty}
    if [ -n "$running" ] && ! git -C "$flake" cat-file -e "$running^{commit}" 2>/dev/null; then
      git -C "$flake" fetch -q origin "+refs/snapshots/$rebuildTarget/*:refs/snapshots/$rebuildTarget/*" 2>/dev/null || true
      if ! git -C "$flake" cat-file -e "$running^{commit}" 2>/dev/null; then
        [ "$supersede" = 1 ] && return 0
        echo "error: the home profile on $rebuildTarget runs $running, which neither this clone nor origin has; pass --supersede to deploy over it blind" >&2
        return 3
      fi
    fi
  elif [ -z "$target" ]; then
    running=$(nixos-version --configuration-revision 2>/dev/null || true)
  else
    git -C "$flake" fetch -q origin "+refs/deploys/$rebuildTarget:refs/remotes/deploys/$rebuildTarget" "+refs/snapshots/$rebuildTarget/*:refs/snapshots/$rebuildTarget/*" 2>/dev/null || true
    running=$(git -C "$flake" rev-parse -q --verify "refs/remotes/deploys/$rebuildTarget" 2>/dev/null \
      || git -C "$flake" rev-parse -q --verify "refs/deploys/$rebuildTarget" 2>/dev/null || true)
  fi
  running=${running%-dirty}
  [ -n "$running" ] && git -C "$flake" cat-file -e "$running^{commit}" 2>/dev/null && echo "$running"
}

snapshotRevision() {
  local index tree subject
  index=$(mktemp)
  trap 'rm -f "$index"' RETURN
  if ! overlayOnto "$base" "$index" "${onlyPaths[@]}"; then
    echo "error: the changes under ${onlyPaths[*]} do not apply onto ${base:0:7}; pass --base HEAD to build on HEAD instead" >&2
    return 1
  fi
  tree=$(GIT_INDEX_FILE=$index git -C "$flake" write-tree)
  if [ "$tree" = "$(git -C "$flake" rev-parse "$base^{tree}")" ]; then
    echo "$base"
    return
  fi
  subject="snapshot: $rebuildTarget $action${note:+ ($note)}"
  GIT_INDEX_FILE=$index git -C "$flake" commit-tree "$tree" -p "$base" -m "$subject" \
    -m "$(GIT_INDEX_FILE=$index git -C "$flake" diff --cached --stat "$base")"
}

dirtyPaths() {
  git -C "$flake" status --porcelain=v1 -uall --no-renames "$@" | cut -c4-
}

for spec in '+refs/deploys/*:refs/remotes/deploys/*' '+refs/snapshots/*:refs/snapshots/*'; do
  git -C "$flake" config --get-all remote.origin.fetch | grep -qxF -- "$spec" \
    || git -C "$flake" config --add remote.origin.fetch "$spec"
done

headRev=$(git -C "$flake" rev-parse HEAD)
final=$headRev
running=$(runningRevision) || { [ $? -ne 3 ] || exit 3; }
if [ "${#onlyPaths[@]}" -eq 0 ] || [ -z "$running$baseArg" ]; then
  timeout 15 git -C "$flake" fetch -q origin main 2>/dev/null || true
  mainRev=$(git -C "$flake" rev-parse -q --verify origin/main 2>/dev/null || true)
  if [ -n "$baseArg" ]; then
    final=$(git -C "$flake" rev-parse --verify "$baseArg^{commit}") || exit 2
  elif [ -n "$mainRev" ] && [ "$mainRev" != "$headRev" ] && git -C "$flake" merge-base --is-ancestor "$headRev" "$mainRev"; then
    echo "note: HEAD ${headRev:0:7} is behind origin/main, which has landed commits this clone has not pulled; building origin/main"
    final=$mainRev
  fi
  if [ -n "$mainRev" ] && ! git -C "$flake" merge-base --is-ancestor "$mainRev" "$final"; then
    echo "error: ${final:0:7} lacks commits landed on origin/main ${mainRev:0:7}; deploying it would drop them" >&2
    echo "  land or rebase local commits first, or deploy origin/main with --base origin/main" >&2
    exit 2
  fi
fi
carried=()
if [ -n "$running" ] && ! git -C "$flake" merge-base --is-ancestor "$running" "$final"; then
  mapfile -t carried < <(git -C "$flake" diff --name-only "$(git -C "$flake" merge-base "$running" "$final")" "$running")
fi
if [ "${#onlyPaths[@]}" -eq 0 ]; then
  base=$final
  rev=$final
  echo "building ${final:0:7} ($(git -C "$flake" log -1 --format=%s "$final"))"
  if [ "${#carried[@]}" -gt 0 ]; then
    echo "warning: $rebuildTarget runs ${running:0:7}, whose snapshots carry work not on ${final:0:7}; deploying it drops it:" >&2
    printf '  %s\n' "${carried[@]}" >&2
  fi
else
  if [ -n "$baseArg" ]; then
    base=$(git -C "$flake" rev-parse --verify "$baseArg^{commit}") || exit 2
  else
    base=$running
    if [ "${#carried[@]}" -gt 0 ]; then
      echo "note: ${running:0:7} carries other snapshots' work not on HEAD; this build includes it:"
      printf '  %s\n' "${carried[@]}"
    fi
    if [ -z "$base" ]; then
      echo "warning: the revision $rebuildTarget runs is unknown here; building on ${final:0:7}" >&2
      base=$final
    fi
  fi
  echo "building on ${base:0:7} ($(git -C "$flake" log -1 --format=%s "$base"))"
  rev=$(snapshotRevision) || exit 1
fi
mapfile -t included < <([ "${#onlyPaths[@]}" -gt 0 ] && dirtyPaths -- "${onlyPaths[@]}")
mapfile -t leftOut < <(dirtyPaths | grep -vxF -f <(printf '%s\n' "${included[@]}" "") || true)
if [ "${#included[@]}" -gt 0 ]; then
  echo "uncommitted work included:"
  printf '  %s\n' "${included[@]}"
fi
if [ "${#leftOut[@]}" -gt 0 ]; then
  echo "uncommitted work left out (add it with --only PATH):"
  printf '  %s\n' "${leftOut[@]}"
fi
deployRef="refs/deploys/$(deployName "${profiles[0]}")"
if [ "$rev" != "$base" ]; then
  echo "snapshot ${rev:0:7} on ${base:0:7}:"
  git -C "$flake" diff --stat "$base" "$rev" | sed 's/^/  /'
fi
if [ "$rev" = "$headRev" ]; then
  source="git+file://$flake?rev=$rev"
else
  snapshotRef="$deployRef.pending"
  git -C "$flake" update-ref "$snapshotRef" "$rev"
  source="git+file://$flake?ref=$snapshotRef&rev=$rev"
fi

srcPath=$(nix eval --impure --raw --expr "(builtins.fetchGit { url = \"$flake\"; rev = \"$rev\"; allRefs = true; }).outPath") || exit 1
pinArgs=()
pinOut=$(nix eval --raw --impure --expr "let p = import \"$srcPath/lib/pins.nix\" { root = \"$srcPath\"; host = \"$rebuildTarget\"; }; in builtins.concatStringsSep \"\\n\" p.argv") || exit 1
[ -n "$pinOut" ] && mapfile -t pinArgs <<< "$pinOut"
opts+=("${pinArgs[@]}")

publishSnapshot() {
  local mainRev
  mainRev=$(git -C "$flake" rev-parse -q --verify origin/main 2>/dev/null || true)
  [ -n "$mainRev" ] && git -C "$flake" merge-base --is-ancestor "$rev" "$mainRev" && return 0
  if ! timeout 60 git -C "$flake" push -q origin "$rev:refs/snapshots/$rebuildTarget/$rev"; then
    echo "error: could not push ${rev:0:7} to origin as refs/snapshots/$rebuildTarget/$rev" >&2
    echo "  a host must never run a commit other machines cannot fetch; fix the push and rerun" >&2
    exit 2
  fi
}

onTarget() {
  local limit=$1
  shift
  if [ "$target" = "$host" ]; then
    timeout "$limit" bash -c "$*"
  else
    timeout "$limit" ssh -o BatchMode=yes "$target" "$*"
  fi
}

recordDeployed() {
  local name ref
  name=$(deployName "$1")
  ref=refs/deploys/$name
  git -C "$flake" update-ref "$ref" "$rev"
  if [ "$rev" != "$base" ] && [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
    git -C "$flake" update-ref "refs/sessions/$CLAUDE_CODE_SESSION_ID/$name" "$rev"
  fi
  if ! git -C "$flake" push -q --force origin "$rev:$ref" 2>/dev/null; then
    echo "warning: could not push $ref to origin; other machines cannot inspect this deploy" >&2
  fi
}

verifyDeployed() {
  local item now failed wrong=0
  for item in "${profiles[@]}"; do
    now=$(activeRevision "$item")
    if [ "$now" != "$rev" ]; then
      echo "ROLLED BACK: $(deployName "$item") runs ${now:-unknown}, expected ${rev:0:7}" >&2
      wrong=1
      continue
    fi
    recordDeployed "$item"
    failed=$(failedUnits "$item")
    echo "VERIFIED: $(deployName "$item") runs ${rev:0:7}${failed:+; failed units: $failed}"
  done
  publishDeploy
  [ "$wrong" = 0 ] || exit 4
}

failedUnits() {
  local scope=()
  [ "$1" = home ] && scope=(--user)
  if [ -z "$target" ]; then
    systemctl "${scope[@]}" --failed --no-legend --plain 2>/dev/null
  else
    onTarget 30 systemctl "${scope[@]}" --failed --no-legend --plain 2>/dev/null
  fi | awk '{print $1}' | paste -sd, || true
}

checkProfiles() {
  local item
  git -C "$flake" fetch -q origin '+refs/deploys/*:refs/remotes/deploys/*' '+refs/snapshots/*:refs/snapshots/*' 2>/dev/null || true
  for item in "${profiles[@]}"; do
    check_running "$(deployName "$item")" "$(activeRevision "$item")"
  done
}

publishDeploy() {
  local branch snapshot=0
  branch=$(git -C "$flake" symbolic-ref --short -q HEAD || echo detached)
  [ "$rev" = "$base" ] || snapshot=1
  printf 'fleet_deploy_seconds{rev="%s",branch="%s",snapshot="%s",action="%s"} %s\n' \
    "$rev" "$branch" "$snapshot" "$action" "$(date +%s)" \
    | curl -fsS -m 5 --data-binary @- \
      "http://${FLEET_PUSHGATEWAY:-$(cat /etc/fleet-pushgateway 2>/dev/null || echo pi:9093)}/metrics/job/fleet_deploy/instance/$rebuildTarget" >/dev/null \
    || echo "warning: could not publish the deploy record to the pushgateway" >&2
}

buildsAllHere() {
  local previous="" word
  for word in "${opts[@]}" "$@"; do
    [ "$previous" = builders ] && [ -z "$word" ] && return 0
    previous=$word
  done
  return 1
}

stopIfBuilderNeeded() {
  local planned waiting
  buildsAllHere "${extraArgs[@]}" && return 0
  builder-answers && return 0
  echo "no builder answers: checking whether this build needs one"
  planned=$(nix build --dry-run "${opts[@]}" "$@" 2>&1) || return 0
  waiting=$(builder-waits <<< "$planned") || return 0
  [ -n "$waiting" ] || return 0
  echo "waking the builder for: $(paste -sd' ' <<< "$waiting")"
  WAKE_REASON="rebuild $action" builder-answers --wake && return 0
  {
    echo "error: this build needs a remote builder and none answers. Waiting for one:"
    printf '  %s\n' "${waiting//$'\n'/$'\n'  }"
    [ "${#onlyPaths[@]}" -gt 0 ] || echo "  deploy only your change:  rebuild${target:+ --host $target} --only PATH"
    echo "  build everything here:    rebuild --local${target:+ --host $target}${onlyPaths[*]:+ ${onlyPaths[*]/#/--only }}"
  } >&2
  exit 69
}

repo_git() { git -C "$flake" "$@"; }

dropped() {
  local lost=()
  mapfile -t lost < <(repo_git diff --name-only "$(repo_git merge-base "$2" "$rev")" "$2")
  [ "${#lost[@]}" -gt 0 ] || return 0
  echo "warning: $1 runs ${2:0:7}, whose snapshots carry work not on ${rev:0:7}; deploying it drops it:" >&2
  printf '  %s\n' "${lost[@]}" >&2
}

check_running() {
  local node=$1 running=${2%-dirty} base previous
  [ -n "$running" ] && [ "$running" != "$rev" ] || return 0
  if ! repo_git cat-file -e "$running^{commit}" 2>/dev/null; then
    [ "$supersede" = 1 ] && return 0
    echo "error: $node runs $running, which neither this clone nor origin's refs/snapshots has." >&2
    echo "  Fetch it from the clone that deployed it, or pass --supersede to deploy over it blind." >&2
    exit 3
  fi
  base=$(upgrade_base "$running")
  if [ "$base" != "$running" ] && ! repo_git diff --quiet "$running" "$rev" -- flake.lock; then
    echo "note: $node runs the auto-upgrade ${running:0:7}; ${rev:0:7} replaces its inputs with its own flake.lock" >&2
  fi
  repo_git merge-base --is-ancestor "$base" "$rev" && return 0
  previous=$(repo_git rev-parse -q --verify "refs/deploys/$node" 2>/dev/null || true)
  if [ "$running" = "$previous" ]; then
    [ "$node" = "$(deployName "${profiles[0]}")" ] || dropped "$node" "$running"
    return 0
  fi
  [ "$supersede" = 1 ] && return 0
  echo "error: $node runs ${running:0:7} ($(repo_git log -1 --format=%s "$running")), which ${rev:0:7} does not descend from." >&2
  echo "  It was deployed from elsewhere. Pass --supersede to replace it, or land it first." >&2
  exit 3
}

claim_or_exit() {
  claim_deploy "$1" "$rev" "deploying ${rev:0:7} to $1 from $host${CLAUDE_CODE_SESSION_ID:+ (claude $CLAUDE_CODE_SESSION_ID)}" "$supersede" && return 0
  echo "  Wait for it, or pass --supersede to deploy over it." >&2
  exit 75
}

if [ -n "$target" ]; then
  deployOpts=()
  case "$action" in
    switch) ;;
    boot) deployOpts+=(--boot) ;;
    test) deployOpts+=(--test) ;;
    dry-activate) deployOpts+=(--dry-activate) ;;
    home) echo "error: --host deploys the home profile alongside the system" >&2; exit 2 ;;
    *) echo "error: $action is not a deploy action" >&2; exit 2 ;;
  esac

  exec 9>>"$stateDir/$target.lock"
  if ! flock -n 9; then
    echo "error: another deploy to $target is running: $(cat "$stateDir/$target.lock" 2>/dev/null)" >&2
    exit 75
  fi
  printf 'pid %s since %s\n' $$ "$(date -Is)" > "$stateDir/$target.lock"

  if activating; then
    claim_or_exit "$target"
    checkProfiles
    publishSnapshot
  fi

  export NIX_CONFIG="accept-flake-config = true
eval-cache = false"

  # shellcheck disable=SC2194
  case " $REBUILD_WAKE_PEERS " in
    *" $target "*)
      if command -v wake-peer >/dev/null 2>&1; then
        WAKE_REASON="rebuild $action" wake-peer "$target" || echo "warning: could not wake $target" >&2
      fi ;;
  esac

  deployTarget="$source#$target"
  [ -n "$profile" ] && deployTarget="$source#$target.$profile"

  live=$(onTarget 30 'readlink -f /run/current-system ~/.local/state/nix/profiles/home-manager 2>/dev/null' 2>/dev/null || true)
  if [ -n "$live" ]; then
    echo "seeding the store with what $target runs"
    # shellcheck disable=SC2086
    nix copy --no-check-sigs --from "ssh://$target" $live || echo "warning: could not copy $target's live closure; unchanged paths may rebuild" >&2
  fi

  rootsDir="$stateDir/roots"
  mkdir -p "$rootsDir"
  profilePaths=("${profiles[@]/%/.path}")
  stopIfBuilderNeeded "${profilePaths[@]/#/$source#deploy.nodes.$target.profiles.}"
  for rootProfile in "${profiles[@]}"; do
    echo "building $target $rootProfile profile, rooted at $rootsDir/$target-$rootProfile"
    nix build --out-link "$rootsDir/$target-$rootProfile" "${opts[@]}" "$source#deploy.nodes.$target.profiles.$rootProfile.path"
  done

  deployAuthOpts=()
  if [ "${REBUILD_SSH_AGENT_SUDO:-0}" = 1 ]; then
    deployAuthOpts+=(--interactive-sudo false)
  fi

  deployBuildOpts=()
  [ "${#opts[@]}" -gt 0 ] && deployBuildOpts=(-- "${opts[@]}")

  printf -v deployCmd '%q ' nix run "$source#deploy-rs" -- \
    --skip-checks "${deployAuthOpts[@]}" "$deployTarget" "${deployOpts[@]}" "$@" "${deployBuildOpts[@]}"

  status=0
  if getent group novpn >/dev/null 2>&1; then
    /run/wrappers/bin/sg novpn -c "$deployCmd" || status=$?
  else
    bash -c "$deployCmd" || status=$?
  fi
  [ "$status" -eq 0 ] || exit "$status"

  case "$action" in
    switch|test) verifyDeployed ;;
    boot) for item in "${profiles[@]}"; do recordDeployed "$item"; done; publishDeploy; echo "STAGED: ${rev:0:7} becomes current on the next boot of $target" ;;
  esac
  if activating && [ "$rev" != "$base" ]; then
    echo "deployed snapshot ${rev:0:7} to $target; uncommitted: $(git -C "$flake" diff --shortstat "$base" "$rev")"
    echo "  commit it as one change when verified, or leave it: deploy-status reports it."
  fi
  exit 0
fi

case "$action" in
  switch|boot)
    if [ -n "${SSH_CONNECTION:-}" ]; then
      echo "error: remote session; activating here has no rollback guarantee" >&2
      echo "  from your workstation: rebuild --host $host $action" >&2
      exit 1
    fi ;;
esac

case "$action" in
  home) stopIfBuilderNeeded "$source#homeConfigurations.\"max@$host\".activationPackage" ;;
  build|switch|boot|test|dry-activate)
    stopIfBuilderNeeded "$source#nixosConfigurations.$host.config.system.build.toplevel" ;;
esac

case "$action" in
  home)
    export NIX_OBSERVER_KIND=home-rebuild
    rebuildKind=home-rebuild
    claim_or_exit "$host"
    checkProfiles
    publishSnapshot
    home-manager switch --flake "$source#max@$host" "${opts[@]}" "$@"
    verifyDeployed ;;
  build|dry-build|repl)
    nixos-rebuild "$action" --flake "$source#$host" "${opts[@]}" "$@" ;;
  switch|boot|test|dry-activate)
    if activating; then
      claim_or_exit "$host"
      checkProfiles
      publishSnapshot
    fi
    nixos-rebuild build --flake "$source#$host" "${opts[@]}" "$@"
    sudo nixos-rebuild "$action" --flake "$source#$host" "${opts[@]}" "$@"
    case "$action" in
      switch|test) verifyDeployed ;;
      boot) recordDeployed system; publishDeploy ;;
    esac
    if activating && [ "$rev" != "$base" ]; then
      echo "activated snapshot ${rev:0:7}; uncommitted: $(git -C "$flake" diff --shortstat "$base" "$rev")"
    fi ;;
  *)
    sudo nixos-rebuild "$action" --flake "$source#$host" "${opts[@]}" "$@" ;;
esac
