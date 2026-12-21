<?php
/** Rebind a backed-up Mautic configuration as the target runtime user. */
declare(strict_types=1);
try {
    if ($argc !== 2 || !is_file($argv[1]) || is_link($argv[1])) {
        exit(2);
    }
    $values = json_decode(stream_get_contents(STDIN), true, 16, JSON_THROW_ON_ERROR);
    if (!is_array($values) || !preg_match('/^m7[a-f0-9]{24}$/D', $values['db'] ?? '')
        || !preg_match('/^[a-f0-9]{64}$/D', $values['password'] ?? '')
        || !filter_var($values['url'] ?? '', FILTER_VALIDATE_URL)) {
        exit(2);
    }
    $parameters = [];
    require $argv[1];
    if (!is_array($parameters) || empty($parameters['secret_key'])) {
        exit(2);
    }
    $parameters = array_replace($parameters, [
        'db_driver' => 'pdo_mysql', 'db_host' => 'localhost', 'db_port' => '3306',
        'db_name' => $values['db'], 'db_user' => $values['db'],
        'db_password' => $values['password'], 'db_table_prefix' => '', 'site_url' => $values['url'],
    ]);
    echo "<?php\n\$parameters = ".var_export($parameters, true).";\n";
} catch (Throwable $e) {
    fwrite(STDERR, "Cannot rebind Mautic configuration.\n");
    exit(1);
}
