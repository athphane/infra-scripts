"""Private bundle validation and dotenv handling for migrate-laravel.sh."""

import gzip
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import stat
import sys
import tarfile
import time
from urllib.parse import urlsplit


ASSIGNMENT = re.compile(r'^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$')
PAYLOADS = ('source.env', 'files.tar.gz', 'database.sql.gz')


def settings(path):
    values = {}
    for line in path.read_text().splitlines():
        match = ASSIGNMENT.match(line)
        if not match:
            continue
        key, value = match.groups()
        if key in values:
            raise ValueError(f'Duplicate environment key: {key}')
        value = value.strip()
        if value.startswith(('"', "'")):
            if not re.search(re.escape(value[0]) + r'\s*(?:#.*)?$', value[1:]):
                raise ValueError(f'Multiline environment values need separate review: {key}')
        values[key] = value
    return values


def literal(values, key, default=''):
    value = values.get(key, default)
    if value.startswith(('"', "'")):
        end = value.rfind(value[0])
        value = value[1:end]
    else:
        value = re.split(r'\s+#', value, maxsplit=1)[0].strip()
    if '$' in value or '\\' in value:
        raise ValueError(f'Use a literal environment value for {key}')
    return value


def source_metadata(path):
    values = settings(path)
    if literal(values, 'DB_CONNECTION') != 'mysql':
        raise ValueError('Only Laravel MySQL sites are supported')
    database = literal(values, 'DB_DATABASE')
    if not re.fullmatch(r'[a-z][a-z0-9_]{0,26}', database):
        raise ValueError('Database name must use 1-27 lowercase letters, digits or underscores')
    if database in ('mysql', 'sys', 'information_schema', 'performance_schema'):
        raise ValueError('System databases cannot be migrated')
    if literal(values, 'DB_HOST') not in ('localhost', '127.0.0.1'):
        raise ValueError('Source database must use local MySQL')
    if literal(values, 'DB_PORT', '3306') != '3306':
        raise ValueError('Only the local default MySQL port is supported')
    for key in ('DB_URL', 'DATABASE_URL'):
        if literal(values, key):
            raise ValueError(f'{key} needs separate review before migration')
    if not literal(values, 'APP_KEY'):
        raise ValueError('The original APP_KEY is required')
    if literal(values, 'APP_MAINTENANCE_DRIVER', 'file') != 'file':
        raise ValueError('Only file-based maintenance mode is supported')
    url = urlsplit(literal(values, 'APP_URL'))
    if (url.scheme not in ('http', 'https') or not url.hostname or url.port
            or url.username or url.password or url.path not in ('', '/')
            or url.query or url.fragment):
        raise ValueError('APP_URL must be a plain HTTP(S) domain')
    if (not re.fullmatch(r'[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?', url.hostname)
            or len(url.hostname) > 253 or '.' not in url.hostname or '..' in url.hostname):
        raise ValueError('APP_URL contains an unsupported hostname')
    return {'database': database, 'domain': url.hostname}


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            result.update(chunk)
    return result.hexdigest()


def validate_archive(path):
    with tarfile.open(path, 'r:gz') as archive:
        members = archive.getmembers()
    links = {}
    names = set()
    files = set()
    for member in members:
        if member.mode & 0o6000:
            raise ValueError('Archive contains privileged file permissions')
        name = PurePosixPath(member.name)
        if name == PurePosixPath('.') and member.isdir():
            continue
        if name.is_absolute() or '..' in name.parts or not name.parts:
            raise ValueError('Archive contains an unsafe path')
        if name in names:
            raise ValueError('Archive contains duplicate paths')
        names.add(name)
        if not (member.isdir() or member.isfile() or member.issym()):
            raise ValueError('Archive contains a device, hard link or other unsupported entry')
        if member.issym():
            target = posixpath.normpath(posixpath.join(str(name.parent), member.linkname))
            if target.startswith('/') or target == '..' or target.startswith('../'):
                raise ValueError('Archive symlink points outside the application')
            links[name] = member.linkname
        if member.isfile():
            files.add(name)
    for name in names:
        if any(parent in links for parent in name.parents):
            raise ValueError('Archive contains files beneath a symlink')
    for required in ('artisan', 'composer.json', 'vendor/autoload.php', 'public/index.php'):
        if PurePosixPath(required) not in files:
            raise ValueError(f'Archive is missing a regular application file: {required}')
    for required in ('storage', 'bootstrap'):
        if PurePosixPath(required) in links or PurePosixPath(required) in files:
            raise ValueError(f'Application runtime directory must not be a file or symlink: {required}')

    # Resolve link chains before collapsing '..': link/.. can escape when
    # link points to '.', even though lexical normalization says it is safe.
    for name, target in links.items():
        resolved = list(name.parent.parts)
        remaining = target.split('/')
        hops = 0
        while remaining:
            component = remaining.pop(0)
            if component in ('', '.'):
                continue
            if component == '..':
                if not resolved:
                    raise ValueError('Archive symlink chain escapes the application')
                resolved.pop()
                continue
            resolved.append(component)
            path = PurePosixPath(*resolved)
            if path in links:
                hops += 1
                if hops > 40:
                    raise ValueError('Archive contains cyclic symlinks')
                resolved.pop()
                remaining = links[path].split('/') + remaining
    reserved_paths = (
        '.env', 'tmp', 'logs', 'bootstrap/cache', 'storage/framework',
        'storage/logs', 'public/hot',
    )
    for reserved in reserved_paths:
        if any(name == PurePosixPath(reserved) or PurePosixPath(reserved) in name.parents for name in names):
            raise ValueError(f'Archive contains a reserved runtime path: {reserved}')


def verify(directory):
    for name in (*PAYLOADS, 'manifest.json'):
        mode = (directory / name).lstat().st_mode
        if not stat.S_ISREG(mode):
            raise ValueError(f'Bundle file must be regular: {name}')
    manifest = json.loads((directory / 'manifest.json').read_text())
    if not isinstance(manifest, dict) or manifest.get('format') != 1:
        raise ValueError('Unsupported migration bundle format')
    if set(manifest.get('sha256', {})) != set(PAYLOADS):
        raise ValueError('Bundle checksums are missing or unexpected')
    for name in PAYLOADS:
        if digest(directory / name) != manifest['sha256'][name]:
            raise ValueError(f'Bundle checksum mismatch: {name}')
    metadata = source_metadata(directory / 'source.env')
    if any(manifest.get(key) != value for key, value in metadata.items()):
        raise ValueError('Manifest and environment metadata differ')
    if not re.fullmatch(r'[0-9]+\.[0-9]+', manifest.get('php', '')):
        raise ValueError('Invalid PHP version in bundle')
    mysql = manifest.get('mysql', '')
    if (not re.fullmatch(r'8\.(?:0|4)\.[0-9]+(?:[-+][A-Za-z0-9.+~-]+)?', mysql)
            or 'MariaDB' in mysql or 'Percona' in mysql):
        raise ValueError('Unsupported MySQL version in bundle')
    if manifest.get('architecture') not in ('x86_64', 'aarch64'):
        raise ValueError('Unsupported source architecture')
    validate_archive(directory / 'files.tar.gz')
    size = 0
    with gzip.open(directory / 'database.sql.gz', 'rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            size += len(chunk)
    if size == 0:
        raise ValueError('Database backup is empty')
    return manifest


def merge_environment(source, credentials, destination):
    source_metadata(source)
    new_values = settings(credentials)
    expected = {'DB_CONNECTION', 'DB_HOST', 'DB_PORT', 'DB_DATABASE', 'DB_USERNAME', 'DB_PASSWORD'}
    if set(new_values) != expected:
        raise ValueError('Unexpected destination credential file')
    lines = []
    for line in source.read_text().splitlines():
        match = ASSIGNMENT.match(line)
        if match and (match[1].startswith('DB_') or match[1] == 'DATABASE_URL'):
            continue
        lines.append(line)
    lines.extend(f'{key}={value}' for key, value in new_values.items())
    with open(destination, 'x', opener=lambda path, flags: os.open(path, flags, 0o600)) as stream:
        stream.write('\n'.join(lines) + '\n')


def main():
    action = sys.argv[1]
    directory = Path(sys.argv[2])
    if action == 'source':
        print(source_metadata(directory)['database'])
    elif action == 'storage-link':
        link = directory / 'public/storage'
        if link.is_symlink():
            link.unlink()
            link.symlink_to('../storage/app/public')
        elif not link.exists():
            link.symlink_to('../storage/app/public')
    elif action == 'seal':
        manifest = source_metadata(directory / 'source.env')
        manifest.update(format=1, php=sys.argv[3], mysql=sys.argv[4], architecture=sys.argv[5])
        manifest['sha256'] = {name: digest(directory / name) for name in PAYLOADS}
        with (directory / 'manifest.json').open('x') as stream:
            json.dump(manifest, stream, indent=2)
            stream.write('\n')
    elif action == 'verify':
        manifest = verify(directory)
        print(*(manifest[key] for key in ('database', 'php', 'domain', 'mysql', 'architecture')))
    elif action == 'environment':
        merge_environment(directory, Path(sys.argv[3]), Path(sys.argv[4]))
    elif action == 'maintenance':
        payload = {
            'time': int(time.time()),
            'status': 503,
            'retry': 60,
            'secret': None,
            'redirect': None,
        }
        directory.write_text(json.dumps(payload))
        directory.chmod(0o600)
    else:
        raise ValueError('Unknown migration helper action')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, tarfile.TarError) as error:
        print(f'Error: {error}', file=sys.stderr)
        sys.exit(1)
