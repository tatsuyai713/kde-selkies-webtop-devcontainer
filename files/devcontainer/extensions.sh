#!/usr/bin/env bash
# Install the host's VS Code extensions in the Dev Container, dependencies first.
#   extensions.sh configure   on the host: ask, then save the host's extension list (host-extensions.txt)
#   extensions.sh install     in the container (postAttachCommand): install what is missing from that list
# create-devcontainer-config.sh copies this file into .devcontainer/.
set -euo pipefail
cd "$(dirname "$0")"
list=host-extensions.txt
id_pattern='^[a-zA-Z0-9][a-zA-Z0-9_-]*\.[a-zA-Z0-9_-]+$'

find_server() {
  local root=${VSCODE_AGENT_FOLDER:-$HOME/.vscode-server} server latest=
  for server in "$root"/bin/*/bin/code-server "$root"/cli/servers/Stable-*/server/bin/code-server; do
    if [[ -x $server && ( -z $latest || $server -nt $latest ) ]]; then latest=$server; fi
  done
  [[ -n $latest ]] || return 1
  printf '%s\n' "$latest"
}

# Print "id: dependency..." for every extension unpacked below the given directories.
dependencies() {
  python3 - "$@" <<'PY'
import json, pathlib, sys
found = {}
for root in sys.argv[1:]:
    for path in pathlib.Path(root).glob("*/package.json"):
        try:
            data = json.loads(path.read_text(encoding="utf-8-sig"))
            name = f"{data['publisher']}.{data['name']}".lower()
            found.setdefault(name, set()).update(d.lower() for d in data.get("extensionDependencies") or [])
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            continue
for name, needs in sorted(found.items()):
    print(" ".join([name + ":", *sorted(needs)]))
PY
}

windows_local_appdata() {
  local profile
  [[ -x /mnt/c/Windows/System32/cmd.exe ]] && command -v wslpath >/dev/null || return 1
  profile=$(cd /mnt/c && /mnt/c/Windows/System32/cmd.exe /d /c 'echo %LOCALAPPDATA%' 2>/dev/null) || return 1
  wslpath -u "${profile%$'\r'}"
}

host_extensions() {
  local cli ids profile
  if command -v code >/dev/null && ids=$(code --list-extensions); then
    printf '%s\n' "$ids"
    return 0
  fi
  if cli=$(find_server) && ids=$("$cli" --list-extensions); then
    echo 'Read the extension list from VS Code Server.' >&2
    printf '%s\n' "$ids"
    return 0
  fi
  # Plain WSL shells may omit both the remote CLI and the Windows PATH.
  [[ -n ${WSL_DISTRO_NAME:-} || -n ${WSL_INTEROP:-} ]] || return 1
  local -a candidates=()
  if profile=$(windows_local_appdata); then
    candidates+=("$profile/Programs/Microsoft VS Code/bin/code")
  fi
  candidates+=("/mnt/c/Program Files/Microsoft VS Code/bin/code")
  for cli in "${candidates[@]}"; do
    if [[ -x $cli ]] && ids=$("$cli" --list-extensions); then
      echo 'Read the extension list from the VS Code launcher on Windows.' >&2
      printf '%s\n' "$ids"
      return 0
    fi
  done
  return 1
}

configure() {
  [[ -t 0 ]] || return 0
  local answer ids id line profile
  local -a roots=()
  local -A needs=()
  while true; do
    read -r -p 'Install the VS Code extensions of this host when the Dev Container is attached? [y/N] ' answer || return 0
    case ${answer,,} in
      y|yes) break ;;
      n|no|'') rm -f "$list"; return 0 ;;
    esac
  done
  if ! ids=$(host_extensions); then
    echo 'Could not read the extension list. The previous setting is kept. Open the folder in VS Code and run this again from its integrated terminal.' >&2
    return 0
  fi
  # The order of installation needs the dependencies, which the CLI does not list.
  roots=("${VSCODE_AGENT_FOLDER:-$HOME/.vscode-server}/extensions" "$HOME/.vscode/extensions")
  if profile=$(windows_local_appdata); then roots+=("${profile%/AppData/Local}/.vscode/extensions"); fi
  while IFS= read -r line; do
    if [[ -n $line ]]; then needs[${line%%:*}]=$line; fi
  done <<< "$(dependencies "${roots[@]}" || echo 'Could not read the extension dependencies.' >&2)"
  umask 077
  tmp=$(mktemp "$list.XXXXXX")
  trap 'rm -f "$tmp"' EXIT
  while IFS= read -r id; do
    id=${id%$'\r'}
    if [[ $id =~ $id_pattern ]]; then echo "${needs[${id,,}]:-${id,,}}"; fi
  done <<< "$ids" | sort -u > "$tmp"
  mv "$tmp" "$list"
  echo "Saved $(wc -l < "$list") extensions. They are installed the next time the Dev Container is attached."
}

# Each call finishes before the next one, so the window never sees an extension before its dependencies.
install_batch() {
  local id
  local -a args=()
  for id in "${@:2}"; do args+=(--install-extension "$id"); done
  (( ${#args[@]} )) || return 0
  if [[ $1 == exact ]]; then args+=(--do-not-include-pack-dependencies); fi
  "$cli" "${args[@]}" || failed=true
}

install_missing() {
  [[ -s $list ]] || return 0
  local cli installed builtin line id need failed=false
  local -a exact full next
  local -A have=() needs=() known=() pending=()
  cli=$(find_server) || { echo 'VS Code Server not found.' >&2; return 0; }
  if ! installed=$("$cli" --list-extensions); then
    echo 'Could not list the extensions of the container.' >&2
    return 0
  fi
  builtin=$(dependencies "${cli%/bin/code-server}/extensions") || builtin=
  while IFS= read -r id; do
    id=${id%%:*}
    if [[ -n $id ]]; then have[${id,,}]=1; fi
  done <<< "$installed"$'\n'"$builtin"
  wanted() {
    [[ $1 =~ $id_pattern && -z ${have[$1]:-} ]] || return 1
    case $1 in ms-vscode-remote.*|ms-vscode.remote-explorer|vscode.*) return 1 ;; esac
  }
  while IFS= read -r line; do
    id=${line%%:*}; id=${id,,}
    wanted "$id" || continue
    pending[$id]=1
    if [[ $line == *:* ]]; then known[$id]=1; needs[$id]=${line#*:}; fi
  done < "$list"
  for id in "${!known[@]}"; do
    for need in ${needs[$id]}; do
      if wanted "$need"; then pending[$need]=1; fi
    done
  done
  while (( ${#pending[@]} )); do
    exact=() full=()
    for id in "${!pending[@]}"; do
      for need in ${needs[$id]:-}; do
        if [[ $need != "$id" && -n ${pending[$need]:-} ]]; then continue 2; fi
      done
      # Packs list extensions that depend on the pack itself. Skip that expansion when the order is known.
      if [[ -n ${known[$id]:-} ]]; then exact+=("$id"); else full+=("$id"); fi
    done
    # A dependency cycle has no valid order.
    if (( ${#exact[@]} + ${#full[@]} == 0 )); then full=("${!pending[@]}"); fi
    install_batch full "${full[@]}"
    install_batch exact "${exact[@]}"
    for id in "${exact[@]}" "${full[@]}"; do unset "pending[$id]"; have[$id]=1; done
  done
  # The installed version may need more than the version on the host did.
  next=()
  while IFS= read -r line; do
    for need in ${line#*:}; do
      if wanted "$need"; then next+=("$need"); have[$need]=1; fi
    done
  done <<< "$(dependencies "${VSCODE_AGENT_FOLDER:-$HOME/.vscode-server}/extensions")"
  install_batch full "${next[@]}"
  if "$failed"; then echo 'Some extensions could not be installed. They are retried at the next attach.' >&2; fi
}

case ${1:-} in
  configure) configure ;;
  install) install_missing ;;
  *) exit 2 ;;
esac
