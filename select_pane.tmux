#!/usr/bin/env bash

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Default values and shared helpers (shell_quote, get_tmux_option),
# shared with select_pane.sh.
# shellcheck source=defaults.sh
source "${CURRENT_DIR}/defaults.sh"

# The bind key is resolved here rather than in resolve_fzj_options: it selects
# which key runs the picker, not how the picker renders, so select_pane.sh has
# no use for it.
tmux_bind_key="@fzf_pane_switch_bind-key"

set_switch_pane_bindings() {
    local bind_key command arg
    bind_key="$(get_tmux_option "${tmux_bind_key}" "${default_bind_key}")"

    resolve_fzj_options

    local -a env_args=()
    while IFS= read -r arg; do
        env_args+=("${arg}")
    done < <(fzj_runtime_env_args)
    local script_args
    script_args="$(shell_quote "${CURRENT_DIR}/select_pane.sh")"
    while IFS= read -r arg; do
        script_args+=" $(shell_quote "${arg}")"
    done < <(fzj_option_args)

    local native_popup
    native_popup="$(get_tmux_option '@fzf_pane_switch_native-popup' 'off')"
    if [[ "${native_popup}" != 'on' ]] && parse_popup_spec "${fzj_opt_fzf_window_position}"; then
        # Open the popup straight from the key and run the picker inside it: no
        # shell, script or tmux round trip before the popup appears. run-shell -C
        # expands the #{...} formats in-server (display-popup alone does not), so
        # the script learns its client, width and current target for free. Static
        # text is shell-quoted (tmux parses quotes the same way) and has '#'
        # doubled so the format pass leaves it alone.
        command="display-popup -B -E -x C -y C -w ${_fzj_popup_w} -h ${_fzj_popup_h}"
        command+=" -e '_FZJ_POPUP_CLIENT=#{client_name}'"
        command+=" -e '_FZJ_CUR=#{client_width} #{session_id} #{window_id} #{pane_id}'"
        for arg in "${env_args[@]}"; do
            arg="${arg//#/##}"
            command+=" -e ${arg%%=*}=${arg#*=}"
        done
        command+=" ${script_args//#/##}"
        tmux bind-key "${bind_key}" run-shell -C "${command}"
        return
    fi

    # Other window positions (or @fzf_pane_switch_native-popup on): run the
    # script, which opens the picker with `fzf --tmux`.
    command="env ${env_args[*]} ${script_args}"
    tmux bind-key "${bind_key}" run-shell "${command}"
}

set_switch_pane_bindings
