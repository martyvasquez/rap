# Rap's shell integration for zsh.
#
# Rap starts zsh with ZDOTDIR pointing at this folder so this file runs
# first. It puts ZDOTDIR back right away (so zsh reads the rest of your
# startup files, .zprofile, .zshrc, .zlogin, from where they always are),
# reads your own .zshenv, and then, in an interactive shell, adds the hooks
# that tell Rap where prompts and commands begin and end (OSC 133).
# Turn it off with: defaults write com.martyvasquez.rap RapShellIntegration -bool false.
# (The same approach as Ghostty's and kitty's shell integration.)

if [[ -n "${RAP_ZSH_ZDOTDIR+X}" ]]; then
    'builtin' 'export' ZDOTDIR="$RAP_ZSH_ZDOTDIR"
    'builtin' 'unset' 'RAP_ZSH_ZDOTDIR'
else
    'builtin' 'unset' 'ZDOTDIR'
fi

{
    'builtin' 'typeset' _rap_file="${ZDOTDIR-$HOME}/.zshenv"
    [[ ! -r "$_rap_file" ]] || 'builtin' 'source' '--' "$_rap_file"
} always {
    if [[ -o 'interactive' ]]; then
        # ${(%):-%x} is this file's path.
        'builtin' 'typeset' _rap_file="${${(%):-%x}:A:h}/rap-integration.zsh"
        [[ ! -r "$_rap_file" ]] || 'builtin' 'source' '--' "$_rap_file"
    fi
    'builtin' 'unset' '_rap_file'
}
