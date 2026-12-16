# Claudia's shell integration for zsh.
#
# Claudia starts zsh with ZDOTDIR pointing at this folder so this file runs
# first. It puts ZDOTDIR back right away (so zsh reads the rest of your
# startup files, .zprofile, .zshrc, .zlogin, from where they always are),
# reads your own .zshenv, and then, in an interactive shell, adds the hooks
# that tell Claudia where prompts and commands begin and end (OSC 133).
# Turn it off with: defaults write com.martyvasquez.claudia ClaudiaShellIntegration -bool false.
# (The same approach as Ghostty's and kitty's shell integration.)

if [[ -n "${CLAUDIA_ZSH_ZDOTDIR+X}" ]]; then
    'builtin' 'export' ZDOTDIR="$CLAUDIA_ZSH_ZDOTDIR"
    'builtin' 'unset' 'CLAUDIA_ZSH_ZDOTDIR'
else
    'builtin' 'unset' 'ZDOTDIR'
fi

{
    'builtin' 'typeset' _claudia_file="${ZDOTDIR-$HOME}/.zshenv"
    [[ ! -r "$_claudia_file" ]] || 'builtin' 'source' '--' "$_claudia_file"
} always {
    if [[ -o 'interactive' ]]; then
        # ${(%):-%x} is this file's path.
        'builtin' 'typeset' _claudia_file="${${(%):-%x}:A:h}/claudia-integration.zsh"
        [[ ! -r "$_claudia_file" ]] || 'builtin' 'source' '--' "$_claudia_file"
    fi
    'builtin' 'unset' '_claudia_file'
}
