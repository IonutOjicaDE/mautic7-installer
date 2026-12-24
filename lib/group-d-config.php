<?php
/** Read/write managed Mautic configuration from a dedicated unprivileged PHP process. */
declare(strict_types=1);
umask(0077);

try {
    if ($argc !== 3 || !in_array($argv[1], ['inspect', 'render', 'effective'], true)) {
        exit(2);
    }
    $json = stream_get_contents(STDIN);
    $changes = json_decode($json, true, 16, JSON_THROW_ON_ERROR);
    if (!is_array($changes)) {
        exit(2);
    }
    $allowed = [
        'messenger_dsn_email', 'messenger_dsn_hit', 'messenger_dsn_failed',
        'mailer_dsn', 'amazon_ses_sns_topic_arns', 'messenger_retry_strategy_max_retries',
    ];
    foreach ($changes as $key => $value) {
        if (!in_array($key, $allowed, true) || !(is_string($value) || is_int($value) || is_array($value))) {
            exit(2);
        }
        if (is_array($value) && array_filter($value, 'is_string') !== $value) {
            exit(2);
        }
    }
    if ($argv[1] === 'effective') {
        $root = $argv[2];
        if (!chdir($root)) {
            exit(2);
        }
        $argv = $_SERVER['argv'] = ['console', '--env=prod', '--no-debug'];
        $argc = $_SERVER['argc'] = count($argv);
        $application = require $root.'/app/console-application.php';
        $kernel = $application->getKernel();
        $kernel->boot();
        $settings = new \Mautic\CoreBundle\Helper\CoreParametersHelper($kernel->getContainer());
        foreach ($changes as $key => $value) {
            if ($settings->get($key) !== $value) {
                exit(10);
            }
        }
        exit(0);
    }

    $path = $argv[2];
    if (!is_file($path) || is_link($path)) {
        exit(2);
    }
    $parameters = [];
    require $path;
    if (!is_array($parameters)) {
        exit(2);
    }
    if ($argv[1] === 'inspect') {
        foreach ($changes as $key => $value) {
            if (!array_key_exists($key, $parameters) || $parameters[$key] !== $value) {
                exit(10);
            }
        }
        exit(0);
    }
    $parameters = array_replace($parameters, $changes);
    echo "<?php\n// Managed configuration: all pre-existing Mautic parameters preserved.\n";
    echo '$parameters = '.var_export($parameters, true).";\n";
    exit(0);
} catch (Throwable $e) {
    // Never print exception details: local.php and DSNs may contain secrets.
    fwrite(STDERR, "Mautic configuration bridge failed.\n");
    exit(2);
}
