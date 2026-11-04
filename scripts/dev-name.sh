#!/bin/zsh
# The name a dev copy of Dew shows in the Dock and ⌘-Tab: "Dew <Feature> (Dev)", never plain "Dew", so it
# isn't taken for the installed app. <Feature> is the checkout folder's name in words (worktree `workspace-row`: "Dew
# Workspace Row (Dev)"), or the words given. Letters and digits only: the name goes into a path, and into the quoted
# commands that find the app's process (scripts/dev-app.sh).
#   scripts/dev-name.sh [WORDS]    prints the name
#   source scripts/dev-name.sh; dew_dev_name [WORDS]
dew_dev_name() {
  local feature="" word words="${${1:-${${(%):-%x}:A:h:h:t}}//\'/}"
  for word in ${(s: :)${words//[^[:alnum:] ]/ }}; do feature+="${feature:+ }${(U)word[1]}${word[2,-1]}"; done
  print -r -- "Dew ${feature:-Test} (Dev)"
}
[[ $ZSH_EVAL_CONTEXT == toplevel ]] && dew_dev_name "$@"
true
