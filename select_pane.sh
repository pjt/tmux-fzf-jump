#!/usr/bin/env bash

_FZJ_DIR="${BASH_SOURCE[0]%/*}"
[[ "${_FZJ_DIR}" = "${BASH_SOURCE[0]}" ]] && _FZJ_DIR=.
_FZJ_DIR="$(cd "${_FZJ_DIR}" && pwd)"

# Default values and shared helpers (shell_quote, get_tmux_option),
# shared with select_pane.tmux.
# shellcheck source=defaults.sh
source "${_FZJ_DIR}/defaults.sh"

# Shared awk helpers for shell command state, appended after each row program
# (awk allows function definitions anywhere at top level). Every caller passes
# -v now=<epoch>, -v ec=<error rgb> and -v recent=<seconds>.
#
# cmd_state(running, status, dur, end_t, agent) renders the dimmed suffix for a
# row: "⏵ 4m" while an OSC 133 command runs, "✗ <status>" after a failure, and
# "✓" for a success within the recent window. Agent panes get nothing, because
# their agent icon already says more than "a command has run for 3h".
#
# fzj_age(delta) formats a non-negative second count as 42s, 5m, 3h or 2d, and
# agent_details(summary, pr) renders tmux-attention's agent summary phrase
# (dim italic) and branch PR status (dim) after a row label.
# Defined at file scope (not inside select_pane) so tests can extract it.
_FZJ_CMD_AWK_SRC='
function fzj_age(delta) {
    if (delta < 0) delta = 0
    if (delta < 60) return delta "s"
    if (delta < 3600) return int(delta / 60) "m"
    if (delta < 86400) return int(delta / 3600) "h"
    return int(delta / 86400) "d"
}
function agent_details(summary, pr,    out) {
    out = ""
    if (summary != "") out = out " \033[2;3m· " summary "\033[0m"
    if (pr != "") out = out " \033[2m· " pr "\033[0m"
    return out
}
function cmd_state(running, status, dur, end_t, agent) {
    if (agent) return ""
    if (running == "1") return (dur ~ /^[0-9]+$/) ? " \033[2m⏵ " fzj_age(dur) "\033[0m" : ""
    if (status !~ /^[0-9]+$/ || end_t !~ /^[0-9]+$/) return ""
    if (status != 0) return " \033[38;2;" ec "m✗ " status "\033[0m"
    if (recent > 0 && now - end_t <= recent) return " \033[2m✓\033[0m"
    return ""
}'

function select_pane() {
    local fzf_version has_border_styling=false
    local pane target preview_pane preview_min_width client_width preview_window
    local narrow_client=false preview_starts_hidden=false input_hidden=false
    local initial_view="${12:-all}" list_label

    preview_pane="${1}"
    preview_min_width="${2}"
    list_label=' Tmux '
    [[ "${initial_view}" = 'attention' ]] && list_label=' Attention '

    # Client width and current session/window/pane IDs, space-separated (the IDs
    # are handed to the first _fzj_list call; reloads re-query their own). The
    # popup key binding expands these into _FZJ_CUR; otherwise one display-message.
    local cur_fields
    cur_fields="${_FZJ_CUR:-$(tmux display-message -p '#{client_width} #{session_id} #{window_id} #{pane_id}')}"
    if [[ "${preview_min_width}" =~ ^[0-9]+$ && "${preview_min_width}" -gt 0 ]]; then
        client_width="${cur_fields%% *}"
        if [[ "${client_width}" =~ ^[0-9]+$ && "${client_width}" -lt "${preview_min_width}" ]]; then
            narrow_client=true
            [[ "${preview_pane}" = 'true' ]] && preview_starts_hidden=true
        fi
    fi

    local -a fzf_args
    fzf_args=(--exit-0 --reverse --ansi --with-nth=2..)

    # The key binding passes the version it saw at load time (_FZJ_FZF_VERSION);
    # otherwise ask fzf, which costs a process spawn.
    fzf_version="${_FZJ_FZF_VERSION:-}"
    if [[ -z "${fzf_version}" ]]; then
        fzf_version="$(fzf --version)"
        fzf_version="${fzf_version%% *}"
    fi

    if ! fzf_at_least '0.53.0'; then
        echo "tmux-fzf-jump requires fzf >= 0.53.0 (found ${fzf_version})" >&2
        return 1
    fi

    if [[ "${narrow_client}" = true ]] && fzf_at_least '0.60.2'; then
        fzf_args+=(--no-input)
        input_hidden=true
    fi

    if fzf_at_least '0.58.0'; then
        if [[ "${input_hidden}" = false ]]; then
            fzf_args+=(--input-border --input-label=' Search (? for help) ' --info=inline-right)
        fi
        fzf_args+=(
            --list-border --list-label="${list_label}"
            --preview-border --preview-label=' Preview '
        )
        has_border_styling=true
    fi
    if [[ "${input_hidden}" = false ]] && fzf_at_least '0.61.0'; then
        fzf_args+=(--ghost 'type to search...')
    fi
    [[ "${has_border_styling}" = false ]] && fzf_args+=(--preview-label=preview)

    if [[ "${preview_pane}" = 'true' ]]; then
        preview_window="${4}"
        [[ "${preview_starts_hidden}" = true ]] && preview_window+=",hidden"
        fzf_args+=(
            --preview "tmux capture-pane -ep -S -\${FZF_PREVIEW_LINES:-30} -t {1} | awk \"{a[NR]=\\\$0} END{for(i=NR;i>0;i--) if(a[i]~/[^ \\t]/){for(j=1;j<=i;j++) print a[j]; exit}}\" | tail -n \${FZF_PREVIEW_LINES:-30}"
            --preview-window="${preview_window}"
        )
    fi

    local session_icon="${5}" window_icon="${6}" pane_icon="${7}" indent="${8}" separator="${9}"
    local highlight_color="${10}" activity_color="${11}"
    # The key binding pre-resolves these (and _FZJ_EXCL) at load time and passes
    # them in the environment, saving ~a dozen `tmux show-option` round trips per
    # launch. ${VAR-...} only runs the lookup when the variable is unset, so a
    # direct invocation still reads the live tmux options.
    local attention_icon_input attention_icon_blocked attention_icon_review attention_icon_done attention_icon_working
    attention_icon_input="${_FZJ_AI-$(get_tmux_option '@tmux_attention_icon_input' "${default_attention_icon_input}")}"
    attention_icon_blocked="${_FZJ_AB-$(get_tmux_option '@tmux_attention_icon_blocked' "${default_attention_icon_blocked}")}"
    attention_icon_review="${_FZJ_AR-$(get_tmux_option '@tmux_attention_icon_review' "${default_attention_icon_review}")}"
    attention_icon_done="${_FZJ_AD-$(get_tmux_option '@tmux_attention_icon_done' "${default_attention_icon_done}")}"
    attention_icon_working="${_FZJ_AW-$(get_tmux_option '@tmux_attention_icon_working' "${default_attention_icon_working}")}"

    export _FZJ_SI="${session_icon}" _FZJ_WI="${window_icon}" _FZJ_PI="${pane_icon}"
    export _FZJ_IN="${indent}" _FZJ_SEP="${separator}"
    export _FZJ_HC="${highlight_color}" _FZJ_AC="${activity_color}"
    export _FZJ_AI="${attention_icon_input}" _FZJ_AB="${attention_icon_blocked}"
    export _FZJ_AR="${attention_icon_review}" _FZJ_AD="${attention_icon_done}"
    export _FZJ_AW="${attention_icon_working}"
    _FZJ_RECENT="${_FZJ_RECENT-$(get_tmux_option '@fzf_pane_switch_recent-seconds' "${default_recent_seconds}")}"
    [[ "${_FZJ_RECENT}" =~ ^[0-9]+$ ]] || _FZJ_RECENT="${default_recent_seconds}"
    export _FZJ_RECENT _FZJ_EC="${default_error_color}" _FZJ_CMD_AWK="${_FZJ_CMD_AWK_SRC}"

    _fzj_list() {
        local cs cw cp view='all'
        if [[ -n "${_FZJ_VIEW_FILE:-}" && -f "${_FZJ_VIEW_FILE}" ]]; then
            view="$(<"${_FZJ_VIEW_FILE}")"
        fi

        # Current session/window/pane IDs: the caller may pass them as ${1}
        # (space-separated) to save a tmux round trip; reloads query fresh.
        read -r cs cw cp <<< "${1:-$(tmux display-message -p '#{session_id} #{window_id} #{pane_id}')}"
        # Optional: hide sessions whose name matches @fzf_pane_switch_exclude-sessions
        # (a glob such as "phone-*"). Empty by default, so nothing is hidden. Lets a
        # caller exclude derived/mirror sessions without this plugin knowing about them.
        local excl_pat; excl_pat="${_FZJ_EXCL-$(get_tmux_option '@fzf_pane_switch_exclude-sessions' '')}"
        local -a excl=()
        [ -n "${excl_pat}" ] && excl=(-f "#{?#{m:${excl_pat},#{session_name}},0,1}")

        if [[ "${view}" = 'attention' ]]; then
            # Attention is pane-scoped, so this view intentionally flattens the
            # hierarchy and includes marked panes even in single-pane windows.
            # Sort by tmux-attention's priority, then newest marker first.
            tmux list-panes -a "${excl[@]}" -F $'#{session_name}\t#{window_index}\t#{pane_index}\t#{pane_id}\t#{window_name}\t#{pane_current_command}\t#{@agent_pane_attention}\t#{session_id}\t#{@agent_pane_attention_reason}\t#{@pane_name}\t#{@agent_pane_attention_updated_at}\t#{pane_command_running}\t#{pane_command_status}\t#{pane_command_duration}\t#{pane_command_end_time}\t#{@agent_pane_owner}\t#{@agent_pane_summary}' | \
                awk -F'\t' -v pane_icon="${_FZJ_PI}" -v sep="${_FZJ_SEP}" -v cur="${cp}" -v hc="${_FZJ_HC}" -v ac="${_FZJ_AC}" -v ai="${_FZJ_AI}" -v ab="${_FZJ_AB}" -v ar="${_FZJ_AR}" -v ad="${_FZJ_AD}" -v ec="${_FZJ_EC}" -v recent="${_FZJ_RECENT}" -v now="${EPOCHSECONDS:-$(date +%s)}" '
                    function marker_age(updated) {
                        if (updated !~ /^[0-9]+$/ || updated == 0) return ""
                        return fzj_age(now - updated)
                    }'"${_FZJ_CMD_AWK}"'
                    $7=="input" || $7=="blocked" || $7=="review" || $7=="done" {
                        priority = ($7=="input") ? 0 : (($7=="blocked") ? 1 : (($7=="review") ? 2 : 3))
                        updated = ($11 ~ /^[0-9]+$/) ? $11 : 0
                        newest = 9999999999 - updated
                        b = ($4==cur) ? "\033[1;38;2;" hc "m" : ""; r = b!="" ? "\033[0m" : ""
                        state_icon = ($7=="input") ? ai : (($7=="blocked") ? ab : (($7=="review") ? ar : ad))
                        if (state_icon == "") state_icon = pane_icon
                        row_icon = "\033[38;2;" ac "m" state_icon "\033[0m" b
                        label = $1 " " sep " " $5 " " sep " " (($10 != "") ? $10 : $6)
                        rsn = ($9 != "") ? " \033[2m(" $9 ")\033[0m" : ""
                        age = marker_age(updated)
                        age_text = (age != "") ? " \033[2m" age "\033[0m" : ""
                        cmd = cmd_state($12, $13, $14, $15, $16 != "")
                        printf "%d:%010d:%s:%05d:%05d %s %s%s [%s] %s%s%s%s%s%s\n", priority, newest, $8, $2, $3, $4, b, row_icon, $7, label, r, agent_details($17, ""), rsn, age_text, cmd
                    }' | sort | cut -d' ' -f2-
            return
        fi

        # One tmux client for all three lists (`\;` chains the commands, output in
        # order) and one awk, instead of three of each. Each format starts with a
        # row-type tag; awk strips it and re-splits, so $N below match each format.
        # Sessions sort by most recently attached (newest first via inverted
        # timestamp). "${excl[@]}" applies the @fzf_pane_switch_exclude-sessions
        # filter when set.
        # Always list every window beneath its session — including the sole
        # window of a single-window session — so its activity and tmux-attention
        # marker are never hidden. (Panes still collapse when a window has only one.)
        tmux list-sessions "${excl[@]}" -F $'S\t#{session_last_attached}\t#{session_name}\t#{session_id}' \; \
            list-windows -a "${excl[@]}" -F $'W\t#{session_last_attached}\t#{session_name}\t#{window_index}\t#{window_id}\t#{window_name}\t#{window_panes}\t#{session_windows}\t#{window_activity_flag}\t#{@agent_attention}\t#{session_id}\t#{@agent_attention_reason}\t#{@agent_context_active}\t#{pane_command_running}\t#{pane_command_status}\t#{pane_command_duration}\t#{pane_command_end_time}\t#{@agent_pane_owner}\t#{@agent_context_summary}\t#{@agent_context_pr}' \; \
            list-panes -a "${excl[@]}" -F $'P\t#{session_last_attached}\t#{session_name}\t#{window_index}\t#{pane_index}\t#{pane_id}\t#{window_name}\t#{window_panes}\t#{pane_current_command}\t#{pane_unseen_changes}\t#{pane_current_path}\t#{@agent_pane_attention}\t#{session_id}\t#{@agent_pane_attention_reason}\t#{@agent_pane_context_active}\t#{@pane_name}\t#{@agent_pane_context_project}\t#{pane_command_running}\t#{pane_command_status}\t#{pane_command_duration}\t#{pane_command_end_time}\t#{@agent_pane_owner}\t#{@agent_pane_summary}' | \
            awk -F'\t' -v ind="${_FZJ_IN}" -v si="${_FZJ_SI}" -v wi="${_FZJ_WI}" -v pi="${_FZJ_PI}" -v sep="${_FZJ_SEP}" -v cs="${cs}" -v cw="${cw}" -v cp="${cp}" -v hc="${_FZJ_HC}" -v ac="${_FZJ_AC}" -v ai="${_FZJ_AI}" -v ab="${_FZJ_AB}" -v ar="${_FZJ_AR}" -v ad="${_FZJ_AD}" -v aw="${_FZJ_AW}" -v ec="${_FZJ_EC}" -v recent="${_FZJ_RECENT}" -v now="${EPOCHSECONDS:-$(date +%s)}" '
            function state_icon_for(st, working) {
                if (st=="input") return ai
                if (st=="blocked") return ab
                if (st=="review") return ar
                if (st=="done") return ad
                return (working=="1") ? aw : ""
            }
            { t = substr($0, 1, 1); $0 = substr($0, 3) }
            t=="S" {
                ts = 9999999999 - $1
                b = ($3==cs) ? "\033[1;38;2;" hc "m" : ""; r = b!="" ? "\033[0m" : ""
                printf "1:%010d:%s:00000:00000:0 %s %s%s %s%s\n", ts, $3, $3, b, si, $2, r
            }
            t=="W" {
                ts = 9999999999 - $1
                b = ($4==cw) ? "\033[1;38;2;" hc "m" : ""; r = b!="" ? "\033[0m" : ""
                act = ($8=="1") ? " \033[38;2;" ac "m●\033[0m" : ""
                known = ($9=="input" || $9=="blocked" || $9=="review" || $9=="done")
                state_icon = state_icon_for($9, $12)
                row_icon = ind wi
                if (state_icon != "") row_icon = ind "\033[38;2;" ac "m" state_icon "\033[0m" b
                rsn = (known && $11!="") ? " \033[2m(" $11 ")\033[0m" : ""
                # A single-pane window has no pane row, so it carries the command
                # state of that pane (pane formats resolve to the active pane).
                cmd = ($6 == "1") ? cmd_state($13, $14, $15, $16, $12 == "1" || $17 != "") : ""
                # Window names are deliberate, stable human labels. Agent context still
                # controls the working icon, but it does not replace the chosen name.
                printf "1:%010d:%s:%05d:00000:1 %s %s%s %s %s %s%s%s%s%s%s\n", ts, $10, $3, $4, b, row_icon, $2, sep, $5, r, agent_details($18, $19), act, rsn, cmd
            }
            t=="P" && $7 > 1 {
                ts = 9999999999 - $1
                b = ($5==cp) ? "\033[1;38;2;" hc "m" : ""; r = b!="" ? "\033[0m" : ""
                act = ($9=="1") ? " \033[38;2;" ac "m●\033[0m" : ""
                known = ($11=="input" || $11=="blocked" || $11=="review" || $11=="done")
                state_icon = state_icon_for($11, $14)
                row_icon = ind ind pi
                if (state_icon != "") row_icon = ind ind "\033[38;2;" ac "m" state_icon "\033[0m" b
                rsn = (known && $13!="") ? " \033[2m(" $13 ")\033[0m" : ""
                # A pane running an agent is identified by its ticket; otherwise keep the
                # existing custom pane name, then the running command.
                label = $2 " " sep " " (($14=="1" && $16!="") ? $16 : (($15 != "") ? $15 : $8))
                cmd = cmd_state($17, $18, $19, $20, $14 == "1" || $21 != "")
                printf "1:%010d:%s:%05d:%05d:2 %s %s%s %s%s%s%s%s%s\n", ts, $12, $3, $4, $5, b, row_icon, label, r, agent_details($22, ""), act, rsn, cmd
            }'"${_FZJ_CMD_AWK}" | sort | cut -d' ' -f2-
    }
    # Export get_tmux_option too: the reload() bindings run _fzj_list in a fresh
    # bash, which otherwise lacks it and silently drops the session-exclusion
    # filter after any kill/rename/new/detach action.
    export -f _fzj_list get_tmux_option

    local full_hdr='  ctrl-a : all / attention\n  ctrl-x : kill\n  ctrl-r : rename\n  ctrl-n : new\n  ctrl-d : detach\n  ctrl-p : toggle preview\n  ?      : close'
    local short_hdr=''
    [[ "${has_border_styling}" = false ]] && short_hdr='  ctrl-a: view  ctrl-p: preview  ?: help'
    local _help_state _view_state
    local _state_dir
    _state_dir=$(mktemp -d)
    _help_state="${_state_dir}/help"
    _view_state="${_state_dir}/view"
    : > "${_help_state}"; : > "${_view_state}"
    printf '%s\n' "${initial_view}" > "${_view_state}"
    export _FZJ_VIEW_FILE="${_view_state}"
    # shellcheck disable=SC2064  # bake the path in now; the var is local
    trap "rm -rf '${_state_dir}'" EXIT INT TERM
    local action_cmd toggle_cmd
    action_cmd="$(shell_quote "${BASH_SOURCE[0]}") --action"
    toggle_cmd="$(shell_quote "${BASH_SOURCE[0]}") --toggle-view $(shell_quote "${_view_state}") $(shell_quote "${has_border_styling}")"

    [[ -n "${short_hdr}" ]] && fzf_args+=(--header "${short_hdr}")
    fzf_args+=(
        --bind "?:transform(if [ \"\$(cat '${_help_state}')\" = 1 ]; then echo 0 > '${_help_state}'; echo 'change-header(${short_hdr})'; else echo 1 > '${_help_state}'; echo 'change-header(${full_hdr})'; fi)"
        --bind "ctrl-a:transform(${toggle_cmd})"
        --bind "ctrl-d:execute-silent(${action_cmd} detach {1})+reload(bash -c _fzj_list)"
        --bind 'ctrl-p:toggle-preview'
    )
    if [[ "${has_border_styling}" = true ]]; then
        # Kill/rename/new ask for input in the search box itself (see
        # print_prompt_action): the list stays visible and reloads on submit.
        local prompt_cmd has_ghost=false
        fzf_at_least '0.61.0' && has_ghost=true
        : > "${_state_dir}/prompt"
        prompt_cmd="$(shell_quote "${BASH_SOURCE[0]}") --prompt $(shell_quote "${_state_dir}/prompt") ${input_hidden} ${has_ghost}"
        fzf_args+=(
            --bind "ctrl-x:transform(${prompt_cmd} begin kill {1})"
            --bind "ctrl-r:transform(${prompt_cmd} begin rename {1})"
            --bind "ctrl-n:transform(${prompt_cmd} begin new {1})"
            --bind "enter:transform(${prompt_cmd} submit {q})"
            --bind "esc:transform(${prompt_cmd} cancel)"
        )
    else
        # Older fzf can't relabel the input, so prompt on the bare terminal.
        fzf_args+=(
            --bind "ctrl-x:execute(${action_cmd} kill {1})+reload(bash -c _fzj_list)"
            --bind "ctrl-r:execute(${action_cmd} rename {1})+reload(bash -c _fzj_list)"
            --bind "ctrl-n:execute(${action_cmd} new {1})+reload(bash -c _fzj_list)"
        )
    fi

    local -a switch_client=()
    if [[ -n "${_FZJ_POPUP_CLIENT:-}" ]]; then
        # Already inside the popup the key binding opened, so fzf runs here and the
        # list streams straight into it: fzf draws while tmux is still listing.
        # Switch the client that pressed the key, not tmux's best guess.
        switch_client=(-c "${_FZJ_POPUP_CLIENT}")
        pane=$(_fzj_list "${cur_fields#* }" | SHELL=/bin/sh fzf --border "${fzf_args[@]}")
        fzj_switch_to "${pane%% *}"
        return 0
    fi

    local initial_list
    initial_list="$(_fzj_list "${cur_fields#* }")"
    if [[ "${initial_view}" = 'attention' && -z "${initial_list}" ]]; then
        tmux display-message 'No agents need attention'
        return 0
    fi

    local popup_w popup_h
    local used_popup=false
    if [[ "${_FZJ_NATIVE_POPUP-$(get_tmux_option '@fzf_pane_switch_native-popup' 'off')}" != 'on' ]] &&
        parse_popup_spec "${3}"; then
        # Drive the popup ourselves. `fzf --tmux` costs ~100ms more: an outer fzf
        # plus a wrapper script before the inner fzf even starts.
        popup_w="${_fzj_popup_w}" popup_h="${_fzj_popup_h}"
        printf '%s\n' "${initial_list}" > "${_state_dir}/in"
        write_popup_launcher "${_state_dir}" "${fzf_args[@]}"
        tmux display-popup -B -E -x C -y C -w "${popup_w}" -h "${popup_h}" bash "${_state_dir}/run.sh" 2>/dev/null || true
        # The launcher drops a marker when it starts. No marker means the popup
        # never opened (e.g. no attached client), so use `fzf --tmux` below.
        if [[ -e "${_state_dir}/ran" ]]; then
            used_popup=true
            pane="$(<"${_state_dir}/out")"
        fi
    fi
    if [[ "${used_popup}" = false ]]; then
        pane=$(
            printf '%s\n' "${initial_list}" |
            SHELL=/bin/sh fzf --tmux "${3}" "${fzf_args[@]}"
        )
    fi

    fzj_switch_to "${pane%% *}"
}

# Switch to the picked target. ${switch_client[@]} (a local of select_pane,
# visible via dynamic scoping) optionally names the client to switch.
function fzj_switch_to() {
    local target="${1}"
    case "${target}" in
        \$*|@*)
            tmux switch-client "${switch_client[@]}" -t "${target}"
            ;;
        %*)
            # switch-client moves to the pane's session; select-window and
            # select-pane ensure focus lands on that exact pane. One tmux client
            # for all three.
            tmux switch-client "${switch_client[@]}" -t "${target}" \; \
                select-window -t "${target}" \; select-pane -t "${target}"
            ;;
        *)
            # Empty or unrecognized target (e.g. fzf was cancelled with Esc):
            # the picker runs in a popup (display-popup or `fzf --tmux`), so the client never
            # left the current pane and there's nothing to switch back to.
            ;;
    esac
}

# Write ${1}/run.sh, which the popup executes: it restores the environment and
# exported functions fzf's reload() bindings need (the popup process inherits
# tmux's environment, not ours), then runs fzf reading ${1}/in, writing ${1}/out.
# Remaining arguments are the fzf arguments.
function write_popup_launcher() {
    local dir="${1}" var
    shift
    {
        printf '#!/usr/bin/env bash\n'
        printf ': > %q\n' "${dir}/ran"
        printf 'export PATH=%q\n' "${PATH}"
        for var in $(compgen -v _FZJ_) FZF_DEFAULT_OPTS FZF_DEFAULT_COMMAND; do
            [[ -n "${!var+x}" ]] && printf 'export %s=%q\n' "${var}" "${!var}"
        done
        declare -f _fzj_list get_tmux_option
        printf 'export -f _fzj_list get_tmux_option\n'
        printf 'SHELL=/bin/sh exec fzf --border'
        printf ' %q' "$@"
        printf ' < %q > %q\n' "${dir}/in" "${dir}/out"
    } > "${dir}/run.sh"
    : > "${dir}/out"
}

function target_type() {
    local target="${1}"
    case "${target}" in
        \$*) printf "session\n" ;;
        %*) printf "pane\n" ;;
        @*) printf "window\n" ;;
        *) printf "unknown\n" ;;
    esac
}

function action_kill() {
    local target="${1}"
    local type
    type="$(target_type "${target}")"

    case "${type}" in
        session|window|pane) ;;
        *) return 1 ;;
    esac

    local confirm="${2-}"
    if [[ $# -lt 2 ]]; then
        printf "Kill %s %s? [y/N]: " "${type}" "${target}"
        read -r confirm
    fi
    case "${confirm}" in
        y|Y|yes|YES) ;;
        *) return 0 ;;
    esac

    case "${type}" in
        session) tmux kill-session -t "${target}" ;;
        pane) tmux kill-pane -t "${target}" ;;
        window) tmux kill-window -t "${target}" ;;
    esac
}

# The optional second argument supplies the name instead of reading it from
# the terminal (the in-picker prompt passes it).
function action_rename() {
    local target="${1}"
    local current_name new_name="${2-}" ask=true
    [[ $# -ge 2 ]] && ask=false

    case "$(target_type "${target}")" in
        session)
            current_name=$(tmux display-message -p -t "${target}" '#{session_name}')
            "${ask}" && { printf "Rename session [%s]: " "${current_name}"; read -r new_name; }
            [[ -n "${new_name}" ]] && tmux rename-session -t "${target}" "${new_name}"
            ;;
        pane)
            current_name=$(tmux display-message -p -t "${target}" '#{@pane_name}')
            "${ask}" && { printf "Rename pane [%s]: " "${current_name}"; read -r new_name; }
            if [[ -n "${new_name}" ]]; then
                tmux set-option -p -t "${target}" @pane_name "${new_name}"
                tmux select-pane -t "${target}" -T "${new_name}"
            fi
            ;;
        window)
            current_name=$(tmux display-message -p -t "${target}" '#{window_name}')
            "${ask}" && { printf "Rename window [%s]: " "${current_name}"; read -r new_name; }
            [[ -n "${new_name}" ]] && tmux rename-window -t "${target}" "${new_name}"
            ;;
    esac
}

function action_new() {
    local target="${1}"
    local session_name window_target new_name="${2-}" ask=true
    [[ $# -ge 2 ]] && ask=false

    case "$(target_type "${target}")" in
        session)
            "${ask}" && { printf "New session name: "; read -r new_name; }
            [[ -n "${new_name}" ]] && tmux new-session -d -s "${new_name}"
            ;;
        pane)
            window_target=$(tmux display-message -p -t "${target}" '#{session_name}:#{window_index}')
            tmux split-window -t "${window_target}" -d
            ;;
        window)
            session_name=$(tmux display-message -p -t "${target}" '#{session_name}')
            "${ask}" && { printf "New window name: "; read -r new_name; }
            if [[ -n "${new_name}" ]]; then
                tmux new-window -t "${session_name}:" -n "${new_name}" -d
            else
                tmux new-window -t "${session_name}:" -d
            fi
            ;;
    esac
}

function action_detach() {
    local target="${1}"
    [[ "$(target_type "${target}")" = "session" ]] && tmux detach-client -s "${target}"
}

function run_action() {
    local action="${1}"
    local target="${2}"

    [[ -n "${target}" ]] || return 0

    case "${action}" in
        kill) action_kill "${target}" ;;
        rename) action_rename "${target}" ;;
        new) action_new "${target}" ;;
        detach) action_detach "${target}" ;;
        *) return 1 ;;
    esac
}

function usage() {
    cat <<EOF
Usage:
  ${0##*/} [--version|--fixture|--fixture-fzf|--test]
  ${0##*/} [--view all|attention] [--test]
  ${0##*/} --action <kill|rename|new|detach> <target>
  ${0##*/} <preview-pane> <preview-min-width> <fzf-window-position> <preview-window-position> <session-icon> <window-icon> <pane-icon> <indent> <separator> <highlight-color> <activity-color>

Run with no arguments to resolve the @fzf_pane_switch_* options, the same way
the key binding does. Passing all eleven positionally overrides that.
EOF
}

function print_toggle_view_action() {
    local state_file="${1}" has_border_styling="${2}" current_view next_view next_label

    [[ -f "${state_file}" && ! -L "${state_file}" ]] || return 1
    current_view="$(<"${state_file}")"
    case "${current_view}" in
        all)
            next_view='attention'
            next_label=' Attention '
            ;;
        attention)
            next_view='all'
            next_label=' Tmux '
            ;;
        *) return 1 ;;
    esac

    printf '%s\n' "${next_view}" > "${state_file}"
    printf 'reload(bash -c _fzj_list)'
    if [[ "${has_border_styling}" = 'true' ]]; then
        printf '+change-list-label(%s)' "${next_label}"
    fi
    printf '\n'
}

# Print fzf action ${1} with argument ${2}, wrapped in a delimiter pair the
# argument doesn't contain (names may hold parentheses). Prints nothing if
# every pair collides.
function fzf_action() {
    local name="${1}" value="${2}" pair
    for pair in '()' '[]' '{}' '<>' '~~' '!!' '@@' '##' '%%' '^^' '**' '||'; do
        if [[ "${value}" != *"${pair:0:1}"* && "${value}" != *"${pair:1:1}"* ]]; then
            printf '%s%s%s%s' "${name}" "${pair:0:1}" "${value}" "${pair:1:1}"
            return
        fi
    done
}

# Join fzf actions (skipping empty ones) with '+' and print them.
function print_actions() {
    local out='' a
    for a in "$@"; do
        [[ -n "${a}" ]] && out+="${out:++}${a}"
    done
    printf '%s\n' "${out}"
}

# The in-picker prompt for kill/rename/new, driven by fzf transform() bindings.
# `begin <verb> <target>` turns the search box into a labelled input (search
# off, optionally pre-filled) and records the pending action in ${state_file};
# `submit <query>` applies it, then restores the search box and reloads the
# list; `cancel` just restores. With no pending action, submit and cancel
# behave like plain enter/esc (accept/abort).
function print_prompt_action() {
    local state_file="${1}" input_hidden="${2}" has_ghost="${3}" step="${4}"
    shift 4
    [[ -f "${state_file}" && ! -L "${state_file}" ]] || return 1

    local -a restore=(
        "$(fzf_action change-input-label ' Search (? for help) ')"
        enable-search clear-query
    )
    [[ "${has_ghost}" = true ]] && restore+=("$(fzf_action change-ghost 'type to search...')")
    [[ "${input_hidden}" = true ]] && restore+=(hide-input)

    local verb target type label ghost='' query=''
    case "${step}" in
        begin)
            verb="${1}" target="${2}"
            type="$(target_type "${target}")"
            [[ "${type}" = unknown ]] && return 0
            case "${verb}" in
                kill)
                    label=" Kill ${type} $(target_display_name "${target}")? "
                    ghost='type y and press enter to confirm'
                    ;;
                rename)
                    label=" Rename ${type} (enter: save, esc: cancel) "
                    ghost="new ${type} name"
                    case "${type}" in
                        session) query="$(tmux display-message -p -t "${target}" '#{session_name}')" ;;
                        window) query="$(tmux display-message -p -t "${target}" '#{window_name}')" ;;
                        pane) query="$(tmux display-message -p -t "${target}" '#{@pane_name}')" ;;
                    esac
                    ;;
                new)
                    if [[ "${type}" = pane ]]; then
                        # Splitting needs no name: do it now.
                        action_new "${target}" >/dev/null 2>&1
                        print_actions 'reload(bash -c _fzj_list)'
                        return 0
                    fi
                    label=" New ${type} (enter: create, esc: cancel) "
                    ghost="${type} name"
                    ;;
                *) return 1 ;;
            esac
            printf '%s %s\n' "${verb}" "${target}" > "${state_file}"
            local -a begin=()
            [[ "${input_hidden}" = true ]] && begin+=(show-input)
            begin+=(disable-search "$(fzf_action change-input-label "${label}")")
            [[ "${has_ghost}" = true ]] && begin+=("$(fzf_action change-ghost "${ghost}")")
            begin+=("$(fzf_action change-query "${query}")")
            print_actions "${begin[@]}"
            ;;
        submit)
            local pending err
            pending="$(<"${state_file}")"
            if [[ -z "${pending}" ]]; then
                print_actions accept
                return 0
            fi
            verb="${pending%% *}" target="${pending#* }" query="${1-}"
            case "${verb}" in
                kill) err="$(action_kill "${target}" "${query}" 2>&1)" ;;
                rename) [[ -z "${query}" ]] || err="$(action_rename "${target}" "${query}" 2>&1)" ;;
                new)
                    # An empty name means "never mind" for a session; a window
                    # just gets tmux's automatic name, as before.
                    if [[ -n "${query}" || "$(target_type "${target}")" = window ]]; then
                        err="$(action_new "${target}" "${query}" 2>&1)"
                    fi
                    ;;
            esac
            if [[ -n "${err}" ]]; then
                # e.g. "duplicate session": keep the prompt open, show why.
                print_actions "$(fzf_action change-input-label " ${err%%$'\n'*} ")"
                return 0
            fi
            : > "${state_file}"
            print_actions "${restore[@]}" 'reload(bash -c _fzj_list)'
            ;;
        cancel)
            if [[ -z "$(<"${state_file}")" ]]; then
                print_actions abort
                return 0
            fi
            : > "${state_file}"
            print_actions "${restore[@]}"
            ;;
        *) return 1 ;;
    esac
}

# A short human name for a target, for prompt labels.
function target_display_name() {
    case "$(target_type "${1}")" in
        session) tmux display-message -p -t "${1}" '#{session_name}' ;;
        window) tmux display-message -p -t "${1}" '#{session_name} / #{window_name}' ;;
        pane) tmux display-message -p -t "${1}" '#{session_name} / #{?#{@pane_name},#{@pane_name},#{pane_current_command}}' ;;
    esac
}

function vercomp() {
  local v1="$1"
  local v2="$2"

  IFS='.' read -r -a ver1 <<< "$v1"
  IFS='.' read -r -a ver2 <<< "$v2"

  for i in 0 1 2; do
    local num1="${ver1[i]:-0}"
    local num2="${ver2[i]:-0}"
    # Strip any non-numeric suffix (e.g. a packager's "0.65.1-1") so the
    # arithmetic comparison below never chokes on a build-metadata tag.
    num1="${num1%%[!0-9]*}"; num1="${num1:-0}"
    num2="${num2%%[!0-9]*}"; num2="${num2:-0}"

    if (( num1 > num2 )); then
      return 1
    elif (( num1 < num2 )); then
      return 2
    fi
  done

  return 0
}

# True when the detected fzf version (${fzf_version}, a local of the calling
# select_pane, visible here via bash dynamic scoping) is >= the given minimum.
# vercomp returns 1 only when its first argument is the newer version.
function fzf_at_least() {
    vercomp "$1" "${fzf_version}"
    [[ $? -ne 1 ]]
}

function print_fixture() {
    local session_icon="${default_session_icon}" window_icon="${default_window_icon}" pane_icon="${default_pane_icon}"
    local indent="${default_indent}" separator="${default_separator}"
    local highlight_color="${default_highlight_color}" activity_color="${default_activity_color}"
    local reset=$'\033[0m'
    local highlight=$'\033[1;38;2;166;227;161m'
    local activity=$'\033[38;2;249;226;175m'
    local dim=$'\033[2m'

    printf "\$1 %s%s workspace%s\n" "${highlight}" "${session_icon}" "${reset}"
    printf "@1 %s workspace %s dashboard%s %s●%s\n" "${highlight}${indent}${activity}${default_attention_icon_input}${reset}${highlight}" "${separator}" "${reset}" "${activity}" "${reset}"
    printf "%%1 %s workspace %s api-agent%s %s(task_running)%s\n" "${highlight}${indent}${indent}${activity}${default_attention_icon_input}${reset}${highlight}" "${separator}" "${reset}" "${dim}" "${reset}"
    printf "%%2 %s workspace %s codex\n" "${indent}${indent}${activity}${default_attention_icon_working}${reset}" "${separator}"
    printf "%%3 %s workspace %s fish\n" "${indent}${indent}${pane_icon}" "${separator}"
    printf "@2 %s project %s api %s(approval_required)%s\n" "${indent}${window_icon}" "${separator}" "${dim}" "${reset}"
    printf "@3 %s project %s review\n" "${indent}${activity}${default_attention_icon_review}${reset}" "${separator}"
    printf "@5 %s project %s active-agent\n" "${indent}${activity}${default_attention_icon_working}${reset}" "${separator}"
    printf "\$2 %s archive\n" "${session_icon}"
    printf "@4 %s archive %s done\n" "${indent}${window_icon}" "${separator}"
}

if [[ "${1:-}" == '--version' ]]; then
    cat "${_FZJ_DIR}/VERSION"
    exit
fi

if [[ "${1:-}" == '--fixture' ]]; then
    print_fixture
    exit
fi

if [[ "${1:-}" == '--fixture-fzf' ]]; then
    print_fixture | fzf --ansi --with-nth=2.. --reverse
    exit
fi

if [[ "${1:-}" == '--toggle-view' ]]; then
    if [[ $# -ne 3 ]]; then
        usage >&2
        exit 2
    fi
    print_toggle_view_action "${2}" "${3}"
    exit
fi

command -v tmux >/dev/null 2>&1 || { echo "tmux not found"; exit 1; }

if [[ "${1:-}" == '--prompt' ]]; then
    if [[ $# -lt 5 ]]; then
        usage >&2
        exit 2
    fi
    shift
    print_prompt_action "$@"
    exit
fi

if [[ "${1:-}" == '--action' ]]; then
    if [[ $# -ne 3 ]]; then
        usage >&2
        exit 2
    fi
    run_action "${2}" "${3}"
    exit
fi

command -v fzf >/dev/null 2>&1 || { echo "fzf not found"; exit 1; }

initial_view='all'
if [[ "${1:-}" == '--view' ]]; then
    if [[ $# -lt 2 ]]; then
        usage >&2
        exit 2
    fi
    initial_view="${2}"
    shift 2
elif [[ "${1:-}" == --view=* ]]; then
    initial_view="${1#--view=}"
    shift
fi

case "${initial_view}" in
    all|attention) ;;
    *)
        printf 'Unknown picker view: %s\n' "${initial_view}" >&2
        usage >&2
        exit 2
        ;;
esac

# --test is an alias of the no-argument invocation: both resolve the
# @fzf_pane_switch_* options exactly as select_pane.tmux does when it builds the
# key binding, so running this script directly and pressing the bound key render
# identically. Eleven arguments come from select_pane.tmux and pass through
# positionally unchanged.
if [[ $# -eq 0 || "${1:-}" == '--test' ]]; then
    resolve_fzj_options
    resolved_args=()
    while IFS= read -r resolved_arg; do
        resolved_args+=("${resolved_arg}")
    done < <(fzj_option_args)
    select_pane "${resolved_args[@]}" "${initial_view}"
elif [[ $# -eq 11 ]]; then
    select_pane "$@" "${initial_view}"
else
    usage >&2
    exit 2
fi
