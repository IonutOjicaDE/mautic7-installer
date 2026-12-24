<?php
// Read the plugin manifest from stdin so unpublished staging stays root-private.
try {
    [, $release, $composer, $plugin] = $argv;
    $manifest = json_decode(stream_get_contents(STDIN), false, 32, JSON_THROW_ON_ERROR);
    if (!$manifest instanceof stdClass || (property_exists($manifest, 'require') && !$manifest->require instanceof stdClass)) {
        throw new RuntimeException('Invalid composer.json requirements');
    }

    $loader = require $release.'/vendor/autoload.php';
    if ($plugin === 'amazon-ses') {
        foreach (['Aws\\Ses\\SesClient', 'Aws\\Sns\\MessageValidator'] as $class) {
            if (!$loader->findFile($class) || !class_exists($class)) {
                throw new RuntimeException("Release autoloader cannot load $class");
            }
        }
    }
    $installed = (require $release.'/vendor/composer/installed.php')['versions'];
    if (!is_array($installed)) {
        throw new RuntimeException('Invalid installed package metadata');
    }
    require 'phar://'.$composer.'/vendor/autoload.php';
    $parser = new Composer\Semver\VersionParser();
    $platform = new Composer\Repository\PlatformRepository();

    foreach (($manifest->require ?? new stdClass()) as $name => $constraint) {
        if (!is_string($constraint) || trim($constraint) === '' || !preg_match('~^[a-z0-9._-]+(?:/[a-z0-9._-]+)?$~D', $name)) {
            throw new RuntimeException('Invalid dependency declaration');
        }
        $required = $parser->parseConstraints($constraint);
        if (Composer\Repository\PlatformRepository::isPlatformPackage($name)) {
            if (!$platform->findPackages($name, $required)) {
                throw new RuntimeException("PHP platform does not satisfy $name $constraint");
            }
            continue;
        }
        $package = $installed[$name] ?? [];
        $ranges = array_merge(
            isset($package['pretty_version']) ? [$package['pretty_version']] : [],
            $package['aliases'] ?? [],
            $package['provided'] ?? [],
            $package['replaced'] ?? []
        );
        if (!$ranges || !$required->matches($parser->parseConstraints(implode(' || ', $ranges)))) {
            throw new RuntimeException("Release does not satisfy $name $constraint");
        }
    }
} catch (Throwable $error) {
    // Keep diagnostics on one line and identify the pin's registry entry.
    $message = preg_replace('/[[:cntrl:]]/', ' ', $error->getMessage());
    fwrite(STDERR, "Plugin {$plugin}: {$message}\n");
    exit(1);
}
