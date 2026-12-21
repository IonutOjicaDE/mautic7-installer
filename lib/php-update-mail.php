<?php
/** Send a PHP update report through SES using the installed AWS SDK. */
declare(strict_types=1);
try {
    $data = json_decode(stream_get_contents(STDIN), true, 8, JSON_THROW_ON_ERROR);
    if ($argc !== 2 || !is_dir($argv[1])) {
        exit(2);
    }
    foreach (['access', 'secret', 'region', 'from', 'to', 'body'] as $key) {
        if (!isset($data[$key]) || !is_string($data[$key]) || $data[$key] === '') {
            exit(2);
        }
    }
    foreach (['from', 'to'] as $key) {
        if (!filter_var($data[$key], FILTER_VALIDATE_EMAIL)) {
            exit(2);
        }
    }
    require_once rtrim($argv[1], '/').'/vendor/autoload.php';
    $client = new Aws\SesV2\SesV2Client([
        'version' => 'latest', 'region' => $data['region'],
        'credentials' => ['key' => $data['access'], 'secret' => $data['secret']],
        'http' => ['connect_timeout' => 5, 'timeout' => 60],
    ]);
    $response = $client->sendEmail([
        'FromEmailAddress' => $data['from'],
        'Destination' => ['ToAddresses' => [$data['to']]],
        'Content' => ['Simple' => [
            'Subject' => ['Data' => 'Mautic VPS PHP update available', 'Charset' => 'UTF-8'],
            'Body' => ['Text' => ['Data' => $data['body'], 'Charset' => 'UTF-8']],
        ]],
    ]);
    exit((string) $response->get('MessageId') !== '' ? 0 : 1);
} catch (Throwable $e) {
    fwrite(STDERR, "PHP update notification failed; inspect SES delivery logs.\n");
    exit(1);
}
