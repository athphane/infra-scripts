<?php

// Read effective (including cached) queue settings without reserving any jobs.
// This file is streamed to PHP as the site user, never executed as root.

function rejectWorkerConfiguration(string $message): void
{
    fwrite(STDERR, "Error: {$message}\n");
    exit(1);
}

[$script, $project, $connection, $timeout, $visibilityTimeout] = $argv;

if (! extension_loaded('pcntl') || ! extension_loaded('posix')) {
    rejectWorkerConfiguration('The selected PHP CLI needs the pcntl and posix extensions for worker timeouts and signals.');
}

try {
    chdir($project);
    require $project.'/vendor/autoload.php';

    $app = require $project.'/bootstrap/app.php';
    $app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
    $configuration = $app->make('config')->get('queue.connections.'.$connection);
} catch (Throwable $error) {
    rejectWorkerConfiguration('Unable to bootstrap Laravel as the site user. Check the application configuration and logs.');
}

if (! is_array($configuration)) {
    rejectWorkerConfiguration("Queue connection '{$connection}' is not defined in config/queue.php.");
}

$driver = $configuration['driver'] ?? '';

if (! in_array($driver, ['database', 'redis', 'beanstalkd', 'sqs'], true)) {
    rejectWorkerConfiguration('Use a database, redis, beanstalkd or sqs queue connection. Sync, deferred, failover and custom drivers need separate configuration.');
}

if ($driver === 'sqs') {
    if ($visibilityTimeout === '') {
        rejectWorkerConfiguration('SQS requires --visibility-timeout matching the queue visibility timeout configured in AWS.');
    }

    $retryAfter = (int) $visibilityTimeout;
} else {
    if ($visibilityTimeout !== '') {
        rejectWorkerConfiguration('--visibility-timeout only applies to SQS connections.');
    }

    $retryAfter = $configuration['retry_after'] ?? null;

    if (! is_numeric($retryAfter) || (int) $retryAfter <= 0) {
        rejectWorkerConfiguration('The queue connection must define a positive retry_after value.');
    }
}

if ((int) $retryAfter < (int) $timeout + 5) {
    rejectWorkerConfiguration("Worker timeout ({$timeout}s) must be at least five seconds below retry_after / SQS visibility timeout ({$retryAfter}s).");
}

$blockFor = $configuration['block_for'] ?? null;

if ($driver === 'redis' && ($blockFor === 0 || $blockFor === '0')) {
    rejectWorkerConfiguration('Redis block_for=0 can block worker shutdown indefinitely. Configure a finite value or null before starting workers.');
}

fwrite(STDOUT, "Queue connection validated: {$connection} ({$driver}), retry / visibility timeout {$retryAfter}s.\n");
