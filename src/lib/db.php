<?php
// =====================================================================
//  La única conexión a la base. Todo lo demás hace:
//      require __DIR__ . '/../lib/db.php';   $pdo = db();
//  Soporta DATABASE_URL (Render/Neon/Supabase) o variables DB_* sueltas.
// =====================================================================

function db(): PDO
{
    static $pdo = null;
    if ($pdo === null) {
        $url = getenv('DATABASE_URL') ?: '';
        if ($url !== '') {
            $u = parse_url($url);
            $host = $u['host'] ?? 'localhost';
            $port = (string)($u['port'] ?? 5432);
            $name = ltrim($u['path'] ?? '', '/');
            $user = isset($u['user']) ? rawurldecode($u['user']) : '';
            $pass = isset($u['pass']) ? rawurldecode($u['pass']) : '';
            parse_str($u['query'] ?? '', $q);
            $ssl = $q['sslmode'] ?? (getenv('DB_SSLMODE') ?: 'require');
        } else {
            $host = getenv('DB_HOST') ?: 'db';
            $port = getenv('DB_PORT') ?: '5432';
            $name = getenv('DB_NAME') ?: 'gestorix';
            $user = getenv('DB_USER') ?: '';
            $pass = getenv('DB_PASSWORD') ?: '';
            $ssl  = getenv('DB_SSLMODE') ?: '';
        }
        $dsn = sprintf('pgsql:host=%s;port=%s;dbname=%s%s',
            $host, $port, $name, $ssl !== '' ? ';sslmode=' . $ssl : '');
        $pdo = new PDO($dsn, $user, $pass, [
            PDO::ATTR_ERRMODE            => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
        ]);
    }
    return $pdo;
}
