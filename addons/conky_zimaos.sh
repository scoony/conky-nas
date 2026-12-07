#!/bin/bash

#######################
## Generating script variables and basics
script_name=$(basename "$0" | cut -d'.' -f1)
script_name_cap=${script_name^^}
script_name_full=$(basename "$0")
script_bin="$0"
script_conf="$HOME/.conky/conky-nas.conf"
script_remote="https://raw.githubusercontent.com/scoony/conky-nas/main/addons/$script_name_full"
script_folder="$HOME/.config/$script_name"
output_file="$HOME/.conky/$script_name.apps.ext"
conky_dir="$HOME/.conky"
mkdir -p "$script_folder" "$conky_dir" || exit 1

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
settings_variables=( zimaos_ssh_host zimaos_ssh_password )
touch "$script_conf"
chmod 600 "$script_conf"

for script_variable in "${settings_variables[@]}"; do
  if ! grep -qE "^[[:space:]]*${script_variable}[[:space:]]*=" "$script_conf"; then
    case "$script_variable" in
      *)
        printf '%s=""\n' "$script_variable" >> "$script_conf"
        ;;
    esac
  fi
done

# shellcheck source=/dev/null
source "$script_conf"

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

#######################
## Advanced command arguments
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

output_tmp=$(mktemp "$conky_dir/.${script_name}.XXXXXX") || exit 1
trap 'rm -f -- "$output_tmp"' EXIT

if [[ -z ${zimaos_ssh_host:-} || -z ${zimaos_ssh_password:-} ]]; then
    error=${mui_zimaos_error:-Configuration SSH de ZimaOS manquante}
elif ! command -v sshpass >/dev/null 2>&1; then
    error='Commande sshpass introuvable'
elif vm_result=$(sshpass -d 3 ssh -o BatchMode=no \
    -o PreferredAuthentications=password,keyboard-interactive \
    -o NumberOfPasswordPrompts=1 -o StrictHostKeyChecking=yes -o ConnectTimeout=5 \
    -o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
    -- "$zimaos_ssh_host" 'bash -s' 3<<<"$zimaos_ssh_password" <<'REMOTE'
export LC_ALL=C
virsh_cmd=(virsh --readonly -c qemu:///system)

if ! domains=$("${virsh_cmd[@]}" list --all --name 2>/dev/null); then
    virsh_cmd=(sudo -n "${virsh_cmd[@]}")
    if ! domains=$("${virsh_cmd[@]}" list --all --name 2>/dev/null); then
        exit 20
    fi
fi

read -r _ _ server_ip _ <<< "$SSH_CONNECTION"
printf '%s\n' "${server_ip:-?}"
[[ -n $domains ]] || exit 0

qemu_processes=$(ps -ww -eo etimes=,comm=,args= 2>/dev/null)

while IFS= read -r domain; do
    [[ -n $domain ]] || continue
    domain_xml=$("${virsh_cmd[@]}" dumpxml "$domain" 2>/dev/null)
    title=$(sed -n 's/^[[:space:]]*<title>\(.*\)<\/title>[[:space:]]*$/\1/p' <<< "$domain_xml")
    state=$("${virsh_cmd[@]}" domstate "$domain" 2>/dev/null) || state=unknown
    uptime_seconds=
    if [[ $state == running || $state == idle ]]; then
        uuid=$(sed -n 's/^[[:space:]]*<uuid>\([^<]*\)<\/uuid>[[:space:]]*$/\1/p' <<< "$domain_xml")
        uptime_seconds=$(awk -v uuid="$uuid" '
            uuid != "" && $2 ~ /^(qemu-system-|qemu-kvm$|kvm$)/ {
                for (i = 4; i < NF; i++) {
                    if ($i == "-uuid" && $(i + 1) == uuid) {
                        print $1
                        exit
                    }
                }
            }
        ' <<< "$qemu_processes")
    fi
    printf '%s\t%s\t%s\n' "$state" "${uptime_seconds:--}" "${title:-$domain}"
done <<< "$domains"
REMOTE
); then
    error=
    vm_ip=${vm_result%%$'\n'*}
    vm_rows=${vm_result#"$vm_ip"}
    vm_rows=${vm_rows#$'\n'}
    vm_counts=$(awk -F '\t' '
        NF { total++ }
        $1 == "running" || $1 == "idle" { running++ }
        END { printf "%d/%d", running, total }
    ' <<< "$vm_rows")
else
    case $? in
        5)  error='Authentification SSH refusée' ;;
        20) error='Accès à libvirt indisponible' ;;
        *)  error='Connexion SSH indisponible' ;;
    esac
fi

{
    if [[ -z $error ]]; then
        echo -e "\${font ${font_awesome_font}}${font_awesome_vm}\${font}\${goto 35} ${font_title}ZVM \${voffset 2}\${execbar 1,4 echo 100}\${voffset -2} ${font_standard}${vm_ip} \${voffset 1}\${execbar 1,4 echo 100}\${voffset -1} ${vm_counts} ${font_title}\${voffset -3}\${hr 2}\${voffset 3}"
    else
        echo -e "\${font ${font_awesome_font}}${font_awesome_vm}\${font}\${goto 35} ${font_title}ZVM \${voffset -3}\${hr 2}\${voffset 3}"
    fi
    if [[ -n $error ]]; then
        echo ""
        echo -e "\${execbar 14 echo 100}${font_standard}\${goto 0}\${voffset -1}${txt_align_center:-\${alignc\}}\${color black}${error}\${color}"
    elif [[ -z $vm_rows ]]; then
        echo -e "${font_standard}Aucune VM"
    else
        while IFS=$'\t' read -r state uptime_seconds title; do
            case "$state" in
                running|idle) color=lightgreen ;;
                'shut off')   color=gray ;;
                paused)       color=orange ;;
                crashed)      color=red ;;
                *)            color=lightgray ;;
            esac

            # Les titres distants sont affichés comme du texte dans Conky.
            title=${title//\$/＄}
            title=${title//\\/\\\\}
            vm_uptime=
            if [[ $uptime_seconds =~ ^[0-9]+$ ]]; then
                uptime_seconds=$((10#$uptime_seconds))
                if (( uptime_seconds >= 86400 )); then
                    vm_uptime="$((uptime_seconds / 86400)) j $((uptime_seconds / 3600 % 24)) h"
                else
                    vm_uptime="$((uptime_seconds / 60 % 60)) min"
                    if (( uptime_seconds >= 3600 )); then
                        vm_uptime="$((uptime_seconds / 3600)) h $vm_uptime"
                    fi
                fi
                vm_uptime="${txt_align_right:-\${alignr\}} $vm_uptime"
            fi
            echo -e "\${voffset -1}\${offset -5}\${voffset 3}\${font FontAwesome:size=5}\${color ${color}}\uf0c8\${color}\${voffset -3}\${goto 6} ${font_standard}${title}${vm_uptime}"
        done <<< "$vm_rows"
    fi
    echo -e "\${font}\${voffset -4}"
} > "$output_tmp" || exit 1

mv -f -- "$output_tmp" "$output_file"
