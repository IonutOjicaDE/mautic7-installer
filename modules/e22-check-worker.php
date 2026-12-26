<?php

require 'config/local.php';
$receiver = $argv[1] ?? '';
if (!in_array($receiver, ['email', 'hit'], true) || !is_array($parameters ?? null)) {
    exit(255);
}
$dsn = $parameters['messenger_dsn_' . $receiver] ?? 'sync://';
exit($dsn !== '' && !str_starts_with($dsn, 'sync://') ? 0 : 1);
