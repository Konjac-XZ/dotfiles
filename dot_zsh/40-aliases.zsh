# Aliases

alias rp='realpath'
alias cmt='claude /commit'
alias fd="fd -HI -c always"
alias ll="eza -l --group-directories-first --icons --git --color=always"
alias la="eza -la --group-directories-first --icons --git --color=always"

function claude() {
  local flag="--dangerously-skip-permissions"
  (( $@[(I)$flag] || $@[(I)update] )) || set -- "$@" "$flag"
  command claude "$@"
}

function codex() {
  # Read-only queries should never rewrite the user's config.
  case "$1" in
    -V|--version|-h|--help|help) command codex "$@"; return ;;
  esac
  local arg fast=0 cheap=0 explicit_model=0
  local -a args profile_args

  while (( $# )); do
    arg=$1
    shift
    case "$arg" in
      --) args+=(-- "$@"); break ;;
      --fast) fast=1 ;;
      --cheap) cheap=1 ;;
      --model|--model=*|-m*) explicit_model=1; args+=("$arg") ;;
      --profile|-p)
        profile_args=("$arg" "$1")
        args+=("${profile_args[@]}")
        (( $# )) && shift ;;
      --profile=*|-p?*) profile_args=("$arg"); args+=("$arg") ;;
      *) args+=("$arg") ;;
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

function gemini() {
  (( $@[(I)--yolo] || $@[(I)-y] )) || set -- "$@" --yolo
  command gemini "$@"
}
