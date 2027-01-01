package main

import (
	"context"
	"slices"
	"testing"
)

func TestNightwatch(t *testing.T) {
	root := t.TempDir()
	t.Setenv("PATH", root)
	s := site{Domain: "example.com", Type: "php", Laravel: true, PHP: "8.4", User: "app", Path: "/srv/www/example.com"}
	op, err := prepare(s, "Install Nightwatch", "")
	if err != nil || !slices.Equal(op.args, []string{"laravel-nightwatch.sh", "app", "example.com", "8.4"}) {
		t.Fatal(op, err)
	}
	const config = `# Managed by infra-scripts laravel-nightwatch: app
[program:infra-nightwatch-app]
directory=/srv/www/example.com
user=app
command=/usr/bin/php8.4 /srv/www/example.com/artisan nightwatch:agent --listen-on=127.0.0.1:2408
numprocs=1`
	fixture(t, root, "etc/supervisor/conf.d/infra-nightwatch-app.conf", config)
	mockTool(t, root, "supervisorctl", "echo 'infra-nightwatch-app STOPPED private information'; exit 3")
	sites := []site{s}
	attachWorkers(context.Background(), root, sites)
	s = sites[0]
	if s.Nightwatch == nil || s.Nightwatch.State != "STOPPED" || s.Nightwatch.Endpoint != "127.0.0.1:2408" || len(s.Workers) != 0 {
		t.Fatal(s)
	}
	for _, verb := range []string{"start", "stop", "restart"} {
		op, err = prepare(s, operations["nightwatch-"+verb], "")
		if err != nil || !slices.Equal(op.args[3:], []string{verb, "infra-nightwatch-app"}) {
			t.Fatal(op, err)
		}
	}
	sites[0].Path = "/srv/www/other.example.com"
	attachWorkers(context.Background(), root, sites)
	if _, err = prepare(sites[0], "Stop Nightwatch", ""); err == nil {
		t.Fatal("controlled another site's agent")
	}
}
