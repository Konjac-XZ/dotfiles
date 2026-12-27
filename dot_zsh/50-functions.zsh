# Custom shell functions

tmuxfix () {
    if [ -t 1 ]; then
        printf '\e[?1000l\e[?1002l\e[?1003l\e[?1006l\e[?1015l'
        printf '\e[?1004l\e[?2004l\e[0m\e[?25h'
    fi

    if [ -t 0 ]; then
        stty sane
    fi

    if typeset -f _zsh_tmux_plugin_run >/dev/null 2>&1; then
        _zsh_tmux_plugin_run source-file "$HOME/.tmux.conf" >/dev/null 2>&1 || true
    elif [ -n "$TMUX" ] && command -v tmux >/dev/null 2>&1; then
        tmux source-file "$HOME/.tmux.conf" >/dev/null 2>&1 || true
    fi

    if [ -n "$TMUX" ] && command -v tmux >/dev/null 2>&1; then
        tmux refresh-client >/dev/null 2>&1 || true
    fi
}

tmuxfix-hard () {
    tmuxfix

    if [ -t 0 ] && [ -t 1 ]; then
        reset
    fi

    if [ -n "$TMUX" ] && command -v tmux >/dev/null 2>&1; then
        tmux source-file "$HOME/.tmux.conf" >/dev/null 2>&1 || true
        tmux refresh-client >/dev/null 2>&1 || true
    fi
}

function code() {
  local launcher=${commands[code]}
  local windows_cli="${VSCODE_WINDOWS_CLI:-/mnt/c/Users/Konjac-XZ/AppData/Local/Programs/Microsoft VS Code/bin/code}"
  if [[ -z "$launcher" ]]; then
    if [[ -x "$windows_cli" ]]; then
      "$windows_cli" "$@"
      return
    fi
    # Pick the newest executable remote CLI, including paths with spaces.
    local -a candidates
    candidates=("$HOME"/.vscode-server/**/bin/remote-cli/code(ND.*om[1]))
    launcher=$candidates[1]
    if [[ -z "$launcher" ]]; then
      print -u2 "code: VS Code launcher not found"
      return 127
    fi
  fi

  local ipc=${VSCODE_IPC_HOOK_CLI:-}
  if [[ ! -S "$ipc" && -n "$TMUX" ]]; then
    ipc=$(tmux show-env VSCODE_IPC_HOOK_CLI 2>/dev/null) || ipc=""
    ipc=${ipc#VSCODE_IPC_HOOK_CLI=}
  fi
  if [[ -S "$ipc" ]]; then
    VSCODE_IPC_HOOK_CLI=$ipc "$launcher" "$@"
  else
    (unset VSCODE_IPC_HOOK_CLI; "$launcher" "$@")
  fi
}

function hgrep() {
    if [ -z "$1" ]; then
        echo "Usage: hgrep [search_term]"
        return 1
    fi
    fc -l -n 1 | grep --color=auto -i "$@" | sed 's/\\n/\n/g;G'
}

function apt() {
    if (( ! $+commands[apt-fast] )); then
        command apt "$@"
        return
    fi

    case "$1" in
        install)
            shift
            sudo apt-fast install -y "$@"
            ;;
        update|upgrade|full-upgrade|dist-upgrade|remove|purge|autoremove|clean|autoclean)
            sudo apt-fast "$@"
            ;;
        *)
            apt-fast "$@"
            ;;
    esac
}

function aria2d() {
    if [ -z "$1" ]; then
        echo "Usage: aria2d <URL> [filename]"
        return 1
    fi

    local url=$1
    local output=$2

    local args=("-s" "16" "-x" "16" "-k" "1M" "--continue=true")

    if [ -n "$output" ]; then
        aria2c "${args[@]}" -o "$output" "$url"
    else
        aria2c "${args[@]}" "$url"
    fi
}

function path() {
  if [[ "$1" == "--raw" || "$1" == "-r" ]]; then
    print -rl -- "${path[@]}"
    return
  fi
  local p marker
  local i=1
  for p in "${path[@]}"; do
    if [[ -d "$p" ]]; then
      marker=$'\e[32m[✓]'
    else
      marker=$'\e[31m[✗]'
    fi
    printf "%2d. %s\e[0m %s\n" "$i" "$marker" "$p"
    ((i++))
  done
}

function cf() {
  local file
  file=$(command fd -HI --color=never -t f -- "${1:-}" "${2:-.}" |
         fzf -1 -0 --prompt="Navigate to > ")
  if [[ -n "$file" ]]; then
    cd -- "${file:h}" && ls -p
  elif [[ -n "$*" ]]; then
    echo "No matches found for: $*"
  fi
}

function os() {
  if [ $# -gt 0 ]; then
    printf '\033]52;c;%s\a' "$(printf '%s' "$1" | base64)"
  else
    printf '\033]52;c;%s\a' "$(base64)"
  fi
}

function y() {
	local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
	command yazi "$@" --cwd-file="$tmp"
	IFS= read -r -d '' cwd < "$tmp"
	[ "$cwd" != "$PWD" ] && [ -d "$cwd" ] && builtin cd -- "$cwd"
	rm -f -- "$tmp"
}

function _codex-hard-stop() {
  emulate -L zsh

  local codex_bin="${commands[codex]}"
  local process_pattern='[c]odex.*app-server|[c]odex-code-mode-host'
  local attempt

  if [[ -z "$codex_bin" || ! -x "$codex_bin" ]]; then
    print -u2 'codex-hard-stop: codex executable not found'
    return 127
  fi

  # The daemon command knows the selected managed package and owns socket cleanup.
  "$codex_bin" app-server daemon stop >/dev/null 2>&1 || true
  command pkill -TERM -u "$EUID" -f "$process_pattern" 2>/dev/null || true

  for attempt in {1..20}; do
    command pgrep -u "$EUID" -f "$process_pattern" >/dev/null 2>&1 || break
    command sleep 0.1
  done

  if command pgrep -u "$EUID" -f "$process_pattern" >/dev/null 2>&1; then
    print 'Processes did not stop after SIGTERM; sending SIGKILL...'
    command pkill -KILL -u "$EUID" -f "$process_pattern" 2>/dev/null || true
    for attempt in {1..20}; do
      command pgrep -u "$EUID" -f "$process_pattern" >/dev/null 2>&1 || break
      command sleep 0.1
    done
  fi

  if command pgrep -u "$EUID" -f "$process_pattern" >/dev/null 2>&1; then
    print -u2 'codex-hard-stop: Codex processes are still running'
    command pgrep -a -u "$EUID" -f "$process_pattern" >&2
    return 1
  fi

  return 0
}

function codex-hard-stop() {
  emulate -L zsh

  print 'Stopping Codex app-server, proxy, and code-mode-host...'
  _codex-hard-stop || return
  print 'Codex services stopped successfully.'
}

function codex-hard-restart() {
  emulate -L zsh

  local codex_bin="${commands[codex]}"
  local daemon_status

  print 'Restarting Codex app-server, proxy, and code-mode-host...'
  _codex-hard-stop || return

  "$codex_bin" app-server daemon start >/dev/null || return

  daemon_status=$("$codex_bin" app-server daemon version 2>/dev/null) || {
    print -u2 'codex-hard-restart: daemon did not start'
    return 1
  }
  print -r -- "$daemon_status"
  print 'Codex services restarted successfully.'
}

# Stop this user's Codex clients, servers and their workers across all terminals.
function _codex-stop-sessions() {
  emulate -L zsh
  local snapshot pid parent state name script signal
  local -A parents selected
  local -a pending
  local -i attempt changed quiet=0

  for attempt in {1..32}; do
    snapshot=$(command ps -u "$EUID" -o pid=,ppid=,stat=,comm=) || return 1
    parents=()
    while read -r pid parent state name; do
      [[ $state == Z* ]] && continue
      parents[$pid]=$parent
      # Linux truncates comm to 15 bytes. Avoid matching arbitrary command lines.
      case $name in
        codex|codex-code-mode|codex-exec-serv|codex-app-serve|codex-proxy|codex-mcp-serve|codex-responses)
          selected[$pid]=1 ;;
        node|node-MainThread)
          # Only the Node entry point identifies a launcher.
          { read -r -d "" script && read -r -d "" script; } 2>/dev/null < "/proc/$pid/cmdline" || continue
          [[ $script == */@openai/codex/bin/codex.js ]] && selected[$pid]=1 ;;
      esac
    done <<< "$snapshot"

    # Keep tracking workers even when their original parent has already exited.
    for pid in ${(k)selected}; do
      (( ${+parents[$pid]} )) || unset "selected[$pid]"
    done
    changed=1
    while (( changed )); do
      changed=0
      for pid parent in "${(@kv)parents}"; do
        if (( ${+selected[$parent]} && ! ${+selected[$pid]} )); then
          selected[$pid]=1
          changed=1
        fi
      done
    done
    if (( ${+selected[$$]} )); then
      print -u2 'Run clear-codex-memory from a terminal outside Codex.'
      return 1
    fi

    if (( attempt == 1 && $+commands[codex] )); then
      command timeout -k 1s 5s codex app-server daemon stop &>/dev/null || true
      continue
    elif (( ! $#selected )); then
      # Catch a server immediately relaunched by an editor.
      (( ++quiet >= 3 )) && return 0
      command sleep 0.1
      continue
    fi
    quiet=0
    pending=("${(@k)selected}")
    signal=TERM
    (( attempt > 21 )) && signal=KILL
    (( $#pending )) && builtin kill -s "$signal" "${pending[@]}" 2>/dev/null
    command sleep 0.1
  done
  print -u2 "Codex processes still active or restarting (PIDs: $pending). Aborting cleanup."
  return 1
}

function clear-codex-memory() {
  emulate -L zsh
  if (( $# > 1 )) || [[ $# == 1 && $1 != --dry-run ]]; then
    print -u2 'Usage: clear-codex-memory [--dry-run]'
    return 2
  fi

  local root="${CODEX_HOME:-$HOME/.codex}"
  [[ -d "$root" ]] || { print -u2 "No Codex directory at $root"; return 1; }
  root=${root:A}
  if [[ "$root" == / || "$root" == "${HOME:A}" ||
        ( "${root:t}" != .codex && ! -f "$root/config.toml" && ! -f "$root/auth.json" ) ]]; then
    print -u2 -r -- "Refusing to clear unrecognized Codex directory: $root"
    return 1
  fi

  # Match only known conversation stores and their SQLite sidecars.
  local -a databases targets
  local phase
  for phase in preview delete; do
    # Shutdown can flush new sessions and SQLite files.
    targets=(
      "$root"/(sessions|archived_sessions|memories|MEMORY.md|attachments|generated_images|visualizations)(N)
      "$root"/(log|shell_snapshots|turn-diff-snapshots|thread-writer-locks|tui-thread-reference-capabilities|rollout-migrations)(N)
      "$root"/(history.jsonl|session_index.jsonl|session_index.jsonl.lock|slash_command_usage.json|slash_command_usage.lock)(N)
      "$root"/(goals|logs|memories|queue|state|thread_history|turn_metadata)(|_<->).sqlite(|-wal|-shm|-journal|.lock)(N)
    )
    (( $#targets )) || { print 'No local Codex history found.'; return 0; }
    [[ $phase == delete ]] && break
    print -rl -- "${targets[@]}"
    [[ $1 == --dry-run ]] && return 0

    _codex-stop-sessions || return 1
  done

  databases=("${(@M)targets:#*.sqlite*}")
  if (( $#databases && $+commands[fuser] )) && command fuser "${databases[@]}" &>/dev/null; then
    print -u2 'Codex databases are still in use. Aborting cleanup.'
    return 1
  fi
  command rm -rf -- "${targets[@]}" || return 1
  print 'Local Codex history cleared.'
}
