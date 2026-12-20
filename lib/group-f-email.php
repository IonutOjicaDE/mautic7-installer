<?php
/** Send an encrypted S/MIME attachment directly through SESv2 from an unprivileged UID. */
declare(strict_types=1);
umask(0077);
try {
    if ($argc !== 2 || !is_dir($argv[1])) {
        exit(2);
    }
    $data = json_decode(stream_get_contents(STDIN), true, 8, JSON_THROW_ON_ERROR);
    if (!is_array($data)) {
        exit(2);
    }
    foreach (['access', 'secret', 'region', 'from', 'to', 'instance', 'cms'] as $name) {
        if (!isset($data[$name]) || !is_string($data[$name]) || $data[$name] === '') {
            exit(2);
        }
    }
    foreach (['from', 'to'] as $name) {
        if (!preg_match('/^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$/D', $data[$name])) {
            exit(2);
        }
    }
    if (!preg_match('/^[a-z][a-z0-9-]{0,31}$/D', $data['instance'])) {
        exit(2);
    }
    $cms = base64_decode($data['cms'], true);
    if ($cms === false || strlen($cms) < 32 || strlen($cms) > 500000) {
        exit(2);
    }
    require_once rtrim($argv[1], '/').'/vendor/autoload.php';
    $client = new Aws\SesV2\SesV2Client([
        'version' => 'latest', 'region' => $data['region'],
        'credentials' => ['key' => $data['access'], 'secret' => $data['secret']],
        'http' => ['connect_timeout' => 5, 'timeout' => 60],
    ]);
    $raw = 'From: '.$data['from']."\r\n".
        'To: '.$data['to']."\r\n".
        'Subject: Mautic installation credentials (S/MIME encrypted)'."\r\n".
        'MIME-Version: 1.0'."\r\n".
        'Content-Type: application/pkcs7-mime; smime-type=enveloped-data; name="credentials.p7m"'."\r\n".
        'Content-Disposition: attachment; filename="credentials.p7m"'."\r\n".
        'Content-Transfer-Encoding: base64'."\r\n\r\n".
        chunk_split(base64_encode($cms), 76, "\r\n");
    $response = $client->sendEmail([
        'FromEmailAddress' => $data['from'],
        'Destination' => ['ToAddresses' => [$data['to']]],
        'Content' => ['Raw' => ['Data' => $raw]],
    ]);
    $messageId = (string) $response->get('MessageId');
    if ($messageId === '') {
        exit(1);
    }
    // Do not display IDs or credentials. Delivery acceptance is not final inbox receipt.
    exit(0);
} catch (Throwable $e) {
    fwrite(STDERR, "Encrypted SES notification failed; inspect AWS SES logs.\n");
    exit(1);
}
