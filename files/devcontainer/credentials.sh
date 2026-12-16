#!/usr/bin/env bash
# Runs in the container (postAttachCommand). Use the host's Codex login, found in the mounted host home. Claude Code replaces a linked file when it refreshes the token,
# so devcontainer.json points it at the host directory instead.
set -euo pipefail
source=$HOME/host_home/.codex/auth.json
target=${CODEX_HOME:-$HOME/.codex}/auth.json
[[ -f $source && -w $source && ! $source -ef $target ]] || exit 0
mkdir -p -m 700 "$(dirname "$target")"
if [[ -e $target && ! -L $target ]]; then mv "$target" "$target.container-$(date +%s)"; fi
ln -sfn "$source" "$target"
echo 'The Codex login is now shared with the host.'
