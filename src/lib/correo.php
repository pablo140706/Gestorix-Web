<?php
// =====================================================================
//  Envío de correos (verificación de cuenta y "olvidé mi contraseña").
// =====================================================================
//  Soporta dos métodos:
//    1. Brevo API HTTPS (recomendado para Render Free, puerto 443):
//         BREVO_API_KEY=xkeysib-...
//         SMTP_FROM=correo-verificado@gmail.com
//         SMTP_FROM_NAME=Gestorix
//    2. SMTP SSL tradicional (Docker local, puerto 465 con Gmail):
//         SMTP_HOST=smtp.gmail.com      SMTP_PORT=465
//         SMTP_USER=correo-del-sitio@gmail.com
//         SMTP_PASSWORD=contraseña de aplicación (16 letras)
//
//  Si ninguno está configurado (o falla el envío), el correo NO rompe
//  la app: su texto completo, con el enlace, sale en los logs del servidor.
// =====================================================================

function remitenteCorreo(): string
{
    return trim((string)(getenv('SMTP_FROM') ?: getenv('SMTP_USER') ?: ''));
}

function brevoConfigurado(): bool
{
    return trim((string)(getenv('BREVO_API_KEY') ?: '')) !== ''
        && filter_var(remitenteCorreo(), FILTER_VALIDATE_EMAIL) !== false;
}

function smtpConfigurado(): bool
{
    return trim((string)(getenv('SMTP_HOST') ?: '')) !== ''
        && trim((string)(getenv('SMTP_USER') ?: '')) !== ''
        && (getenv('SMTP_PASSWORD') ?: '') !== '';
}

function correoConfigurado(): bool
{
    return brevoConfigurado() || smtpConfigurado();
}

// true si el proveedor lo aceptó; false si salió solo en el log.
function enviarCorreo(string $para, string $asunto, string $texto): bool
{
    $listo = correoConfigurado();
    if ($listo) {
        try {
            if (brevoConfigurado()) {
                enviarPorBrevo($para, $asunto, $texto);
            } else {
                enviarPorSmtp($para, $asunto, $texto);
            }
            return true;
        } catch (Throwable $e) {
            error_log('CORREO no enviado: ' . $e->getMessage());
        }
    }
    $sep = str_repeat('=', 60);
    $nota = $listo ? 'falló el envío; ver arriba' : 'no se manda; falta configurar correo en variables de entorno';
    error_log("\n$sep\nCORREO ($nota)\nPara:   $para\nAsunto: $asunto\n\n$texto\n$sep");
    return false;
}

function enviarPorBrevo(string $para, string $asunto, string $texto): void
{
    if (preg_match('/[\r\n<>]/', $para) || !filter_var($para, FILTER_VALIDATE_EMAIL)) {
        throw new RuntimeException('Destinatario inválido.');
    }

    $apiKey = trim((string)getenv('BREVO_API_KEY'));
    $de     = remitenteCorreo();
    $nombre = trim((string)(getenv('SMTP_FROM_NAME') ?: 'Gestorix'));
    $payload = json_encode([
        'sender'      => ['name' => $nombre, 'email' => $de],
        'to'          => [['email' => $para]],
        'subject'     => $asunto,
        'textContent' => $texto,
    ], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);

    $url = 'https://api.brevo.com/v3/smtp/email';
    $headers = [
        'Accept: application/json',
        'Content-Type: application/json',
        'api-key: ' . $apiKey,
    ];

    if (function_exists('curl_init')) {
        $ch = curl_init($url);
        curl_setopt_array($ch, [
            CURLOPT_POST           => true,
            CURLOPT_POSTFIELDS     => $payload,
            CURLOPT_HTTPHEADER     => $headers,
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_CONNECTTIMEOUT => 8,
            CURLOPT_TIMEOUT        => 12,
        ]);
        $resp = curl_exec($ch);
        $err  = curl_error($ch);
        $code = (int)curl_getinfo($ch, CURLINFO_HTTP_CODE);
        curl_close($ch);
        if ($resp === false) {
            throw new RuntimeException("Brevo curl error: $err");
        }
    } else {
        $ctx = stream_context_create([
            'http' => [
                'method'        => 'POST',
                'header'        => implode("\r\n", $headers),
                'content'       => $payload,
                'timeout'       => 12,
                'ignore_errors' => true,
            ],
        ]);
        $resp = @file_get_contents($url, false, $ctx);
        $code = 0;
        if (isset($http_response_header[0]) && preg_match('/\s(\d{3})\s/', $http_response_header[0], $m)) {
            $code = (int)$m[1];
        }
        if ($resp === false) {
            throw new RuntimeException('No se pudo conectar a la API de Brevo.');
        }
    }

    if ($code < 200 || $code >= 300) {
        throw new RuntimeException("Brevo HTTP $code: " . mb_substr(trim((string)$resp), 0, 300));
    }
}

function enviarPorSmtp(string $para, string $asunto, string $texto): void
{
    // $para ya viene validado, pero un salto de línea aquí permitiría
    // colar encabezados o destinatarios extra: se rechaza por si acaso.
    if (preg_match('/[\r\n<>]/', $para)) { throw new RuntimeException('Destinatario inválido.'); }

    $host   = getenv('SMTP_HOST');
    $puerto = (int)(getenv('SMTP_PORT') ?: 465);
    $usuario = getenv('SMTP_USER');
    $de     = remitenteCorreo() ?: $usuario;
    $nombre = getenv('SMTP_FROM_NAME') ?: 'Gestorix';

    $s = @stream_socket_client("ssl://$host:$puerto", $errno, $errstr, 15);
    if (!$s) { throw new RuntimeException("No se pudo conectar a $host:$puerto ($errstr)."); }
    stream_set_timeout($s, 15);

    // Lee la respuesta del servidor (puede ser de varias líneas: "250-…"
    // y la última "250 …") y revisa que el código sea el esperado.
    $leer = function (int $esperado) use ($s): void {
        $r = '';
        while (($linea = fgets($s, 1024)) !== false) {
            $r .= $linea;
            if (strlen($linea) < 4 || $linea[3] === ' ') { break; }
        }
        if ((int)substr($r, 0, 3) !== $esperado) {
            throw new RuntimeException("SMTP esperaba $esperado y contestó: " . trim($r));
        }
    };
    $orden = function (string $linea, int $esperado) use ($s, $leer): void {
        fwrite($s, $linea . "\r\n");
        $leer($esperado);
    };

    try {
        $leer(220);
        $orden('EHLO gestorix', 250);
        $orden('AUTH LOGIN', 334);
        $orden(base64_encode($usuario), 334);
        $orden(base64_encode(getenv('SMTP_PASSWORD')), 235);   // 535 = usuario o contraseña de aplicación mal
        $orden("MAIL FROM:<$de>", 250);
        $orden("RCPT TO:<$para>", 250);
        $orden('DATA', 354);

        // Asunto y remitente en UTF-8 (acentos, ¡, ñ) y el cuerpo en base64:
        // así ninguna línea del texto se confunde con el "." que cierra el correo.
        $dominio = substr(strrchr($de, '@'), 1) ?: 'gestorix';
        $correo = implode("\r\n", [
            'Date: ' . date('r'),
            'From: =?UTF-8?B?' . base64_encode($nombre) . "?= <$de>",
            "To: <$para>",
            'Subject: =?UTF-8?B?' . base64_encode($asunto) . '?=',
            'Message-ID: <' . bin2hex(random_bytes(12)) . "@$dominio>",
            'MIME-Version: 1.0',
            'Content-Type: text/plain; charset=UTF-8',
            'Content-Transfer-Encoding: base64',
            '',
            rtrim(chunk_split(base64_encode($texto), 76, "\r\n")),
        ]);
        $orden($correo . "\r\n.", 250);
        fwrite($s, "QUIT\r\n");
    } finally {
        fclose($s);
    }
}

// Dirección pública de la app, para armar los enlaces de los correos.
function urlApp(string $ruta = ''): string
{
    return rtrim(getenv('APP_URL') ?: 'http://localhost:8080', '/') . '/' . ltrim($ruta, '/');
}
