<?php

// Streamed to PHP as the site owner. Never return the token to the installer.
function rejectAgent(string $message): never
{
    fwrite(STDERR, "Error: $message\n");
    exit(1);
}

require 'vendor/autoload.php';
$app = require 'bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
$config = $app->make('config');

if (! $config->get('nightwatch.enabled') || ! $config->get('nightwatch.token')) {
    rejectAgent('Enable Nightwatch and set NIGHTWATCH_TOKEN. Refresh cached configuration if needed.');
}

$uri = $config->get('nightwatch.ingest.uri');
if (! is_string($uri) || ! preg_match('/^127\.0\.0\.1:([1-9][0-9]{3,4})$/D', $uri, $match)) {
    rejectAgent('Expected a local NIGHTWATCH_INGEST_URI such as 127.0.0.1:2407.');
}

$port = (int) $match[1];
if ($port < 1024 || $port > 65535) {
    rejectAgent('Use a port between 1024 and 65535.');
}

if (($argv[1] ?? '') === '--verify') {
    if ((string) $port !== $argv[2]) {
        rejectAgent('The effective ingest URI differs from the agent endpoint. Check your Laravel configuration.');
    }

    exit(0);
}

$reserved = array_slice($argv, 1);
function availablePort(int $port, array $reserved): bool
{
    if (in_array((string) $port, $reserved, true)) {
        return false;
    }

    $socket = @stream_socket_server("tcp://127.0.0.1:$port");
    if (! $socket) {
        return false;
    }

    fclose($socket);

    return true;
}

if (availablePort($port, $reserved)) {
    echo $port;
    exit(0);
}

// Only assign a new endpoint when the application uses the implicit default.
$env = $app->environmentFilePath();
if ($port !== 2407 || ! is_file($env) || is_link($env) || ! is_readable($env)
    || preg_match('/^\s*(?:export\s+)?NIGHTWATCH_INGEST_URI\s*=/m', file_get_contents($env))) {
    rejectAgent('Agent port already reserved or in use. Check existing agents and NIGHTWATCH_INGEST_URI.');
}

for ($candidate = 2408; $candidate <= 2507; $candidate++) {
    if (! availablePort($candidate, $reserved)) {
        continue;
    }

    $setting = "\nNIGHTWATCH_INGEST_URI=127.0.0.1:$candidate\n";
    if (file_put_contents($env, $setting, FILE_APPEND | LOCK_EX) !== strlen($setting)) {
        rejectAgent('Unable to save the new endpoint in the application environment.');
    }

    echo $candidate;
    exit(0);
}

rejectAgent('No free Nightwatch port found. Configure a dedicated NIGHTWATCH_INGEST_URI.');
