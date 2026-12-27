# Codex CLI wrapper
function codex() {
  # Read-only queries should never rewrite the user's config.
  case "$1" in
    -V|--version|-h|--help|help) command codex "$@"; return ;;
  esac
  local arg fast=0 cheap=0 explicit_model=0 scope=root effort
  local -a args profile_args

  while (( $# )); do
    arg=$1
    shift
    case "$arg" in
      --) args+=(-- "$@"); break ;;
      --fast) fast=1 ;;
      --cheap) cheap=1 ;;
      --effort|--effort=*)
        # Native subcommands (including exec and review) parse their own flags.
        if [[ $scope == native ]]; then
          args+=("$arg")
          continue
        fi
        if [[ $arg == --effort ]]; then
          effort=$1
          (( $# )) && shift
        else
          effort=${arg#*=}
        fi
        if [[ -z $effort || $effort == -* || $effort == *[^a-zA-Z0-9_-]* ]]; then
          print -u2 'codex: --effort requires a reasoning level (e.g. high)'
          return 2
        fi
        args+=(-c "model_reasoning_effort=\"$effort\"") ;;
      --model=*|-m?*) explicit_model=1; args+=("$arg") ;;
      --model|-m|-c|--config|--enable|--disable|--remote|--remote-auth-token-env|--env|\
      -i|--image|--local-provider|-s|--sandbox|-C|--cd|--add-dir|-a|--ask-for-approval)
        # An option value such as a model name must not change the command scope.
        [[ $arg == --model || $arg == -m ]] && explicit_model=1
        args+=("$arg")
        if (( $# )); then args+=("$1"); shift; fi ;;
      --profile|-p)
        profile_args=("$arg" "$1")
        args+=("${profile_args[@]}")
        (( $# )) && shift ;;
      --profile=*|-p?*) profile_args=("$arg"); args+=("$arg") ;;
      -*) args+=("$arg") ;;
      *)
        if [[ $scope == root ]]; then
          case $arg in
            resume|fork) scope=interactive ;;
            *) scope=native ;;
          esac
        fi
        args+=("$arg") ;;
    esac
  done

  if (( cheap && ! explicit_model )); then
    local luna_model
    # The catalog has no release dates. Compare numeric components so 6.10 beats 6.9.
    luna_model=$(setopt pipefail; command codex "${profile_args[@]}" debug models | jq -er '
      [.models[] | select(.visibility == "list") | .slug | select(test("luna"; "i"))]
      | max_by([scan("[0-9]+") | tonumber]) // error("no available Luna model")
    ') || return 1
    args=(--model "$luna_model" "${args[@]}")
  fi

  if (( ! ${#profile_args} )); then
    python3 "$HOME/.zsh/scripts/codex-service-tier.py" "${CODEX_HOME:-$HOME/.codex}/config.toml" "$fast" || return
  fi
  (( fast )) && args=(-c service_tier=fast "${args[@]}")

  command codex "${args[@]}"
}

# Service management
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

# Session and history cleanup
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

# Interactive completion
# Extend Codex's generated completion on first Tab, after compinit.
[[ ${IS_INTERACTIVE_SHELL:-0} == 1 ]] && (( $+functions[compdef] )) || return 0
have_command codex || return 0

function _codex_catalog_values() {
  have_command jq || return 1
  local cache="${CODEX_HOME:-$HOME/.codex}/models_cache.json"
  local model="${opt_args[--model]:-${opt_args[-m]:-$codex_parent_model}}" entries
  local filter='
    [.models[] | select(.visibility == "list")] | sort_by(.priority)
    | if $kind == "effort" then
        (map(select(.slug == $model)) | first) as $selected
        | (if $selected then [$selected] else . end)
        | .[].supported_reasoning_levels[]? | .effort
      else
        .[] | select(.slug | type == "string" and length > 0)
        | (.slug | gsub(":"; "\\:")) + ":" + ((.description // "") | gsub("[[:cntrl:]]"; " "))
      end
  '
  local -a query=(jq -er --arg kind "$1" --arg model "$model" "$filter")
  # Stay offline and bypass the wrapper, which may update config.toml.
  if [[ ! -r "$cache" ]] || ! entries=$(command "${query[@]}" "$cache" 2>/dev/null); then
    entries=$(command codex debug models --bundled 2>/dev/null |
      command "${query[@]}" 2>/dev/null) || return 1
  fi
  local -aU candidates=("${(@f)entries}")
  _describe -V -t "$1" "$1" candidates
}

function _codex_profiles() {
  local -a profiles=("${CODEX_HOME:-$HOME/.codex}"/*.config.toml(N:t:r:r))
  compadd -a profiles
}

function _codex_features() {
  local -a features
  features=("${(@f)$(command codex features list 2>/dev/null |
    command awk 'NF >= 3 && $2 != "removed" && $2 != "deprecated" {
      name=$1; $1=""; print name ":" substr($0, 2)
    }')}")
  _describe -t features 'feature' features
}

function _codex_env_names() {
  # Never include values, even when extra-verbose completion is enabled.
  local -a names=( ${(k)parameters[(R)*export*]} )
  compadd -a names
}

function _codex_config_names() {
  local config="${CODEX_HOME:-$HOME/.codex}/config.toml"
  [[ -r "$config" ]] && have_command python3 || return 1
  local keys
  keys=$(command python3 -I -c '
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    table = tomllib.load(f).get(sys.argv[2], {})
for key in table if isinstance(table, dict) else ():
    if key.isprintable():
        print(key)
' "$config" "$1" 2>/dev/null) || return 1
  [[ -n $keys ]] && compadd - "${(@f)keys}"
}

function _codex_review_refs() {
  local -a refs
  if [[ $1 == branches ]]; then
    refs=("${(@f)$(command git for-each-ref --format='%(refname:short)' refs/heads refs/remotes 2>/dev/null)}")
    compadd -a refs
  else
    refs=("${(@f)$(command git log -50 --format='%h:%s' 2>/dev/null)}")
    _describe -V -t commits 'commit' refs
  fi
}

function _codex_load_completion() {
  setopt localoptions pipefail
  local script
  # Stop root option parsing at the subcommand (plugin -m means marketplace).
  # Only TUI scopes need a synthetic --effort. The remote option distinguishes
  # interactive resume/fork from exec resume/fork, which already have --effort.
  # Keep the parent model for --effort. Clap also puts an optional prompt or
  # command before three dispatchers, shifting their subcommand index by one.
  script=$(command codex completion zsh 2>/dev/null | command sed -E '
    /^    _arguments |^\((resume|fork)\)$/,/^&& ret=0/ {
      /--remote=.*Connect the TUI/s/^(.)(--remote=)/\1--effort=[Reasoning effort for this session]:LEVEL:_default\1 \1\2/
    }
    /^    _arguments /s/_arguments /_arguments -A "-*" /
    /^    \(codex-cli\)$/a\
        local codex_parent_model="${opt_args[--model]:-${opt_args[-m]}}"
    /::prompt -- (Optional user prompt to start the session|Initial instructions for the agent)|::command -- Full command args to run under the Linux sandbox/,/case \$line\[2\] in/ {
      /::(prompt|command) --/d
      s/\$line\[2\]/$line[1]/g
    }
    s/:MODEL:_default/:MODEL: _codex_catalog_values model/g
    /--effort=/s/:LEVEL:_default/:LEVEL: _codex_catalog_values effort/
    s/:CONFIG_PROFILE(_V2)?:_default/:CONFIG_PROFILE:_codex_profiles/
    s/:OSS_PROVIDER:_default/:OSS_PROVIDER:(lmstudio ollama)/
    /--service-tier=/s/:TIER:_default/:TIER:(fast flex)/
    s/:ENV_VAR:_default/:ENV_VAR:_codex_env_names/
    s|:DIR:_files([^ ])|:DIR:_files -/\1|
    s/:BRANCH:_default/:BRANCH: _codex_review_refs branches/
    s/:SHA:_default/:SHA: _codex_review_refs commits/
    /:FEATURE:|:feature --/s/:_default/:_codex_features/
    /:name -- Name of the MCP server/s/:_default/: _codex_config_names mcp_servers/
    /:MARKETPLACE:|:marketplace_name --/s/:_default/: _codex_config_names marketplaces/
    /:plugin -- Plugin selector to remove/s/:_default/: _codex_config_names plugins/
    /--model-provider=/s/:ID:_default/:ID: _codex_config_names model_providers/
    /--permission-profile=|^.-P\+/s/:NAME:_default/:NAME: _codex_config_names permissions/
  ') || return 1
  local flags="'--fast[Use the fast service tier]' '--cheap[Default to the latest Luna model]'"
  script=${script//\'--model=/${flags} \'--model=}
  # The generated script registers _codex for subsequent completions.
  eval "$script" || return 1
  _codex "$@"
}

# Keep catalog priority and reasoning levels in their original order in fzf-tab.
zstyle ':completion:complete:codex*:option-(-model|m|-effort|-commit)-1' sort false

compdef _codex_load_completion codex
