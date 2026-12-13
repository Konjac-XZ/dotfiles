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
