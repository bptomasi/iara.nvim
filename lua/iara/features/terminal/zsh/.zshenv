# Load the normal startup files from the user's original directory.
if [[ -v IARA_ORIGINAL_ZDOTDIR ]]; then
  export ZDOTDIR=$IARA_ORIGINAL_ZDOTDIR
else
  unset ZDOTDIR
fi
unset IARA_ORIGINAL_ZDOTDIR
if [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]]; then
  source "${ZDOTDIR:-$HOME}/.zshenv"
fi

if [[ -o interactive ]]; then
  _iara_zle_mode() {
    case $KEYMAP in
      vicmd) print -rn -- $'\e]1337;IaraZle=normal\e\\' ;;
      main|viins) print -rn -- $'\e]1337;IaraZle=input\e\\' ;;
    esac
  }

  _iara_zle_finish() {
    print -rn -- $'\e]1337;IaraZle=done\e\\'
  }

  _iara_zle_exit() {
    builtin exit
  }

  _iara_zle_yank() {
    zle ".$WIDGET" -- "$@" || return $?
    local encoded
    encoded=$(print -rn -- "$CUTBUFFER" | command base64) || return 0
    # Neovim delivers OSC 52 to its configured clipboard provider.
    printf '\e]52;c;%s\e\\' "${encoded//$'\n'/}"
  }

  _iara_zle_setup_yank() {
    (( $+commands[base64] )) || return 0
    zmodload zsh/parameter || return 0
    local widget
    for widget in vi-yank vi-yank-eol vi-yank-whole-line; do
      if [[ $widgets[$widget] == builtin ]]; then
        zle -N "$widget" _iara_zle_yank
      fi
    done
  }

  _iara_zle_cursor() {
    [[ $KEYMAP == vicmd && -z ${_iara_reporting_cursor-} ]] || return 0
    (( KEYS_QUEUED_COUNT == 0 && PENDING == 0 )) || return 0
    # Report the terminal cursor after painting the command line. The
    # guard also covers ZLE versions that call redraw hooks from zle -R.
    local _iara_reporting_cursor=1
    zle -R
    print -rn -- $'\e]1337;IaraZle=cursor\e\\'
  }

  _iara_command_start() {
    print -rn -- $'\e]1337;IaraCommand=start\e\\'
  }

  _iara_command_prompt() {
    local code=$?
    print -rn -- $'\e]1337;IaraCommand='"$code"$'\e\\'
  }

  preexec_functions+=(_iara_command_start)
  precmd_functions+=(_iara_command_prompt)

  _iara_zle_setup() {
    precmd_functions=("${(@)precmd_functions:#_iara_zle_setup}")
    bindkey -v
    # Match shell_vi.lua without waiting on the shell's Escape timeout.
    bindkey -M viins $'\e[>1337~' vi-cmd-mode
    zle -N _iara_zle_exit
    # Use the same exit shortcut with a command pending in either keymap.
    bindkey -M viins '^D' _iara_zle_exit
    bindkey -M vicmd '^D' _iara_zle_exit
    _iara_zle_setup_yank
    autoload -Uz add-zle-hook-widget
    add-zle-hook-widget line-init _iara_zle_mode
    add-zle-hook-widget keymap-select _iara_zle_mode
    add-zle-hook-widget line-finish _iara_zle_finish
    add-zle-hook-widget line-pre-redraw _iara_zle_cursor
  }
  precmd_functions+=(_iara_zle_setup)
fi
