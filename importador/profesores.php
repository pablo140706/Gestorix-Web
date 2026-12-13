<?php
// =====================================================================
//  profesores.php: links y métricas de MisProfesores.
// =====================================================================
//  Lee data/profesores/links-cedulas.csv:
//
//      nombre,link,calidad,recomiendan,dificultad
//
//  · calidad (0–10), recomiendan (0–100, sin %), dificultad (0–10): las de
//    MisProfesores. Vacías = no se tocan; si traen número, pisan las de la base.
//  · link: la dirección de MisProfesores; "SI" = ya estaba en la base;
//    "NO" = no tiene perfil en MisProfesores.
//
//  Uso:  docker compose run --rm web php importador/profesores.php
//        (con --prueba solo reporta, no guarda nada)
// =====================================================================

require __DIR__ . '/comun.php';
require __DIR__ . '/../html/lib/db.php';

$prueba = in_array('--prueba', $argv, true);
$archivo = __DIR__ . '/../data/profesores/links-cedulas.csv';
if (!is_file($archivo)) { fwrite(STDERR, "No existe data/profesores/links-cedulas.csv\n"); exit(1); }
$pdo = db();

function palabras(string $nombre): array
{
    $n = norm($nombre);
    $n = preg_replace('/\bM\. EN [A-Z.]+\s*/u', '', $n);
    $sin = array_filter(explode(' ', $n), fn($t) => !in_array($t, ['DR.', 'DRA.', 'ING.', 'LIC.', 'MTRO.', 'MTRA.'], true));
    return array_values($sin);
}

function mismoNombre(array $base, array $csv): bool
{
    if (count($base) !== count($csv)) { return false; }
    foreach ($base as $i => $t) {
        if ($t === $csv[$i]) { continue; }
        if (preg_match('/^([A-Z]+)\.$/', $t, $m) && str_starts_with($csv[$i], $m[1])) { continue; }
        if ($i === count($base) - 1 && str_starts_with($csv[$i], $t)) { continue; }
        return false;
    }
    return true;
}

$profes = $pdo->query('SELECT id, nombre, nombre_norm, mp_link FROM profesor')->fetchAll();
$porNorm = [];
foreach ($profes as $p) { $porNorm[$p['nombre_norm']] = $p; }

function buscar(string $nombre, array $porNorm, array $profes): ?array
{
    if (isset($porNorm[norm($nombre)])) { return $porNorm[norm($nombre)]; }
    $csv = palabras($nombre);
    $hits = array_values(array_filter($profes, fn($p) => mismoNombre(palabras($p['nombre']), $csv)));
    return count($hits) === 1 ? $hits[0] : null;
}

$f = fopen($archivo, 'r');
fgetcsv($f);
$conMetricas = 0; $linksNuevos = 0; $sinPerfil = 0;
$noEncontrados = []; $linksDistintos = []; $raras = []; $porTitulo = [];
$cambios = [];
while (($r = fgetcsv($f)) !== false) {
    if (!$r || trim($r[0]) === '') { continue; }
    [$nombre, $link, $mCal, $mRec, $mDif] = array_pad(array_map('trim', $r), 5, '');
    $p = buscar($nombre, $porNorm, $profes);
    if (!$p) { $noEncontrados[] = $nombre; continue; }
    if ($p['nombre_norm'] !== norm($nombre)) { $porTitulo[] = "$nombre = {$p['nombre']}"; }

    $nuevoLink = null;
    if (str_starts_with($link, 'http')) {
        if (!$p['mp_link']) { $nuevoLink = $link; $linksNuevos++; }
        elseif (rtrim($p['mp_link'], '/') !== rtrim($link, '/')) { $linksDistintos[] = "$nombre: base {$p['mp_link']} · CSV $link"; }
    } elseif ($link === 'NO') { $sinPerfil++; }

    $metr = [];
    foreach ([['mp_calidad', $mCal, 10], ['mp_recomiendan', rtrim($mRec, '%'), 100], ['mp_dificultad', $mDif, 10]] as [$col, $v, $max]) {
        if ($v === '') { continue; }
        $v = str_replace(',', '.', $v);
        if (!is_numeric($v) || $v < 0 || $v > $max) { $raras[] = "$nombre: $col = «{$v}» fuera de 0–$max; no se guarda"; continue; }
        $metr[$col] = (float)$v;
    }
    if ($metr) { $conMetricas++; }
    if ($nuevoLink !== null || $metr) { $cambios[] = [(int)$p['id'], $nuevoLink, $metr]; }
}
fclose($f);

if (!$prueba) {
    $pdo->beginTransaction();
    $upLink = $pdo->prepare('UPDATE profesor SET mp_link = ? WHERE id = ? AND mp_link IS NULL');
    foreach ($cambios as [$id, $link, $metr]) {
        foreach ($metr as $col => $v) { $pdo->prepare("UPDATE profesor SET $col = ? WHERE id = ?")->execute([$v, $id]); }
        if ($link !== null) { $upLink->execute([$link, $id]); }
    }
    $pdo->commit();
}

$out = fn($t, $a) => print("$t (" . count($a) . ")" . ($a ? ":\n  " . implode("\n  ", $a) : '') . "\n");
echo ($prueba ? "PRUEBA: no se guardó nada.\n" : "Guardado.\n");
echo "Links nuevos: $linksNuevos · sin perfil en MisProfesores: $sinPerfil · métricas de $conMetricas profesores\n";
$out('Cruzados quitando título o iniciales', $porTitulo);
$out('No encontrados en la base', $noEncontrados);
$out('Link distinto al de la base (no se pisó)', $linksDistintos);
$out('Valores fuera de rango', $raras);
