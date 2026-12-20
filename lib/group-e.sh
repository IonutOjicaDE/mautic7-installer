#!/bin/bash
# Group E: systemd-only workers/timers, backups and health checks.
source "$MI_LIB_DIR/group-d.sh" || return 1

mi_e_paths() {
    mi_d_paths || return 1
    MI_E_UNIT_DIR=/etc/systemd/system
    MI_E_PREFIX=mautic7-$MI_INSTANCE
    MI_E_LOGROTATE=/etc/logrotate.d/mautic7-$MI_INSTANCE
    MI_E_BACKUP_TOOL=$MI_LIB_DIR/group-e-backup.sh
    MI_E_HEALTH_TOOL=$MI_LIB_DIR/group-e-health.sh
    MI_E_BACKUP_PATH=$MI_BACKUP_DIR
    MI_E_UNATTENDED=/etc/apt/apt.conf.d/52mautic-installer-unattended
}
mi_e_services() {
    MI_E_WORKERS=(email hit)
    MI_E_JOBS=(segments campaigns-update campaigns-trigger)
    MI_E_TIMERS=(segments campaigns-update campaigns-trigger backup health)
}
mi_e_unit_name() { printf '%s-%s.%s' "$MI_E_PREFIX" "$1" "$2"; }
mi_e_unit_file() { printf '%s/%s' "$MI_E_UNIT_DIR" "$(mi_e_unit_name "$1" "$2")"; }
mi_e_unit_status() {
    local file content rc
    file=$(mi_e_unit_file "$1" "$2") || return 20
    content=$(mi_e_unit_text "$1" "$2") || return 20
    mi_b_managed_status "$file" "$content"; rc=$?
    return "$rc"
}
mi_e_unit_apply() {
    local file content
    file=$(mi_e_unit_file "$1" "$2") && content=$(mi_e_unit_text "$1" "$2") || return 1
    mi_b_write_managed "$file" "$content"
}
mi_e_unit_text() {
    local job=$1 typ=$2 command= unit= schedule=
    case "$job:$typ" in
      email:service|hit:service)
        cat <<EOF
[Unit]
Description=Mautic 7 $MI_INSTANCE Messenger $job worker
After=network-online.target mariadb.service $MI_C_FPM_SERVICE
Wants=network-online.target
[Service]
Type=simple
User=$MI_C_USER
Group=$MI_C_USER
WorkingDirectory=$MI_APP_DIR
Environment=APP_ENV=prod
Environment=APP_DEBUG=0
UMask=0077
ExecStart=$MI_C_PHP -d memory_limit=512M $MI_APP_DIR/bin/console messenger:consume $job --time-limit=300 --memory-limit=512M --no-interaction --env=prod --no-debug
Restart=always
RestartSec=10
TimeoutStopSec=90
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict
ReadWritePaths=$MI_APP_DIR/var $MI_APP_DIR/media $MI_C_HOME
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
[Install]
WantedBy=multi-user.target
EOF
        ;;
      segments:service|campaigns-update:service|campaigns-trigger:service)
        case "$job" in
          segments) command='mautic:segments:update';;
          campaigns-update) command='mautic:campaigns:update';;
          campaigns-trigger) command='mautic:campaigns:trigger';;
        esac
        cat <<EOF
[Unit]
Description=Mautic 7 $MI_INSTANCE scheduled $command
After=network-online.target mariadb.service
[Service]
Type=oneshot
User=$MI_C_USER
Group=$MI_C_USER
WorkingDirectory=$MI_APP_DIR
Environment=APP_ENV=prod
Environment=APP_DEBUG=0
UMask=0077
ExecStart=/usr/bin/flock -n /run/lock/mautic7-$MI_INSTANCE-$job.lock $MI_C_PHP -d memory_limit=512M $MI_APP_DIR/bin/console $command --no-interaction --env=prod --no-debug
TimeoutStartSec=1800
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict
ReadWritePaths=$MI_APP_DIR/var $MI_APP_DIR/media $MI_C_HOME /run/lock
EOF
        ;;
      backup:service)
        cat <<EOF
[Unit]
Description=Mautic 7 $MI_INSTANCE local protected backup
After=mariadb.service
[Service]
Type=oneshot
User=root
Group=root
UMask=0077
ExecStart=/usr/bin/flock -n /run/lock/mautic7-$MI_INSTANCE-backup.lock /bin/bash $MI_E_BACKUP_TOOL $MI_INSTANCE
TimeoutStartSec=3600
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict
ReadWritePaths=$MI_E_BACKUP_PATH /run/lock
EOF
        ;;
      health:service)
        cat <<EOF
[Unit]
Description=Mautic 7 $MI_INSTANCE local health check
After=network-online.target
[Service]
Type=oneshot
User=root
Group=root
UMask=0077
ExecStart=/bin/bash $MI_E_HEALTH_TOOL $MI_INSTANCE
TimeoutStartSec=90
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict
EOF
        ;;
      segments:timer|campaigns-update:timer|campaigns-trigger:timer|backup:timer|health:timer)
        case "$job" in
          segments) schedule='OnCalendar=*:0/5';;
          campaigns-update) schedule='OnCalendar=*:1/5';;
          campaigns-trigger) schedule='OnCalendar=*:2/5';;
          backup) schedule='OnCalendar=*-*-* 02:15:00';;
          health) schedule='OnCalendar=*:0/10';;
        esac
        cat <<EOF
[Unit]
Description=Timer for Mautic 7 $MI_INSTANCE $job
[Timer]
$schedule
Persistent=true
RandomizedDelaySec=15
Unit=$(mi_e_unit_name "$job" service)
[Install]
WantedBy=timers.target
EOF
        ;;
      *) return 2;;
    esac
}
mi_e_all_unit_status() {
    local -a jobs=("$@")
    local j typ rc missing=0
    for j in "${jobs[@]}"; do
      typ=service; mi_e_unit_status "$j" "$typ"; rc=$?
      case "$rc" in 0);; 10) missing=1;; *) return 20;; esac
      if [[ $j != email && $j != hit ]]; then
        mi_e_unit_status "$j" timer; rc=$?
        case "$rc" in 0);; 10) missing=1;; *) return 20;; esac
      fi
    done
    (( missing == 0 )) && return 0
    return 10
}
mi_e_all_unit_apply() {
    local j
    for j in "$@"; do
       mi_e_unit_apply "$j" service || return 1
       if [[ $j != email && $j != hit ]]; then mi_e_unit_apply "$j" timer || return 1; fi
    done
    systemctl daemon-reload || return 1
    for j in "$@"; do
        if [[ $j == email || $j == hit ]]; then
            systemctl enable --now "$(mi_e_unit_name "$j" service)" || return 1
        else
            systemctl enable --now "$(mi_e_unit_name "$j" timer)" || return 1
        fi
    done
}
mi_e_all_unit_verify() {
    local j rc
    mi_e_all_unit_status "$@"; rc=$?
    [[ $rc == 0 ]] || return "$rc"
    for j in "$@"; do
       if [[ $j == email || $j == hit ]]; then
           systemctl is-enabled --quiet "$(mi_e_unit_name "$j" service)" && systemctl is-active --quiet "$(mi_e_unit_name "$j" service)" || return 20
       else
           systemctl is-enabled --quiet "$(mi_e_unit_name "$j" timer)" && systemctl is-active --quiet "$(mi_e_unit_name "$j" timer)" || return 20
       fi
    done
}
mi_e_messenger_verify() {
    mi_d_queue_verify || return 20
    mi_e_all_unit_verify email hit
}
mi_e_messenger_check() {
    mi_d_queue_verify && mi_require_commands systemctl flock && mi_c_allow_missing mi_e_messenger_verify
}
mi_e_messenger_apply() { mi_e_all_unit_apply email hit; }
mi_e_timers_verify() {
    mi_e_messenger_verify || return 20
    mi_e_all_unit_verify "${MI_E_JOBS[@]}"
}
mi_e_timers_check() { mi_e_messenger_verify && mi_require_commands systemctl flock && mi_c_allow_missing mi_e_timers_verify; }
mi_e_timers_apply() { mi_e_all_unit_apply "${MI_E_JOBS[@]}"; }
mi_e_backup_dir_status() {
    mi_safe_path "$MI_E_BACKUP_PATH" || return 20
    [[ -e $MI_E_BACKUP_PATH ]] || return 10
    mi_private_dir "$MI_E_BACKUP_PATH" || return 20
}
mi_e_backup_verify() {
    local rc
    mi_c_db_verify && mi_c_permissions_verify || return 20
    mi_e_backup_dir_status; rc=$?
    [[ $rc == 0 ]] || return "$rc"
    mi_e_all_unit_verify backup
}
mi_e_backup_check() {
    mi_c_permissions_verify && mi_c_db_verify && mi_require_commands tar mariadb-dump systemctl flock && \
        mi_c_allow_missing mi_e_backup_verify
}
mi_e_backup_apply() {
    mi_ensure_private_dir "$MI_E_BACKUP_PATH" && mi_e_all_unit_apply backup
}
mi_e_logrotate_text() {
    cat <<EOF
/var/log/mautic-installer/$MI_INSTANCE/*.log {
    weekly
    rotate 8
    missingok
    notifempty
    compress
    su root root
    create 0600 root root
}
$MI_APP_DIR/var/logs/*.log {
    daily
    rotate 14
    missingok
    notifempty
    compress
    su $MI_C_USER $MI_C_USER
    create 0600 $MI_C_USER $MI_C_USER
}
EOF
}
mi_e_logrotate_verify() {
    local content
    content=$(mi_e_logrotate_text) || return 20
    mi_b_managed_status "$MI_E_LOGROTATE" "$content"
}
mi_e_logrotate_check() { mi_c_permissions_verify && mi_require_commands logrotate && mi_c_allow_missing mi_e_logrotate_verify; }
mi_e_logrotate_apply() {
    local text
    text=$(mi_e_logrotate_text) && mi_b_write_managed "$MI_E_LOGROTATE" "$text" && logrotate -d "$MI_E_LOGROTATE" >/dev/null 2>&1
}
mi_e_monitor_verify() {
    mi_e_messenger_verify && mi_e_timers_verify && mi_e_backup_verify && mi_e_logrotate_verify || return 20
    mi_e_all_unit_verify health
}
mi_e_monitor_check() { mi_e_timers_verify && mi_e_backup_verify && mi_e_logrotate_verify && mi_c_allow_missing mi_e_monitor_verify; }
mi_e_monitor_apply() { mi_e_all_unit_apply health; }
mi_e_unattended_text() {
    cat <<'EOF'
// Managed by mautic7-installer. Only the standard Debian security origin.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
};
Unattended-Upgrade::Automatic-Reboot "false";
EOF
}
mi_e_unattended_verify() {
    local text
    text=$(mi_e_unattended_text) || return 20
    mi_b_packages unattended-upgrades || return 10
    mi_b_managed_status "$MI_E_UNATTENDED" "$text"
}
mi_e_unattended_check() { mi_b_ready && mi_require_commands apt-get systemctl && mi_c_allow_missing mi_e_unattended_verify; }
mi_e_unattended_apply() {
    local text
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends unattended-upgrades || return 1
    text=$(mi_e_unattended_text) && mi_b_write_managed "$MI_E_UNATTENDED" "$text" || return 1
    unattended-upgrade --dry-run >/dev/null 2>&1
}
