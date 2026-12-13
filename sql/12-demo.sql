-- =====================================================================
--  Gestorix · 12-demo.sql · cuenta demo verificada para evaluacion
-- =====================================================================
--  Cuenta de prueba (sin credenciales en texto plano en el repo).
-- =====================================================================

INSERT INTO usuario (correo, hash, verificado, alias, rol, carrera, ingreso)
VALUES (
    'demo@gestorix.escom',
    '$2y$10$KknL2FneRr.sAgd3u2BB1eiV8mpj7.DCH/.Ie1IJf8W0NRaDpxz6e',
    true,
    'Ajolote Demo 26',
    'alumno',
    'ISC',
    '25/1'
)
ON CONFLICT (correo) DO NOTHING;

INSERT INTO avance (usuario, materia, veces, calif, calif_ets, resultado, resultado_ets, periodo_reprobada, proyecto_en_curso)
SELECT u.id, v.materia, v.veces, v.calif, v.calif_ets, v.resultado, v.resultado_ets, v.periodo_reprobada, false
FROM usuario u
CROSS JOIN (VALUES
    ('C101', 1, 9,  NULL::smallint, NULL::varchar(9), NULL::varchar(9), NULL::varchar(4)),
    ('C102', 1, 8,  NULL, NULL, NULL, NULL),
    ('C103', 1, 7,  NULL, NULL, NULL, NULL),
    ('C104', 1, 8,  NULL, NULL, NULL, NULL),
    ('C105', 1, 10, NULL, NULL, NULL, NULL),
    ('C201', 1, 9,  NULL, NULL, NULL, NULL),
    ('C202', 1, 8,  NULL, NULL, NULL, NULL),
    ('C203', 1, 5,  NULL, NULL, NULL, '26/1'),
    ('C204', 1, 7,  NULL, NULL, NULL, NULL),
    ('C205', 1, 9,  NULL, NULL, NULL, NULL),
    ('C206', 1, 8,  NULL, NULL, NULL, NULL)
) AS v(materia, veces, calif, calif_ets, resultado, resultado_ets, periodo_reprobada)
WHERE u.correo = 'demo@gestorix.escom'
ON CONFLICT (usuario, materia) DO NOTHING;

INSERT INTO recordatorio (usuario, fecha, hora, titulo, materia, nota)
SELECT u.id, DATE '2026-12-14', TIME '10:30', 'Proyecto final de Bases de Datos', 'C306', 'Entregar despliegue en linea y repositorio'
FROM usuario u
WHERE u.correo = 'demo@gestorix.escom'
  AND NOT EXISTS (
      SELECT 1 FROM recordatorio r WHERE r.usuario = u.id AND r.titulo = 'Proyecto final de Bases de Datos'
  );
