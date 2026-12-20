<?php
/** Mautic 7 CLI bridge: pass credentials via stdin, never process arguments. */
declare(strict_types=1);
umask(0077);

try {
    if ($argc !== 3 || !in_array($argv[1], ['install', 'verify', 'verify-initial', 'db-auth', 'db-auth-only'], true)) {
        exit(2);
    }
    $mode = $argv[1];
    $root = $argv[2];
    $data = json_decode(stream_get_contents(STDIN), true, 16, JSON_THROW_ON_ERROR);
    foreach (['db', 'user', 'db_password'] as $key) {
        if (!is_string($data[$key] ?? null)) {
            exit(2);
        }
    }
    if (!preg_match('/^m7[a-f0-9]{24}$/D', $data['db']) || !preg_match('/^m7[a-f0-9]{24}$/D', $data['user']) || !preg_match('/^[a-f0-9]{64}$/D', $data['db_password'])) {
        exit(2);
    }
    if ($mode === 'db-auth' || $mode === 'db-auth-only') {
        $dsn = 'mysql:host=localhost' . ($mode === 'db-auth' ? ';dbname='.$data['db'] : '');
        $pdo = new PDO($dsn, $data['user'], $data['db_password'], [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
        exit((int) $pdo->query('SELECT 1')->fetchColumn() === 1 ? 0 : 1);
    }
    if (!is_string($data['url'] ?? null) || !is_string($data['admin'] ?? null) || !is_string($data['email'] ?? null)) {
        exit(2);
    }
    if ($mode === 'verify' || $mode === 'verify-initial') {
        // Execute the local configuration only as the dedicated runtime UID.
        $parameters = [];
        require $root.'/config/local.php';
        foreach (['db_driver'=>'pdo_mysql','db_host'=>'localhost','db_name'=>$data['db'], 'db_user'=>$data['user'], 'db_password'=>$data['db_password'], 'site_url'=>$data['url']] as $key => $value) {
            if (!isset($parameters[$key]) || !hash_equals($value, (string)$parameters[$key])) {
                exit(1);
            }
        }
        if ((string)($parameters['db_port'] ?? '') !== '3306' || !empty($parameters['db_table_prefix']) || empty($parameters['secret_key'])) {
            exit(1);
        }
        $pdo = new PDO('mysql:host=localhost;dbname='.$data['db'], $data['user'], $data['db_password'], [PDO::ATTR_ERRMODE=>PDO::ERRMODE_EXCEPTION]);
        foreach (['users', 'roles', 'leads', 'campaigns'] as $table) {
            $pdo->query('SELECT 1 FROM `'.$table.'` LIMIT 1');
        }
        // The original admin may rotate their password/email after installation.
        $stmt = $pdo->prepare('SELECT u.email, u.password, r.is_admin FROM users u JOIN roles r ON r.id=u.role_id WHERE u.username=?');
        $stmt->execute([$data['admin']]);
        $row = $stmt->fetch(PDO::FETCH_ASSOC);
        if (!$row || (int)$row['is_admin'] !== 1) {
            exit(1);
        }
        if ($mode === 'verify-initial' && (!hash_equals($data['email'], $row['email']) || !password_verify($data['admin_password'], $row['password']))) {
            exit(1);
        }
        exit(0);
    }
    if (!is_string($data['admin_password'] ?? null) || !preg_match('/^[a-f0-9]{64}$/D', $data['admin_password'])) {
        exit(2);
    }
    if (!chdir($root)) {
        exit(1);
    }
    // Bootstrap the official application, with a sanitized argv (no secrets).
    $argv = $_SERVER['argv'] = ['console', 'mautic:install', '--env=prod', '--no-debug', '--no-interaction'];
    $argc = $_SERVER['argc'] = count($argv);
    require_once $root.'/vendor/autoload.php';
    $application = require $root.'/app/console-application.php';
    $application->setAutoExit(false);
    $input = new Symfony\Component\Console\Input\ArrayInput([
        'command'=>'mautic:install', 'site_url'=>$data['url'],
        '--db_driver'=>'pdo_mysql', '--db_host'=>'localhost', '--db_port'=>'3306',
        '--db_name'=>$data['db'], '--db_user'=>$data['user'], '--db_password'=>$data['db_password'],
        '--db_table_prefix'=>'', '--db_backup_tables'=>'false',
        '--admin_firstname'=>'Admin', '--admin_lastname'=>'Mautic', '--admin_username'=>$data['admin'],
        '--admin_email'=>$data['email'], '--admin_password'=>$data['admin_password'],
        '--env'=>'prod', '--no-debug'=>true, '--no-interaction'=>true,
    ]);
    $input->setInteractive(false);
    $output = new Symfony\Component\Console\Output\BufferedOutput();
    $rc = $application->run($input, $output);
    // Some upstream early exits can return zero; require the explicit completion text too.
    if ($rc !== 0 || !str_contains($output->fetch(), 'Install complete')) {
        fwrite(STDERR, "Mautic did not confirm installation; inspect protected runtime logs.\n");
        exit(1);
    }
    exit(0);
} catch (Throwable $e) {
    // Exception messages can contain credentials. Do not print them.
    fwrite(STDERR, "Mautic CLI/DB verification failed; inspect protected runtime logs.\n");
    exit(1);
}
