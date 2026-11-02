"""Render managed nginx performance settings without changing application caches."""

from pathlib import Path
import re
import sys


ASSETS = r'''# Managed by infra-scripts/web-performance.sh.
gzip on;
gzip_vary on;
gzip_comp_level 5;
gzip_min_length 1024;
gzip_types text/plain text/css text/javascript application/javascript
    application/json application/xml image/svg+xml application/wasm;

# Hashed Vite assets can be cached permanently. Never route misses to PHP.
location ~* '^/build/assets/[^/]+-[A-Za-z0-9_-]{8,}\.(?:css|js|mjs|wasm|woff2?|ttf|otf|png|jpe?g|gif|svg|webp|avif|ico)$' {
    try_files $uri =404;
    add_header_inherit merge;
    add_header Cache-Control "public, max-age=31536000, immutable";
}

# Other public static assets revalidate after one hour. Uploads and application
# routes keep their own behavior, including Laravel's private/no-cache headers.
location ~* '^/(?:build/|css/|js/|fonts/|images/)[^?]*\.(?:css|js|mjs|wasm|woff2?|ttf|otf|png|jpe?g|gif|svg|webp|avif|ico)$' {
    try_files $uri =404;
    add_header_inherit merge;
    add_header Cache-Control "public, max-age=3600, must-revalidate";
}
'''


def main():
    action, filename = sys.argv[1:3]
    path = Path(filename)
    if action == 'assets':
        path.write_text(ASSETS)
        return

    text = path.read_text()
    if action == 'main':
        include = 'include /etc/nginx/infra-modules/*.conf;'
        if include not in text:
            text = include + '\n' + text
    elif action == 'site':
        if re.search(r'^\s*location\s+[^\n]*(?:build|assets|css|/js|fonts|images|woff|png|svg)', text, re.MULTILINE):
            raise ValueError('Review existing static asset locations before applying this profile.')
        include = 'include /etc/nginx/snippets/infra-static-assets.conf;'
        if include not in text:
            # Apply to the application server only, never the HTTP redirect block.
            roots = list(re.finditer(r'^(\s*)root\s+[^;]+;', text, re.MULTILINE))
            if len(roots) != 1:
                raise ValueError('Expected one public document root in the site config.')
            root = roots[0]
            text = text[:root.end()] + '\n' + root[1] + include + text[root.end():]
    else:
        raise ValueError('Unknown operation')

    path.write_text(text)


if __name__ == '__main__':
    main()
