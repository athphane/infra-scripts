<?php
return new class {
    public function make($name) { return $this; }
    public function bootstrap() {}
    public function get($key) {
        if ($key !== 'queue.connections.test') { return null; }
        return json_decode(file_get_contents(__DIR__.'/queue.json'), true);
    }
};
