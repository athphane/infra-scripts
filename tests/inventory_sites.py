import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
from inventory.sites import discover


class SitesTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.enabled = self.root / "etc/nginx/sites-enabled"
        self.enabled.mkdir(parents=True)

    def write(self, name, content=""):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        return path

    def test_php_and_certbot(self):
        config = self.write("etc/nginx/sites-available/example.com", """
            server {
                server_name example.com
                    www.example.com; # alias
                root /srv/www/example.com/public;
                location ~ \\.php$ {
                    fastcgi_pass unix:/run/php/infra-app.sock;
                }
                ssl_certificate /etc/cert.pem; # managed by Certbot
            }
            server {
                server_name example.com www.example.com;
                return 404;
            }
        """)
        (self.enabled / "example.com").symlink_to(config)
        self.write("etc/cert.pem")
        self.write("srv/www/example.com/artisan")
        self.write("srv/www/example.com/composer.json")
        self.write("etc/php/8.4/fpm/pool.d/infra-app.conf", "listen = /run/php/infra-app.sock")
        self.write("etc/php/8.3/fpm/pool.d/infra-app.conf", "listen = /run/php/other.sock")

        with patch("inventory.sites.subprocess.run") as run:
            run.return_value.stdout = "notAfter=Jan  1 00:00:00 2000 GMT\n"
            site, = discover(self.root)

        self.assertEqual(site["aliases"], ["www.example.com"])
        self.assertEqual(site["type"], "php")
        self.assertEqual(site["user"], "app")
        self.assertEqual(site["php"], "8.4")
        self.assertTrue(site["laravel"])
        self.assertEqual(site["certificate"], "expired 2000-01-01")

    def test_ambiguous_pool_and_future_certificate(self):
        self.write("etc/nginx/sites-enabled/example.com", """
            server_name example.com;
            root /srv/www/example.com/public;
            fastcgi_pass unix:/run/php/infra-app.sock;
            ssl_certificate /etc/cert.pem;
        """)
        self.write("etc/cert.pem")
        for version in ("8.3", "8.4"):
            self.write(
                f"etc/php/{version}/fpm/pool.d/infra-app.conf",
                "listen = /run/php/infra-app.sock",
            )

        with patch("inventory.sites.subprocess.run") as run:
            run.return_value.stdout = "notAfter=Dec 31 23:59:59 2099 GMT\n"
            site, = discover(self.root)

        self.assertEqual(site["php"], "")
        self.assertFalse(site["laravel"])
        self.assertRegex(site["certificate"], r"^expires 2099-12-31 \(\d+ days\)$")

    def test_static_tunnel_proxy_and_unmanaged(self):
        self.write("etc/nginx/sites-enabled/docs.example.com", """
            server_name docs.example.com;
            root /srv/www/docs.example.com/public;
            # fastcgi_pass unix:/run/php/infra-app.sock;
            ssl_certificate /missing;
        """)
        self.write("etc/nginx/sites-enabled/api.example.com", """
            server_name api.example.com;
            listen 127.0.0.1:8080;
            location / { proxy_pass http://127.0.0.1:3000; }
        """)
        self.write("etc/nginx/sites-enabled/other.example.com", """
            server_name other.example.com;
            root /var/www/custom;
        """)
        self.write("etc/nginx/sites-available/disabled.example.com", """
            server_name disabled.example.com;
            root /srv/www/disabled.example.com/public;
        """)

        proxy, static = discover(self.root)
        self.assertEqual(proxy["type"], "proxy")
        self.assertEqual(proxy["exposure"], "tunnel")
        self.assertEqual(proxy["upstream"], "http://127.0.0.1:3000")
        self.assertEqual(proxy["certificate"], "external")
        self.assertEqual(static["type"], "static")
        self.assertEqual(static["certificate"], "unknown")


if __name__ == "__main__":
    unittest.main()
