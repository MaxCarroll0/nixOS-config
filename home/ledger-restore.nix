# Restores disk-ledger shrunk and partial git clones before direnv loads a flake.

{ pkgs, ... }:

let
  unpartial = pkgs.writeShellApplication {
    name = "git-unpartial";
    runtimeInputs = [
      pkgs.git
      pkgs.gnused
      pkgs.gnugrep
    ];
    text = ''
      cd "''${1:-.}"
      remote=$(git config --get extensions.partialclone || git config --get-regexp '^remote\..*\.promisor$' | sed -n 's/^remote\.\(.*\)\.promisor true$/\1/p' | head -1 || true)
      if [ -z "$remote" ]; then
        echo "not a partial clone"
        exit 0
      fi
      git config --unset-all "remote.$remote.partialclonefilter" || true
      git fetch --refetch "$remote"
      if git rev-list --objects --all --missing=print | grep -q '^?'; then
        echo "objects still missing; left as a partial clone" >&2
        exit 1
      fi
      git config --unset "remote.$remote.promisor" || true
      git config --unset extensions.partialclone || true
      echo "full clone"
    '';
  };
in
{
  home.packages = [ unpartial ];

  programs.git.settings.alias.unpartial = "!git-unpartial";

  programs.direnv.stdlib = ''
    _ledger_restore() {
      local top=$PWD admin="" common
      while [[ ! -e $top/.git && $top != / ]]; do
        top=$(dirname "$top")
      done
      if [[ -f $top/.git ]]; then
        admin=$(sed -n 's/^gitdir: //p' "$top/.git")
        [[ $admin == /* ]] || admin="$top/$admin"
        common=$(cat "$admin/commondir" 2>/dev/null || echo .)
        [[ $common == /* ]] || common="$admin/$common"
      elif [[ -d $top/.git ]]; then
        common="$top/.git"
      else
        return 0
      fi
      if [[ -x $common/ledger/restore ]]; then
        log_status "restoring the clone the disk ledger shrank"
        "$common/ledger/restore" >&2 || return 1
      fi
      if [[ -n $admin && -x $admin/ledger/restore ]]; then
        log_status "restoring the worktree the disk ledger shrank"
        "$admin/ledger/restore" >&2 || return 1
      fi
      if git --git-dir="$common" config --get extensions.partialclone >/dev/null \
        || git --git-dir="$common" config --get-regexp '^remote\..*\.promisor$' 2>/dev/null | grep -q ' true$'; then
        log_status "fetching the partial clone back to a full clone"
        ${unpartial}/bin/git-unpartial "$top" >&2 || return 1
      fi
    }

    for _ledger_fn in use_flake use_nix; do
      if declare -F "$_ledger_fn" >/dev/null; then
        eval "_ledger_$(declare -f "$_ledger_fn")"
        eval "$_ledger_fn() { _ledger_restore || return 1; _ledger_$_ledger_fn \"\$@\"; }"
      fi
    done
    unset _ledger_fn
  '';
}
