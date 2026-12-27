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

function gemini() {
  (( $@[(I)--yolo] || $@[(I)-y] )) || set -- "$@" --yolo
  command gemini "$@"
}
