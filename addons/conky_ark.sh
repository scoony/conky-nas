#!/bin/bash

#######################
## Scoony Fix because Ubuntu 22.04 doesn't use the proper version of nodejs, nodejs v16+ required
##nodejs manual install required and "use" the installed version
##export NVM_DIR="$([ -z "${XDG_CONFIG_HOME-}" ] && printf %s "${HOME}/.nvm" || printf %s "${XDG_CONFIG_HOME}/nvm")"
##[-s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
##nvm use 24

#######################
## Load NVM when available; GameDig requires Node.js 16.20 or newer.
if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
  NVM_DIR="$XDG_CONFIG_HOME/nvm"
else
  NVM_DIR="$HOME/.nvm"
fi
export NVM_DIR
# shellcheck source=/dev/null
[[ -s "$NVM_DIR/nvm.sh" ]] && source "$NVM_DIR/nvm.sh"


#######################
## Generating script variables and basics
script_name=$(basename "$0" | cut -d'.' -f1)
script_name_cap=${script_name^^}
script_name_full=$(basename "$0")
script_bin="$0"
script_conf="$HOME/.conky/conky-nas.conf"
script_remote="https://raw.githubusercontent.com/scoony/conky-nas/main/addons/$script_name_full"
script_folder="$HOME/.config/$script_name"
mkdir -p "$script_folder" || exit 1

SERVER_LIST_URL="https://cdn2.arkdedicated.com/servers/asa/officialserverlist.json"
DYNAMIC_CONFIG_URL="https://cdn2.arkdedicated.com/asa/dynamicconfig.ini"
OUTPUT_DIR="$HOME/.conky"
OUTPUT_FILE="$OUTPUT_DIR/$script_name.games.ext"
STATE_DIR="$script_folder/state"
QUERY_TIMEOUT=10
QUERY_ATTEMPTS=2

font_awesome_ark="\uf8bc"
mui_ark_title="ARK SURVIVAL ASCENDED"
smart_glyph="\uf0c8"


#### Check local language and apply MUI
os_language=$(locale | grep LANG | sed -n '1p' | cut -d= -f2 | cut -d_ -f1)
if [[ -f "$HOME/.conky/MUI/$os_language.lang" ]]; then
  source "$HOME/.conky/MUI/$os_language.lang"
else
  source "$HOME/.conky/MUI/en.lang"
fi

#######################
## Check if this script is running
lock_file="$script_folder/$script_name.lock"
exec 200>"$lock_file"

if ! flock -n 200; then
    echo "Script already running..."
    exit 1
fi

#######################
## Advanced command arguments
die() { echo "$*" >&2; exit 2; }  # complain to STDERR and exit with error
needs_arg() { if [ -z "$OPTARG" ]; then die "No arg for --$OPT option"; fi; }
needs_long_arg() {
  if [[ -z "$OPTARG" ]] && (( OPTIND <= $# )); then
    OPTARG="${!OPTIND}"
    ((OPTIND++))
  fi
  needs_arg
}

#######################
## Script configuration
settings_variables=( ark_servers ark_push_token_app ark_push_target ark_GameUserSettings ark_last_joined )
touch "$script_conf"
chmod 600 "$script_conf"

for script_variable in "${settings_variables[@]}"; do
  if ! grep -qE "^[[:space:]]*${script_variable}[[:space:]]*=" "$script_conf"; then
    case "$script_variable" in
      ark_GameUserSettings)
        printf "%s=\"\"  ## mettre l'ID du doc sur Drive\n" "$script_variable" >> "$script_conf"
        ;;
      ark_last_joined)
        printf '%s=\n' "$script_variable" >> "$script_conf"
        ;;
      *)
        printf '%s=""\n' "$script_variable" >> "$script_conf"
        ;;
    esac
  fi
done

# shellcheck source=/dev/null
source "$script_conf"

save_last_joined_session() {
  local ini_file=$1 line value='' config_tmp written=0
  local version_suffix_regex='^(.*)[[:space:]]+-[[:space:]]+\(v[^)]*\)[[:space:]]*$'

  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    if [[ "$line" =~ ^[[:space:]]*LastJoinedSessionPerCategory[[:space:]]*=[[:space:]]*(.*)$ ]]; then
      value=${BASH_REMATCH[1]}
      break
    fi
  done < "$ini_file"

  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  if [[ "$value" == \"*\" ]]; then
    value=${value#\"}
    value=${value%\"}
  fi
  if [[ "$value" =~ $version_suffix_regex ]]; then
    value=${BASH_REMATCH[1]}
  fi
  value=${value%"${value##*[![:space:]]}"}

  if [[ ! "$value" =~ ^[[:alnum:]_.+-]+$ ]]; then
    printf 'Erreur: première valeur LastJoinedSessionPerCategory absente ou invalide.\n' >&2
    return 1
  fi

  config_tmp=$(mktemp "$script_folder/.${script_name}.conf.XXXXXX") || die 'Unable to create config temporary file'
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*ark_last_joined[[:space:]]*= ]]; then
      if (( ! written )); then
        printf 'ark_last_joined=%s\n' "$value" >> "$config_tmp"
        written=1
      fi
    else
      printf '%s\n' "$line" >> "$config_tmp"
    fi
  done < "$script_conf"
  (( written )) || printf 'ark_last_joined=%s\n' "$value" >> "$config_tmp"

  chmod 600 "$config_tmp"
  mv -f "$config_tmp" "$script_conf"
  ark_last_joined=$value
}

update_server_list() {
  local action=$1
  local requested_server=$2
  local server found=0 new_value config_tmp line written=0
  local -a current_servers updated_servers

  if [[ ! "$requested_server" =~ ^[[:alnum:]_.+-]+$ ]]; then
    die "Invalid server name: $requested_server"
  fi

  IFS='|' read -r -a current_servers <<< "${ark_servers:-}"
  for server in "${current_servers[@]}"; do
    [[ -n "$server" ]] || continue
    if [[ "${server,,}" == "${requested_server,,}" ]]; then
      found=1
      [[ "$action" == 'remove' ]] && continue
    fi
    updated_servers+=("$server")
  done

  if [[ "$action" == 'add' ]]; then
    if (( found )); then
      echo "ark_servers already contains: $requested_server"
      return 0
    fi
    updated_servers+=("$requested_server")
  elif (( ! found )); then
    echo "ark_servers does not contain: $requested_server"
    return 0
  elif (( ${#updated_servers[@]} == 0 )); then
    die 'At least one server must remain in ark_servers'
  fi

  new_value=$(IFS='|'; echo "${updated_servers[*]}")
  config_tmp=$(mktemp "$script_folder/.${script_name}.conf.XXXXXX") || die 'Unable to create config temporary file'

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*ark_servers[[:space:]]*= ]]; then
      if (( ! written )); then
        printf 'ark_servers="%s"\n' "$new_value" >> "$config_tmp"
        written=1
      fi
    else
      printf '%s\n' "$line" >> "$config_tmp"
    fi
  done < "$script_conf"

  chmod 600 "$config_tmp"
  mv -f "$config_tmp" "$script_conf"
  echo "servers updated: $new_value"
}

manage_cron() {
  local action=${1:-status}
  local cron_tmp cron_line cron_found=0 cron_enabled=0

  command -v crontab >/dev/null 2>&1 || die 'crontab is not installed'
  cron_tmp=$(mktemp "$script_folder/.${script_name}.cron.XXXXXX") || die 'Unable to create cron temporary file'
  crontab -l > "$cron_tmp" 2>/dev/null || :

  while IFS= read -r cron_line; do
    if [[ "$cron_line" == *"$script_name"* ]]; then
      cron_found=1
      [[ "$cron_line" =~ ^[[:space:]]*# ]] || cron_enabled=1
    fi
  done < "$cron_tmp"

  case "$action" in
    status|'')
      if (( ! cron_found )); then
        echo 'Script is not present in cron'
      elif (( cron_enabled )); then
        echo 'Script is currently enabled in cron'
      else
        echo 'Script is currently disabled in cron'
      fi
      ;;
    enable)
      if (( ! cron_found )); then
        rm -f "$cron_tmp"
        die 'Script is not present in cron'
      fi
      sed -i -E "/$script_name/s/^[[:space:]]*#[[:space:]]?//" "$cron_tmp"
      crontab "$cron_tmp" || { rm -f "$cron_tmp"; die 'Unable to update cron'; }
      echo 'Script enabled in cron'
      ;;
    disable)
      if (( ! cron_found )); then
        rm -f "$cron_tmp"
        die 'Script is not present in cron'
      fi
      sed -i -E "/$script_name/{/^[[:space:]]*#/!s/^/#/;}" "$cron_tmp"
      crontab "$cron_tmp" || { rm -f "$cron_tmp"; die 'Unable to update cron'; }
      echo 'Script disabled in cron'
      ;;
    *)
      rm -f "$cron_tmp"
      die "Invalid status action: $action (expected: status, enable or disable)"
      ;;
  esac

  rm -f "$cron_tmp"
}

while getopts 'eush-:' OPT; do
  if [[ "$OPT" == '-' ]]; then
    OPT="${OPTARG%%=*}"
    OPTARG="${OPTARG#"$OPT"}"
    OPTARG="${OPTARG#=}"
  fi

  case "$OPT" in
    h|help)
      echo -e "\033[1m$script_name_cap - help\033[0m"
      echo
      echo "Usage: $script_bin [option]"
      echo
      echo 'Available options:'
      echo ' -h or --help                         : this help menu'
      echo ' -u or --update                       : update this script'
      echo ' -e [editor] or --edit-config[=editor]: edit config file (default: nano)'
      echo ' -s [action] or --status[=action]     : status/enable/disable the script in cron'
      echo ' --add-server=[name]                  : add a server to servers'
      echo ' --remove-server=[name]               : remove a server from servers'
      exit 0
      ;;
    add-server)
      needs_long_arg "$@"
      update_server_list add "$OPTARG"
      exit 0
      ;;
    remove-server)
      needs_long_arg "$@"
      update_server_list remove "$OPTARG"
      exit 0
      ;;
    u|update)
      echo -e "\033[1m$script_name_cap - Update initiated\033[0m"
      read -r -n 1 -p 'Do you want to proceed [y/N]: ' answer
      echo
      if [[ "$answer" == [yY] ]]; then
        this_script=$(realpath -s "$0")
        update_tmp=$(mktemp "$script_folder/.${script_name}.update.XXXXXX") || die 'Unable to create update temporary file'
        if curl -fsSL --max-time 20 "$script_remote" -o "$update_tmp"; then
          chmod --reference="$this_script" "$update_tmp" 2>/dev/null || chmod +x "$update_tmp"
          mv -f "$update_tmp" "$this_script"
          echo 'Update completed'
        else
          rm -f "$update_tmp"
          die 'Script unavailable online'
        fi
      else
        echo 'Nothing was done'
      fi
      exit 0
      ;;
    e|edit-config)
      editor=${OPTARG:-}
      if [[ -z "$editor" && $OPTIND -le $# && "${!OPTIND}" != -* ]]; then
        editor=${!OPTIND}
      fi
      editor=${editor:-nano}
      command -v "$editor" >/dev/null 2>&1 || die "There is no software called '$editor' installed"
      "$editor" "$script_conf"
      exit 0
      ;;
    s|status)
      status_action=${OPTARG:-}
      if [[ -z "$status_action" && $OPTIND -le $# && "${!OPTIND}" != -* ]]; then
        status_action=${!OPTIND}
      fi
      manage_cron "${status_action:-status}"
      exit 0
      ;;
    ??*) die "Illegal option --$OPT" ;;
    ?) exit 2 ;;
  esac
done
shift $((OPTIND - 1))

if [[ -z "${ark_servers:-}" ]]; then
  rm -f "$OUTPUT_FILE" >/dev/null 2>&1
  die "ark_servers is empty in $script_conf"
fi

for command in curl jq gamedig timeout; do
  if ! command -v "$command" >/dev/null 2>&1; then
    printf 'Erreur: commande requise introuvable: %s\n' "$command" >&2
    exit 1
  fi
done

if ! mkdir -p "$OUTPUT_DIR" "$STATE_DIR"; then
  printf 'Erreur: impossible de créer les répertoires de sortie ou d’état.\n' >&2
  exit 1
fi

server_list=$(mktemp) || exit 1
output_tmp=$(mktemp "$OUTPUT_DIR/.conky_ark.ext.XXXXXX") || exit 1
trap 'rm -f "$server_list" "$output_tmp"' EXIT

xp_multiplier=''
if dynamic_config=$(curl -fsSL --retry 2 --connect-timeout 5 --max-time 30 "$DYNAMIC_CONFIG_URL"); then
  while IFS= read -r line; do
    line=${line%$'\r'}
    if [[ "$line" =~ ^[[:space:]]*XPMultiplier[[:space:]]*=[[:space:]]*([0-9]+([.][0-9]+)?)[[:space:]]*$ ]]; then
      xp_multiplier=${BASH_REMATCH[1]}
      break
    fi
  done <<< "$dynamic_config"

  if [[ -z "$xp_multiplier" ]]; then
    printf 'Avertissement: taux XPMultiplier absent ou invalide.\n' >&2
  fi
else
  printf 'Avertissement: impossible de récupérer les taux ARK.\n' >&2
fi

if [[ "$xp_multiplier" =~ ^([0-9]+)\.0+$ ]]; then
  xp_multiplier=${BASH_REMATCH[1]}
fi

rate_title=''
[[ -n "$xp_multiplier" ]] && rate_title=" \${voffset 3}\${execbar 1,4 echo 100}\${voffset -3} ${font_standard}${mui_ark_rate}${xp_multiplier}"
echo -e "\${font ${font_awesome_font}}${font_awesome_ark}\${font}\${goto 35} ${font_title}${mui_ark_title}${rate_title} ${font_title}\${hr 2}" >> "$output_tmp"

if ! curl -fsSL --retry 2 --connect-timeout 5 --max-time 30 "$SERVER_LIST_URL" -o "$server_list"; then
  printf 'Erreur: impossible de récupérer la liste officielle des serveurs.\n' >&2
  exit 1
fi

if ! jq -e 'type == "array"' "$server_list" >/dev/null 2>&1; then
  printf 'Erreur: la liste officielle reçue est invalide.\n' >&2
  exit 1
fi

format_duration() {
  local seconds=$1
  local days hours minutes

  (( seconds < 0 )) && seconds=0
  days=$((seconds / 86400))
  hours=$((seconds % 86400 / 3600))
  minutes=$((seconds % 3600 / 60))

  if (( days > 0 )); then
    printf '%dj %dh %dm' "$days" "$hours" "$minutes"
  elif (( hours > 0 )); then
    printf '%dh %dm' "$hours" "$minutes"
  else
    printf '%dm' "$minutes"
  fi
}

send_push() {
  local title=$1
  local message=$2
  local targets recipient
  local -a recipients

  [[ -n "${ark_push_token_app:-}" && -n "${ark_push_target:-}" ]] || return 0

  targets=${ark_push_target//,/|}
  targets=${targets//;/|}
  IFS='|' read -r -a recipients <<< "$targets"

  for recipient in "${recipients[@]}"; do
    recipient=${recipient#"${recipient%%[![:space:]]*}"}
    recipient=${recipient%"${recipient##*[![:space:]]}"}
    [[ -n "$recipient" ]] || continue

    curl --silent --show-error --fail --max-time 20 \
      --form-string "token=$ark_push_token_app" \
      --form-string "user=$recipient" \
      --form-string "title=$title" \
      --form-string "message=$message" \
      --form-string 'html=1' \
      https://api.pushover.net/1/messages.json >/dev/null ||
      printf 'Erreur: notification Pushover non envoyée à %s.\n' "$recipient" >&2
  done
}

show_conky_status() {
  local name=$1
  local status=$2
  local smart_color=$3
  local status_prefix=${4:-}
  local status_leading=${5:-}
  local status_output=''

  [[ -n "$status" ]] && status_output="${txt_align_right}${status_prefix}${status_leading}${status}"
  printf '%b\n' "\${offset -5}\${voffset 2}\${font FontAwesome:size=5}\${color $smart_color}$smart_glyph\${color}\${voffset -3}\${goto 6}${font_standard} ${name}${status_output}" >> "$output_tmp"
}

show_offline() {
  local name=$1
  local state_file=$2
  local status_file=$3
  local status_prefix=${4:-}
  local now offline_since duration push_message previous_status='' online_file

  online_file=${state_file%.offline}.online

  if [[ -r "$status_file" ]]; then
    read -r previous_status < "$status_file"
  elif [[ -f "$state_file" ]]; then
    previous_status='offline'
  fi

  now=$(date +%s)
  if [[ -r "$state_file" ]]; then
    read -r offline_since < "$state_file"
  else
    offline_since=$now
  fi

  [[ "$offline_since" =~ ^[0-9]+$ ]] || offline_since=$now
  rm -f "$online_file"
  printf '%s\n' "$offline_since" > "$state_file"
  printf 'offline\n' > "$status_file"
  if [[ "$previous_status" == 'online' ]]; then
    printf -v push_message '<b>%s</b>\n\n<b>Statut</b> : OFFLINE' "$name"
    send_push "[ARK] Serveur OFFLINE" "$push_message"
  fi
  duration=$(format_duration "$((now - offline_since))")
  show_conky_status "$name" "$duration" "red" "$status_prefix"
}

show_online() {
  local name=$1
  local players=$2
  local max_players=$3
  local state_file=$4
  local status_file=$5
  local status_prefix=${6:-}
  local session_id=${7:-}
  local previous_status='' now offline_since online_since previous_session online_file duration='' player_count
  local push_duration restored_at push_message

  online_file=${state_file%.offline}.online
  now=$(date +%s)

  if [[ -r "$status_file" ]]; then
    read -r previous_status < "$status_file"
  elif [[ -f "$state_file" ]]; then
    previous_status='offline'
  fi

  if [[ "$previous_status" == 'offline' ]]; then
    if [[ -r "$state_file" ]]; then
      read -r offline_since < "$state_file"
    else
      offline_since=$now
    fi
    [[ "$offline_since" =~ ^[0-9]+$ ]] || offline_since=$now
    push_duration=$(format_duration "$((now - offline_since))")
    restored_at=$(date '+%d/%m/%Y %H:%M')
    printf -v push_message '<b>%s</b>\n\n<b>Statut</b> : ONLINE\n<b>Indisponibilité</b> : %s\n<b>Rétabli</b> : %s' \
      "$name" "$push_duration" "$restored_at"
    send_push "[ARK] Serveur ONLINE" "$push_message"
  fi

  # Track the first observation of the EOS session, which changes on restart.
  if [[ -n "$session_id" ]]; then
    if [[ -r "$online_file" ]]; then
      read -r online_since previous_session < "$online_file"
    fi
    if [[ ! "$online_since" =~ ^[1-9][0-9]{0,11}$ || "$previous_session" != "$session_id" ]] ||
       (( online_since > now )); then
      online_since=$now
    fi
    printf '%s %s\n' "$online_since" "$session_id" > "$online_file"
    duration="$(format_duration "$((now - online_since))") "
  fi
  printf -v player_count '%5s' "$players/$max_players"

  rm -f "$state_file"
  printf 'online\n' > "$status_file"
  show_conky_status "$name" "$player_count" "lightgreen" "$status_prefix" "$duration"
}

if [[ -n "${ark_GameUserSettings:-}" ]]; then
  if curl -fsL -o "$script_folder/GameUserSettings.ini" "https://drive.usercontent.google.com/download?export=download&confirm=t&id=$ark_GameUserSettings"; then
    save_last_joined_session "$script_folder/GameUserSettings.ini"
    mui_ark_joined="\${font FontAwesome:size=8}\uf005"
  else
    mui_ark_joined="\${font FontAwesome:size=8}\uf127"
  fi
else
  mui_ark_joined="\${font FontAwesome:size=8}\uf127"
fi

IFS='|' read -r -a server_names <<< "$ark_servers"
if [[ -n "${ark_last_joined:-}" ]]; then
  last_joined_found=0
  for name in "${server_names[@]}"; do
    if [[ "${name,,}" == "${ark_last_joined,,}" ]]; then
      last_joined_found=1
      break
    fi
  done
  if (( ! last_joined_found )); then
    server_names+=("$ark_last_joined")
  fi
fi

for name in "${server_names[@]}"; do
  [[ -z "$name" ]] && continue
  status_prefix=''
  if [[ -n "${ark_last_joined:-}" && "${name,,}" == "${ark_last_joined,,}" ]]; then
    status_prefix="${mui_ark_joined}${font_standard} "
  fi
  state_name=${name//[^[:alnum:]_.-]/_}
  state_file="$STATE_DIR/$state_name.offline"
  status_file="$STATE_DIR/$state_name.status"
  server_data=$(jq -r --arg name "$name" 'first(.[] | select(.Name == $name)) as $server | [$server.IP, ($server.Port | tostring), ($server.SessionID // "")] | @tsv' "$server_list")
  if [[ -z "$server_data" ]]; then
    show_offline "$name" "$state_file" "$status_file" "$status_prefix"
    continue
  fi
  IFS=$'\t' read -r ip port session_id <<< "$server_data"
  result=''
  for ((attempt = 1; attempt <= QUERY_ATTEMPTS; attempt++)); do
    if result=$(timeout "${QUERY_TIMEOUT}s" gamedig --type asa "$ip:$port" 2>/dev/null) && jq -e '.numplayers >= 0 and .maxplayers > 0' <<< "$result" >/dev/null 2>&1; then
      break
    fi
    result=''
  done
  if [[ -n "$result" ]]; then
    players=$(jq -r '.numplayers' <<< "$result")
    max_players=$(jq -r '.maxplayers' <<< "$result")
    show_online "$name" "$players" "$max_players" "$state_file" "$status_file" "$status_prefix" "$session_id"
  else
    show_offline "$name" "$state_file" "$status_file" "$status_prefix"
    pgrep ping | xargs kill -9 >/dev/null 2>&1
  fi
done

echo "\${font}\${voffset -4}" >> "$output_tmp"
mv -f "$output_tmp" "$OUTPUT_FILE"
