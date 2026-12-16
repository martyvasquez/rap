# Claudia's zsh hooks (sourced by .zshenv in an interactive shell). They
# only print invisible OSC 133 marks:
#   A  a prompt is starting          (precmd)
#   B  zsh is reading what you type  (zle-line-init)
#   C  a command is starting         (preexec)
#   D  it finished, with its status  (the next precmd)
# The marks go straight to the terminal ($TTY), not stdout, so nothing that
# captures startup output (Powerlevel10k's instant prompt) sees them.

'builtin' 'typeset' -gi _claudia_ran=0
'builtin' 'typeset' -gi _claudia_deferred=1

_claudia_mark() {
    [[ -n $TTY && -w $TTY ]] && 'builtin' 'print' -n -- "\e]133;$1\a" >"$TTY"
}

_claudia_precmd() {
    'builtin' 'local' ret=$?
    if (( _claudia_ran )); then
        _claudia_mark "D;$ret"
        _claudia_ran=0
    fi
    _claudia_mark A
    # The line editor's hook is added at the first prompt, after your
    # startup files (ZLE isn't ready while .zshenv runs, and this keeps a
    # zle-line-init widget of yours: add-zle-hook-widget calls it too).
    if (( _claudia_deferred )); then
        _claudia_deferred=0
        # (zsh/zle loads with the line editor, after this first precmd,
        # unless a startup file loaded it already.)
        if 'builtin' 'zmodload' zsh/zle 2>/dev/null && 'builtin' 'autoload' -Uz add-zle-hook-widget 2>/dev/null; then
            add-zle-hook-widget line-init _claudia_line_init 2>/dev/null
        fi
    fi
}

_claudia_preexec() {
    _claudia_ran=1
    _claudia_mark C
}

_claudia_line_init() {
    _claudia_mark B
}

'builtin' 'autoload' -Uz add-zsh-hook
add-zsh-hook precmd _claudia_precmd
add-zsh-hook preexec _claudia_preexec
