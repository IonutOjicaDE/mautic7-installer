<?php
// Hold a shared lock for the entire web request. Backup takes the exclusive lock.
$control = getenv('MAUTIC_BACKUP_CONTROL');
$lock = $control ? @fopen($control.'/request.lock', 'r') : false;
if (!$lock || !is_file($control.'/ready')
    || is_file($control.'/backup-in-progress') || is_file($control.'/restore-in-progress')
    || !flock($lock, LOCK_SH) || is_file($control.'/backup-in-progress')
    || is_file($control.'/restore-in-progress')) {
    http_response_code(503);
    exit('Maintenance in progress');
}
// Keep the handle alive until PHP finishes the request.
$GLOBALS['mautic_backup_request_lock'] = $lock;
