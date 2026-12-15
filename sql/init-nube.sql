-- >>> 00-tablas.sql
-- =====================================================================
--  Gestorix · 00-tablas.sql · esquema de la base (Postgres 17)
-- =====================================================================
--  Lo corre Postgres solo la primera vez, cuando el volumen de la base
--  está vacío (docker-entrypoint-initdb.d). Para cambiar el esquema con
--  la base ya en uso se escribe un archivo nuevo en migraciones/.
--
--  Reglas de negocio: CLAUDE.md §4–§7. Esquema cerrado el 2026-11-08.
--
--  Convenciones:
--   · Las tablas del catálogo (carrera, materia, profesor, oferta…) NO
--     borran en cascada: pgAdmin se niega a borrar una materia o un
--     profesor que se está usando.
--   · Lo que es de un usuario (avance, horario, agenda) sí se borra
--     cuando el usuario borra su cuenta.
-- =====================================================================


-- ---------------------------------------------------------------------
--  1. Plan de estudios
-- ---------------------------------------------------------------------

CREATE TABLE carrera (
    codigo          VARCHAR(3)  PRIMARY KEY,           -- ISC, IA, LCD
    letra           CHAR(1)     NOT NULL UNIQUE        -- la de la clave y el grupo
                    CHECK (letra IN ('A', 'B', 'C')),  -- C = ISC, B = IA, A = LCD
    nombre          TEXT        NOT NULL,
    plan            SMALLINT    NOT NULL,              -- 2020
    carga_min_ua    SMALLINT    NOT NULL,              -- 4
    carga_media_ua  SMALLINT    NOT NULL,              -- 7 en ISC, 6 en IA y LCD
    carga_max_ua    SMALLINT    NOT NULL,              -- 9
    CHECK (0 < carga_min_ua
           AND carga_min_ua   <= carga_media_ua
           AND carga_media_ua <= carga_max_ua)
);

CREATE TABLE materia (
    clave        VARCHAR(5)    PRIMARY KEY,            -- clave oficial: C101, B643…
    carrera      VARCHAR(3)    NOT NULL REFERENCES carrera,
    nombre       TEXT          NOT NULL,               -- como se ve en la app, con acentos
    nombre_saes  TEXT          NOT NULL,               -- tal cual lo escribe SAES (para cruzar)
    nombre_en    TEXT,                                 -- nombre oficial en inglés (optativas de ISC)
    tipo         CHAR(3)       NOT NULL CHECK (tipo IN ('OBL', 'OPT')),
    semestre     SMALLINT      NOT NULL CHECK (semestre BETWEEN 1 AND 8),
    creditos     NUMERIC(4,1)  NOT NULL CHECK (creditos > 0),   -- solo informativo
    ua           SMALLINT      NOT NULL DEFAULT 1 CHECK (ua IN (1, 2)),  -- TT I y TT II = 2
    horas_t      NUMERIC(3,1),
    horas_p      NUMERIC(3,1),
    orden        SMALLINT,                             -- posición dentro de su semestre
    -- En IA y LCD cada optativa tiene clave de 6.º y de 7.º en SAES, pero
    -- solo vale la del semestre que marca su PDF. Se guardan las dos; la
    -- otra lleva se_ofrece = false y la app no la muestra.
    se_ofrece    BOOLEAN       NOT NULL DEFAULT true,
    -- TT I, TT II y la Estancia profesional NO llevan clase: son proyectos y
    -- solo tienen calificación (usuario, 2026-11-25). No tienen oferta ni
    -- grupo ni horario; en SAES son los grupos X, con cupo sin límite.
    sin_clase    BOOLEAN       NOT NULL DEFAULT false,
    -- Propósito y temas del programa sintético, tal cual el PDF: el
    -- propósito, una línea en blanco y una línea por unidad ("I. …").
    -- Lo llena importador/materias.php.
    descripcion  TEXT,
    -- NULL = salió del programa oficial (el PDF). Si no, de dónde se
    -- investigó (el PDF es un escaneo sin texto): data/programas/investigadas.csv.
    descripcion_fuente TEXT,
    pdf          TEXT,                                 -- ruta relativa: materias/C101.pdf
    -- El importador encuentra la materia por carrera + semestre + nombre de
    -- SAES (en IA y LCD el nombre se repite entre 6.º y 7.º).
    UNIQUE (carrera, semestre, nombre_saes),
    CONSTRAINT materia_clave_tipo_uk UNIQUE (clave, tipo)
);

CREATE TABLE materia_obligatoria (
    clave      VARCHAR(5)  PRIMARY KEY,
    tipo       CHAR(3)     NOT NULL DEFAULT 'OBL' CHECK (tipo = 'OBL'),
    sin_clase  BOOLEAN     NOT NULL DEFAULT false,
    orden      SMALLINT,
    FOREIGN KEY (clave, tipo) REFERENCES materia (clave, tipo) ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE TABLE materia_optativa (
    clave      VARCHAR(5)  PRIMARY KEY,
    tipo       CHAR(3)     NOT NULL DEFAULT 'OPT' CHECK (tipo = 'OPT'),
    nombre_en  TEXT,
    se_ofrece  BOOLEAN     NOT NULL DEFAULT true,
    FOREIGN KEY (clave, tipo) REFERENCES materia (clave, tipo) ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE OR REPLACE FUNCTION sync_materia_subtipo() RETURNS TRIGGER AS $$
BEGIN
    IF NEW.tipo = 'OBL' THEN
        DELETE FROM materia_optativa WHERE clave = NEW.clave;
        INSERT INTO materia_obligatoria (clave, tipo, sin_clase, orden)
        VALUES (NEW.clave, 'OBL', NEW.sin_clase, NEW.orden)
        ON CONFLICT (clave) DO UPDATE
        SET sin_clase = EXCLUDED.sin_clase, orden = EXCLUDED.orden;
    ELSE
        DELETE FROM materia_obligatoria WHERE clave = NEW.clave;
        INSERT INTO materia_optativa (clave, tipo, nombre_en, se_ofrece)
        VALUES (NEW.clave, 'OPT', NEW.nombre_en, NEW.se_ofrece)
        ON CONFLICT (clave) DO UPDATE
        SET nombre_en = EXCLUDED.nombre_en, se_ofrece = EXCLUDED.se_ofrece;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_sync_materia_subtipo
AFTER INSERT OR UPDATE ON materia
FOR EACH ROW EXECUTE FUNCTION sync_materia_subtipo();

-- Solo avisa, nunca bloquea.
CREATE TABLE seriacion (
    materia    VARCHAR(5)  REFERENCES materia,
    requisito  VARCHAR(5)  REFERENCES materia,
    oficial    BOOLEAN     NOT NULL,   -- ISC: mapa oficial. IA y LCD: propuesta aprobada
    PRIMARY KEY (materia, requisito),
    CHECK (materia <> requisito)
);

-- Equivalencias entre carreras, de SAES (migraciones/2026-11-21; datos en
-- sql/10-equivalencias.sql). Cada par una vez; se usa en los dos sentidos.
CREATE TABLE equivalencia (
    materia      VARCHAR(5)  REFERENCES materia,
    equivalente  VARCHAR(5)  REFERENCES materia,
    PRIMARY KEY (materia, equivalente),
    CHECK (materia <> equivalente)
);

-- ISC: las 14 ramas. IA y LCD: solo las parejas obvias (CLAUDE.md §4.3).
CREATE TABLE ruta_optativa (
    id       SERIAL      PRIMARY KEY,
    carrera  VARCHAR(3)  NOT NULL REFERENCES carrera,
    nombre   TEXT        NOT NULL,
    icono    VARCHAR(4),                 -- siglas para la tarjeta: BD, IoT, PLN…
    UNIQUE (carrera, nombre)
);

-- El semestre ya viene en materia.semestre.
CREATE TABLE ruta_materia (
    ruta     INT         REFERENCES ruta_optativa,
    materia  VARCHAR(5)  REFERENCES materia,
    PRIMARY KEY (ruta, materia)
);


-- ---------------------------------------------------------------------
--  2. Periodos y calendario del IPN
-- ---------------------------------------------------------------------

CREATE TABLE periodo (
    codigo  VARCHAR(4)  PRIMARY KEY CHECK (codigo ~ '^[0-9]{2}/[12]$'),  -- 26/2, 27/1
    inicio  DATE,                       -- NULL si todavía no se sabe
    fin     DATE,
    CHECK (fin IS NULL OR inicio IS NULL OR fin >= inicio)
);

-- La prioridad para pintar cada tipo vive en el front (calendario-ui.js).
CREATE TABLE evento_calendario (
    id       SERIAL      PRIMARY KEY,
    periodo  VARCHAR(4)  REFERENCES periodo,   -- NULL = no es de un periodo (vacaciones, descansos)
    inicio   DATE        NOT NULL,
    fin      DATE,                             -- NULL = un solo día
    tipo     TEXT        NOT NULL CHECK (tipo IN (
                 'reinscripcion', 'inicio', 'fin', 'ordinaria', 'extraordinaria',
                 'inscripcion_ets', 'ets', 'vacaciones', 'descanso', 'sindical',
                 'politecnico', 'limite_saberes', 'planeacion')),
    CHECK (fin IS NULL OR fin >= inicio)
);


-- ---------------------------------------------------------------------
--  3. Profesores, ofertas y horario de clases
-- ---------------------------------------------------------------------

CREATE TABLE profesor (
    id                  SERIAL        PRIMARY KEY,
    nombre              TEXT          NOT NULL,         -- como se muestra, con acentos
    nombre_norm         TEXT          NOT NULL UNIQUE,  -- MAYÚSCULAS sin acentos: llave para cruzar
    -- MisProfesores. NULL = sin dato. Nunca se promedian con los comentarios propios.
    mp_link             TEXT,
    mp_calidad          NUMERIC(3,1)  CHECK (mp_calidad     BETWEEN 0 AND 10),
    mp_recomiendan      NUMERIC(4,1)  CHECK (mp_recomiendan BETWEEN 0 AND 100),  -- %
    mp_dificultad       NUMERIC(3,1)  CHECK (mp_dificultad  BETWEEN 0 AND 10)    -- bajo = bueno
);

-- Una oferta = grupo + materia + profesor en un periodo. Un mismo grupo
-- tiene varias ofertas, y en TT el mismo grupo + materia se repite con
-- varios asesores. El historial son las ofertas de periodos pasados.
CREATE TABLE oferta (
    id         SERIAL      PRIMARY KEY,
    periodo    VARCHAR(4)  NOT NULL REFERENCES periodo,
    -- El número puede tener dos dígitos: en 26/2 existió 1CM10.
    grupo      VARCHAR(5)  NOT NULL CHECK (grupo ~ '^[1-8][ABC][MVX][1-9][0-9]?$'),
    materia    VARCHAR(5)  NOT NULL REFERENCES materia,
    profesor   INT         REFERENCES profesor,         -- NULL = sin asignar; se corrige a mano
    turno      CHAR(1)     GENERATED ALWAYS AS (substr(grupo, 3, 1)) STORED,  -- M, V o X (TT)
    -- Edificio y salón: los del HTML de SAES, corregidos con el PDF oficial
    -- de distribución de salones (importador/salones.php), que manda.
    -- NULL si no hay dato (SAES trae X o POR DEFINIR; el PDF, SA).
    edificio   TEXT,
    salon      TEXT,
    -- NULLS NOT DISTINCT: dos ofertas "sin profesor" del mismo grupo y
    -- materia también cuentan como repetidas.
    UNIQUE NULLS NOT DISTINCT (periodo, grupo, materia, profesor)
);

-- Postgres no indexa solo las llaves foráneas. La ficha del maestro busca
-- sus ofertas por profesor.
CREATE INDEX oferta_profesor ON oferta (profesor);

-- Rejilla fija: 9 bloques de 1:30, con recesos de 10:00–10:30 y 18:00–18:30.
CREATE TABLE bloque (
    numero  SMALLINT  PRIMARY KEY CHECK (numero BETWEEN 1 AND 9),
    inicio  TIME      NOT NULL UNIQUE,
    fin     TIME      NOT NULL UNIQUE,
    CHECK (fin > inicio)
);

INSERT INTO bloque (numero, inicio, fin) VALUES
    (1, '07:00', '08:30'),
    (2, '08:30', '10:00'),
    (3, '10:30', '12:00'),
    (4, '12:00', '13:30'),
    (5, '13:30', '15:00'),
    (6, '15:00', '16:30'),
    (7, '16:30', '18:00'),
    (8, '18:30', '20:00'),
    (9, '20:00', '21:30');

-- Cada fila es un bloque de clase de una oferta. TT no tiene sesiones.
CREATE TABLE sesion (
    oferta  INT       REFERENCES oferta ON DELETE CASCADE,
    dia     SMALLINT  CHECK (dia BETWEEN 1 AND 6),     -- 1 = lunes … 6 = sábado
    bloque  SMALLINT  REFERENCES bloque,
    PRIMARY KEY (oferta, dia, bloque)
);

-- Cupo de SAES (importador/cupos.php). Es de grupo + materia, no de cada
-- oferta: en TT varios asesores comparten un cupo, y los grupos X de TT
-- tienen cupo aunque no tengan oferta. Se cruza con oferta por
-- periodo + grupo + materia. Disponibles = cupo − inscritos (sale negativo
-- con sobrecupo). El +4 de sobrecupo de 2.º en adelante lo suma la app.
CREATE TABLE cupo (
    periodo    VARCHAR(4)  REFERENCES periodo,
    grupo      VARCHAR(5)  CHECK (grupo ~ '^[1-8][ABC][MVX][1-9][0-9]?$'),
    materia    VARCHAR(5)  REFERENCES materia,
    cupo       SMALLINT    NOT NULL CHECK (cupo >= 0),       -- tal cual SAES; 250/255 en TT = sin límite
    inscritos  SMALLINT    NOT NULL CHECK (inscritos >= 0),
    PRIMARY KEY (periodo, grupo, materia)
);


-- ---------------------------------------------------------------------
--  4. Usuarios
-- ---------------------------------------------------------------------
--  No se guarda boleta, teléfono ni nombre real. El inicio de sesión usa
--  la sesión normal de PHP (una cookie), así que no necesita tabla.

CREATE TABLE usuario (
    id                SERIAL       PRIMARY KEY,
    correo            TEXT         NOT NULL UNIQUE
                      CHECK (correo = lower(correo)),  -- se guarda en minúsculas
    hash              TEXT         NOT NULL,           -- password_hash() de PHP
    verificado        BOOLEAN      NOT NULL DEFAULT false,
    alias             VARCHAR(30)  NOT NULL,           -- generado al azar, cambiable
    rol               VARCHAR(10)  NOT NULL DEFAULT 'alumno'
                      CHECK (rol IN ('alumno', 'moderador', 'admin')),
    carrera           VARCHAR(3)   NOT NULL REFERENCES carrera,  -- fija desde el registro
    creado            TIMESTAMPTZ  NOT NULL DEFAULT now(),
    suspendido_hasta  TIMESTAMPTZ,                     -- NULL = no está suspendido
    ingreso           VARCHAR(4)   CHECK (ingreso ~ '^[0-9]{2}/[12]$'),  -- periodo en que entró ("25/1"); NULL = no lo dijo
    baneado           BOOLEAN      NOT NULL DEFAULT false,
    alias_cambios     SMALLINT     NOT NULL DEFAULT 0 CHECK (alias_cambios BETWEEN 0 AND 2)  -- máximo 2 cambios de alias (migraciones/2026-11-21)
);

-- "Pablo" y "pablo" son el mismo alias.
CREATE UNIQUE INDEX usuario_alias_unico ON usuario (lower(alias));

-- Cambios de alias (migraciones/2026-11-22): el alumno puede cambiarlo 3 veces
-- al año; los que hace un admin (por alias ofensivo) no cuentan.
CREATE TABLE alias_cambio (
    id               SERIAL        PRIMARY KEY,
    usuario          INT           NOT NULL REFERENCES usuario ON DELETE CASCADE,
    alias_anterior   VARCHAR(30)   NOT NULL,
    alias_nuevo      VARCHAR(30)   NOT NULL,
    por              INT           REFERENCES usuario ON DELETE SET NULL,
    cuando           TIMESTAMPTZ   NOT NULL DEFAULT now()
);
CREATE INDEX alias_cambio_usuario ON alias_cambio (usuario, cuando);

-- Qué carreras modera cada moderador (migraciones/2026-11-22). La carrera de
-- un comentario es la de su materia. El admin modera todas sin estar aquí.
CREATE TABLE moderador_carrera (
    usuario  INT         NOT NULL REFERENCES usuario ON DELETE CASCADE,
    carrera  VARCHAR(3)  NOT NULL REFERENCES carrera,
    PRIMARY KEY (usuario, carrera)
);

-- Enlaces de verificación y de "olvidé mi contraseña". Se guarda el hash
-- del token, no el token. Al usarlo, se borra la fila.
CREATE TABLE token (
    hash     CHAR(64)     PRIMARY KEY,                -- sha256 en hexadecimal
    usuario  INT          NOT NULL REFERENCES usuario ON DELETE CASCADE,
    tipo     VARCHAR(10)  NOT NULL CHECK (tipo IN ('verificar', 'recuperar')),
    expira   TIMESTAMPTZ  NOT NULL
);

-- Correos de cuentas borradas hace poco: no se pueden volver a registrar
-- hasta "hasta" (7 días). Solo el sha256 del correo, no el correo.
CREATE TABLE correo_borrado (
    hash   CHAR(64)     PRIMARY KEY,
    hasta  TIMESTAMPTZ  NOT NULL
);


-- ---------------------------------------------------------------------
--  5. Avance, horario y agenda (solo los ve su dueño)
-- ---------------------------------------------------------------------

-- Una fila por materia cursada. Sin fila = no la has cursado.
-- calif es la del último curso; calif_ets, la del ETS que presentaste
-- después de ese curso. Status y calificación final: vista avance_status.
CREATE TABLE avance (
    usuario    INT         REFERENCES usuario ON DELETE CASCADE,
    materia    VARCHAR(5)  REFERENCES materia,
    veces      SMALLINT    NOT NULL DEFAULT 1 CHECK (veces IN (1, 2)),  -- 1 ordinario, 2 recurse
    calif      SMALLINT    CHECK (calif     BETWEEN 0 AND 10),  -- NULL = la estás cursando
    calif_ets  SMALLINT    CHECK (calif_ets BETWEEN 0 AND 10),  -- NULL = sin ETS
    -- Resultado SIN número, para quien no quiere dar sus calificaciones
    -- (migraciones/2026-11-21). Solo vale si no hay número. No entra al promedio.
    resultado      VARCHAR(9)  CHECK (resultado     IN ('aprobada', 'reprobada')),
    resultado_ets  VARCHAR(9)  CHECK (resultado_ets IN ('aprobado', 'reprobado')),
    -- Periodo en que la reprobaste ("26/1"), para el aviso de desfase (migraciones/2026-11-21).
    periodo_reprobada  VARCHAR(4)  CHECK (periodo_reprobada ~ '^[0-9]{2}/[12]$'),
    -- Solo para las materias sin clase (TT I, TT II, Estancia): el alumno marcó
    -- que lo está llevando, para que ocupe su carga (migraciones/2026-11-25).
    -- No va en `horario` porque ahí cada renglón es una oferta y un proyecto no
    -- tiene. Deja de contar solo, al capturar la calificación.
    proyecto_en_curso  BOOLEAN     NOT NULL DEFAULT false,
    PRIMARY KEY (usuario, materia),
    CONSTRAINT avance_periodo_solo_si_reprobo CHECK (
        periodo_reprobada IS NULL OR calif < 6 OR resultado = 'reprobada'),
    CONSTRAINT avance_resultado_sin_calif     CHECK (resultado     IS NULL OR calif     IS NULL),
    CONSTRAINT avance_resultado_ets_sin_calif CHECK (resultado_ets IS NULL OR calif_ets IS NULL),
    -- Solo hay ETS si reprobaste el curso (con número o sin él).
    CONSTRAINT avance_ets_solo_si_reprobo CHECK (
        (calif_ets IS NULL AND resultado_ets IS NULL) OR calif < 6 OR resultado = 'reprobada')
);

CREATE TABLE horario (
    usuario  INT  REFERENCES usuario ON DELETE CASCADE,
    oferta   INT  REFERENCES oferta,
    PRIMARY KEY (usuario, oferta)
);

-- Solo se muestran en el calendario. No mandan avisos.
CREATE TABLE recordatorio (
    id          SERIAL        PRIMARY KEY,
    usuario     INT           NOT NULL REFERENCES usuario ON DELETE CASCADE,
    fecha       DATE          NOT NULL,
    hora        TIME,                       -- hora de la Ciudad de México; NULL = todo el día
    titulo      VARCHAR(100)  NOT NULL CHECK (btrim(titulo) <> ''),
    materia     VARCHAR(5)    REFERENCES materia,   -- opcional
    nota        VARCHAR(500)
);

CREATE INDEX recordatorio_usuario ON recordatorio (usuario, fecha);


-- ---------------------------------------------------------------------
--  6. Comentarios y moderación
-- ---------------------------------------------------------------------

-- Sin UNIQUE: cada usuario comenta las veces que quiera.
CREATE TABLE comentario (
    id          SERIAL        PRIMARY KEY,
    -- Si el autor borra su cuenta, sus comentarios se borran con ella
    -- (migraciones/2026-11-21). Los NULL que haya son de antes de ese cambio.
    usuario     INT           REFERENCES usuario ON DELETE CASCADE,
    profesor    INT           NOT NULL REFERENCES profesor,
    materia     VARCHAR(5)    NOT NULL REFERENCES materia,  -- etiqueta: una de las que da ese profesor
    -- Escalas de MisProfesores, por comentario: enteros de 0 a 10 y sí/no.
    calidad     SMALLINT      NOT NULL CHECK (calidad    BETWEEN 0 AND 10),
    recomienda  BOOLEAN       NOT NULL,     -- la ficha muestra el % de "sí"
    dificultad  SMALLINT      NOT NULL CHECK (dificultad BETWEEN 0 AND 10),
    texto       VARCHAR(500)  NOT NULL,
    anonimo     VARCHAR(15)   CHECK (anonimo ~ '^[A-Za-z0-9]{6,15}$'),  -- publicado como anónimo: nombre al azar; NULL = con el alias
    creado      TIMESTAMPTZ   NOT NULL DEFAULT now(),  -- editar o borrar: solo en 24 h
    editado     TIMESTAMPTZ,
    estado      VARCHAR(7)    NOT NULL DEFAULT 'visible'
                CHECK (estado IN ('visible', 'oculto'))
);

-- La ficha del maestro lista sus comentarios, del más nuevo al más viejo.
CREATE INDEX comentario_profesor ON comentario (profesor, creado DESC);

-- Cómo evalúa: examen 60 %, proyecto 40 %…
CREATE TABLE rubrica (
    comentario  INT          REFERENCES comentario ON DELETE CASCADE,
    concepto    VARCHAR(40),
    porcentaje  SMALLINT     NOT NULL CHECK (porcentaje BETWEEN 1 AND 100),
    PRIMARY KEY (comentario, concepto)
);

-- Respuestas a un comentario: solo texto, sin calificaciones, un solo nivel
-- (usuario, 2026-11-26; migraciones/2026-11-26-respuestas.sql). No entran a
-- ninguna métrica. Se ocultan junto con el comentario que contestan.
CREATE TABLE respuesta (
    id          SERIAL        PRIMARY KEY,
    comentario  INT           NOT NULL REFERENCES comentario ON DELETE CASCADE,
    usuario     INT           REFERENCES usuario ON DELETE CASCADE,
    texto       VARCHAR(300)  NOT NULL,
    anonimo     VARCHAR(15)   CHECK (anonimo ~ '^[A-Za-z0-9]{6,15}$'),
    creado      TIMESTAMPTZ   NOT NULL DEFAULT now(),   -- editar o borrar: solo en 24 h
    editado     TIMESTAMPTZ,
    estado      VARCHAR(7)    NOT NULL DEFAULT 'visible'
                CHECK (estado IN ('visible', 'oculto')),
    -- Se ocultó con su comentario, no por sí misma: al mostrar el comentario
    -- regresan estas y no las que un moderador ocultó aparte.
    oculta_con_padre  BOOLEAN NOT NULL DEFAULT false
);

CREATE INDEX respuesta_comentario ON respuesta (comentario, creado);

-- Un reporte es de un comentario O de una respuesta, nunca de los dos.
CREATE TABLE reporte (
    id            SERIAL        PRIMARY KEY,
    comentario    INT           REFERENCES comentario ON DELETE CASCADE,
    respuesta     INT           REFERENCES respuesta  ON DELETE CASCADE,
    CONSTRAINT reporte_comentario_o_respuesta CHECK ((comentario IS NULL) <> (respuesta IS NULL)),
    reportante    INT           REFERENCES usuario ON DELETE SET NULL,
    motivo        VARCHAR(500)  NOT NULL,
    creado        TIMESTAMPTZ   NOT NULL DEFAULT now(),
    estado        VARCHAR(10)   NOT NULL DEFAULT 'pendiente'
                  CHECK (estado IN ('pendiente', 'atendido', 'descartado')),
    resuelto_por  INT           REFERENCES usuario ON DELETE SET NULL
);

-- La ventana de moderación solo pide los pendientes.
CREATE INDEX reporte_pendiente ON reporte (comentario) WHERE estado = 'pendiente';
CREATE INDEX reporte_pendiente_respuesta ON reporte (respuesta) WHERE estado = 'pendiente';

-- Todo lo que hacen moderadores y admins queda aquí.
CREATE TABLE bitacora (
    id                   SERIAL        PRIMARY KEY,
    actor                INT           REFERENCES usuario ON DELETE SET NULL,
    accion               VARCHAR(20)   NOT NULL CHECK (accion IN (
                             'ocultar', 'mostrar', 'suspender', 'banear', 'desbanear',
                             'nombrar_moderador', 'quitar_moderador', 'ver_correo',
                             'carreras_moderador', 'cambiar_alias', 'respaldo', 'probar_correo',
                             'importar_horarios', 'periodo_nuevo')),
    objetivo_usuario     INT           REFERENCES usuario    ON DELETE SET NULL,
    objetivo_comentario  INT           REFERENCES comentario ON DELETE SET NULL,
    motivo               VARCHAR(500),
    cuando               TIMESTAMPTZ   NOT NULL DEFAULT now()
);


-- ---------------------------------------------------------------------
--  7. Vistas
-- ---------------------------------------------------------------------

-- Status derivado de cada materia (CLAUDE.md §4.2). La calificación final
-- es la que entra al promedio: la aprobatoria del curso o la del ETS.
CREATE VIEW avance_status AS
SELECT a.usuario,
       a.materia,
       a.veces,
       a.calif,
       a.calif_ets,
       CASE
           WHEN a.calif_ets >= 6 OR a.resultado_ets = 'aprobado'        THEN 'aprobada por ETS'
           WHEN a.calif >= 6 OR a.resultado = 'aprobada'                THEN 'aprobada'
           WHEN a.calif IS NULL AND a.resultado IS NULL AND a.veces = 1 THEN 'pendiente'
           WHEN a.calif IS NULL AND a.resultado IS NULL                 THEN 'en recurse'
           WHEN a.veces = 1                                             THEN 'reprobada'
           ELSE                                                              'solo por ETS'
       END AS status,
       -- Al promedio solo entra la calificación con NÚMERO con que se aprobó.
       CASE
           WHEN a.calif_ets >= 6 THEN a.calif_ets
           WHEN a.calif >= 6     THEN a.calif
       END AS calif_final,
       a.resultado,
       a.resultado_ets
FROM avance a;


-- >>> 01-carreras.sql
-- =====================================================================
--  Gestorix · 01-carreras.sql · carga inicial (initdb)
-- =====================================================================
--  Carga académica en UA (CLAUDE.md §4.1): mínima 4, media 7 en ISC y 6
--  en IA y LCD, máxima 9.
-- =====================================================================

INSERT INTO carrera (codigo, letra, nombre, plan, carga_min_ua, carga_media_ua, carga_max_ua) VALUES
    ('ISC', 'C', 'Ingeniería en Sistemas Computacionales', 2020, 4, 7, 9),
    ('IA',  'B', 'Ingeniería en Inteligencia Artificial',  2020, 4, 6, 9),
    ('LCD', 'A', 'Licenciatura en Ciencia de Datos',       2020, 4, 6, 9);


-- >>> 02-calendario.sql
-- =====================================================================
--  Gestorix · 02-calendario.sql · carga inicial (initdb)
-- =====================================================================
--  Generado UNA VEZ el 2026-11-08 por importador/iscweb/convertir.php
--  desde iscweb 2419470 (calendario.csv). No se vuelve a generar:
--  desde aquí la base manda y se corrige en pgAdmin.
--
--  Calendario del IPN 2026-2027 (escolarizada), transcrito a mano del PDF:
--  ahí las fechas son colores, no texto. fin NULL = un solo día.
-- =====================================================================

INSERT INTO periodo (codigo, inicio, fin) VALUES
    ('26/2', NULL, NULL),
    ('27/1', '2026-08-24', '2026-12-18'),
    ('27/2', '2027-01-25', '2027-06-22'),
    ('28/1', '2027-08-16', NULL);

INSERT INTO evento_calendario (periodo, inicio, fin, tipo) VALUES
    (NULL, '2026-08-01', '2026-08-07', 'vacaciones'),
    (NULL, '2026-08-10', '2026-08-14', 'planeacion'),
    ('27/1', '2026-08-17', '2026-08-21', 'reinscripcion'),
    ('27/1', '2026-08-24', NULL, 'inicio'),
    (NULL, '2026-09-16', NULL, 'descanso'),
    ('27/1', '2026-09-18', NULL, 'limite_saberes'),
    ('27/1', '2026-09-28', '2026-09-30', 'ordinaria'),
    (NULL, '2026-11-01', '2026-11-02', 'sindical'),
    ('27/1', '2026-11-05', '2026-11-06', 'ordinaria'),
    ('27/1', '2026-11-09', NULL, 'ordinaria'),
    (NULL, '2026-11-16', NULL, 'descanso'),
    ('27/1', '2026-12-11', NULL, 'ordinaria'),
    ('27/1', '2026-12-14', '2026-12-15', 'ordinaria'),
    ('27/1', '2026-12-16', '2026-12-18', 'extraordinaria'),
    ('27/1', '2026-12-18', NULL, 'fin'),
    (NULL, '2026-12-21', '2027-01-01', 'vacaciones'),
    (NULL, '2026-12-25', NULL, 'descanso'),
    (NULL, '2027-01-01', NULL, 'descanso'),
    (NULL, '2027-01-04', '2027-01-08', 'planeacion'),
    ('27/2', '2027-01-06', '2027-01-07', 'inscripcion_ets'),
    ('27/2', '2027-01-11', '2027-01-15', 'ets'),
    ('27/2', '2027-01-18', '2027-01-22', 'reinscripcion'),
    ('27/2', '2027-01-25', NULL, 'inicio'),
    (NULL, '2027-02-01', NULL, 'descanso'),
    ('27/2', '2027-02-19', NULL, 'limite_saberes'),
    ('27/2', '2027-03-04', '2027-03-05', 'ordinaria'),
    ('27/2', '2027-03-08', NULL, 'ordinaria'),
    (NULL, '2027-03-15', NULL, 'descanso'),
    (NULL, '2027-03-22', '2027-04-02', 'vacaciones'),
    ('27/2', '2027-04-30', NULL, 'ordinaria'),
    (NULL, '2027-05-01', NULL, 'descanso'),
    ('27/2', '2027-05-03', '2027-05-04', 'ordinaria'),
    (NULL, '2027-05-05', NULL, 'descanso'),
    (NULL, '2027-05-10', NULL, 'sindical'),
    (NULL, '2027-05-15', NULL, 'sindical'),
    (NULL, '2027-05-21', NULL, 'politecnico'),
    ('27/2', '2027-06-15', '2027-06-17', 'ordinaria'),
    ('27/2', '2027-06-18', NULL, 'extraordinaria'),
    ('27/2', '2027-06-21', '2027-06-22', 'extraordinaria'),
    ('27/2', '2027-06-22', NULL, 'fin'),
    ('28/1', '2027-06-24', NULL, 'inscripcion_ets'),
    (NULL, '2027-06-28', '2027-07-02', 'planeacion'),
    ('28/1', '2027-07-05', '2027-07-09', 'ets'),
    (NULL, '2027-07-12', '2027-07-16', 'planeacion'),
    (NULL, '2027-07-19', '2027-08-01', 'vacaciones'),
    (NULL, '2027-07-21', NULL, 'descanso'),
    ('28/1', '2027-08-09', '2027-08-13', 'reinscripcion'),
    ('28/1', '2027-08-16', NULL, 'inicio');



-- >>> 03-materias.sql
-- =====================================================================
--  Gestorix · 03-materias.sql · carga inicial (initdb)
-- =====================================================================
--  Generado UNA VEZ el 2026-11-08 por importador/iscweb/convertir.php
--  desde iscweb 2419470 (planes.js). No se vuelve a generar:
--  desde aquí la base manda y se corrige en pgAdmin.
--
--  planes.js salió del mapa curricular de SAES (data/*/mp.html) más el nombre
--  con acentos y el orden de nombres.csv. ua = 2 en Trabajo Terminal I y II.
--  se_ofrece = false en la clave de IA/LCD que no corresponde al semestre
--  que marca el PDF de optativas. nombre_en: optativas de ISC (optativas.js).
-- =====================================================================

INSERT INTO materia (clave, carrera, nombre, nombre_saes, tipo, semestre, creditos, ua, horas_t, horas_p, orden, se_ofrece, nombre_en) VALUES
    ('C103', 'ISC', 'Cálculo', 'CALCULO', 'OBL', 1, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('C104', 'ISC', 'Análisis vectorial', 'ANALISIS VECTORIAL', 'OBL', 1, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('C102', 'ISC', 'Matemáticas discretas', 'MATEMATICAS DISCRETAS', 'OBL', 1, 10.5, 1, 4.5, 1.5, 3, true, NULL),
    ('C105', 'ISC', 'Comunicación oral y escrita', 'COMUNICACION ORAL Y ESCRITA', 'OBL', 1, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('C101', 'ISC', 'Fundamentos de programación', 'FUNDAMENTOS DE PROGRAMACION', 'OBL', 1, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('C201', 'ISC', 'Algoritmos y estructura de datos', 'ALGORITMOS Y ESTRUCTURA DE DATOS', 'OBL', 2, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('C202', 'ISC', 'Álgebra lineal', 'ALGEBRA LINEAL', 'OBL', 2, 9, 1, 4.5, 0, 2, true, NULL),
    ('C203', 'ISC', 'Cálculo aplicado', 'CALCULO APLICADO', 'OBL', 2, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('C204', 'ISC', 'Mecánica y electromagnetismo', 'MECANICA Y ELECTROMAGNETISMO', 'OBL', 2, 10.5, 1, 4.5, 1.5, 4, true, NULL),
    ('C205', 'ISC', 'Ingeniería, ética y sociedad', 'INGENIERIA ETICA Y SOCIEDAD', 'OBL', 2, 9, 1, 4.5, 0, 5, true, NULL),
    ('C206', 'ISC', 'Fundamentos económicos', 'FUNDAMENTOS ECONOMICOS', 'OBL', 2, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('C301', 'ISC', 'Análisis y diseño de algoritmos', 'ANALISIS Y DISEÑO DE ALGORITMOS', 'OBL', 3, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('C302', 'ISC', 'Paradigmas de programación', 'PARADIGMAS DE PROGRAMACION', 'OBL', 3, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('C303', 'ISC', 'Ecuaciones diferenciales', 'ECUACIONES DIFERENCIALES', 'OBL', 3, 9, 1, 4.5, 0, 3, true, NULL),
    ('C304', 'ISC', 'Fundamentos de diseño digital', 'FUNDAMENTOS DE DISEÑO DIGITAL', 'OBL', 3, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('C305', 'ISC', 'Circuitos eléctricos', 'CIRCUITOS ELECTRICOS', 'OBL', 3, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('C306', 'ISC', 'Bases de datos', 'BASES DE DATOS', 'OBL', 3, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('C307', 'ISC', 'Finanzas empresariales', 'FINANZAS EMPRESARIALES', 'OBL', 3, 7.5, 1, 3, 1.5, 7, true, NULL),
    ('C401', 'ISC', 'Teoría de la computación', 'TEORIA DE LA COMPUTACION', 'OBL', 4, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('C402', 'ISC', 'Probabilidad y estadística', 'PROBABILIDAD Y ESTADISTICA', 'OBL', 4, 9, 1, 4.5, 0, 2, true, NULL),
    ('C403', 'ISC', 'Matemáticas avanzadas para la ingeniería', 'MATEMATICAS AVANZADAS PARA LA INGENIERIA', 'OBL', 4, 9, 1, 4.5, 0, 3, true, NULL),
    ('C404', 'ISC', 'Diseño de sistemas digitales', 'DISEÑO DE SISTEMAS DIGITALES', 'OBL', 4, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('C405', 'ISC', 'Electrónica analógica', 'ELECTRONICA ANALOGICA', 'OBL', 4, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('C406', 'ISC', 'Tecnologías para desarrollo de aplicaciones web', 'TECNOLOGIAS PARA DESARROLLO DE APLICACIONES WEB', 'OBL', 4, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('C407', 'ISC', 'Sistemas operativos', 'SISTEMAS OPERATIVOS', 'OBL', 4, 7.5, 1, 3, 1.5, 7, true, NULL),
    ('C501', 'ISC', 'Compiladores', 'COMPILADORES', 'OBL', 5, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('C502', 'ISC', 'Procesamiento digital de señales', 'PROCESAMIENTO DIGITAL DE SEÑALES', 'OBL', 5, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('C503', 'ISC', 'Arquitectura de computadoras', 'ARQUITECTURA DE COMPUTADORAS', 'OBL', 5, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('C504', 'ISC', 'Instrumentación y control', 'INSTRUMENTACION Y CONTROL', 'OBL', 5, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('C505', 'ISC', 'Análisis y diseño de sistemas', 'ANALISIS Y DISEÑO DE SISTEMAS', 'OBL', 5, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('C506', 'ISC', 'Formulación y evaluación de proyectos informáticos', 'FORMULACION Y EVALUACION DE PROYECTOS INFORMATICOS', 'OBL', 5, 6, 1, 1.5, 3, 6, true, NULL),
    ('C507', 'ISC', 'Redes de computadoras', 'REDES DE COMPUTADORAS', 'OBL', 5, 7.5, 1, 3, 1.5, 7, true, NULL),
    ('C601', 'ISC', 'Inteligencia artificial', 'INTELIGENCIA ARTIFICIAL', 'OBL', 6, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('C602', 'ISC', 'Sistemas en chip', 'SISTEMAS EN CHIP', 'OBL', 6, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('C603', 'ISC', 'Métodos cuantitativos para la toma de decisiones', 'METODOS CUANTITATIVOS PARA LA TOMA DE DECISIONES', 'OBL', 6, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('C618', 'ISC', 'Ingeniería de software', 'INGENIERIA DE SOFTWARE', 'OBL', 6, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('C619', 'ISC', 'Aplicaciones para comunicaciones en red', 'APLICACIONES PARA COMUNICACIONES EN RED', 'OBL', 6, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('C701', 'ISC', 'Trabajo terminal I', 'TRABAJO TERMINAL I', 'OBL', 7, 12, 2, 3, 6, 1, true, NULL),
    ('C702', 'ISC', 'Sistemas distribuidos', 'SISTEMAS DISTRIBUIDOS', 'OBL', 7, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('C717', 'ISC', 'Desarrollo de aplicaciones móviles nativas', 'DESARROLLO DE APLICACIONES MOVILES NATIVAS', 'OBL', 7, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('C718', 'ISC', 'Administración de servicios en red', 'ADMINISTRACION DE SERVICIOS EN RED', 'OBL', 7, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('C801', 'ISC', 'Trabajo terminal II', 'TRABAJO TERMINAL II', 'OBL', 8, 12, 2, 3, 6, 1, true, NULL),
    ('C802', 'ISC', 'Liderazgo personal', 'LIDERAZGO PERSONAL', 'OBL', 8, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('C803', 'ISC', 'Gestión empresarial', 'GESTION EMPRESARIAL', 'OBL', 8, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('C804', 'ISC', 'Estancia profesional', 'ESTANCIA PROFESIONAL', 'OBL', 8, 3, 1, 0, 3, 4, true, NULL),
    ('C805', 'ISC', 'Desarrollo de habilidades sociales para la alta dirección', 'DESARROLLO DE HABILIDADES SOCIALES PARA LA ALTA DIRECCION', 'OBL', 8, 3, 1, 0, 3, 5, true, NULL),
    ('C604', 'ISC', 'Bases de datos no relacionales', 'BIG DATA|NON-RELATIONAL DATABASES', 'OPT', 6, 7.5, 1, NULL, NULL, 1, true, 'Non-Relational Databases'),
    ('C605', 'ISC', 'Aseguramiento de la calidad del software y patrones de diseño', 'DES. DE APLIC|SOFTWARE QUALLITY ASSURANCE AND DESING PATTERNS', 'OPT', 6, 7.5, 1, NULL, NULL, 2, true, 'Software Quality Assurance and Design Patterns'),
    ('C606', 'ISC', 'Herramientas estadísticas para analítica de datos', 'MINERIA DE DATOS|STATISTICAL TOOLS FOR DATA ANALYTICS', 'OPT', 6, 7.5, 1, NULL, NULL, 3, true, 'Statistical Tools for Data Analytics'),
    ('C607', 'ISC', 'Instrumentación virtual', 'INSTRUMENTAL VIRTUAL|VIRTUAL INSTRUMENTATION', 'OPT', 6, 7.5, 1, NULL, NULL, 4, true, 'Virtual Instrumentation'),
    ('C608', 'ISC', 'Sistemas embebidos', 'INTERNET DE LAS COSAS|EMBEDDED SYSTEMS', 'OPT', 6, 7.5, 1, NULL, NULL, 5, true, 'Embedded Systems'),
    ('C609', 'ISC', 'Seguridad informática', 'GOBIERNO DE TI|COMPUTER SECURITY', 'OPT', 6, 7.5, 1, NULL, NULL, 6, true, 'Computer Security'),
    ('C610', 'ISC', 'Introducción a la criptografía', 'CRIPTOGRAFIA|INTRODUCTION TO CRYPTOGRAPHY', 'OPT', 6, 7.5, 1, NULL, NULL, 7, true, 'Introduction to Cryptography'),
    ('C611', 'ISC', 'Aprendizaje automático', 'PROC. DE LENG. NAT|MACHINE LEARNING', 'OPT', 6, 7.5, 1, NULL, NULL, 8, true, 'Machine Learning'),
    ('C612', 'ISC', 'Algoritmos genéticos', 'ALGORITMOS BIOINSPIRADOS|GENETIC ALGORITHMS', 'OPT', 6, 7.5, 1, NULL, NULL, 9, true, 'Genetic Algorithms'),
    ('C613', 'ISC', 'Computación gráfica', 'COMPUTACION GRAFICA|COMPUTER GRAPHICS', 'OPT', 6, 7.5, 1, NULL, NULL, 10, true, 'Computer Graphics'),
    ('C614', 'ISC', 'Aprendizaje automático aplicado a visión', 'VISION POR COMPUTADORA|MACHINE LEARNING', 'OPT', 6, 7.5, 1, NULL, NULL, 11, true, 'Machine Learning'),
    ('C615', 'ISC', 'Autómatas celulares', 'SISTEMAS COMPLEJOS|CELLULAR AUTOMATA', 'OPT', 6, 7.5, 1, NULL, NULL, 12, true, 'Cellular Automata'),
    ('C616', 'ISC', 'Gestión de empresas de alta tecnología', 'GES. DE EMP. DE ALTA TEC|HIGH TECHNOLOGY ENTERPRISE MANAGEMENT', 'OPT', 6, 7.5, 1, NULL, NULL, 13, true, 'High Technology Enterprise Management'),
    ('C617', 'ISC', 'Tópicos selectos de computación I', 'TOPICOS SEL. DE COM|COMPUTIG SELECTED TOPICS I', 'OPT', 6, 7.5, 1, NULL, NULL, 14, true, 'Computing Selected Topics I'),
    ('C703', 'ISC', 'Big Data', 'BIG DATA|BIG DATA', 'OPT', 7, 7.5, 1, NULL, NULL, 1, true, 'Big Data'),
    ('C704', 'ISC', 'Frameworks de cliente web y backend', 'DES. DE APLIC|WEB CLIENT AND BACKEND DEVELOPMEN FRAMEWORKS', 'OPT', 7, 7.5, 1, NULL, NULL, 2, true, 'Web Client and Backend Development Frameworks'),
    ('C705', 'ISC', 'Minería de datos', 'MINERIA DE DATOS|DATA MINING', 'OPT', 7, 7.5, 1, NULL, NULL, 3, true, 'Data Mining'),
    ('C706', 'ISC', 'Aplicaciones de instrumentación virtual', 'INSTRUMENTAL VIRTUAL|VIRTUAL INSTRUMENTIATION APPLICATIONS', 'OPT', 7, 7.5, 1, NULL, NULL, 4, true, 'Virtual Instrumentation Applications'),
    ('C707', 'ISC', 'Internet de las cosas', 'INTERNET DE LAS COSAS|INTERNET OF THINGS', 'OPT', 7, 7.5, 1, NULL, NULL, 5, true, 'Internet of Things'),
    ('C708', 'ISC', 'Gobierno de TI', 'GOBIERNO DE TI|IT GOVERNANCE', 'OPT', 7, 7.5, 1, NULL, NULL, 6, true, 'IT Governance'),
    ('C709', 'ISC', 'Tópicos selectos en criptografía', 'CRIPTOGRAFIA|SELECTED TOPICS IN CRYPTOGRAPHY', 'OPT', 7, 7.5, 1, NULL, NULL, 7, true, 'Selected Topics in Cryptography'),
    ('C710', 'ISC', 'Procesamiento de lenguaje natural', 'PROC. DE LENG|NATURAL LANGUAGE PROCESSING', 'OPT', 7, 7.5, 1, NULL, NULL, 8, true, 'Natural Language Processing'),
    ('C711', 'ISC', 'Bioinformática', 'ALGORITMOS BIOINSPIRADOS|BIOINFORMATICS', 'OPT', 7, 7.5, 1, NULL, NULL, 9, true, 'Bioinformatics'),
    ('C712', 'ISC', 'Realidad virtual y aumentada', 'COMPUTACION GRAFICA|VIRTUAL AND AUGMENTED REALITY', 'OPT', 7, 7.5, 1, NULL, NULL, 10, true, 'Virtual and Augmented Reality'),
    ('C713', 'ISC', 'Análisis de imágenes', 'VISION POR COMPUTADORA|IMAGE ANALYSIS', 'OPT', 7, 7.5, 1, NULL, NULL, 11, true, 'Image Analysis'),
    ('C714', 'ISC', 'Sistemas complejos', 'SISTEMAS COMPLEJOS|COMPLEX SYSTEMS', 'OPT', 7, 7.5, 1, NULL, NULL, 12, true, 'Complex Systems'),
    ('C715', 'ISC', 'Ingeniería económica', 'GES. DE EMP. DE ALTA TEC|ECONOMIC ENGINEERING', 'OPT', 7, 7.5, 1, NULL, NULL, 13, true, 'Economic Engineering'),
    ('C716', 'ISC', 'Tópicos selectos de computación II', 'TOPICOS SEL. DE COM|COMPUTTING SELECTED TOPICS II', 'OPT', 7, 7.5, 1, NULL, NULL, 14, true, 'Computing Selected Topics II'),
    ('B101', 'IA', 'Fundamentos de programación', 'FUNDAMENTOS DE PROGRAMACIÓN', 'OBL', 1, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('B102', 'IA', 'Matemáticas discretas', 'MATEMATICAS DISCRETAS', 'OBL', 1, 10.5, 1, 4.5, 1.5, 2, true, NULL),
    ('B103', 'IA', 'Comunicación oral y escrita', 'COMUNICACIÓN ORAL Y ESCRITA', 'OBL', 1, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('B104', 'IA', 'Cálculo', 'CALCULO', 'OBL', 1, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('B105', 'IA', 'Mecánica y electromagnetismo', 'MECANICA Y ELECTROMAGNETISMO', 'OBL', 1, 10.5, 1, 4.5, 1.5, 5, true, NULL),
    ('B106', 'IA', 'Fundamentos económicos', 'FUNDAMENTOS ECONOMICOS', 'OBL', 1, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('B201', 'IA', 'Algoritmos y estructuras de datos', 'ALGORITMOS Y ESTRUCTURAS DE DATOS', 'OBL', 2, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('B202', 'IA', 'Álgebra lineal', 'ALGEBRA LINEAL', 'OBL', 2, 9, 1, 4.5, 0, 2, true, NULL),
    ('B203', 'IA', 'Fundamentos de diseño digital', 'FUNDAMENTOS DE DISEÑO DIGITAL', 'OBL', 2, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('B204', 'IA', 'Cálculo multivariable', 'CALCULO MULTIVARIABLE', 'OBL', 2, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('B205', 'IA', 'Ingeniería, ética y sociedad', 'INGENIERIA, ETICA Y SOCIEDAD', 'OBL', 2, 9, 1, 4.5, 0, 5, true, NULL),
    ('B206', 'IA', 'Finanzas empresariales', 'FINANZAS EMPRESARIALES', 'OBL', 2, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('B301', 'IA', 'Análisis y diseño de algoritmos', 'ANÁLISIS Y DISEÑO DE ALGORITMOS', 'OBL', 3, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('B302', 'IA', 'Paradigmas de programación', 'PARADIGMAS DE PROGRAMACIÓN', 'OBL', 3, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('B303', 'IA', 'Ecuaciones diferenciales', 'ECUACIONES DIFERENCIALES', 'OBL', 3, 9, 1, 4.5, 0, 3, true, NULL),
    ('B304', 'IA', 'Bases de datos', 'BASES DE DATOS', 'OBL', 3, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('B305', 'IA', 'Diseño de sistemas digitales', 'DISEÑO DE SISTEMAS DIGITALES', 'OBL', 3, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('B306', 'IA', 'Liderazgo personal', 'LIDERAZGO PERSONAL', 'OBL', 3, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('B401', 'IA', 'Fundamentos de inteligencia artificial', 'FUNDAMENTOS DE INTELIGENCIA ARTIFICIAL', 'OBL', 4, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('B402', 'IA', 'Probabilidad y estadística', 'PROBABILIDAD Y ESTADÍSTICA', 'OBL', 4, 9, 1, 4.5, 0, 2, true, NULL),
    ('B403', 'IA', 'Matemáticas avanzadas para la ingeniería', 'MATEMÁTICAS AVANZADAS PARA LA INGENIERÍA', 'OBL', 4, 9, 1, 4.5, 0, 3, true, NULL),
    ('B404', 'IA', 'Tecnologías para el desarrollo de aplicaciones web', 'TECNOLOGÍAS PARA EL DESARROLLO DE APLICACIONES WEB', 'OBL', 4, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('B405', 'IA', 'Análisis y diseño de sistemas', 'ANÁLISIS Y DISEÑO DE SISTEMAS', 'OBL', 4, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('B406', 'IA', 'Procesamiento digital de imágenes', 'PROCESAMIENTO DIGITAL DE IMÁGENES', 'OBL', 4, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('B501', 'IA', 'Aprendizaje de máquina', 'APRENDIZAJE DE MÁQUINA', 'OBL', 5, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('B502', 'IA', 'Visión artificial', 'VISIÓN ARTIFICIAL', 'OBL', 5, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('B503', 'IA', 'Teoría de la computación', 'TEORÍA DE LA COMPUTACIÓN', 'OBL', 5, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('B504', 'IA', 'Procesamiento de señales', 'PROCESAMIENTO DE SEÑALES', 'OBL', 5, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('B505', 'IA', 'Algoritmos bioinspirados', 'ALGORITMOS BIOINSPIRADOS', 'OBL', 5, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('B506', 'IA', 'Tecnologías de lenguaje natural', 'TECNOLOGÍAS DE LENGUAJE NATURAL', 'OBL', 5, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('B601', 'IA', 'Cómputo paralelo', 'CÓMPUTO PARALELO', 'OBL', 6, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('B602', 'IA', 'Redes neuronales y aprendizaje profundo', 'REDES NEURONALES Y APRENDIZAJE PROFUNDO', 'OBL', 6, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('B603', 'IA', 'Ingeniería de software para sistemas inteligentes', 'INGENIERÍA DE SOFTWARE PARA SISTEMAS INTELIGENTES', 'OBL', 6, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('B604', 'IA', 'Metodología de la investigación y divulgación científica', 'METODOLOGÍA DE LA INVESTIGACIÓN Y DIVULGACIÓN CIENTÍFICA', 'OBL', 6, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('B701', 'IA', 'Trabajo terminal I', 'TRABAJO TERMINAL I', 'OBL', 7, 12, 2, 3, 6, 1, true, NULL),
    ('B702', 'IA', 'Reconocimiento de voz', 'RECONOCIMIENTO DE VOZ', 'OBL', 7, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('B703', 'IA', 'Formulación y evaluación de proyectos informáticos', 'FORMULACIÓN Y EVALUACIÓN DE PROYECTOS INFORMÁTICOS', 'OBL', 7, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('B801', 'IA', 'Trabajo terminal II', 'TRABAJO TERMINAL II', 'OBL', 8, 12, 2, 3, 6, 1, true, NULL),
    ('B802', 'IA', 'Gestión empresarial', 'GESTIÓN EMPRESARIAL', 'OBL', 8, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('B803', 'IA', 'Estancia profesional', 'ESTANCIA PROFESIONAL', 'OBL', 8, 3, 1, 0, 3, 3, true, NULL),
    ('B804', 'IA', 'Desarrollo de habilidades sociales para la alta dirección', 'DESARROLLO DE HABILIDADES SOCIALES PARA LA ALTA DIRECCIÓN', 'OBL', 8, 3, 1, 0, 3, 4, true, NULL),
    ('B640', 'IA', 'Innovación y emprendimiento tecnológico', 'INNOVACIÓN Y EMPRENDIMIENTO TECNOLÓGICO', 'OPT', 6, 7.5, 1, NULL, NULL, 1, false, NULL),
    ('B641', 'IA', 'Propiedad intelectual', 'PROPIEDAD INTELECTUAL', 'OPT', 6, 7.5, 1, NULL, NULL, 2, true, NULL),
    ('B642', 'IA', 'Aplicaciones de lenguaje natural', 'APLICACIONES DE LENGUAJE NATURAL', 'OPT', 6, 7.5, 1, NULL, NULL, 3, true, NULL),
    ('B643', 'IA', 'Sistemas multiagentes', 'SISTEMAS MULTIAGENTES', 'OPT', 6, 7.5, 1, NULL, NULL, 4, true, NULL),
    ('B644', 'IA', 'Aplicaciones de sistemas multiagentes', 'APLICACIONES DE SISTEMAS MULTIAGENTES', 'OPT', 6, 7.5, 1, NULL, NULL, 5, false, NULL),
    ('B645', 'IA', 'Minería de datos', 'MINERÍA DE DATOS', 'OPT', 6, 7.5, 1, NULL, NULL, 6, true, NULL),
    ('B646', 'IA', 'Big data', 'BIG DATA', 'OPT', 6, 7.5, 1, NULL, NULL, 7, false, NULL),
    ('B647', 'IA', 'Temas selectos de inteligencia artificial', 'TEMAS SELECTOS DE INTELIGENCIA ARTIFICIAL', 'OPT', 6, 7.5, 1, NULL, NULL, 8, false, NULL),
    ('B648', 'IA', 'Cómputo en la nube', 'CÓMPUTO EN LA NUBE', 'OPT', 6, 7.5, 1, NULL, NULL, 9, true, NULL),
    ('B649', 'IA', 'Técnicas de programación para robots móviles', 'TÉCNICAS DE PROGRAMACIÓN PARA ROBOTS MÓVILES', 'OPT', 6, 7.5, 1, NULL, NULL, 10, false, NULL),
    ('B650', 'IA', 'Interacción humano-máquina', 'INTERACCIÓN HUMANO - MÁQUINA', 'OPT', 6, 7.5, 1, NULL, NULL, 11, true, NULL),
    ('B651', 'IA', 'Programación de dispositivos móviles', 'PROGRAMACIÓN DE DISPOSITIVOS MÓVILES', 'OPT', 6, 7.5, 1, NULL, NULL, 12, true, NULL),
    ('B652', 'IA', 'Aplicaciones de inteligencia artificial en sistemas embebidos', 'APLICACIONES DE INTELIGENCIA ARTIFICIAL EN SISTEMAS EMBEBIDOS', 'OPT', 6, 7.5, 1, NULL, NULL, 13, false, NULL),
    ('B653', 'IA', 'Tópicos selectos de algoritmos bioinspirados', 'TÓPICOS SELECTOS DE ALGORITMOS BIOINSPIRADOS', 'OPT', 6, 7.5, 1, NULL, NULL, 14, false, NULL),
    ('B740', 'IA', 'Innovación y emprendimiento tecnológico', 'INNOVACIÓN Y EMPRENDIMIENTO TECNOLÓGICO', 'OPT', 7, 7.5, 1, NULL, NULL, 1, true, NULL),
    ('B741', 'IA', 'Propiedad intelectual', 'PROPIEDAD INTELECTUAL', 'OPT', 7, 7.5, 1, NULL, NULL, 2, false, NULL),
    ('B742', 'IA', 'Aplicaciones de lenguaje natural', 'APLICACIONES DE LENGUAJE NATURAL', 'OPT', 7, 7.5, 1, NULL, NULL, 3, false, NULL),
    ('B743', 'IA', 'Sistemas multiagentes', 'SISTEMAS MULTIAGENTES', 'OPT', 7, 7.5, 1, NULL, NULL, 4, false, NULL),
    ('B744', 'IA', 'Aplicaciones de sistemas multiagentes', 'APLICACIONES DE SISTEMAS MULTIAGENTES', 'OPT', 7, 7.5, 1, NULL, NULL, 5, true, NULL),
    ('B745', 'IA', 'Minería de datos', 'MINERÍA DE DATOS', 'OPT', 7, 7.5, 1, NULL, NULL, 6, false, NULL),
    ('B746', 'IA', 'Big data', 'BIG DATA', 'OPT', 7, 7.5, 1, NULL, NULL, 7, true, NULL),
    ('B747', 'IA', 'Temas selectos de inteligencia artificial', 'TEMAS SELECTOS DE INTELIGENCIA ARTIFICIAL', 'OPT', 7, 7.5, 1, NULL, NULL, 8, true, NULL),
    ('B748', 'IA', 'Cómputo en la nube', 'CÓMPUTO EN LA NUBE', 'OPT', 7, 7.5, 1, NULL, NULL, 9, false, NULL),
    ('B749', 'IA', 'Técnicas de programación para robots móviles', 'TÉCNICAS DE PROGRAMACIÓN PARA ROBOTS MÓVILES', 'OPT', 7, 7.5, 1, NULL, NULL, 10, true, NULL),
    ('B750', 'IA', 'Interacción humano-máquina', 'INTERACCIÓN HUMANO - MÁQUINA', 'OPT', 7, 7.5, 1, NULL, NULL, 11, false, NULL),
    ('B751', 'IA', 'Programación de dispositivos móviles', 'PROGRAMACIÓN DE DISPOSITIVOS MÓVILES', 'OPT', 7, 7.5, 1, NULL, NULL, 12, false, NULL),
    ('B752', 'IA', 'Aplicaciones de inteligencia artificial en sistemas embebidos', 'APLICACIONES DE INTELIGENCIA ARTIFICIAL EN SISTEMAS EMBEBIDOS', 'OPT', 7, 7.5, 1, NULL, NULL, 13, true, NULL),
    ('B753', 'IA', 'Tópicos selectos de algoritmos bioinspirados', 'TÓPICOS SELECTOS DE ALGORITMOS BIOINSPIRADOS', 'OPT', 7, 7.5, 1, NULL, NULL, 14, true, NULL),
    ('A101', 'LCD', 'Fundamentos de programación', 'FUNDAMENTOS DE PROGRAMACIÓN', 'OBL', 1, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('A102', 'LCD', 'Matemáticas discretas', 'MATEMATICAS DISCRETAS', 'OBL', 1, 10.5, 1, 4.5, 1.5, 2, true, NULL),
    ('A103', 'LCD', 'Comunicación oral y escrita', 'COMUNICACIÓN ORAL Y ESCRITA', 'OBL', 1, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('A104', 'LCD', 'Cálculo', 'CALCULO', 'OBL', 1, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('A105', 'LCD', 'Introducción a la ciencia de datos', 'INTRODUCCION A LA CIENCIA DE DATOS', 'OBL', 1, 6, 1, 3, 0, 5, true, NULL),
    ('A201', 'LCD', 'Algoritmos y estructuras de datos', 'ALGORITMOS Y ESTRUCTURAS DE DATOS', 'OBL', 2, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('A202', 'LCD', 'Álgebra lineal', 'ALGEBRA LINEAL', 'OBL', 2, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('A203', 'LCD', 'Ética y legalidad', 'ETICA Y LEGALIDAD', 'OBL', 2, 9, 1, 4.5, 0, 3, true, NULL),
    ('A204', 'LCD', 'Cálculo multivariable', 'CALCULO MULTIVARIABLE', 'OBL', 2, 10.5, 1, 4.5, 1.5, 4, true, NULL),
    ('A205', 'LCD', 'Fundamentos económicos', 'FUNDAMENTOS ECONOMICOS', 'OBL', 2, 7.5, 1, 3, 1.5, 5, true, NULL),
    ('A301', 'LCD', 'Análisis y diseño de algoritmos', 'ANALISIS Y DISEÑO DE ALGORITMOS', 'OBL', 3, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('A302', 'LCD', 'Programación para ciencia de datos', 'PROGRAMACION PARA CIENCIA DE DATOS', 'OBL', 3, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('A303', 'LCD', 'Bases de datos', 'BASES DE DATOS', 'OBL', 3, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('A304', 'LCD', 'Probabilidad', 'PROBABILIDAD', 'OBL', 3, 10.5, 1, 3, 1.5, 4, true, NULL),
    ('A305', 'LCD', 'Métodos numéricos', 'METODOS NUMERICOS', 'OBL', 3, 10.5, 1, 3, 1.5, 5, true, NULL),
    ('A306', 'LCD', 'Finanzas empresariales', 'FINANZAS EMPRESARIALES', 'OBL', 3, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('A401', 'LCD', 'Desarrollo de aplicaciones web', 'DESARROLLO DE APLICACIONES WEB', 'OBL', 4, 7.5, 1, 3, 3, 1, true, NULL),
    ('A402', 'LCD', 'Cómputo de alto desempeño', 'COMPUTO DE ALTO DESEMPEÑO', 'OBL', 4, 9, 1, 3, 3, 2, true, NULL),
    ('A403', 'LCD', 'Desarrollo de aplicaciones para análisis de datos', 'DESARROLLO DE APLICACIONES PARA ANALISIS DE DATOS', 'OBL', 4, 7.5, 1, 3, 3, 3, true, NULL),
    ('A404', 'LCD', 'Bases de datos avanzadas', 'BASES DE DATOS AVANZADAS', 'OBL', 4, 10.5, 1, 3, 3, 4, true, NULL),
    ('A405', 'LCD', 'Estadística', 'ESTADISTICA', 'OBL', 4, 10.5, 1, 3, 3, 5, true, NULL),
    ('A406', 'LCD', 'Liderazgo personal', 'LIDERAZGO PERSONAL', 'OBL', 4, 7.5, 1, 3, 3, 6, true, NULL),
    ('A501', 'LCD', 'Aprendizaje de máquina e inteligencia artificial', 'APRENDIZAJE DE MAQUINA E INTELIGENCIA ARTIFICIAL', 'OBL', 5, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('A502', 'LCD', 'Analítica y visualización de datos', 'ANALITICA Y VISUALIZACION DE DATOS', 'OBL', 5, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('A503', 'LCD', 'Minería de datos', 'MINERIA DE DATOS', 'OBL', 5, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('A504', 'LCD', 'Procesos estocásticos', 'PROCESOS ESTOCASTICOS', 'OBL', 5, 10.5, 1, 3, 1.5, 4, true, NULL),
    ('A505', 'LCD', 'Matemáticas avanzadas para ciencia de datos', 'MATEMATICAS AVANZADAS PARA CIENCIA DE DATOS', 'OBL', 5, 10.5, 1, 3, 1.5, 5, true, NULL),
    ('A506', 'LCD', 'Metodología de la investigación y divulgación científica', 'METODOLOGIA DE LA INVESTIGACION Y DIVULGACION CIENTIFICA', 'OBL', 5, 7.5, 1, 3, 1.5, 6, true, NULL),
    ('A601', 'LCD', 'Procesamiento de lenguaje natural', 'PROCESAMIENTO DE LENGUAJE NATURAL', 'OBL', 6, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('A602', 'LCD', 'Analítica avanzada de datos', 'ANALITICA AVANZADA DE DATOS', 'OBL', 6, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('A603', 'LCD', 'Modelado predictivo', 'MODELADO PREDICTIVO', 'OBL', 6, 7.5, 1, 3, 1.5, 3, true, NULL),
    ('A604', 'LCD', 'Análisis de series de tiempo', 'ANALISIS DE SERIES DE TIEMPO', 'OBL', 6, 7.5, 1, 3, 1.5, 4, true, NULL),
    ('A701', 'LCD', 'Big data', 'BIG DATA', 'OBL', 7, 7.5, 1, 3, 1.5, 1, true, NULL),
    ('A702', 'LCD', 'Modelos econométricos', 'MODELOS ECONOMETRICOS', 'OBL', 7, 7.5, 1, 3, 1.5, 2, true, NULL),
    ('A703', 'LCD', 'Trabajo terminal I', 'TRABAJO TERMINAL I', 'OBL', 7, 12, 2, 3, 6, 3, true, NULL),
    ('A704', 'LCD', 'Administración de proyectos de TI', 'ADMINISTRACION DE PROYECTOS DE TI', 'OBL', 7, 10.5, 1, 3, 1.5, 4, true, NULL),
    ('A801', 'LCD', 'Desarrollo de habilidades sociales para la alta dirección', 'DESARROLLO DE HABILIDADES SOCIALES PARA LA ALTA DIRECCION', 'OBL', 8, 6, 1, 0, 3, 1, true, NULL),
    ('A802', 'LCD', 'Gestión empresarial', 'GESTION EMPRESARIAL', 'OBL', 8, 10.5, 1, 3, 1.5, 2, true, NULL),
    ('A803', 'LCD', 'Trabajo terminal II', 'TRABAJO TERMINAL II', 'OBL', 8, 12, 2, 3, 6, 3, true, NULL),
    ('A804', 'LCD', 'Estancia profesional', 'ESTANCIA PROFESIONAL', 'OBL', 8, 4.5, 1, 0, 3, 4, true, NULL),
    ('A620', 'LCD', 'Estadística avanzada', 'ESTADISTICA AVANZADA', 'OPT', 6, 7.5, 1, NULL, NULL, 1, true, NULL),
    ('A621', 'LCD', 'Temas selectos de inteligencia artificial', 'TEMAS SELECTOS DE INTELIGENCIA ARTIFICIAL', 'OPT', 6, 7.5, 1, NULL, NULL, 2, false, NULL),
    ('A622', 'LCD', 'Temas selectos de aprendizaje profundo', 'TEMAS SELECTOS DE APRENDIZAJE PROFUNDO', 'OPT', 6, 7.5, 1, NULL, NULL, 3, false, NULL),
    ('A623', 'LCD', 'Temas selectos de procesamiento de lenguaje natural', 'TEMAS SELECTOS DE PROCESAMIENTO DE LENGUAJE NATURAL', 'OPT', 6, 7.5, 1, NULL, NULL, 4, false, NULL),
    ('A624', 'LCD', 'Bioinformática básica', 'BIOINFORMATICA BASICA', 'OPT', 6, 7.5, 1, NULL, NULL, 5, true, NULL),
    ('A625', 'LCD', 'Bioinformática avanzada', 'BIOINFORMATICA AVANZADA', 'OPT', 6, 7.5, 1, NULL, NULL, 6, false, NULL),
    ('A626', 'LCD', 'Sistemas de información geográfica', 'SISTEMAS DE INFORMACION GEOGRAFICA', 'OPT', 6, 7.5, 1, NULL, NULL, 7, true, NULL),
    ('A627', 'LCD', 'Ciberseguridad', 'CIBERSEGURIDAD', 'OPT', 6, 7.5, 1, NULL, NULL, 8, true, NULL),
    ('A628', 'LCD', 'Protección de datos', 'PROTECCION DE DATOS', 'OPT', 6, 7.5, 1, NULL, NULL, 9, false, NULL),
    ('A629', 'LCD', 'Innovación y emprendimiento tecnológico', 'INNOVACION Y EMPRENDIMIENTO TECNOLOGICO', 'OPT', 6, 7.5, 1, NULL, NULL, 10, false, NULL),
    ('A630', 'LCD', 'Propiedad intelectual', 'PROPIEDAD INTELECTUAL', 'OPT', 6, 7.5, 1, NULL, NULL, 11, true, NULL),
    ('A631', 'LCD', 'Simulación básica', 'SIMULACION BASICA', 'OPT', 6, 7.5, 1, NULL, NULL, 12, true, NULL),
    ('A632', 'LCD', 'Simulación avanzada', 'SIMULACION AVANZADA', 'OPT', 6, 7.5, 1, NULL, NULL, 13, false, NULL),
    ('A720', 'LCD', 'Estadística avanzada', 'ESTADISTICA AVANZADA', 'OPT', 7, 7.5, 1, NULL, NULL, 1, false, NULL),
    ('A721', 'LCD', 'Temas selectos de inteligencia artificial', 'TEMAS SELECTOS DE INTELIGENCIA ARTIFICIAL', 'OPT', 7, 7.5, 1, NULL, NULL, 2, true, NULL),
    ('A722', 'LCD', 'Temas selectos de aprendizaje profundo', 'TEMAS SELECTOS DE APRENDIZAJE PROFUNDO', 'OPT', 7, 7.5, 1, NULL, NULL, 3, true, NULL),
    ('A723', 'LCD', 'Temas selectos de procesamiento de lenguaje natural', 'TEMAS SELECTOS DE PROCESAMIENTO DE LENGUAJE NATURAL', 'OPT', 7, 7.5, 1, NULL, NULL, 4, true, NULL),
    ('A724', 'LCD', 'Bioinformática básica', 'BIOINFORMATICA BASICA', 'OPT', 7, 7.5, 1, NULL, NULL, 5, false, NULL),
    ('A725', 'LCD', 'Bioinformática avanzada', 'BIOINFORMATICA AVANZADA', 'OPT', 7, 7.5, 1, NULL, NULL, 6, true, NULL),
    ('A726', 'LCD', 'Sistemas de información geográfica', 'SISTEMAS DE INFORMACION GEOGRAFICA', 'OPT', 7, 7.5, 1, NULL, NULL, 7, false, NULL),
    ('A727', 'LCD', 'Ciberseguridad', 'CIBERSEGURIDAD', 'OPT', 7, 7.5, 1, NULL, NULL, 8, false, NULL),
    ('A728', 'LCD', 'Protección de datos', 'PROTECCION DE DATOS', 'OPT', 7, 7.5, 1, NULL, NULL, 9, true, NULL),
    ('A729', 'LCD', 'Innovación y emprendimiento tecnológico', 'INNOVACION Y EMPRENDIMIENTO TECNOLOGICO', 'OPT', 7, 7.5, 1, NULL, NULL, 10, true, NULL),
    ('A730', 'LCD', 'Propiedad intelectual', 'PROPIEDAD INTELECTUAL', 'OPT', 7, 7.5, 1, NULL, NULL, 11, false, NULL),
    ('A731', 'LCD', 'Simulación básica', 'SIMULACION BASICA', 'OPT', 7, 7.5, 1, NULL, NULL, 12, false, NULL),
    ('A732', 'LCD', 'Simulación avanzada', 'SIMULACION AVANZADA', 'OPT', 7, 7.5, 1, NULL, NULL, 13, true, NULL);



-- >>> 04-seriacion.sql
-- =====================================================================
--  Gestorix · 04-seriacion.sql · carga inicial (initdb)
-- =====================================================================
--  Generado UNA VEZ el 2026-11-08 por importador/iscweb/convertir.php
--  desde iscweb 2419470 (planes.js). No se vuelve a generar:
--  desde aquí la base manda y se corrige en pgAdmin.
--
--  ISC: los pares del mapa oficial (oficial = true). IA y LCD: la propuesta
--  por nombres que aprobó el usuario el 2026-11-02 (oficial = false).
--  Solo avisa, nunca bloquea.
-- =====================================================================

INSERT INTO seriacion (materia, requisito, oficial) VALUES
    ('C201', 'C101', true),
    ('C202', 'C104', true),
    ('C203', 'C103', true),
    ('C301', 'C201', true),
    ('C302', 'C201', true),
    ('C303', 'C203', true),
    ('C305', 'C204', true),
    ('C401', 'C301', true),
    ('C403', 'C303', true),
    ('C404', 'C304', true),
    ('C405', 'C305', true),
    ('C406', 'C306', true),
    ('C501', 'C301', true),
    ('C502', 'C403', true),
    ('C503', 'C404', true),
    ('C504', 'C405', true),
    ('C602', 'C503', true),
    ('C618', 'C505', true),
    ('C619', 'C507', true),
    ('C702', 'C407', true),
    ('C718', 'C507', true),
    ('B201', 'B101', false),
    ('B204', 'B104', false),
    ('B301', 'B201', false),
    ('B302', 'B201', false),
    ('B303', 'B204', false),
    ('B305', 'B203', false),
    ('B403', 'B303', false),
    ('B404', 'B304', false),
    ('B501', 'B401', false),
    ('B503', 'B301', false),
    ('B602', 'B501', false),
    ('B801', 'B701', false),
    ('A201', 'A101', false),
    ('A204', 'A104', false),
    ('A301', 'A201', false),
    ('A302', 'A201', false),
    ('A404', 'A303', false),
    ('A405', 'A304', false),
    ('A504', 'A304', false),
    ('A505', 'A204', false),
    ('A602', 'A502', false),
    ('A603', 'A501', false),
    ('A803', 'A703', false);



-- >>> 05-rutas.sql
-- =====================================================================
--  Gestorix · 05-rutas.sql · carga inicial (initdb)
-- =====================================================================
--  Generado UNA VEZ el 2026-11-08 por importador/iscweb/convertir.php
--  desde iscweb 2419470 (optativas.js). No se vuelve a generar:
--  desde aquí la base manda y se corrige en pgAdmin.
--
--  ISC: las 14 ramas de mapaCurricularISC2020_optativas.pdf (una materia de
--  6.º y una de 7.º cada una). IA y LCD: solo las parejas obvias; las demás
--  optativas se eligen libres dentro de su semestre.
-- =====================================================================

INSERT INTO ruta_optativa (carrera, nombre, icono) VALUES
    ('ISC', 'Big Data', 'BD'),
    ('ISC', 'Desarrollo de aplicaciones', 'DA'),
    ('ISC', 'Minería de datos', 'MD'),
    ('ISC', 'Instrumentación virtual', 'IV'),
    ('ISC', 'Internet de las cosas', 'IoT'),
    ('ISC', 'Gobierno de TI', 'TI'),
    ('ISC', 'Criptografía', 'CR'),
    ('ISC', 'Procesamiento de lenguaje natural', 'PLN'),
    ('ISC', 'Algoritmos bioinspirados', 'AB'),
    ('ISC', 'Computación gráfica', 'CG'),
    ('ISC', 'Visión por computadora', 'VC'),
    ('ISC', 'Sistemas complejos', 'SC'),
    ('ISC', 'Gestión de empresas de alta tecnología', 'GE'),
    ('ISC', 'Tópicos selectos de computación', 'TS'),
    ('IA', 'Sistemas Multiagentes → Aplicaciones de Sistemas Multiagentes', NULL),
    ('IA', 'Propiedad Intelectual → Innovación y Emprendimiento Tecnológico', NULL),
    ('IA', 'Minería de Datos → Big Data', NULL),
    ('LCD', 'Bioinformática Básica → Bioinformática Avanzada', NULL),
    ('LCD', 'Simulación Básica → Simulación Avanzada', NULL),
    ('LCD', 'Ciberseguridad → Protección de Datos', NULL),
    ('LCD', 'Propiedad Intelectual → Innovación y Emprendimiento Tecnológico', NULL);

INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C604'), ('C703')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Big Data';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C605'), ('C704')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Desarrollo de aplicaciones';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C606'), ('C705')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Minería de datos';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C607'), ('C706')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Instrumentación virtual';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C608'), ('C707')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Internet de las cosas';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C609'), ('C708')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Gobierno de TI';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C610'), ('C709')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Criptografía';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C611'), ('C710')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Procesamiento de lenguaje natural';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C612'), ('C711')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Algoritmos bioinspirados';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C613'), ('C712')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Computación gráfica';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C614'), ('C713')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Visión por computadora';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C615'), ('C714')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Sistemas complejos';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C616'), ('C715')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Gestión de empresas de alta tecnología';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('C617'), ('C716')) AS m(clave)
WHERE r.carrera = 'ISC' AND r.nombre = 'Tópicos selectos de computación';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('B643'), ('B744')) AS m(clave)
WHERE r.carrera = 'IA' AND r.nombre = 'Sistemas Multiagentes → Aplicaciones de Sistemas Multiagentes';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('B641'), ('B740')) AS m(clave)
WHERE r.carrera = 'IA' AND r.nombre = 'Propiedad Intelectual → Innovación y Emprendimiento Tecnológico';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('B645'), ('B746')) AS m(clave)
WHERE r.carrera = 'IA' AND r.nombre = 'Minería de Datos → Big Data';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('A624'), ('A725')) AS m(clave)
WHERE r.carrera = 'LCD' AND r.nombre = 'Bioinformática Básica → Bioinformática Avanzada';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('A631'), ('A732')) AS m(clave)
WHERE r.carrera = 'LCD' AND r.nombre = 'Simulación Básica → Simulación Avanzada';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('A627'), ('A728')) AS m(clave)
WHERE r.carrera = 'LCD' AND r.nombre = 'Ciberseguridad → Protección de Datos';
INSERT INTO ruta_materia (ruta, materia)
SELECT r.id, m.clave FROM ruta_optativa r, (VALUES ('A630'), ('A729')) AS m(clave)
WHERE r.carrera = 'LCD' AND r.nombre = 'Propiedad Intelectual → Innovación y Emprendimiento Tecnológico';


-- >>> 06-profesores.sql
-- =====================================================================
--  Gestorix · 06-profesores.sql · carga inicial (initdb)
-- =====================================================================
--  Generado UNA VEZ el 2026-11-08 por importador/iscweb/convertir.php
--  desde iscweb 2419470 (metrics.js + maestros_manual.js). No se vuelve a generar:
--  desde aquí la base manda y se corrige en pgAdmin.
--
--  Métricas de MisProfesores (calidad 0–10, recomiendan 0–100 %, dificultad
--  0–10) y links. NULL = sin dato. Correcciones de captura aplicadas:
--    LUNA BENOSO BENJAMIN: dificultad 44 → 4.4
--    MARQUEZ ARREGUIN GUILLERMO: dificultad 33 → 3.3
--    OLALDE MOGOLLAN NORMA: calidad 83 → 8.3
--    LEVARIO MEDINA SERGIO: dificultad 6.4 → 3.5
-- =====================================================================

INSERT INTO profesor (nombre, nombre_norm, mp_link, mp_calidad, mp_recomiendan, mp_dificultad) VALUES
    ('AGUILAR GARCIA RAFAEL', 'AGUILAR GARCIA RAFAEL', 'https://www.misprofesores.com/profesores/Rafael-Aguilar-Garcia_32564', 7.7, 79, 2.5),
    ('AGUILAR SANCHEZ FERNANDO', 'AGUILAR SANCHEZ FERNANDO', 'https://www.misprofesores.com/profesores/Fernando-Aguilar-Sanchez_36942', 8.5, 86, 1.8),
    ('AGUSTIN DOMINGUEZ VERONICA', 'AGUSTIN DOMINGUEZ VERONICA', 'https://www.misprofesores.com/profesores/Veronica-Agustin-Dominguez_81650', 9.3, 90, 1.6),
    ('ALBORTANTE MORATO CECILIA', 'ALBORTANTE MORATO CECILIA', 'https://www.misprofesores.com/profesores/CECILIA-ALBORTANTE-MORATO_139095', 8.9, 92, 1.4),
    ('ALCANTARA MENDEZ ALBERTO JESUS', 'ALCANTARA MENDEZ ALBERTO JESUS', 'https://www.misprofesores.com/profesores/Alberto-Jesus-Alcantara-Mendez_32201', 7.9, 76, 2),
    ('ALCARAZ TORRES JUAN JESUS', 'ALCARAZ TORRES JUAN JESUS', 'https://www.misprofesores.com/profesores/Juan-Jesus-Alcaraz-Torres_54284', 7.8, 79, 1.4),
    ('ALEMAN ARCE MIGUEL ANGEL', 'ALEMAN ARCE MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/MIGUEL-ANGEL-ALEMAN-ARCE_161476', 8.2, 100, 1.3),
    ('ALMAZAN FARFAN ROCIO', 'ALMAZAN FARFAN ROCIO', 'https://www.misprofesores.com/profesores/ROCIO-ALMAZAN-FARFAN_36702', 7.1, 66, 4.2),
    ('ARCOS DIAZ ELSA LETICIA', 'ARCOS DIAZ ELSA LETICIA', 'https://www.misprofesores.com/profesores/Elsa-Leticia-Arcos-Diaz_166842', 4.9, 31, 5.8),
    ('ARREDONDO SANCHEZ ANA LAURA', 'ARREDONDO SANCHEZ ANA LAURA', 'https://www.misprofesores.com/profesores/ANA-LAURA-ARREDONDO-SANCHEZ_187685', NULL, NULL, NULL),
    ('ARZATE GORDILLO JACQUELINE', 'ARZATE GORDILLO JACQUELINE', 'https://www.misprofesores.com/profesores/Jaqueline-Arzate-Gordillo_26667', 8.3, 80, 3.8),
    ('AVILA SANCHEZ CRISTHIAN ALEJANDRO', 'AVILA SANCHEZ CRISTHIAN ALEJANDRO', 'https://www.misprofesores.com/profesores/Cristhian-Alejandro-Avila-Sanches_108267', 7, 66, 3.9),
    ('BARRALES LOPEZ ANA LUZ', 'BARRALES LOPEZ ANA LUZ', 'https://www.misprofesores.com/profesores/Ana-Luz-Barrales-Lopez_182628', 4.2, 14, 5.7),
    ('BARRON VERA JOSUE EMANUEL', 'BARRON VERA JOSUE EMANUEL', 'https://www.misprofesores.com/profesores/josue-barron-vera_108138', 6.7, 46, 4.3),
    ('BAUTISTA ROSALES SANDRA IVETTE', 'BAUTISTA ROSALES SANDRA IVETTE', 'https://www.misprofesores.com/profesores/Sandra-Ivette-Bautista-Rosales_72205', 4.9, 35, 3.8),
    ('BLANCO ALMAZAN IVAN EDUARDO', 'BLANCO ALMAZAN IVAN EDUARDO', 'https://www.misprofesores.com/profesores/Ivan-Eduardo-Blanco-Almazan_134344?pag=4', 7.8, 83, 3.2),
    ('BUITRON DAMASO ISRAEL', 'BUITRON DAMASO ISRAEL', 'https://www.misprofesores.com/profesores/ISRAEL-BUITRON-DAMASO_59068', 5.6, 35, 5.3),
    ('CABRERA CHAVEZ GLORIA LOURDES', 'CABRERA CHAVEZ GLORIA LOURDES', 'https://www.misprofesores.com/profesores/Gloria-Lourdes-Cabrera-Chavez_75866', 8.5, 88, 1.5),
    ('CALDERON SAMBARINO MARIA JULIA', 'CALDERON SAMBARINO MARIA JULIA', 'https://www.misprofesores.com/profesores/Maria-Julia-Calderon-Sambarino_41226', 8.6, 81, 3.7),
    ('CAMACHO VAZQUEZ VANESSA ALEJANDRA', 'CAMACHO VAZQUEZ VANESSA ALEJANDRA', 'https://www.misprofesores.com/profesores/VANESSA-ALEJANDRA-CAMACHO-VAZQUEZ_172919', 7.7, 83, 0.2),
    ('CAÑEDO SUAREZ LETICIA', 'CANEDO SUAREZ LETICIA', 'https://www.misprofesores.com/profesores/Leticia-Canedo-Suarez_37380', 8, 72, 4.6),
    ('CARBALLO JIMENEZ JUAN MANUEL', 'CARBALLO JIMENEZ JUAN MANUEL', 'https://www.misprofesores.com/profesores/Juan-Manuel-Carballo-Jimenez_18610', 8.6, 87, 4.4),
    ('CARMONA GARCIA ENRIQUE ALFONSO', 'CARMONA GARCIA ENRIQUE ALFONSO', 'https://www.misprofesores.com/profesores/Enrique-Alfonso-Carmona-Garcia_182408', NULL, NULL, NULL),
    ('CARRANZA CASTILLO OSCAR', 'CARRANZA CASTILLO OSCAR', 'https://www.misprofesores.com/profesores/Oscar-Carranza_49780', 9.2, 92, 2.2),
    ('CARRETO ARELLANO CHADWICK', 'CARRETO ARELLANO CHADWICK', 'https://www.misprofesores.com/profesores/Chadwick-Carreto-Arellano_27575', 8.7, 89, 1.8),
    ('CASTILLO CABRERA GELACIO', 'CASTILLO CABRERA GELACIO', 'https://www.misprofesores.com/profesores/GELACIO-CASTILLO-CABRERA_40736', 6.2, 56, 3.2),
    ('CASTILLO MARRUFO JUAN ANTONIO', 'CASTILLO MARRUFO JUAN ANTONIO', 'https://www.misprofesores.com/profesores/Juan-Antonio-Castillo-Marrufo_46409', 8.2, 86, 3.9),
    ('CASTILLO MARTÍNEZ MIGUEL ÁNGEL', 'CASTILLO MARTINEZ MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/Miguel-Angel-Castillo-Martinez_181507', 6.5, 71, 4.6),
    ('CEBALLOS SEBASTIAN RICARDO', 'CEBALLOS SEBASTIAN RICARDO', 'https://www.misprofesores.com/profesores/Ricardo-Ceballos-Sebastian_37147', 6.4, 62, 3.7),
    ('CENTENO ARRAZOLA MARIA SOLEDAD', 'CENTENO ARRAZOLA MARIA SOLEDAD', 'https://www.misprofesores.com/profesores/Maria-Soledad-Centeno-Arrazola_173169', 7.9, 80, 0.4),
    ('CERVANTES DE ANDA ISMAEL', 'CERVANTES DE ANDA ISMAEL', 'https://www.misprofesores.com/profesores/Ismael-Cervantes-de-Anda_27238', 8.7, 86, 2.9),
    ('CERVANTES ESPINOSA LUIS MOCTEZUMA', 'CERVANTES ESPINOSA LUIS MOCTEZUMA', 'https://www.misprofesores.com/profesores/Luis-Moctezuma-Cervantes-Espinoza_40667', 7.5, 77, 3.3),
    ('CHAVARRIA BAEZ LORENA', 'CHAVARRIA BAEZ LORENA', 'https://www.misprofesores.com/profesores/Lorena-Chavarria-Baez_25549', 6.1, 49, 5.3),
    ('CHAVEZ LIMA EDUARDO', 'CHAVEZ LIMA EDUARDO', 'https://www.misprofesores.com/profesores/Eduardo-Chavez-Lima_18617', 6.6, 49, 3.9),
    ('CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO', 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO', 'https://www.misprofesores.com/profesores/Aljeandro-Sigfrido-Cifuentes-Alvarez_41228', 5.4, 48, 2.8),
    ('CORDERO LOPEZ MARTHA ROSA', 'CORDERO LOPEZ MARTHA ROSA', 'https://www.misprofesores.com/profesores/MARTHA-ROSA-CORDERO-LOPEZ_41541', 6.1, 54, 3),
    ('CORONILLA CONTRERAS UKRANIO', 'CORONILLA CONTRERAS UKRANIO', 'https://www.misprofesores.com/profesores/UKRANIO-CORONILLA_26980', 6.5, 57, 4.2),
    ('CORREA COYAC DAVID', 'CORREA COYAC DAVID', 'https://www.misprofesores.com/profesores/David-Correa-Coyac_177040', 7.9, 70, 2),
    ('CORTÉS DÁVALOS ANDRÉS', 'CORTES DAVALOS ANDRES', 'https://www.misprofesores.com/profesores/Andres-Cortes-Davalos_182249', 7.5, 50, 3),
    ('CORTES GALICIA JORGE', 'CORTES GALICIA JORGE', 'https://www.misprofesores.com/profesores/Jorge-Cortes-Galicia_40470', 9.5, 93, 2.4),
    ('CORTEZ DUARTE NIDIA ASUNCIÓN', 'CORTEZ DUARTE NIDIA ASUNCION', 'https://www.misprofesores.com/profesores/Nidia-Asuncion-Cortes-Duarte_35872', 7.1, 66, 3.1),
    ('CRUZ CARLIN EFREN', 'CRUZ CARLIN EFREN', 'https://www.misprofesores.com/profesores/Efren-Cruz-Carlin_166851', 8.9, 89, 2),
    ('CRUZ GARCIA DANIEL', 'CRUZ GARCIA DANIEL', 'https://www.misprofesores.com/profesores/daniel-cruz-garcia_41229', 5.5, 34, 4.3),
    ('CRUZ MEZA MARIA ELENA', 'CRUZ MEZA MARIA ELENA', 'https://www.misprofesores.com/profesores/Maria-Elena-Cruz-Meza_41789', 5.9, 43, 3.4),
    ('CRUZ ROJAS JORGE ALBERTO', 'CRUZ ROJAS JORGE ALBERTO', 'https://www.misprofesores.com/profesores/Jorger-Alberto-Cruz-Rojas_148153', 6.5, 56, 1.1),
    ('DAVALOS LOPEZ JOSE CARLOS', 'DAVALOS LOPEZ JOSE CARLOS', 'https://www.misprofesores.com/profesores/Juan-Jose-Davalos-Lopez_100680', 8.3, 86, 3),
    ('DE LUNA CABALLERO ROBERTO', 'DE LUNA CABALLERO ROBERTO', 'https://www.misprofesores.com/profesores/Roberto-De-Luna-Caballero_29034', 3.1, 7, 4.2),
    ('DIAZ HUERTA CLAUDIA CELIA', 'DIAZ HUERTA CLAUDIA CELIA', 'https://www.misprofesores.com/profesores/claudia-celia-DIAZ-HUERTA_51280', 8.1, 66, 4.1),
    ('DIAZ SANCHEZ HUGO', 'DIAZ SANCHEZ HUGO', 'https://www.misprofesores.com/profesores/Hugo-Diaz-Sanchez_181488', 7, 60, 3.6),
    ('DIAZ SANTIAGO RICARDO FELIPE', 'DIAZ SANTIAGO RICARDO FELIPE', 'https://www.misprofesores.com/profesores/Ricardo-Felipe-Diaz-de-Santiago_22498', 7.2, 72, 2.1),
    ('DIAZ SANTIAGO SANDRA', 'DIAZ SANTIAGO SANDRA', 'https://www.misprofesores.com/profesores/Sandra-Diaz_72290', 8.6, 88, 3.6),
    ('DIAZ TOALA IVAN', 'DIAZ TOALA IVAN', 'https://www.misprofesores.com/profesores/IVAN-DIAZ-TOALA_40755', 8.7, 85, 3.3),
    ('DOMINGUEZ HERNANDEZ SAMUEL', 'DOMINGUEZ HERNANDEZ SAMUEL', 'https://www.misprofesores.com/profesores/Samuel-Dominguez-Hernandez_179045', 7.4, 78, 2.2),
    ('DORANTES CORDERO MARTHA MARGARITA', 'DORANTES CORDERO MARTHA MARGARITA', 'https://www.misprofesores.com/profesores/MARTHA-MARGARITA-DORANTES-CORDERO_182002', 9.8, 100, 0),
    ('DORANTES VILLA CLAUDIA JISELA', 'DORANTES VILLA CLAUDIA JISELA', 'https://www.misprofesores.com/profesores/Claudia-Jisela-Dorantes-Villa_36840', 6.7, 57, 3.1),
    ('DURÀN CAMARILLO EDMUNDO RENÈ', 'DURAN CAMARILLO EDMUNDO RENE', 'https://www.misprofesores.com/profesores/Edmundo-Rene-Duran-Camarillo_38205', 6.4, 61, 3.8),
    ('ENRIQUEZ ZARATE Dr. JOSE ASUNCION', 'ENRIQUEZ ZARATE DR. JOSE ASUNCION', 'https://www.misprofesores.com/profesores/Jose-Asuncion-Enriquez-Zarate_46663', 8.3, 84, 1.6),
    ('ESCAMILLA MIRANDA PATRICIA', 'ESCAMILLA MIRANDA PATRICIA', 'https://www.misprofesores.com/profesores/Patricia-Escamilla-Miranda_120943', 7.4, 65, 2.2),
    ('ESQUIVEL CENTENO JOSE ARMANDO', 'ESQUIVEL CENTENO JOSE ARMANDO', 'https://www.misprofesores.com/profesores/Armando-Esquivel-Centeno_18613', 8.3, 85, 1.4),
    ('FERNANDEZ VAZQUEZ ALFONSO', 'FERNANDEZ VAZQUEZ ALFONSO', 'https://www.misprofesores.com/profesores/ALFONSO-FERNANDEZ-VAZQUEZ_82880', 7.2, 67, 5.3),
    ('FLORES DELGADO RAQUEL', 'FLORES DELGADO RAQUEL', 'https://www.misprofesores.com/profesores/Raquel-FLORES-DELGADO_75786', 6.5, 66, 0.7),
    ('FLORES FUENTES NARIA ADRIANA', 'FLORES FUENTES NARIA ADRIANA', 'https://www.misprofesores.com/profesores/NARIA-ADRIANA-FLORES-FUENTES_38310', 9.2, 94, 4.2),
    ('FLORES MENDOZA YAXKIN', 'FLORES MENDOZA YAXKIN', 'https://www.misprofesores.com/profesores/Yaxkin-Flores-Mendoza_36537', 5.7, 44, 3.2),
    ('FLORES MERAZ YESICA SONIA', 'FLORES MERAZ YESICA SONIA', 'https://www.misprofesores.com/profesores/YESICA-SONIA-FLORES-MERAZ_161606', 6.9, 58, 5.2),
    ('FRANCO MARTINEZ EDGARDO ADRIAN', 'FRANCO MARTINEZ EDGARDO ADRIAN', 'https://www.misprofesores.com/profesores/Edgardo-Adrian-Franco-Martinez_25963', 8.6, 88, 3.6),
    ('GALEANA CHAVEZ M. en A.P. MARIA DEL ROSARIO', 'GALEANA CHAVEZ M. EN A.P. MARIA DEL ROSARIO', 'https://www.misprofesores.com/profesores/Maria-del-Rosario-Galenana-Chavez_148068', 9.3, 100, 1.6),
    ('GALICIA MEJIA RUBEN', 'GALICIA MEJIA RUBEN', 'https://www.misprofesores.com/profesores/Ruben-Galicia-Mejia_46751', 6.2, 51, 2.4),
    ('GALIÑANES RODRIGUEZ MARIA GABRIELA', 'GALINANES RODRIGUEZ MARIA GABRIELA', 'https://www.misprofesores.com/profesores/Maria-Gabriela-Galinanes-Rodriguez_45929', 6.9, 60, 3),
    ('GARCIA FLORIANO ANDRES', 'GARCIA FLORIANO ANDRES', 'https://www.misprofesores.com/profesores/Andres-Garcia-Floriano_172614', 9.9, 100, 0.4),
    ('GARCIA SALES JUAN VICENTE', 'GARCIA SALES JUAN VICENTE', 'https://www.misprofesores.com/profesores/Juan-Vicente-Garcia_34924', 7.8, 62, 1.9),
    ('GASPAR MEDINA FABIAN', 'GASPAR MEDINA FABIAN', 'https://www.misprofesores.com/profesores/Fabian-Gaspar_114932', 8.7, 79, 1.7),
    ('GOMEZ MAYORGA MARGARITA ELIZABETH', 'GOMEZ MAYORGA MARGARITA ELIZABETH', 'https://www.misprofesores.com/profesores/Margarita-Elizabeth-Gomez-Mayorga_35949', 4.3, 32, 5),
    ('GOMEZ TRESS MARIANA', 'GOMEZ TRESS MARIANA', 'https://www.misprofesores.com/profesores/Mariana-Gomez-Tress_161428', 10, 100, 0.2),
    ('GONZALEZ ALBARRAN GISELA', 'GONZALEZ ALBARRAN GISELA', 'https://www.misprofesores.com/profesores/GISELA-GONZALEZ-ALBARRAN_38379', 7.9, 84, 0.3),
    ('GONZALEZ CASTILLO JESUS ROBERTO', 'GONZALEZ CASTILLO JESUS ROBERTO', 'https://www.misprofesores.com/profesores/Jesus-Roberto-Gonzalez-Castillo_166635', 9, 83, 2.5),
    ('GONZALEZ CISNEROS ALEJANDRO', 'GONZALEZ CISNEROS ALEJANDRO', 'https://www.misprofesores.com/profesores/Alejandro-Gonzalez-Cisneros_47846', 6, 45, 3.3),
    ('GONZALEZ RAMIREZ MARKO ALFONSO', 'GONZALEZ RAMIREZ MARKO ALFONSO', 'https://www.misprofesores.com/profesores/MARKO-ALFONSO-GONZALEZ-RAMIREZ_127605', 7.3, 44, 2.4),
    ('GUTIERREZ MEJIA DARWIN', 'GUTIERREZ MEJIA DARWIN', 'https://www.misprofesores.com/profesores/Darwin-Gutierrez-Mejia_32199', 9.1, 95, 3.6),
    ('GUZMAN AGUILAR FLORENCIO', 'GUZMAN AGUILAR FLORENCIO', 'https://www.misprofesores.com/profesores/FLORENCIO-GUZMAN-AGUILAR_35905', 7.9, 85, 1.6),
    ('GUZMAN FLORES JESSIE PAULINA', 'GUZMAN FLORES JESSIE PAULINA', 'https://www.misprofesores.com/profesores/JESSIE-PAULINA-GUZMAN-FLORES_59069', 6.2, 61, 4.3),
    ('HENESTROSA CARRASCO LETICIA', 'HENESTROSA CARRASCO LETICIA', 'https://www.misprofesores.com/profesores/Leticia-Henestrosa-Carrasco_64190', 8.4, 84, 3.5),
    ('HERNANDEZ AGUILAR JOSE LUIS', 'HERNANDEZ AGUILAR JOSE LUIS', 'https://www.misprofesores.com/profesores/JOSE-LUIS-HERNANDEZ-AGUILAR_40740', 7.4, 74, 4),
    ('HERNANDEZ OLVERA LUIS ENRIQUE', 'HERNANDEZ OLVERA LUIS ENRIQUE', 'https://www.misprofesores.com/profesores/Luis-Enrique-Hernandez-Olvera_64460', 6.9, 50, 3.9),
    ('HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS', 'HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS', 'https://www.misprofesores.com/profesores/Jose-Celestino-Elias-Hernandez-Secundino_108386', 7.4, 67, 1.3),
    ('HERNANDEZ VASQUEZ CESAR', 'HERNANDEZ VASQUEZ CESAR', 'https://www.misprofesores.com/profesores/CESAR-HERNANDEZ-VASQUEZ_133402', 8.2, 80, 4.1),
    ('HERRERA YAÑEZ CRISPIN', 'HERRERA YANEZ CRISPIN', 'https://www.misprofesores.com/profesores/CRISPIN-HERRERA-YANEZ_52816', 5.9, 45, 4.1),
    ('HURTADO AVILÉS GABRIEL', 'HURTADO AVILES GABRIEL', 'https://www.misprofesores.com/profesores/Gabriel-Hurtado-Aviles_181032', 7.1, 69, 2.6),
    ('JIMENEZ BENITEZ JOSE ALFREDO', 'JIMENEZ BENITEZ JOSE ALFREDO', 'https://www.misprofesores.com/profesores/Jose-Alfredo-Jimenez-Benitez_27484', 8.2, 78, 1.7),
    ('JIMENEZ GALAN YASMIN IVETTE', 'JIMENEZ GALAN YASMIN IVETTE', 'https://www.misprofesores.com/profesores/Yasmin-Ivette-Jimenez-Galan_22560', 7.9, 81, 2.6),
    ('JIMENEZ RUIZ RENE BALTAZAR', 'JIMENEZ RUIZ RENE BALTAZAR', 'https://www.misprofesores.com/profesores/Rene-Baltazar-Jimenez-Ruiz_80611', 7.2, 67, 5.3),
    ('JUAREZ LEON CARLOS', 'JUAREZ LEON CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Juarez-Leon_30233', 4.4, 24, 6.1),
    ('JUAREZ MARTINEZ GENARO', 'JUAREZ MARTINEZ GENARO', 'https://www.misprofesores.com/profesores/Genaro-Juarez-Martinez_51074', 6.9, 59, 3.4),
    ('JUÁREZ MÉNDEZ ANA BELEM', 'JUAREZ MENDEZ ANA BELEM', 'https://www.misprofesores.com/profesores/Ana-Belem-Juarez-Mendez_112059', 8.5, 81, 3.2),
    ('JUAREZ RAMIREZ JAZMIN ADRIANA', 'JUAREZ RAMIREZ JAZMIN ADRIANA', 'https://www.misprofesores.com/profesores/Jazmin-Adriana-Juarez-Ramirez_36277', 8.9, 86, 2.9),
    ('JURADO JIMENEZ ROBERTO', 'JURADO JIMENEZ ROBERTO', 'https://www.misprofesores.com/profesores/ROBERTO-JURADO-JIMENEZ_25341', 6.1, 47, 6.4),
    ('LAZCANO XOXOTLA LAURA', 'LAZCANO XOXOTLA LAURA', 'https://www.misprofesores.com/profesores/Laura-Lazcano-Xoxotla_60404', 6.7, 68, 1.6),
    ('LEAL PACHECO CHRISTIAN RENE', 'LEAL PACHECO CHRISTIAN RENE', 'https://www.misprofesores.com/profesores/Cristian-Pacheco_172939', 8.7, 100, 2.7),
    ('LEON HERNANDEZ MIGUEL ABEL', 'LEON HERNANDEZ MIGUEL ABEL', 'https://www.misprofesores.com/profesores/Miguel-Abel-Leon-Hernandez_36411', 7, 54, 4.5),
    ('LERMA MAGAÑA CARLOS', 'LERMA MAGANA CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Lerma-Magana_182102', 7.2, 50, 0.7),
    ('LEVARIO MEDINA SERGIO', 'LEVARIO MEDINA SERGIO', 'https://www.misprofesores.com/profesores/Sergio-Levario-Medina_154603', 6.1, 47, 3.5),
    ('LINARES VALLEJO ERICK EUGENIO', 'LINARES VALLEJO ERICK EUGENIO', 'https://www.misprofesores.com/profesores/Erick-Eugenio-Linares-Vallejo_35112', 6.4, 51, 4.1),
    ('LOPEZ CARRERA BENJAMIN', 'LOPEZ CARRERA BENJAMIN', 'https://www.misprofesores.com/profesores/Benjamin-Lopez-Carrera_41460', 6.6, 64, 5.3),
    ('LOPEZ LEYVA LUIS OCTAVIO', 'LOPEZ LEYVA LUIS OCTAVIO', 'https://www.misprofesores.com/profesores/lUIS-OCTAVIO-LOPEZ-LEIVA_37434', 6.8, 60, 4.6),
    ('LOPEZ ROJAS ARIEL', 'LOPEZ ROJAS ARIEL', 'https://www.misprofesores.com/profesores/ariel-lopez-rojas_23217', 9.5, 92, 1.5),
    ('LOPEZ SANCHEZ JOSE MANUEL', 'LOPEZ SANCHEZ JOSE MANUEL', 'https://www.misprofesores.com/profesores/Jose-Manuel-Lopez-Sanchez_161740', 9, 93, 4.1),
    ('LOYOLA ESPINOSA ARACELI', 'LOYOLA ESPINOSA ARACELI', 'https://www.misprofesores.com/profesores/Araceli-Loyola-Espinoza_134228', 9.3, 100, 0.7),
    ('LUCIO PEÑA PERLA CECILIA', 'LUCIO PENA PERLA CECILIA', 'https://www.misprofesores.com/profesores/Perla-Cecilia-Lucio-Pena_178581', 8.4, 80, 3.6),
    ('LUNA BENOSO BENJAMIN', 'LUNA BENOSO BENJAMIN', 'https://www.misprofesores.com/profesores/Benjamin-Luna-Benoso_21841', 8.3, 83, 4.4),
    ('MALDONADO CASTILLO IDALIA', 'MALDONADO CASTILLO IDALIA', 'https://www.misprofesores.com/profesores/Idalia-Maldonado-Castillo_36341', 7.9, 83, 3.9),
    ('MALDONADO MUÑOZ MIGUEL ANGEL', 'MALDONADO MUNOZ MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/Miguel-Angel-Maldonado-Munoz_28269', 8.4, 89, 0.6),
    ('MANZANILLA GRANADOS HECTOR MANUEL', 'MANZANILLA GRANADOS HECTOR MANUEL', 'https://www.misprofesores.com/profesores/Hector-Manuel-Manzanilla-Granados_36232', 5.8, 48, 3.8),
    ('MARQUEZ ARREGUIN GUILLERMO', 'MARQUEZ ARREGUIN GUILLERMO', 'https://www.misprofesores.com/profesores/Guillermo-Marquez-Arreguin_51117', 7.6, 61, 3.3),
    ('MARTINEZ ACOSTA LILIAN', 'MARTINEZ ACOSTA LILIAN', 'https://www.misprofesores.com/profesores/Lilian-Martinez-Acosta_30438', 7.2, 70, 4.3),
    ('MARTINEZ DIAZ JUAN CARLOS', 'MARTINEZ DIAZ JUAN CARLOS', 'https://www.misprofesores.com/profesores/Juan-Carlos-Martinez-Diaz_18615', 7.2, 66, 4.6),
    ('MARTÍNEZ GARCÍA CÉSAR RÓMAN', 'MARTINEZ GARCIA CESAR ROMAN', 'https://www.misprofesores.com/profesores/Cesar-Roman-Martinez-Garcia_36418', 9, 93, 1.1),
    ('MARTINEZ GUERRERO JOSE ALFREDO', 'MARTINEZ GUERRERO JOSE ALFREDO', 'https://www.misprofesores.com/profesores/Jose-Alfredo-Martinez-Guerrero_37501', 6.1, 61, 3.5),
    ('MARTINEZ NUÑO JESUS ALFREDO', 'MARTINEZ NUNO JESUS ALFREDO', 'https://www.misprofesores.com/profesores/JESUS-ALFREDO-MARTINEZ-NUNO_30730', 6.1, 61, 4.7),
    ('MARTINEZ PERALES JOSE CRUZ', 'MARTINEZ PERALES JOSE CRUZ', 'https://www.misprofesores.com/profesores/Jose-Cruz-Martinez-Perales_46506', 7.4, 73, 1.6),
    ('MARTINEZ ROSALES RICARDO', 'MARTINEZ ROSALES RICARDO', 'https://www.misprofesores.com/profesores/Ricardo-Martines-Rosales_69051', 8.1, 89, 2.9),
    ('MEDINA MEJIA VIRGINIA', 'MEDINA MEJIA VIRGINIA', 'https://www.misprofesores.com/profesores/Vijinia-Mejia-Medina_24794', 9.4, 96, 0.5),
    ('MELARA ABARCA REYNA ELIA', 'MELARA ABARCA REYNA ELIA', 'https://www.misprofesores.com/profesores/Reyna-Elia-Melara-Abarca_46396', 6.9, 53, 2.2),
    ('MENDOZA MACIAS ELBA', 'MENDOZA MACIAS ELBA', 'https://www.misprofesores.com/profesores/ELBA-MENDOZA-MACIAS_25993', 8.8, 88, 3.5),
    ('MIGUEL PILAR ZELIN', 'MIGUEL PILAR ZELIN', 'https://www.misprofesores.com/profesores/Zelin-Miguel-Pilar_24528', 6.3, 64, 3.3),
    ('MONTIEL SANCHEZ ANGEL SALVADOR', 'MONTIEL SANCHEZ ANGEL SALVADOR', 'https://www.misprofesores.com/profesores/ANGEL-SALVADOR-MONTIEL-SANCHEZ_30899', 7.4, 68, 4.1),
    ('MORALES CRUZ JUAN CARLOS', 'MORALES CRUZ JUAN CARLOS', 'https://www.misprofesores.com/profesores/Juan-Carlos-Morales-Cruz_27305', 7.5, 62, 3.2),
    ('MORALES GONZALEZ ANGEL', 'MORALES GONZALEZ ANGEL', 'https://www.misprofesores.com/profesores/Angel-Morales_27860', 6.7, 57, 4.6),
    ('MORALES GUITRON SANDRA LUZ', 'MORALES GUITRON SANDRA LUZ', 'https://www.misprofesores.com/profesores/SANDRA-LUZ-MORALES-GUITRON_36708', 5, 40, 2.7),
    ('MORALES RODRIGUEZ URSULA SAMANTHA', 'MORALES RODRIGUEZ URSULA SAMANTHA', 'https://www.misprofesores.com/profesores/URSULA-SAMANTHA-MORALES-RODRIGUEZ_154604', 4, 23, 5),
    ('MORENO CERVANTES AXEL ERNESTO', 'MORENO CERVANTES AXEL ERNESTO', 'https://www.misprofesores.com/profesores/Axel-Ernesto-Moreno-Cervantes_40753', 9.3, 92, 1.4),
    ('MOSCOSO MALAGON YOSAFAT', 'MOSCOSO MALAGON YOSAFAT', 'https://www.misprofesores.com/profesores/YOSAFAT-MOSCOSO-MALAGON_32413', 6.9, 54, 2.3),
    ('MUJICA ASCENCIO CESAR', 'MUJICA ASCENCIO CESAR', 'https://www.misprofesores.com/profesores/Cesar-Mujica-Ascencio_32134', 5.7, 47, 4.6),
    ('NAVA LARA JOEL', 'NAVA LARA JOEL', 'https://www.misprofesores.com/profesores/Joel-Nava-Lara_90290', 8.3, 86, 3.2),
    ('NÚÑEZ PRADO CÉSAR JESÚS', 'NUNEZ PRADO CESAR JESUS', 'https://www.misprofesores.com/profesores/CESAR-JESUS-NUNEZ-PRADO_173659', 9.5, 100, 3.8),
    ('OCAMPO BOTELLO FABIOLA', 'OCAMPO BOTELLO FABIOLA', 'https://www.misprofesores.com/profesores/FABIOLA-OCAMPO-BOTELLO_36696', 6.7, 62, 4.4),
    ('OJEDA SANTILLAN RODRIGO', 'OJEDA SANTILLAN RODRIGO', 'https://www.misprofesores.com/profesores/Rodrigo-Ojeda-Santillan_172613', 3.2, 23, 2.8),
    ('OLALDE MOGOLLAN NORMA', 'OLALDE MOGOLLAN NORMA', 'https://www.misprofesores.com/profesores/Norma-Olalde-Mogollan_166503', 8.3, 88, 0.2),
    ('ORTEGA GONZALEZ RUBEN', 'ORTEGA GONZALEZ RUBEN', 'https://www.misprofesores.com/profesores/Ruben-Ortega-Gonzalez_51229', 8.1, 73, 5.4),
    ('ORTIGOZA CAMPOS M. en C. ANDRES', 'ORTIGOZA CAMPOS M. EN C. ANDRES', 'https://www.misprofesores.com/profesores/Andres-Ortigoza-Campos_41860', 8.4, 88, 4.1),
    ('ORTIZ CASTILLO MARCO ANTONIO', 'ORTIZ CASTILLO MARCO ANTONIO', 'https://www.misprofesores.com/profesores/Marco-Antonio-Ortiz-Castillo_186347', 8.3, 80, 2.6),
    ('ORTIZ RAMIREZ JOSE ANTONIO', 'ORTIZ RAMIREZ JOSE ANTONIO', 'https://www.misprofesores.com/profesores/JOSE-ANTONIO-ORTIZ-RAMIREZ_40751', 8.6, 89, 1.1),
    ('ORTUÑO ARAUJO JESUS', 'ORTUNO ARAUJO JESUS', 'https://www.misprofesores.com/profesores/Jesus-Ortuno-Araujo_38716', 8.3, 85, 3),
    ('PACHUCA HERRERA YANIRA', 'PACHUCA HERRERA YANIRA', 'https://www.misprofesores.com/profesores/Yanira-Pachuca-Herrera_161429', 8.1, 83, 1.6),
    ('PALACIOS SOLANO ROCIO', 'PALACIOS SOLANO ROCIO', 'https://www.misprofesores.com/profesores/Rocio-Solano-Palacios_95392', 7.5, 71, 3.6),
    ('PALMA OROZCO ROSAURA', 'PALMA OROZCO ROSAURA', 'https://www.misprofesores.com/profesores/Rosaura-Palma-Orozco_46507', 7.6, 70, 1.5),
    ('PAREDES CADENA MYRIAM NOEMI', 'PAREDES CADENA MYRIAM NOEMI', 'https://www.misprofesores.com/profesores/Myriam-Noemi-Paredes-Cadena_113407', 6.8, 46, 1.2),
    ('PASTRANA FERNANDEZ CARLOS JESUS', 'PASTRANA FERNANDEZ CARLOS JESUS', 'https://www.misprofesores.com/profesores/Carlos-Jesus-Pastrana-Fernandez_72344?pag=2', 4.7, 30, 4.5),
    ('PEREDO VALDERRAMA RUBEN', 'PEREDO VALDERRAMA RUBEN', 'https://www.misprofesores.com/profesores/Ruben-PEREDO-VALDERRAMA_41594', 6.1, 50, 4.2),
    ('PEREZ DE LOS SANTOS MONDRAGON TANIBET', 'PEREZ DE LOS SANTOS MONDRAGON TANIBET', 'https://www.misprofesores.com/profesores/Mondragon-Tanibet-Perez-de-los-santos_41488', 5.8, 46, 4),
    ('PEREZ PEREZ JOSE JUAN', 'PEREZ PEREZ JOSE JUAN', 'https://www.misprofesores.com/profesores/Jose-Juan-Perez-Perez_182852', 7.8, 75, 1.5),
    ('PINEDA GUERRERO CARLOS', 'PINEDA GUERRERO CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Pineda-Guerrero_120837', 8.1, 82, 3.3),
    ('PUEBLA LOMAS JAIME HUGO', 'PUEBLA LOMAS JAIME HUGO', 'https://www.misprofesores.com/profesores/jaime-hugo-puebla-lomas_50910', 6.3, 52, 3.9),
    ('RAMIREZ ROMERO TONAHTIU ARTURO', 'RAMIREZ ROMERO TONAHTIU ARTURO', 'https://www.misprofesores.com/profesores/TONAHTIU-ARTURO-RAMIREZ-ROMERO_69232', 7.2, 63, 4.1),
    ('RESENDIZ MUÑOZ ROCIO', 'RESENDIZ MUNOZ ROCIO', 'https://www.misprofesores.com/profesores/Rocio-Resendiz-Munoz_31944', 5.8, 43, 5.1),
    ('REYES BERMEJO TLATOANI DE JESUS', 'REYES BERMEJO TLATOANI DE JESUS', 'https://www.misprofesores.com/profesores/TLATOANI-DE-JESUS-REYES-BERMEJO_31985', 6.4, 48, 5.2),
    ('REYES VERA ABDIEL', 'REYES VERA ABDIEL', 'https://www.misprofesores.com/profesores/Abdiel-Reyes-Vera_181487', 6.3, 67, 4),
    ('RIVERA DE LA ROSA MONICA', 'RIVERA DE LA ROSA MONICA', 'https://www.misprofesores.com/profesores/Monica-Rivera-de-la-Rosa_34427', 5.3, 57, 1.8),
    ('RODRIGUEZ CASTILLO MIGUEL ANGEL', 'RODRIGUEZ CASTILLO MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/Miguel-Angel-Rodriguez-Castillo_124446', 8.9, 89, 1.4),
    ('RODRIGUEZ FLORES EDUARDO', 'RODRIGUEZ FLORES EDUARDO', 'https://www.misprofesores.com/profesores/EDUARDO-RODRIGUEZ-FLORES_40734', 8.5, 84, 2.8),
    ('RODRIGUEZ JORDAN GABRIEL DE JESUS', 'RODRIGUEZ JORDAN GABRIEL DE JESUS', 'https://www.misprofesores.com/profesores/Gabriel-de-Jesus-Rodriguez-Jordan_165125', 6.9, 50, 2.3),
    ('RODRIGUEZ ORDAZ MARISOL', 'RODRIGUEZ ORDAZ MARISOL', 'https://www.misprofesores.com/profesores/Marisol-Rodriguez-Ordaz_107759', 6.3, 55, 1.9),
    ('RODRIGUEZ SARABIA TANIA', 'RODRIGUEZ SARABIA TANIA', 'https://www.misprofesores.com/profesores/TANIA-RODRIGUEZ-SARABIA_100422', 5.2, 36, 2),
    ('RODRIGUEZ VILLARREAL JOSE GREGORIO', 'RODRIGUEZ VILLARREAL JOSE GREGORIO', 'https://www.misprofesores.com/profesores/Jose-Gregorio-Rodriguez_173007', 7.8, 75, 4),
    ('ROJAS MEXICANO ISMAEL', 'ROJAS MEXICANO ISMAEL', 'https://www.misprofesores.com/profesores/Ismael-Rojas-Mexicano_27473', 6.8, 70, 1),
    ('ROMÁN GODÍNEZ RODRIGO FRANCISCO', 'ROMAN GODINEZ RODRIGO FRANCISCO', 'https://www.misprofesores.com/profesores/Rodrigo-Francisco-Roman-Godinez_181435', 7.3, 67, 3.8),
    ('ROMERO HERRERA RODOLFO', 'ROMERO HERRERA RODOLFO', 'https://www.misprofesores.com/profesores/rodolfo-romero-herrera_56142', 5.9, 46, 3.6),
    ('ROSAS CARRILLO ARY SHARED', 'ROSAS CARRILLO ARY SHARED', 'https://www.misprofesores.com/profesores/Ary-Shared-Rosas-Castillo_166948', 7.2, 67, 1.7),
    ('ROSAS TRIGUEROS JORGE LUIS', 'ROSAS TRIGUEROS JORGE LUIS', 'https://www.misprofesores.com/profesores/Jorge-Luis-Rosas-Mendoza_43076', NULL, NULL, NULL),
    ('RUIZ LEDESMA ELENA FABIOLA', 'RUIZ LEDESMA ELENA FABIOLA', 'https://www.misprofesores.com/profesores/Elena-Fabiola-Ruiz-Ledesma_18618', 7.4, 69, 3.1),
    ('SALAZAR RAMIREZ MANUEL', 'SALAZAR RAMIREZ MANUEL', 'https://www.misprofesores.com/profesores/Manuel-Salazar-Ramirez_46659', 7.8, 81, 2.8),
    ('SALDÍVAR ALMOREJO MARÍA MAGDALENA', 'SALDIVAR ALMOREJO MARIA MAGDALENA', 'https://www.misprofesores.com/profesores/Maria-Magdalena-Saldivar-Almorejo_177039', 2.4, 0, 2.8),
    ('SALINAS CALLEJAS MARÍA DE LOURDES', 'SALINAS CALLEJAS MARIA DE LOURDES', 'https://www.misprofesores.com/profesores/Maria-de-lourdes-callejas-salinas_182584', 8.2, 100, 0),
    ('SALINAS HERNANDEZ ENCARNACION', 'SALINAS HERNANDEZ ENCARNACION', 'https://www.misprofesores.com/profesores/encarnacion-salinas-hernandez_43174', 6.6, 54, 5.7),
    ('SANCHEZ ARROYO JOSE EMILIO', 'SANCHEZ ARROYO JOSE EMILIO', 'https://www.misprofesores.com/profesores/Jose-Emilio-Sanchez-Arroyo_134871', 3.6, 20, 3.7),
    ('SANCHEZ BRITO MIGUEL', 'SANCHEZ BRITO MIGUEL', 'https://www.misprofesores.com/profesores/Miguel-Sanchez-Brito_154593', 5.5, 25, 5.7),
    ('SANCHEZ CRUZ VIRGINIA', 'SANCHEZ CRUZ VIRGINIA', 'https://www.misprofesores.com/profesores/VIRGINIA-SANCHEZ-CRUZ_32050', 6.1, 51, 3.3),
    ('SANCHEZ GARCIA LUZ MARIA', 'SANCHEZ GARCIA LUZ MARIA', 'https://www.misprofesores.com/profesores/Luz-Maria-Sanchez-Garcia_41700', 7.6, 69, 1.5),
    ('SANCHEZ JUAREZ JOSE', 'SANCHEZ JUAREZ JOSE', 'https://www.misprofesores.com/profesores/Jose-Sanchez-Juarez_105323', 7.7, 100, 0.7),
    ('SANCHEZ MORENO ADRIANA DE LA P', 'SANCHEZ MORENO ADRIANA DE LA P', 'https://www.misprofesores.com/profesores/Adriana-Sanchez-Moreno_38715', 9.4, 94, 0.9),
    ('SANCHEZ PALACIOS MARIA SUSANA', 'SANCHEZ PALACIOS MARIA SUSANA', 'https://www.misprofesores.com/profesores/Maria-Susana-Sanchez-Palacios_42022', 5.5, 43, 3.7),
    ('SANCHEZ QUINTANILLA GILBERTO', 'SANCHEZ QUINTANILLA GILBERTO', 'https://www.misprofesores.com/profesores/Gilberto-Sanchez-Quintanilla_36963', 6.1, 45, 4.9),
    ('SANCHEZ VARGAS PERLA REBECA', 'SANCHEZ VARGAS PERLA REBECA', 'https://www.misprofesores.com/profesores/Sanchez-Vargas-Perla-Rebeca_92539', 7.7, 84, 3.3),
    ('SANCHEZ VELEZ RICARDO', 'SANCHEZ VELEZ RICARDO', 'https://www.misprofesores.com/profesores/Ricardo-Sanchez-Velez_166082', 4.9, 27, 5.1),
    ('SANTIAGO VALENTIN ERIC', 'SANTIAGO VALENTIN ERIC', 'https://www.misprofesores.com/profesores/Eric-Santiago-Valentin_166233', 8.9, 81, 2.8),
    ('SANTILLAN LUNA RAUL', 'SANTILLAN LUNA RAUL', 'https://www.misprofesores.com/profesores/Raul-Santillan-Luna_56290', 7.6, 78, 2.9),
    ('SERRANO ROMERO CLAUDIA WENDY', 'SERRANO ROMERO CLAUDIA WENDY', 'https://misprofesores.com/profesores/Claudia-Wendy-Serrano-Romero_189554', 6.7, 67, 2.7),
    ('SILVA GARCIA VICTOR MANUEL', 'SILVA GARCIA VICTOR MANUEL', 'https://www.misprofesores.com/profesores/Victor-Manuel-Silva-Garcia_50624', 8.5, 89, 1.7),
    ('SILVA MARTINEZ JORGE JAVIER', 'SILVA MARTINEZ JORGE JAVIER', 'https://www.misprofesores.com/profesores/Jorge-Javier-Silva-Martinez_32563', 9.5, 94, 1.3),
    ('SILVA SANCHEZ CARLOS', 'SILVA SANCHEZ CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Silva_28421', 6.8, 44, 4.9),
    ('SOLORZA GUZMAN MISAEL', 'SOLORZA GUZMAN MISAEL', 'https://www.misprofesores.com/profesores/Misael-Solorza-Guzman_32991', 4, 11, 5.7),
    ('SOSA ADAN FANNY', 'SOSA ADAN FANNY', 'https://misprofesores.com/profesores/Fanny-Adan-Sosa_135983', 8.8, 88, 1.6),
    ('SOTO RAMOS MANUEL ALEJANDRO', 'SOTO RAMOS MANUEL ALEJANDRO', 'https://www.misprofesores.com/profesores/MANUEL-ALEJANDRO-SOTO-RAMOS_28304', 7.3, 78, 2.8),
    ('TECLA PARRA ROBERTO', 'TECLA PARRA ROBERTO', 'https://www.misprofesores.com/profesores/Roberto-Tecla-Parra_32018', 7.2, 79, 1.5),
    ('TELLEZ BARRERA JUAN CARLOS', 'TELLEZ BARRERA JUAN CARLOS', 'https://www.misprofesores.com/profesores/Juan-Carlos-Tellez-Barrera_113020', 8.6, 82, 2.1),
    ('TELLEZ REYES MA. DEL SOCORRO', 'TELLEZ REYES MA. DEL SOCORRO', 'https://www.misprofesores.com/profesores/Maria-del-Socorro-Tellez-Reyes_108013', 9.6, 100, 0.2),
    ('TENORIO MARRON MARCO ANTONIO', 'TENORIO MARRON MARCO ANTONIO', 'https://www.misprofesores.com/profesores/Marco-Antonio-Marron-Tenorio_154635', 9.3, 100, 1.1),
    ('TESTA NAVA ALEXIS', 'TESTA NAVA ALEXIS', 'https://www.misprofesores.com/profesores/Alexis-Testa-Navas_113459', 5.7, 45, 5.1),
    ('TIRADO LULE JUDITH MARGARITA', 'TIRADO LULE JUDITH MARGARITA', 'https://www.misprofesores.com/profesores/Judith-Margarita-Tirado-Lule_26714', 8.5, 81, 4.8),
    ('TORRES GONZALEZ ENRIQUE', 'TORRES GONZALEZ ENRIQUE', 'https://www.misprofesores.com/profesores/ENRIQUE-TORRES-GONZALEZ_36707', 7.1, 64, 0.9),
    ('VAZQUEZ ARREGUIN ROBERTO', 'VAZQUEZ ARREGUIN ROBERTO', 'https://www.misprofesores.com/profesores/Roberto-Vazquez-Arreguin_36420', 6.9, 68, 2.1),
    ('VAZQUEZ ORTIZ MIJAIL', 'VAZQUEZ ORTIZ MIJAIL', 'https://www.misprofesores.com/profesores/Mijail-Vazquez-Ortiz_80630', 7.6, 75, 3.8),
    ('VELEZ SALDAÑA ULISES', 'VELEZ SALDANA ULISES', 'https://www.misprofesores.com/profesores/Ulises-Velez-Saldana_31636', 6.1, 47, 5.7),
    ('VILLEGAS NAVARRETE SONIA', 'VILLEGAS NAVARRETE SONIA', 'https://www.misprofesores.com/profesores/Sonia-Villegas-Navarrete_54380', 8.4, 86, 2),
    ('VIVEROS VELA KARINA', 'VIVEROS VELA KARINA', 'https://www.misprofesores.com/profesores/Karina-Viveros-Vela_18612', 8.3, 86, 3.6),
    ('WINFIELD REYES ANA MARIA', 'WINFIELD REYES ANA MARIA', 'https://www.misprofesores.com/profesores/ANA-MARIA-WINFIELD-REYES_36765', 7.4, 73, 2.3),
    ('ZARATE CARDENAS ALEJANDRO', 'ZARATE CARDENAS ALEJANDRO', 'https://www.misprofesores.com/profesores/Alejandro-Zarate-Cardenas_126790', 7.4, 86, 1);



-- >>> 07-historial.sql
-- =====================================================================
--  Gestorix · 07-historial.sql · carga inicial (initdb)
-- =====================================================================
--  Generado UNA VEZ el 2026-11-08 por importador/iscweb/convertir.php
--  desde iscweb 2419470 (historial.js). No se vuelve a generar:
--  desde aquí la base manda y se corrige en pgAdmin.
--
--  Ofertas de 26/2 de ISC (no hay historial de IA ni de LCD). El 27/1 que
--  también traía historial.js (350 filas) NO se carga: el 27/1 sale del
--  HTML de SAES con importador/horarios.php.
-- =====================================================================

-- Profes que dieron clase en 26/2 y no están en las métricas ni en los links.
INSERT INTO profesor (nombre, nombre_norm) VALUES
    ('ESCALANTE NOTARIO ENRIQUE', 'ESCALANTE NOTARIO ENRIQUE'),
    ('GARCIA CORTES ROCIO', 'GARCIA CORTES ROCIO'),
    ('MOLINA PÉREZ DANIEL', 'MOLINA PEREZ DANIEL'),
    ('MORAN RUIZ ROBERTO', 'MORAN RUIZ ROBERTO'),
    ('OJEDA SILVA OSCAR ALONSO', 'OJEDA SILVA OSCAR ALONSO')
ON CONFLICT (nombre_norm) DO NOTHING;

-- Una oferta por sentencia, con sus sesiones (día 1–6, bloque 1–9).
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM1', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'RESENDIZ MUNOZ ROCIO'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM1', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'HERRERA YANEZ CRISPIN'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM1', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES VILLA CLAUDIA JISELA'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM1', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN AGUILAR FLORENCIO'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM1', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ MORENO ADRIANA DE LA P'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM2', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'PAREDES CADENA MYRIAM NOEMI'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM2', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANCHEZ HUGO'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (3, 4), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM2', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VARGAS PERLA REBECA'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM2', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'MIGUEL PILAR ZELIN'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM2', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM3', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'FRANCO MARTINEZ EDGARDO ADRIAN'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM3', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ PALACIOS MARIA SUSANA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (4, 4), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM3', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ RAMIREZ JAZMIN ADRIANA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM3', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VELEZ RICARDO'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM3', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM4', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'FRANCO MARTINEZ EDGARDO ADRIAN'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM4', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ PALACIOS MARIA SUSANA'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (2, 4), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM4', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ SANCHEZ JOSE MANUEL'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM4', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VELEZ RICARDO'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM4', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ REYES MA. DEL SOCORRO'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM5', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'RESENDIZ MUNOZ ROCIO'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM5', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VARGAS PERLA REBECA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM5', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES VILLA CLAUDIA JISELA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM5', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'LUCIO PENA PERLA CECILIA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM5', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ REYES MA. DEL SOCORRO'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM6', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'DAVALOS LOPEZ JOSE CARLOS'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM6', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VARGAS PERLA REBECA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM6', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES FUENTES NARIA ADRIANA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM6', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VELEZ RICARDO'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM6', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'ARREDONDO SANCHEZ ANA LAURA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM7', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'DAVALOS LOPEZ JOSE CARLOS'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM7', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'PACHUCA HERRERA YANIRA'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (2, 2), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM7', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES VILLA CLAUDIA JISELA'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM7', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ VILLARREAL JOSE GREGORIO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM8', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'REYES BERMEJO TLATOANI DE JESUS'), '2', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM8', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'LEAL PACHECO CHRISTIAN RENE'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM9', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GARCIA CESAR ROMAN'), '2', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CM10', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA GARCIA VICTOR MANUEL'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM1', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM1', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN AGUILAR FLORENCIO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM1', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'VIVEROS VELA KARINA'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM1', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS HERNANDEZ ENCARNACION'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM1', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'ARREDONDO SANCHEZ ANA LAURA'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM1', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO MARRUFO JUAN ANTONIO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM2', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'DE LUNA CABALLERO ROBERTO'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM2', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GONZALEZ ANGEL'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM2', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'ARCOS DIAZ ELSA LETICIA'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM2', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CORREA COYAC DAVID'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM2', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM2', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'GALINANES RODRIGUEZ MARIA GABRIELA'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM3', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'DE LUNA CABALLERO ROBERTO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM3', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ARREGUIN ROBERTO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM3', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM3', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ VASQUEZ CESAR'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 1), (3, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM3', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ ARROYO JOSE EMILIO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM3', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ CRUZ VIRGINIA'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM4', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM4', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'CANEDO SUAREZ LETICIA'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM4', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM4', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CEBALLOS SEBASTIAN RICARDO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (2, 4), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM4', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ ARROYO JOSE EMILIO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM4', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'TORRES GONZALEZ ENRIQUE'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM5', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM5', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'MIGUEL PILAR ZELIN'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM5', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'RUIZ LEDESMA ELENA FABIOLA'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM5', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CEBALLOS SEBASTIAN RICARDO'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM5', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ ACOSTA LILIAN'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM5', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'TORRES GONZALEZ ENRIQUE'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM6', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MENDOZA YAXKIN'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM6', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'REYES BERMEJO TLATOANI DE JESUS'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM6', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'VIVEROS VELA KARINA'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM6', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS HERNANDEZ ENCARNACION'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (4, 5), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM6', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ MORENO ADRIANA DE LA P'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CM6', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO MARRUFO JUAN ANTONIO'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM1', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO RICARDO FELIPE'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM1', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'DAVALOS LOPEZ JOSE CARLOS'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM1', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA MARTINEZ JORGE JAVIER'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM1', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ TOALA IVAN'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM1', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'ALCANTARA MENDEZ ALBERTO JESUS'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM1', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'CHAVARRIA BAEZ LORENA'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM1', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'GALINANES RODRIGUEZ MARIA GABRIELA'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM2', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO RICARDO FELIPE'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM2', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR GARCIA RAFAEL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM2', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'CHAVEZ LIMA EDUARDO'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM2', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'TESTA NAVA ALEXIS'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM2', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'DURAN CAMARILLO EDMUNDO RENE'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM2', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'GALEANA CHAVEZ M. EN A.P. MARIA DEL ROSARIO'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM2', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'AGUSTIN DOMINGUEZ VERONICA'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM3', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'LUNA BENOSO BENJAMIN'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM3', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR GARCIA RAFAEL'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM3', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA MARTINEZ JORGE JAVIER'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM3', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM3', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'ALCANTARA MENDEZ ALBERTO JESUS'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM3', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'GALEANA CHAVEZ M. EN A.P. MARIA DEL ROSARIO'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM3', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'MENDOZA MACIAS ELBA'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM4', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ GARCIA LUZ MARIA'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM4', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ CASTILLO MIGUEL ANGEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM4', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'CARBALLO JIMENEZ JUAN MANUEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM4', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM4', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'ALMAZAN FARFAN ROCIO'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM4', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'MELARA ABARCA REYNA ELIA'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM4', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'MENDOZA MACIAS ELBA'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM5', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM5', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ JUAREZ JOSE'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM5', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ CARRERA BENJAMIN'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM5', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM5', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'ALMAZAN FARFAN ROCIO'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM5', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'VELEZ SALDANA ULISES'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CM5', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'GALINANES RODRIGUEZ MARIA GABRIELA'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM1', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MARTINEZ GENARO'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM1', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'CHAVEZ LIMA EDUARDO'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM1', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES ESPINOSA LUIS MOCTEZUMA'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM1', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'TESTA NAVA ALEXIS'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM1', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'DURAN CAMARILLO EDMUNDO RENE'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM1', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM1', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'CORTES GALICIA JORGE'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM2', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MARTINEZ GENARO'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM2', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'CORREA COYAC DAVID'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM2', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES ESPINOSA LUIS MOCTEZUMA'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM2', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'MUJICA ASCENCIO CESAR'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM2', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ DIAZ JUAN CARLOS'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM2', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'RIVERA DE LA ROSA MONICA'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM2', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MENDEZ ANA BELEM'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM3', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM3', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'CANEDO SUAREZ LETICIA'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM3', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'ARCOS DIAZ ELSA LETICIA'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM3', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'GALICIA MEJIA RUBEN'), '2', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM3', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'CARRANZA CASTILLO OSCAR'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM3', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA CORTES ROCIO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM3', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MENDEZ ANA BELEM'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM4', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM4', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM4', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'LEAL PACHECO CHRISTIAN RENE'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM4', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'GALICIA MEJIA RUBEN'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM4', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'DURAN CAMARILLO EDMUNDO RENE'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM4', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'ESCAMILLA MIRANDA PATRICIA'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM4', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'CORTES GALICIA JORGE'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM5', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ GARCIA LUZ MARIA'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM5', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES FUENTES NARIA ADRIANA'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM5', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM5', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ DIAZ JUAN CARLOS'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CM5', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'ESCAMILLA MIRANDA PATRICIA'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM1', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIGOZA CAMPOS M. EN C. ANDRES'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM1', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'MUJICA ASCENCIO CESAR'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM1', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ MAYORGA MARGARITA ELIZABETH'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM1', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ORTEGA GONZALEZ RUBEN'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM1', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'PEREDO VALDERRAMA RUBEN'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM1', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ FLORES EDUARDO'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM1', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'ALCARAZ TORRES JUAN JESUS'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM2', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM2', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ TOALA IVAN'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM2', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ MAYORGA MARGARITA ELIZABETH'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM2', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ BARRERA JUAN CARLOS'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM2', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'ROJAS MEXICANO ISMAEL'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM2', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ FLORES EDUARDO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM2', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ QUINTANILLA GILBERTO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM3', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ JUAREZ JOSE'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM3', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO CABRERA GELACIO'), '3', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM3', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ORTEGA GONZALEZ RUBEN'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM3', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO CASTILLO IDALIA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM3', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'AGUSTIN DOMINGUEZ VERONICA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM3', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ QUINTANILLA GILBERTO'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM4', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM4', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'LERMA MAGANA CARLOS'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM4', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES CRUZ JUAN CARLOS'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM4', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ALCANTARA MENDEZ ALBERTO JESUS'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM4', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'MELARA ABARCA REYNA ELIA'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM4', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'CORTEZ DUARTE NIDIA ASUNCION'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM5', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM5', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO CABRERA GELACIO'), '3', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM5', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'PASTRANA FERNANDEZ CARLOS JESUS'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM5', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ALCANTARA MENDEZ ALBERTO JESUS'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM5', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ ORDAZ MARISOL'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM5', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'ALCARAZ TORRES JUAN JESUS'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CM6', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'MUJICA ASCENCIO CESAR'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM1', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'ROMAN GODINEZ RODRIGO FRANCISCO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM1', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR SANCHEZ FERNANDO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM1', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MARQUEZ ARREGUIN GUILLERMO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM1', 'C610', (SELECT id FROM profesor WHERE nombre_norm = 'CORTEZ DUARTE NIDIA ASUNCION'), '3', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM1', 'C616', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM1', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'ROJAS MEXICANO ISMAEL'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM1', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'MORENO CERVANTES AXEL ERNESTO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM2', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'ROMERO HERRERA RODOLFO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM2', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM2', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MARQUEZ ARREGUIN GUILLERMO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM2', 'C605', (SELECT id FROM profesor WHERE nombre_norm = 'CORDERO LOPEZ MARTHA ROSA'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM2', 'C607', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ BARRERA JUAN CARLOS'), '3', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM2', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'CORDERO LOPEZ MARTHA ROSA'), '3', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM2', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'MORENO CERVANTES AXEL ERNESTO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM3', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'ROMAN GODINEZ RODRIGO FRANCISCO'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM3', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM3', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM3', 'C604', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM3', 'C608', (SELECT id FROM profesor WHERE nombre_norm = 'ALEMAN ARCE MIGUEL ANGEL'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM3', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'ROJAS MEXICANO ISMAEL'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM3', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM4', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'REYES VERA ABDIEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM4', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES CRUZ JUAN CARLOS'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM4', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM4', 'C611', (SELECT id FROM profesor WHERE nombre_norm = 'REYES VERA ABDIEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM4', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM4', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CM6', 'C606', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ CISNEROS ALEJANDRO'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM1', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CARRETO ARELLANO CHADWICK'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM1', 'C707', (SELECT id FROM profesor WHERE nombre_norm = 'LERMA MAGANA CARLOS'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM1', 'C709', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO SANDRA'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM1', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'RIVERA DE LA ROSA MONICA'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM1', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ ROSALES RICARDO'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM2', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CORONILLA CONTRERAS UKRANIO'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM2', 'C706', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ BARRERA JUAN CARLOS'), '3', '309')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM2', 'C710', (SELECT id FROM profesor WHERE nombre_norm = 'ROSAS TRIGUEROS JORGE LUIS'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM2', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'RIVERA DE LA ROSA MONICA'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM2', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ ROSALES RICARDO'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM3', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CORONILLA CONTRERAS UKRANIO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM3', 'C704', (SELECT id FROM profesor WHERE nombre_norm = 'ENRIQUEZ ZARATE DR. JOSE ASUNCION'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM3', 'C713', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ MEZA MARIA ELENA'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM3', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM3', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'TENORIO MARRON MARCO ANTONIO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM4', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CORONILLA CONTRERAS UKRANIO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM4', 'C714', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MARTINEZ GENARO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM4', 'C715', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GONZALEZ ANGEL'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM4', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM4', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'TENORIO MARRON MARCO ANTONIO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM5', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM5', 'C705', (SELECT id FROM profesor WHERE nombre_norm = 'OCAMPO BOTELLO FABIOLA'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM5', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'VELEZ SALDANA ULISES'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM5', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'ALCARAZ TORRES JUAN JESUS'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CM6', 'C708', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN FLORES JESSIE PAULINA'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM1', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '4', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM1', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO MUNOZ MIGUEL ANGEL'), '4', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM1', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '4', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM2', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ ALBARRAN GISELA'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM2', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO MUNOZ MIGUEL ANGEL'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM2', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM3', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'OLALDE MOGOLLAN NORMA'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM3', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'SOSA ADAN FANNY'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM3', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM4', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'SALDIVAR ALMOREJO MARIA MAGDALENA'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM4', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'SOSA ADAN FANNY'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CM4', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'LOYOLA ESPINOSA ARACELI'), '2', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV1', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV1', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'BUITRON DAMASO ISRAEL'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (2, 8), (3, 8), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV1', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'LEVARIO MEDINA SERGIO'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV1', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'ORTUNO ARAUJO JESUS'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV1', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'WINFIELD REYES ANA MARIA'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV2', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ ROMERO TONAHTIU ARTURO'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV2', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'LUCIO PENA PERLA CECILIA'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (2, 5), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV2', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SOLORZA GUZMAN MISAEL'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV2', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'ORTUNO ARAUJO JESUS'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV2', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'LAZCANO XOXOTLA LAURA'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV3', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES RODRIGUEZ URSULA SAMANTHA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV3', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ MEJIA DARWIN'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV3', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'JURADO JIMENEZ ROBERTO'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV3', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'ORTUNO ARAUJO JESUS'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV3', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'LAZCANO XOXOTLA LAURA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV4', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ CARLIN EFREN'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV4', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'NAVA LARA JOEL'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV4', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'JURADO JIMENEZ ROBERTO'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV4', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ HUERTA CLAUDIA CELIA'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV4', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ TRESS MARIANA'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV5', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'SANTILLAN LUNA RAUL'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV5', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'BUITRON DAMASO ISRAEL'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 9), (3, 9), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV5', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'LEVARIO MEDINA SERGIO'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV5', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ HUERTA CLAUDIA CELIA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV5', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV6', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'LEVARIO MEDINA SERGIO'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (3, 5), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV6', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ CASTILLO JESUS ROBERTO'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '1CV6', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MERAZ YESICA SONIA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV1', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'CARMONA GARCIA ENRIQUE ALFONSO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV1', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MERAZ YESICA SONIA'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV1', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ LEON CARLOS'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV1', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'ESQUIVEL CENTENO JOSE ARMANDO'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (2, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV1', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CABRERA CHAVEZ GLORIA LOURDES'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV2', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ GARCIA DANIEL'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV2', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'TIRADO LULE JUDITH MARGARITA'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV2', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ LEON CARLOS'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV2', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'DOMINGUEZ HERNANDEZ SAMUEL'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (2, 5), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV2', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'WINFIELD REYES ANA MARIA'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV2', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CABRERA CHAVEZ GLORIA LOURDES'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV3', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ GARCIA DANIEL'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV3', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV3', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV3', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CEBALLOS SEBASTIAN RICARDO'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (4, 5), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV3', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'OLALDE MOGOLLAN NORMA'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV3', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'VILLEGAS NAVARRETE SONIA'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV4', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'MOSCOSO MALAGON YOSAFAT'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV4', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'LEAL PACHECO CHRISTIAN RENE'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV4', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV4', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV4', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SILVA OSCAR ALONSO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV4', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ PERALES JOSE CRUZ'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV5', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'CARMONA GARCIA ENRIQUE ALFONSO'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV5', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ VILLARREAL JOSE GREGORIO'), '1', '114')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV5', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV5', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'ESQUIVEL CENTENO JOSE ARMANDO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8), (5, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV5', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'OLALDE MOGOLLAN NORMA'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV5', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ PERALES JOSE CRUZ'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '2CV6', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'NAVA LARA JOEL'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV1', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV1', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SALAZAR RAMIREZ MANUEL'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV1', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ LEYVA LUIS OCTAVIO'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV1', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GUERRERO JOSE ALFREDO'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV1', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV2', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MENDEZ ANA BELEM'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV2', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA SALES JUAN VICENTE'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV2', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SALAZAR RAMIREZ MANUEL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV2', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'SANTILLAN LUNA RAUL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV2', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV2', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV3', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV3', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'CORTES DAVALOS ANDRES'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV3', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV3', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'BARRON VERA JOSUE EMANUEL'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV3', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'SANTILLAN LUNA RAUL'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV3', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS CALLEJAS MARIA DE LOURDES'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV3', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV4', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA FLORIANO ANDRES'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV4', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV4', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'BARRON VERA JOSUE EMANUEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV4', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ORTIZ MIJAIL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV4', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV4', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES DELGADO RAQUEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV5', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '3CV5', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES DELGADO RAQUEL'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV1', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'MOSCOSO MALAGON YOSAFAT'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV1', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'MONTIEL SANCHEZ ANGEL SALVADOR'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV1', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'LEON HERNANDEZ MIGUEL ABEL'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV1', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'FERNANDEZ VAZQUEZ ALFONSO'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV1', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ORTIZ MIJAIL'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV1', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ BENITEZ JOSE ALFREDO'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV2', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MENDOZA YAXKIN'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV2', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'PACHUCA HERRERA YANIRA'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV2', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ RUIZ RENE BALTAZAR'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV2', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ AGUILAR JOSE LUIS'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV2', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GUITRON SANDRA LUZ'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV2', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ BENITEZ JOSE ALFREDO'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV3', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'CAMACHO VAZQUEZ VANESSA ALEJANDRA'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV3', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'TIRADO LULE JUDITH MARGARITA'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV3', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'LEAL PACHECO CHRISTIAN RENE'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV3', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'LINARES VALLEJO ERICK EUGENIO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV3', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GUERRERO JOSE ALFREDO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV3', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'SOTO RAMOS MANUEL ALEJANDRO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV3', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ DE LOS SANTOS MONDRAGON TANIBET'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV4', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MENDOZA YAXKIN'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV4', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV4', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ NUNO JESUS ALFREDO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV4', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'BARRALES LOPEZ ANA LUZ'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV4', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GUERRERO JOSE ALFREDO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV4', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ RAMIREZ JOSE ANTONIO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV4', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ BENITEZ JOSE ALFREDO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '4CV5', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'MANZANILLA GRANADOS HECTOR MANUEL'), '2', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV1', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ OLVERA LUIS ENRIQUE'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV1', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'ARZATE GORDILLO JACQUELINE'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV1', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'LERMA MAGANA CARLOS'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV1', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ AGUILAR JOSE LUIS'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV1', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV1', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA SANCHEZ CARLOS'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV1', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'ALCARAZ TORRES JUAN JESUS'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV2', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'PUEBLA LOMAS JAIME HUGO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV2', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'BARRALES LOPEZ ANA LUZ'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV2', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES DE ANDA ISMAEL'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV2', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV2', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA SANCHEZ CARLOS'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV2', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'HENESTROSA CARRASCO LETICIA'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV3', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV3', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'ARZATE GORDILLO JACQUELINE'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV3', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO MARTINEZ MIGUEL ANGEL'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV3', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ BARRERA JUAN CARLOS'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV3', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS CALLEJAS MARIA DE LOURDES'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV3', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'CALDERON SAMBARINO MARIA JULIA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV3', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'HENESTROSA CARRASCO LETICIA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV4', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV4', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ TOALA IVAN'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV4', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'LINARES VALLEJO ERICK EUGENIO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV4', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES DE ANDA ISMAEL'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV4', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV4', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ ORDAZ MARISOL'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '5CV4', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'PUEBLA LOMAS JAIME HUGO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV1', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'CAMACHO VAZQUEZ VANESSA ALEJANDRA'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV1', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV1', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MEDINA MEJIA VIRGINIA'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV1', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ RAMIREZ MARKO ALFONSO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV1', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ DE LOS SANTOS MONDRAGON TANIBET'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV2', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ CASTILLO MARCO ANTONIO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV2', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'LINARES VALLEJO ERICK EUGENIO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV2', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MEDINA MEJIA VIRGINIA'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV2', 'C613', (SELECT id FROM profesor WHERE nombre_norm = 'PALMA OROZCO ROSAURA'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV2', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ RAMIREZ MARKO ALFONSO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV2', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ DE LOS SANTOS MONDRAGON TANIBET'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV3', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'ESCALANTE NOTARIO ENRIQUE'), '3', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (3, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV3', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO MARTINEZ MIGUEL ANGEL'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV3', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV3', 'C609', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV3', 'C610', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO SANDRA'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV3', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS CALLEJAS MARIA DE LOURDES'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (2, 9), (3, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV3', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV4', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA FLORIANO ANDRES'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV4', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ RUIZ RENE BALTAZAR'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV4', 'C612', (SELECT id FROM profesor WHERE nombre_norm = 'MOLINA PEREZ DANIEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV4', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '6CV5', 'C611', (SELECT id FROM profesor WHERE nombre_norm = 'ROSAS CARRILLO ARY SHARED'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV1', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV1', 'C709', (SELECT id FROM profesor WHERE nombre_norm = 'CORTEZ DUARTE NIDIA ASUNCION'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV1', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ RAMIREZ JOSE ANTONIO'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV1', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'SOTO RAMOS MANUEL ALEJANDRO'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV2', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV2', 'C712', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ CARLIN EFREN'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV2', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GUITRON SANDRA LUZ'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV2', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'GASPAR MEDINA FABIAN'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV3', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV3', 'C711', (SELECT id FROM profesor WHERE nombre_norm = 'NUNEZ PRADO CESAR JESUS'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV3', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ RAMIREZ JOSE ANTONIO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV3', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'GASPAR MEDINA FABIAN'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV4', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV4', 'C703', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV4', 'C708', (SELECT id FROM profesor WHERE nombre_norm = 'PALACIOS SOLANO ROCIO'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV4', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV4', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'SOTO RAMOS MANUEL ALEJANDRO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV5', 'C705', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV5', 'C715', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '7CV7', 'C716', (SELECT id FROM profesor WHERE nombre_norm = 'MOLINA PEREZ DANIEL'), '3', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV1', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'LOYOLA ESPINOSA ARACELI'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV1', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'SOSA ADAN FANNY'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV1', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'MORAN RUIZ ROBERTO'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV2', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'SALDIVAR ALMOREJO MARIA MAGDALENA'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV2', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'VILLEGAS NAVARRETE SONIA'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV2', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV3', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'OLALDE MOGOLLAN NORMA'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV3', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('26/2', '8CV3', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7)) AS s(dia, bloque);


-- >>> 08-ofertas-extra.sql
-- =====================================================================
--  Gestorix · 08-ofertas-extra.sql · carga inicial (initdb)
-- =====================================================================
--  Ofertas de 27/1 que NO vienen en el HTML de SAES, pero que iscweb
--  conservaba a mano (lista $EXTRA de build-data.ps1, commit 2419470) y que
--  el usuario confirmó el 2026-11-08. Eran 5 y quedan 3: las dos de Trabajo
--  terminal I se quitaron el 2026-11-25, porque TT no es una clase. Con las
--  tres, 27/1 cuadra en 663 ofertas; sin ellas, el HTML de SAES da 660.
--
--  Corre antes que importador/horarios.php, así que primero se aseguran
--  los profes (si el importador los vuelve a ver, ya existen y no duplica).
-- =====================================================================

INSERT INTO profesor (nombre, nombre_norm) VALUES
    ('CRUZ LAZARO ING. APOLINAR FRANCISCO', 'CRUZ LAZARO ING. APOLINAR FRANCISCO'),
    ('AGUILAR SANCHEZ FERNANDO',            'AGUILAR SANCHEZ FERNANDO'),
    ('SANCHEZ MORENO ADRIANA DE LA P',      'SANCHEZ MORENO ADRIANA DE LA P'),
    ('RIVERA DE LA ROSA MONICA',            'RIVERA DE LA ROSA MONICA'),
    ('SOSA ADAN FANNY',                     'SOSA ADAN FANNY')
ON CONFLICT (nombre_norm) DO NOTHING;

-- 2CV1 · Ingeniería, ética y sociedad · mar, mié y vie 18:30–20:00
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV1', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ LAZARO ING. APOLINAR FRANCISCO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);

-- 6CM5 · Sistemas en chip · lun 10:30, mar 08:30, jue 10:30 (salón por definir)
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM5', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR SANCHEZ FERNANDO'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);

-- 7CM1 y 7CM2 · Trabajo terminal I: YA NO SE CARGAN (usuario, 2026-11-25).
-- TT I no es una clase sino un proyecto, así que no tiene oferta ni grupo ni
-- maestro que elegir: `materia.sin_clase` lo marca y el alumno solo dice que lo
-- está llevando (migraciones/2026-11-25-proyectos-sin-clase.sql). Las dos
-- profesoras sí se quedan arriba: son reales y pueden tener comentarios.

-- 8CM3 · Gestión empresarial · lun 10:30, mar 08:30, jue 10:30
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM3', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'SOSA ADAN FANNY'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);


-- >>> 09-cupos-26-2.sql
-- =====================================================================
--  Gestorix · 09-cupos-26-2.sql · carga inicial (initdb)
-- =====================================================================
--  Generado UNA VEZ el 2026-11-08 por importador/iscweb/convertir.php
--  desde iscweb 2419470 (cupos_2026_2.csv). No se vuelve a generar:
--  desde aquí la base manda y se corrige en pgAdmin.
--
--  Cupos de 26/2 (solo ISC). La ficha del maestro los usa para mostrar
--  cuántos inscritos tuvo cada grupo el periodo pasado.
-- =====================================================================

INSERT INTO cupo (periodo, grupo, materia, cupo, inscritos) VALUES
    ('26/2', '7CX1', 'C701', 255, 0),
    ('26/2', '8CX1', 'C801', 255, 0),
    ('26/2', '7CX2', 'C701', 100, 0),
    ('26/2', '8CX2', 'C804', 255, 177),
    ('26/2', '8CX2', 'C801', 50, 0),
    ('26/2', '4CM5', 'C404', 36, 0),
    ('26/2', '4CM5', 'C407', 36, 0),
    ('26/2', '4CV1', 'C403', 36, 2),
    ('26/2', '8CM5', 'C803', 36, 2),
    ('26/2', '8CM5', 'C805', 36, 2),
    ('26/2', '4CM2', 'C401', 36, 4),
    ('26/2', '3CV3', 'C301', 36, 5),
    ('26/2', '4CV5', 'C402', 36, 7),
    ('26/2', '6CX1', 'C612', 30, 1),
    ('26/2', '7CV3', 'C711', 36, 7),
    ('26/2', '1CM8', 'C102', 36, 8),
    ('26/2', '5CM3', 'C504', 36, 8),
    ('26/2', '6CX1', 'C611', 30, 2),
    ('26/2', '2CV3', 'C204', 36, 9),
    ('26/2', '6CM2', 'C618', 36, 9),
    ('26/2', '7CM5', 'C717', 36, 9),
    ('26/2', '2CV2', 'C203', 36, 10),
    ('26/2', '6CX1', 'C604', 30, 4),
    ('26/2', '6CX1', 'C617', 30, 4),
    ('26/2', '3CV1', 'C304', 36, 11),
    ('26/2', '3CV2', 'C303', 36, 11),
    ('26/2', '5CM3', 'C507', 36, 11),
    ('26/2', '5CV1', 'C501', 36, 11),
    ('26/2', '5CV2', 'C506', 36, 11),
    ('26/2', '7CM6', 'C708', 36, 11),
    ('26/2', '4CM1', 'C401', 36, 13),
    ('26/2', '4CM2', 'C406', 36, 14),
    ('26/2', '4CV4', 'C403', 36, 14),
    ('26/2', '6CV4', 'C619', 36, 14),
    ('26/2', '6CX1', 'C609', 30, 8),
    ('26/2', '4CM3', 'C403', 36, 15),
    ('26/2', '4CV3', 'C405', 36, 15),
    ('26/2', '3CM2', 'C303', 36, 16),
    ('26/2', '7CM3', 'C702', 36, 16),
    ('26/2', '1CV2', 'C103', 36, 17),
    ('26/2', '2CV3', 'C201', 36, 17),
    ('26/2', '3CM1', 'C306', 36, 17),
    ('26/2', '3CV5', 'C307', 36, 17),
    ('26/2', '7CX1', 'C703', 20, 1),
    ('26/2', '7CX1', 'C707', 20, 1),
    ('26/2', '7CX1', 'C709', 20, 1),
    ('26/2', '7CX1', 'C711', 20, 1),
    ('26/2', '8CM3', 'C805', 36, 17),
    ('26/2', '1CV5', 'C102', 36, 18),
    ('26/2', '2CV1', 'C203', 36, 18),
    ('26/2', '2CV5', 'C202', 36, 18),
    ('26/2', '3CM5', 'C303', 36, 18),
    ('26/2', '4CV2', 'C407', 36, 18),
    ('26/2', '7CM2', 'C706', 36, 18),
    ('26/2', '7CM2', 'C718', 30, 12),
    ('26/2', '7CX1', 'C708', 20, 2),
    ('26/2', '7CX1', 'C713', 20, 2),
    ('26/2', '8CV3', 'C801', 36, 18),
    ('26/2', '3CV2', 'C305', 36, 19),
    ('26/2', '3CV4', 'C304', 36, 19),
    ('26/2', '3CV4', 'C305', 36, 19),
    ('26/2', '6CM2', 'C601', 36, 19),
    ('26/2', '2CV2', 'C205', 36, 20),
    ('26/2', '2CV3', 'C206', 36, 20),
    ('26/2', '3CM5', 'C306', 36, 20),
    ('26/2', '7CM3', 'C713', 30, 14),
    ('26/2', '7CV5', 'C705', 36, 20),
    ('26/2', '7CX1', 'C710', 20, 4),
    ('26/2', '8CM5', 'C801', 36, 20),
    ('26/2', '1CV1', 'C102', 36, 21),
    ('26/2', '4CM5', 'C405', 36, 21),
    ('26/2', '5CV1', 'C506', 36, 21),
    ('26/2', '6CM4', 'C611', 36, 21),
    ('26/2', '7CM4', 'C714', 36, 21),
    ('26/2', '7CM4', 'C715', 35, 20),
    ('26/2', '8CV4', 'C801', 34, 19),
    ('26/2', '1CM10', 'C103', 36, 22),
    ('26/2', '4CM1', 'C402', 36, 22),
    ('26/2', '4CM2', 'C405', 36, 22),
    ('26/2', '5CM1', 'C504', 30, 16),
    ('26/2', '7CM3', 'C717', 36, 22),
    ('26/2', '7CM4', 'C717', 36, 22),
    ('26/2', '7CX1', 'C716', 20, 6),
    ('26/2', '1CX1', 'C103', 30, 17),
    ('26/2', '4CV3', 'C402', 36, 23),
    ('26/2', '5CM5', 'C501', 36, 23),
    ('26/2', '6CV3', 'C619', 36, 23),
    ('26/2', '8CM2', 'C805', 36, 23),
    ('26/2', '2CM6', 'C204', 36, 24),
    ('26/2', '3CM3', 'C302', 36, 24),
    ('26/2', '3CV4', 'C306', 36, 24),
    ('26/2', '4CV4', 'C405', 36, 25),
    ('26/2', '5CV3', 'C506', 36, 25),
    ('26/2', '5CV4', 'C501', 36, 25),
    ('26/2', '8CM3', 'C801', 36, 25),
    ('26/2', '1CV3', 'C103', 36, 26),
    ('26/2', '2CX1', 'C201', 20, 10),
    ('26/2', '3CV3', 'C305', 36, 26),
    ('26/2', '7CM5', 'C705', 35, 25),
    ('26/2', '7CV4', 'C701', 36, 26),
    ('26/2', '8CM3', 'C802', 36, 26),
    ('26/2', '3CV1', 'C303', 36, 27),
    ('26/2', '3CV3', 'C306', 36, 27),
    ('26/2', '7CM2', 'C702', 36, 27),
    ('26/2', '7CV2', 'C701', 36, 27),
    ('26/2', '8CM4', 'C802', 33, 24),
    ('26/2', '1CV1', 'C103', 36, 28),
    ('26/2', '2CM1', 'C204', 36, 28),
    ('26/2', '3CV1', 'C305', 36, 28),
    ('26/2', '4CV2', 'C401', 36, 28),
    ('26/2', '4CV3', 'C403', 36, 28),
    ('26/2', '4CV4', 'C404', 36, 28),
    ('26/2', '5CV2', 'C503', 35, 27),
    ('26/2', '6CV1', 'C619', 34, 26),
    ('26/2', '7CM1', 'C709', 36, 28),
    ('26/2', '8CM2', 'C803', 33, 25),
    ('26/2', '1CV4', 'C103', 36, 29),
    ('26/2', '2CM2', 'C201', 36, 29),
    ('26/2', '2CV2', 'C206', 36, 29),
    ('26/2', '3CM4', 'C303', 36, 29),
    ('26/2', '3CV4', 'C307', 36, 29),
    ('26/2', '4CM3', 'C402', 36, 29),
    ('26/2', '5CV2', 'C502', 34, 27),
    ('26/2', '7CM1', 'C707', 36, 29),
    ('26/2', '2CV1', 'C204', 36, 30),
    ('26/2', '2CV2', 'C201', 36, 30),
    ('26/2', '3CM3', 'C301', 36, 30),
    ('26/2', '3CM5', 'C307', 36, 30),
    ('26/2', '5CM2', 'C507', 36, 30),
    ('26/2', '1CM7', 'C101', 36, 31),
    ('26/2', '1CV3', 'C105', 36, 31),
    ('26/2', '2CM3', 'C201', 36, 31),
    ('26/2', '3CV2', 'C307', 36, 31),
    ('26/2', '4CM1', 'C404', 36, 31),
    ('26/2', '4CV2', 'C402', 36, 31),
    ('26/2', '5CM5', 'C503', 36, 31),
    ('26/2', '6CM2', 'C603', 36, 31),
    ('26/2', '7CM2', 'C701', 36, 31),
    ('26/2', '8CV2', 'C801', 36, 31),
    ('26/2', '1CM6', 'C105', 36, 32),
    ('26/2', '2CV4', 'C203', 36, 32),
    ('26/2', '3CM2', 'C302', 36, 32),
    ('26/2', '3CV1', 'C301', 36, 32),
    ('26/2', '4CM4', 'C401', 36, 32),
    ('26/2', '4CV3', 'C407', 36, 32),
    ('26/2', '5CV2', 'C504', 36, 32),
    ('26/2', '6CV2', 'C619', 36, 32),
    ('26/2', '7CM3', 'C701', 36, 32),
    ('26/2', '8CV2', 'C803', 36, 32),
    ('26/2', '1CM2', 'C103', 36, 33),
    ('26/2', '1CM7', 'C103', 36, 33),
    ('26/2', '1CV2', 'C105', 36, 33),
    ('26/2', '1CV3', 'C101', 36, 33),
    ('26/2', '1CV4', 'C104', 36, 33),
    ('26/2', '2CM3', 'C204', 36, 33),
    ('26/2', '2CM5', 'C204', 36, 33),
    ('26/2', '5CM1', 'C503', 36, 33),
    ('26/2', '5CV3', 'C503', 36, 33),
    ('26/2', '6CM4', 'C618', 36, 33),
    ('26/2', '7CM3', 'C704', 36, 33),
    ('26/2', '7CM4', 'C702', 36, 33),
    ('26/2', '8CM3', 'C803', 36, 33),
    ('26/2', '8CM4', 'C801', 36, 33),
    ('26/2', '8CV1', 'C805', 36, 33),
    ('26/2', '8CV2', 'C805', 36, 33),
    ('26/2', '1CM1', 'C101', 36, 34),
    ('26/2', '1CM1', 'C105', 36, 34),
    ('26/2', '1CM2', 'C105', 36, 34),
    ('26/2', '1CM3', 'C101', 36, 34),
    ('26/2', '1CM3', 'C103', 36, 34),
    ('26/2', '1CM3', 'C105', 36, 34),
    ('26/2', '1CM4', 'C105', 36, 34),
    ('26/2', '1CM5', 'C103', 36, 34),
    ('26/2', '1CM5', 'C105', 36, 34),
    ('26/2', '1CM6', 'C103', 36, 34),
    ('26/2', '1CM6', 'C104', 36, 34),
    ('26/2', '1CV5', 'C101', 36, 34),
    ('26/2', '1CV5', 'C103', 36, 34),
    ('26/2', '1CV5', 'C104', 36, 34),
    ('26/2', '1CV6', 'C102', 36, 34),
    ('26/2', '2CV2', 'C204', 36, 34),
    ('26/2', '3CM3', 'C307', 36, 34),
    ('26/2', '3CM4', 'C301', 36, 34),
    ('26/2', '3CV2', 'C301', 36, 34),
    ('26/2', '3CV4', 'C303', 36, 34),
    ('26/2', '4CM3', 'C404', 36, 34),
    ('26/2', '4CM5', 'C406', 36, 34),
    ('26/2', '4CV1', 'C404', 36, 34),
    ('26/2', '5CM1', 'C505', 36, 34),
    ('26/2', '5CV2', 'C505', 36, 34),
    ('26/2', '6CM1', 'C601', 35, 33),
    ('26/2', '6CM1', 'C603', 36, 34),
    ('26/2', '7CM1', 'C717', 36, 34),
    ('26/2', '7CM1', 'C718', 36, 34),
    ('26/2', '7CV3', 'C717', 36, 34),
    ('26/2', '7CV3', 'C718', 36, 34),
    ('26/2', '7CV4', 'C702', 36, 34),
    ('26/2', '7CV4', 'C703', 36, 34),
    ('26/2', '8CM2', 'C801', 36, 34),
    ('26/2', '8CM4', 'C803', 34, 32),
    ('26/2', '8CV1', 'C801', 36, 34),
    ('26/2', '8CV2', 'C802', 34, 32),
    ('26/2', '1CM1', 'C103', 36, 35),
    ('26/2', '1CM2', 'C101', 36, 35),
    ('26/2', '1CM3', 'C104', 36, 35),
    ('26/2', '1CM5', 'C104', 36, 35),
    ('26/2', '1CM6', 'C101', 36, 35),
    ('26/2', '1CM6', 'C102', 36, 35),
    ('26/2', '1CM7', 'C102', 36, 35),
    ('26/2', '1CM7', 'C104', 36, 35),
    ('26/2', '1CV1', 'C101', 36, 35),
    ('26/2', '1CV3', 'C102', 36, 35),
    ('26/2', '1CV4', 'C102', 36, 35),
    ('26/2', '1CV4', 'C105', 36, 35),
    ('26/2', '1CV6', 'C103', 36, 35),
    ('26/2', '2CM2', 'C203', 36, 35),
    ('26/2', '2CM2', 'C204', 36, 35),
    ('26/2', '2CM3', 'C205', 36, 35),
    ('26/2', '2CM4', 'C202', 36, 35),
    ('26/2', '2CM5', 'C203', 36, 35),
    ('26/2', '2CM5', 'C205', 36, 35),
    ('26/2', '2CM6', 'C205', 36, 35),
    ('26/2', '2CM6', 'C206', 34, 33),
    ('26/2', '2CV1', 'C206', 36, 35),
    ('26/2', '2CV2', 'C202', 37, 36),
    ('26/2', '2CV3', 'C202', 36, 35),
    ('26/2', '2CV3', 'C205', 36, 35),
    ('26/2', '2CV4', 'C206', 36, 35),
    ('26/2', '3CM1', 'C301', 36, 35),
    ('26/2', '3CM2', 'C301', 34, 33),
    ('26/2', '3CM2', 'C304', 36, 35),
    ('26/2', '3CV2', 'C302', 36, 35),
    ('26/2', '3CV3', 'C304', 36, 35),
    ('26/2', '3CV4', 'C301', 36, 35),
    ('26/2', '4CM1', 'C403', 36, 35),
    ('26/2', '4CM3', 'C405', 36, 35),
    ('26/2', '4CM3', 'C407', 36, 35),
    ('26/2', '4CM4', 'C406', 36, 35),
    ('26/2', '4CM5', 'C402', 36, 35),
    ('26/2', '4CV1', 'C401', 36, 35),
    ('26/2', '4CV1', 'C407', 36, 35),
    ('26/2', '4CV2', 'C406', 36, 35),
    ('26/2', '4CV4', 'C401', 36, 35),
    ('26/2', '5CM1', 'C502', 34, 33),
    ('26/2', '5CM2', 'C503', 36, 35),
    ('26/2', '5CM2', 'C504', 36, 35),
    ('26/2', '5CM6', 'C502', 36, 35),
    ('26/2', '5CV3', 'C501', 33, 32),
    ('26/2', '5CV4', 'C504', 36, 35),
    ('26/2', '6CM1', 'C618', 36, 35),
    ('26/2', '6CM2', 'C602', 36, 35),
    ('26/2', '6CM3', 'C608', 36, 35),
    ('26/2', '6CM4', 'C602', 36, 35),
    ('26/2', '6CM4', 'C619', 34, 33),
    ('26/2', '6CM6', 'C612', 1, 0),
    ('26/2', '6CV1', 'C618', 36, 35),
    ('26/2', '6CV2', 'C618', 36, 35),
    ('26/2', '6CV3', 'C603', 35, 34),
    ('26/2', '6CV3', 'C610', 36, 35),
    ('26/2', '6CV3', 'C618', 34, 33),
    ('26/2', '6CV4', 'C602', 34, 33),
    ('26/2', '7CM1', 'C701', 36, 35),
    ('26/2', '7CM3', 'C718', 36, 35),
    ('26/2', '7CM4', 'C701', 36, 35),
    ('26/2', '7CV1', 'C702', 36, 35),
    ('26/2', '7CV1', 'C717', 36, 35),
    ('26/2', '7CV1', 'C718', 35, 34),
    ('26/2', '7CV3', 'C702', 36, 35),
    ('26/2', '7CV4', 'C718', 36, 35),
    ('26/2', '7CV6', 'C711', 1, 0),
    ('26/2', '8CM1', 'C802', 35, 34),
    ('26/2', '8CM1', 'C805', 36, 35),
    ('26/2', '8CM2', 'C802', 36, 35),
    ('26/2', '8CM4', 'C805', 36, 35),
    ('26/2', '8CV1', 'C803', 34, 33),
    ('26/2', '1CM2', 'C102', 36, 36),
    ('26/2', '1CM2', 'C104', 36, 36),
    ('26/2', '1CM3', 'C102', 36, 36),
    ('26/2', '1CM4', 'C101', 36, 36),
    ('26/2', '1CM4', 'C102', 36, 36),
    ('26/2', '1CM4', 'C103', 36, 36),
    ('26/2', '1CM5', 'C101', 36, 36),
    ('26/2', '1CM5', 'C102', 36, 36),
    ('26/2', '1CM8', 'C103', 36, 36),
    ('26/2', '1CV1', 'C104', 36, 36),
    ('26/2', '1CV1', 'C105', 36, 36),
    ('26/2', '1CV2', 'C101', 36, 36),
    ('26/2', '1CV2', 'C102', 36, 36),
    ('26/2', '1CV2', 'C104', 36, 36),
    ('26/2', '1CV3', 'C104', 36, 36),
    ('26/2', '1CV5', 'C105', 36, 36),
    ('26/2', '1CV6', 'C104', 36, 36),
    ('26/2', '2CM1', 'C203', 36, 36),
    ('26/2', '2CM1', 'C205', 36, 36),
    ('26/2', '2CM1', 'C206', 36, 36),
    ('26/2', '2CM2', 'C202', 36, 36),
    ('26/2', '2CM2', 'C206', 36, 36),
    ('26/2', '2CM3', 'C206', 36, 36),
    ('26/2', '2CM4', 'C205', 36, 36),
    ('26/2', '2CM5', 'C201', 36, 36),
    ('26/2', '2CM5', 'C206', 36, 36),
    ('26/2', '2CM6', 'C202', 36, 36),
    ('26/2', '2CV1', 'C201', 36, 36),
    ('26/2', '2CV1', 'C202', 36, 36),
    ('26/2', '2CV3', 'C203', 36, 36),
    ('26/2', '2CV4', 'C204', 36, 36),
    ('26/2', '2CV4', 'C205', 36, 36),
    ('26/2', '2CV5', 'C201', 36, 36),
    ('26/2', '2CV5', 'C203', 36, 36),
    ('26/2', '2CV5', 'C204', 36, 36),
    ('26/2', '2CV5', 'C205', 36, 36),
    ('26/2', '2CV5', 'C206', 36, 36),
    ('26/2', '2CV6', 'C202', 36, 36),
    ('26/2', '3CM1', 'C302', 36, 36),
    ('26/2', '3CM1', 'C305', 36, 36),
    ('26/2', '3CM2', 'C305', 36, 36),
    ('26/2', '3CM2', 'C307', 36, 36),
    ('26/2', '3CM3', 'C303', 36, 36),
    ('26/2', '3CM4', 'C304', 36, 36),
    ('26/2', '3CM4', 'C305', 36, 36),
    ('26/2', '3CM4', 'C307', 36, 36),
    ('26/2', '3CM5', 'C302', 36, 36),
    ('26/2', '3CM5', 'C304', 36, 36),
    ('26/2', '3CM5', 'C305', 36, 36),
    ('26/2', '3CV2', 'C306', 36, 36),
    ('26/2', '3CV3', 'C302', 36, 36),
    ('26/2', '3CV3', 'C303', 36, 36),
    ('26/2', '3CV3', 'C307', 36, 36),
    ('26/2', '3CV5', 'C302', 36, 36),
    ('26/2', '4CM1', 'C405', 36, 36),
    ('26/2', '4CM1', 'C406', 36, 36),
    ('26/2', '4CM1', 'C407', 36, 36),
    ('26/2', '4CM2', 'C404', 36, 36),
    ('26/2', '4CM3', 'C406', 36, 36),
    ('26/2', '4CM4', 'C403', 36, 36),
    ('26/2', '4CM4', 'C404', 34, 34),
    ('26/2', '4CM4', 'C405', 36, 36),
    ('26/2', '4CM4', 'C407', 35, 35),
    ('26/2', '4CM5', 'C403', 36, 36),
    ('26/2', '4CV3', 'C401', 36, 36),
    ('26/2', '4CV4', 'C406', 36, 36),
    ('26/2', '5CM1', 'C501', 36, 36),
    ('26/2', '5CM1', 'C506', 36, 36),
    ('26/2', '5CM3', 'C505', 36, 36),
    ('26/2', '5CM4', 'C503', 36, 36),
    ('26/2', '5CM4', 'C504', 36, 36),
    ('26/2', '5CM4', 'C507', 36, 36),
    ('26/2', '5CV1', 'C504', 36, 36),
    ('26/2', '5CV3', 'C507', 36, 36),
    ('26/2', '5CV4', 'C505', 36, 36),
    ('26/2', '5CV4', 'C506', 36, 36),
    ('26/2', '5CV4', 'C507', 36, 36),
    ('26/2', '6CM2', 'C605', 36, 36),
    ('26/2', '6CM2', 'C619', 36, 36),
    ('26/2', '6CM3', 'C601', 36, 36),
    ('26/2', '6CM3', 'C602', 34, 34),
    ('26/2', '6CM3', 'C619', 36, 36),
    ('26/2', '6CM4', 'C601', 36, 36),
    ('26/2', '6CM6', 'C609', 1, 1),
    ('26/2', '6CV3', 'C601', 36, 36),
    ('26/2', '6CV3', 'C602', 36, 36),
    ('26/2', '6CV3', 'C609', 35, 35),
    ('26/2', '6CV6', 'C612', 1, 1),
    ('26/2', '7CM2', 'C710', 36, 36),
    ('26/2', '7CM2', 'C717', 36, 36),
    ('26/2', '7CM4', 'C718', 34, 34),
    ('26/2', '7CM5', 'C718', 34, 34),
    ('26/2', '7CV1', 'C701', 36, 36),
    ('26/2', '7CV2', 'C702', 36, 36),
    ('26/2', '7CV2', 'C712', 36, 36),
    ('26/2', '7CV2', 'C717', 36, 36),
    ('26/2', '7CV2', 'C718', 34, 34),
    ('26/2', '7CV3', 'C701', 36, 36),
    ('26/2', '7CV4', 'C708', 36, 36),
    ('26/2', '7CV5', 'C715', 36, 36),
    ('26/2', '7CV6', 'C710', 2, 2),
    ('26/2', '7CV7', 'C716', 1, 1),
    ('26/2', '8CM1', 'C803', 36, 36),
    ('26/2', '8CV1', 'C802', 36, 36),
    ('26/2', '8CV3', 'C802', 34, 34),
    ('26/2', '8CV3', 'C805', 36, 36),
    ('26/2', '1CM9', 'C103', 36, 37),
    ('26/2', '1CV4', 'C101', 36, 37),
    ('26/2', '2CM1', 'C201', 36, 37),
    ('26/2', '2CM1', 'C202', 36, 37),
    ('26/2', '2CM4', 'C203', 36, 37),
    ('26/2', '2CM4', 'C204', 36, 37),
    ('26/2', '2CM6', 'C201', 36, 37),
    ('26/2', '2CM6', 'C203', 36, 37),
    ('26/2', '2CV4', 'C202', 36, 37),
    ('26/2', '3CM1', 'C304', 36, 37),
    ('26/2', '3CM1', 'C307', 36, 37),
    ('26/2', '3CM3', 'C304', 36, 37),
    ('26/2', '3CM4', 'C302', 36, 37),
    ('26/2', '3CM4', 'C306', 36, 37),
    ('26/2', '3CM5', 'C301', 36, 37),
    ('26/2', '3CV1', 'C306', 36, 37),
    ('26/2', '4CM2', 'C403', 36, 37),
    ('26/2', '4CM2', 'C407', 34, 35),
    ('26/2', '4CM3', 'C401', 36, 37),
    ('26/2', '4CV1', 'C402', 36, 37),
    ('26/2', '4CV1', 'C405', 36, 37),
    ('26/2', '4CV2', 'C404', 36, 37),
    ('26/2', '4CV2', 'C405', 36, 37),
    ('26/2', '4CV4', 'C407', 36, 37),
    ('26/2', '5CM1', 'C507', 36, 37),
    ('26/2', '5CM2', 'C501', 36, 37),
    ('26/2', '5CM2', 'C502', 35, 36),
    ('26/2', '5CM2', 'C505', 36, 37),
    ('26/2', '5CM2', 'C506', 36, 37),
    ('26/2', '5CM3', 'C501', 36, 37),
    ('26/2', '5CM3', 'C503', 34, 35),
    ('26/2', '5CM3', 'C506', 36, 37),
    ('26/2', '5CM5', 'C504', 36, 37),
    ('26/2', '5CM5', 'C506', 36, 37),
    ('26/2', '5CM5', 'C507', 36, 37),
    ('26/2', '5CV1', 'C505', 36, 37),
    ('26/2', '5CV2', 'C507', 36, 37),
    ('26/2', '5CV3', 'C505', 36, 37),
    ('26/2', '5CV4', 'C502', 35, 36),
    ('26/2', '6CM1', 'C610', 36, 37),
    ('26/2', '6CM1', 'C616', 36, 37),
    ('26/2', '6CM3', 'C603', 36, 37),
    ('26/2', '6CM3', 'C618', 35, 36),
    ('26/2', '6CM6', 'C606', 36, 37),
    ('26/2', '6CV2', 'C602', 36, 37),
    ('26/2', '6CV2', 'C603', 36, 37),
    ('26/2', '6CV5', 'C611', 36, 37),
    ('26/2', '1CM1', 'C102', 36, 38),
    ('26/2', '1CM1', 'C104', 36, 38),
    ('26/2', '1CM4', 'C104', 36, 38),
    ('26/2', '2CM2', 'C205', 36, 38),
    ('26/2', '2CM3', 'C202', 36, 38),
    ('26/2', '2CM3', 'C203', 36, 38),
    ('26/2', '2CM4', 'C201', 36, 38),
    ('26/2', '2CM4', 'C206', 36, 38),
    ('26/2', '2CM5', 'C202', 36, 38),
    ('26/2', '2CV4', 'C201', 36, 38),
    ('26/2', '3CM2', 'C306', 36, 38),
    ('26/2', '3CM3', 'C305', 36, 38),
    ('26/2', '3CM3', 'C306', 36, 38),
    ('26/2', '4CM2', 'C402', 36, 38),
    ('26/2', '4CM4', 'C402', 36, 38),
    ('26/2', '4CM5', 'C401', 36, 38),
    ('26/2', '4CV3', 'C404', 36, 38),
    ('26/2', '4CV3', 'C406', 36, 38),
    ('26/2', '4CV4', 'C402', 36, 38),
    ('26/2', '5CM4', 'C501', 35, 37),
    ('26/2', '5CM4', 'C502', 36, 38),
    ('26/2', '5CM4', 'C505', 36, 38),
    ('26/2', '5CM5', 'C502', 35, 37),
    ('26/2', '5CV1', 'C502', 35, 37),
    ('26/2', '5CV1', 'C503', 35, 37),
    ('26/2', '5CV1', 'C507', 36, 38),
    ('26/2', '5CV3', 'C502', 36, 38),
    ('26/2', '5CV3', 'C504', 34, 36),
    ('26/2', '6CM1', 'C602', 36, 38),
    ('26/2', '6CM2', 'C607', 36, 38),
    ('26/2', '6CM4', 'C603', 36, 38),
    ('26/2', '6CV1', 'C602', 36, 38),
    ('26/2', '6CV1', 'C603', 36, 38),
    ('26/2', '6CV2', 'C601', 35, 37),
    ('26/2', '6CV2', 'C613', 36, 38),
    ('26/2', '6CV4', 'C601', 36, 38),
    ('26/2', '6CV4', 'C612', 36, 38),
    ('26/2', '7CM1', 'C702', 34, 36),
    ('26/2', '7CM5', 'C702', 36, 38),
    ('26/2', '7CV1', 'C709', 34, 36),
    ('26/2', '7CV4', 'C717', 36, 38),
    ('26/2', '8CM1', 'C801', 36, 38),
    ('26/2', '8CV3', 'C803', 34, 36),
    ('26/2', '3CM1', 'C303', 36, 39),
    ('26/2', '5CV4', 'C503', 36, 39),
    ('26/2', '6CM1', 'C619', 36, 39),
    ('26/2', '6CM3', 'C604', 36, 39),
    ('26/2', '6CV1', 'C601', 36, 40);



-- >>> 10-equivalencias.sql
-- Equivalencias de materias entre ISC, IA y LCD (plan 2020), de SAES (2026-11-21).
-- La tabla está en 00-tablas.sql; en una base que ya existe se cargó con migraciones/2026-11-21-equivalencias.sql.

INSERT INTO equivalencia (materia, equivalente) VALUES
    ('C101', 'B101'),
    ('C102', 'B102'),
    ('C103', 'B104'),
    ('C105', 'B103'),
    ('C201', 'B201'),
    ('C202', 'B202'),
    ('C204', 'B105'),
    ('C205', 'B205'),
    ('C206', 'B106'),
    ('C301', 'B301'),
    ('C302', 'B302'),
    ('C303', 'B303'),
    ('C304', 'B203'),
    ('C306', 'B304'),
    ('C307', 'B206'),
    ('C401', 'B503'),
    ('C404', 'B305'),
    ('C502', 'B504'),
    ('C505', 'B405'),
    ('C506', 'B703'),
    ('C601', 'B401'),
    ('C618', 'B603'),
    ('C701', 'B701'),
    ('C705', 'B645'),
    ('C802', 'B306'),
    ('C803', 'B802'),
    ('C805', 'B804'),
    ('C101', 'A101'),
    ('C102', 'A102'),
    ('C103', 'A104'),
    ('C105', 'A103'),
    ('C201', 'A201'),
    ('C202', 'A202'),
    ('C205', 'A203'),
    ('C206', 'A205'),
    ('C301', 'A301'),
    ('C306', 'A303'),
    ('C307', 'A306'),
    ('C701', 'A703'),
    ('C703', 'A701'),
    ('C705', 'A503'),
    ('C710', 'A601'),
    ('C802', 'A406'),
    ('C803', 'A802'),
    ('C805', 'A801'),
    ('B101', 'A101'),
    ('B102', 'A102'),
    ('B103', 'A103'),
    ('B104', 'A104'),
    ('B106', 'A205'),
    ('B201', 'A201'),
    ('B202', 'A202'),
    ('B204', 'A204'),
    ('B205', 'A203'),
    ('B206', 'A306'),
    ('B301', 'A301'),
    ('B304', 'A303'),
    ('B306', 'A406'),
    ('B402', 'A304'),
    ('B402', 'A405'),
    ('B506', 'A601'),
    ('B604', 'A506'),
    ('B645', 'A503'),
    ('B646', 'A701'),
    ('B701', 'A703'),
    ('B703', 'A704'),
    ('B745', 'A503'),
    ('B746', 'A701'),
    ('B802', 'A802'),
    ('B804', 'A801');


-- >>> 11-ofertas-27-1.sql
-- =====================================================================
--  Gestorix · 11-ofertas-27-1.sql · carga inicial (initdb)
-- =====================================================================
--  Generado el 2026-11-26 desde la base ya cargada.
--
--  Por qué existe: las ofertas del periodo vigente 27/1 solo vivían
--  dentro de la base, cargadas por importador/horarios.php leyendo
--  data/<carrera>/horario-*.html. Si se borraba el volumen de Postgres,
--  el periodo actual se perdía. Ese HTML ya no se guarda en git (pesaba
--  1 MB y se vuelve a bajar de SAES); esta semilla lo reemplaza.
--
--  Trae los 260 profesores que dan clase en 27/1 (63 de ellos no están
--  en 06-profesores.sql: los creó el importador al leer el HTML), 664
--  ofertas con sus sesiones, y los 668 cupos del periodo. Las otras 3
--  ofertas de 27/1 las pone 08-ofertas-extra.sql, así que aquí se
--  omiten: 664 + 3 = 667.
--
--  Al profesor se le busca por nombre_norm y no por id, para no depender
--  del orden en que 06-profesores.sql haya insertado.
--
--  Un periodo nuevo NO se agrega aquí: se carga desde Admin → Horarios
--  o con importador/horarios.php. Desde ahí manda la base.
-- =====================================================================

-- --- Profesores que dan clase en 27/1 --------------------------------
--  ON CONFLICT: a los que ya puso 06-profesores.sql no se les toca.
INSERT INTO profesor (nombre, nombre_norm, mp_link, mp_calidad, mp_recomiendan, mp_dificultad) VALUES
    ('AGUILAR SANCHEZ FERNANDO', 'AGUILAR SANCHEZ FERNANDO', 'https://www.misprofesores.com/profesores/Fernando-Aguilar-Sanchez_36942', 8.5, 86.0, 1.8),
    ('AGUILAR VELAZQUEZ DANIEL', 'AGUILAR VELAZQUEZ DANIEL', 'https://misprofesores.com/profesores/Daniel-Aguilar-Velazquez_166850', 8.5, 100.0, 2.5),
    ('AGUSTIN DOMINGUEZ VERONICA', 'AGUSTIN DOMINGUEZ VERONICA', 'https://www.misprofesores.com/profesores/Veronica-Agustin-Dominguez_81650', 9.3, 90.0, 1.6),
    ('ALBORTANTE MORATO CECILIA', 'ALBORTANTE MORATO CECILIA', 'https://www.misprofesores.com/profesores/CECILIA-ALBORTANTE-MORATO_139095', 8.9, 92.0, 1.4),
    ('ALCANTARA MENDEZ ALBERTO JESUS', 'ALCANTARA MENDEZ ALBERTO JESUS', 'https://www.misprofesores.com/profesores/Alberto-Jesus-Alcantara-Mendez_32201', 7.9, 76.0, 2.0),
    ('ALCARAZ TORRES JUAN JESUS', 'ALCARAZ TORRES JUAN JESUS', 'https://www.misprofesores.com/profesores/Juan-Jesus-Alcaraz-Torres_54284', 7.8, 79.0, 1.4),
    ('ALEMAN ARCE MIGUEL ANGEL', 'ALEMAN ARCE MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/MIGUEL-ANGEL-ALEMAN-ARCE_161476', 8.2, 100.0, 1.3),
    ('ALMAZAN FARFAN ROCIO', 'ALMAZAN FARFAN ROCIO', 'https://www.misprofesores.com/profesores/ROCIO-ALMAZAN-FARFAN_36702', 7.1, 66.0, 4.2),
    ('ARCOS DIAZ ELSA LETICIA', 'ARCOS DIAZ ELSA LETICIA', 'https://www.misprofesores.com/profesores/Elsa-Leticia-Arcos-Diaz_166842', 4.9, 31.0, 5.8),
    ('ARREDONDO SANCHEZ ANA LAURA', 'ARREDONDO SANCHEZ ANA LAURA', 'https://www.misprofesores.com/profesores/ANA-LAURA-ARREDONDO-SANCHEZ_187685', NULL, NULL, NULL),
    ('ARZATE GORDILLO JACQUELINE', 'ARZATE GORDILLO JACQUELINE', 'https://www.misprofesores.com/profesores/Jaqueline-Arzate-Gordillo_26667', 8.3, 80.0, 3.8),
    ('AVILA SANCHEZ CRISTHIAN ALEJANDRO', 'AVILA SANCHEZ CRISTHIAN ALEJANDRO', 'https://www.misprofesores.com/profesores/Cristhian-Alejandro-Avila-Sanches_108267', 7.0, 66.0, 3.9),
    ('BARRALES LOPEZ ANA LUZ', 'BARRALES LOPEZ ANA LUZ', 'https://www.misprofesores.com/profesores/Ana-Luz-Barrales-Lopez_182628', 4.2, 14.0, 5.7),
    ('BARRON VERA JOSUE EMANUEL', 'BARRON VERA JOSUE EMANUEL', 'https://www.misprofesores.com/profesores/josue-barron-vera_108138', 6.7, 46.0, 4.3),
    ('BAUTISTA ROSALES SANDRA IVETTE', 'BAUTISTA ROSALES SANDRA IVETTE', 'https://www.misprofesores.com/profesores/Sandra-Ivette-Bautista-Rosales_72205', 4.9, 35.0, 3.8),
    ('BLANCO ALMAZAN IVAN EDUARDO', 'BLANCO ALMAZAN IVAN EDUARDO', 'https://www.misprofesores.com/profesores/Ivan-Eduardo-Blanco-Almazan_134344?pag=4', 7.8, 83.0, 3.2),
    ('BOTELLO CASTILLO ALEJANDRO', 'BOTELLO CASTILLO ALEJANDRO', 'https://misprofesores.com/profesores/alejandro-botello-castillo_40923', 6.5, 59.0, 4.1),
    ('BUITRON DAMASO ISRAEL', 'BUITRON DAMASO ISRAEL', 'https://www.misprofesores.com/profesores/ISRAEL-BUITRON-DAMASO_59068', 5.6, 35.0, 5.3),
    ('CABRERA CHAVEZ GLORIA LOURDES', 'CABRERA CHAVEZ GLORIA LOURDES', 'https://www.misprofesores.com/profesores/Gloria-Lourdes-Cabrera-Chavez_75866', 8.5, 88.0, 1.5),
    ('CALDERON SAMBARINO MARIA JULIA', 'CALDERON SAMBARINO MARIA JULIA', 'https://www.misprofesores.com/profesores/Maria-Julia-Calderon-Sambarino_41226', 8.6, 81.0, 3.7),
    ('CAMACHO VAZQUEZ VANESSA ALEJANDRA', 'CAMACHO VAZQUEZ VANESSA ALEJANDRA', 'https://www.misprofesores.com/profesores/VANESSA-ALEJANDRA-CAMACHO-VAZQUEZ_172919', 7.7, 83.0, 0.2),
    ('CANCINO CALDERON SERGIO', 'CANCINO CALDERON SERGIO', 'https://misprofesores.com/profesores/Sergio-cancino-calderon_41227', 6.9, 63.0, 3.1),
    ('CAÑEDO SUAREZ LETICIA', 'CANEDO SUAREZ LETICIA', 'https://www.misprofesores.com/profesores/Leticia-Canedo-Suarez_37380', 8.0, 72.0, 4.6),
    ('CARBALLO JIMENEZ JUAN MANUEL', 'CARBALLO JIMENEZ JUAN MANUEL', 'https://www.misprofesores.com/profesores/Juan-Manuel-Carballo-Jimenez_18610', 8.6, 87.0, 4.4),
    ('CARMONA GARCIA ENRIQUE ALFONSO', 'CARMONA GARCIA ENRIQUE ALFONSO', 'https://www.misprofesores.com/profesores/Enrique-Alfonso-Carmona-Garcia_182408', NULL, NULL, NULL),
    ('CARRETO ARELLANO CHADWICK', 'CARRETO ARELLANO CHADWICK', 'https://www.misprofesores.com/profesores/Chadwick-Carreto-Arellano_27575', 8.7, 89.0, 1.8),
    ('CASTILLO CABRERA GELACIO', 'CASTILLO CABRERA GELACIO', 'https://www.misprofesores.com/profesores/GELACIO-CASTILLO-CABRERA_40736', 6.2, 56.0, 3.2),
    ('CASTILLO MARRUFO JUAN ANTONIO', 'CASTILLO MARRUFO JUAN ANTONIO', 'https://www.misprofesores.com/profesores/Juan-Antonio-Castillo-Marrufo_46409', 8.2, 86.0, 3.9),
    ('CASTILLO MARTÍNEZ MIGUEL ÁNGEL', 'CASTILLO MARTINEZ MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/Miguel-Angel-Castillo-Martinez_181507', 6.5, 71.0, 4.6),
    ('CATALAN SALGADO EDGAR ARMANDO', 'CATALAN SALGADO EDGAR ARMANDO', 'https://misprofesores.com/profesores/Edgar-Armando-Catalan-Salgado_36678', 5.3, 47.0, 4.4),
    ('CEBALLOS SEBASTIAN RICARDO', 'CEBALLOS SEBASTIAN RICARDO', 'https://www.misprofesores.com/profesores/Ricardo-Ceballos-Sebastian_37147', 6.4, 62.0, 3.7),
    ('CENTENO ARRAZOLA MARIA SOLEDAD', 'CENTENO ARRAZOLA MARIA SOLEDAD', 'https://www.misprofesores.com/profesores/Maria-Soledad-Centeno-Arrazola_173169', 7.9, 80.0, 0.4),
    ('CERVANTES DE ANDA ISMAEL', 'CERVANTES DE ANDA ISMAEL', 'https://www.misprofesores.com/profesores/Ismael-Cervantes-de-Anda_27238', 8.7, 86.0, 2.9),
    ('CERVANTES ESPINOSA LUIS MOCTEZUMA', 'CERVANTES ESPINOSA LUIS MOCTEZUMA', 'https://www.misprofesores.com/profesores/Luis-Moctezuma-Cervantes-Espinoza_40667', 7.5, 77.0, 3.3),
    ('CHAVARRIA BAEZ LORENA', 'CHAVARRIA BAEZ LORENA', 'https://www.misprofesores.com/profesores/Lorena-Chavarria-Baez_25549', 6.1, 49.0, 5.3),
    ('CHAVEZ LIMA EDUARDO', 'CHAVEZ LIMA EDUARDO', 'https://www.misprofesores.com/profesores/Eduardo-Chavez-Lima_18617', 6.6, 49.0, 3.9),
    ('CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO', 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO', 'https://www.misprofesores.com/profesores/Aljeandro-Sigfrido-Cifuentes-Alvarez_41228', 5.4, 48.0, 2.8),
    ('CORDERO LOPEZ MARTHA ROSA', 'CORDERO LOPEZ MARTHA ROSA', 'https://www.misprofesores.com/profesores/MARTHA-ROSA-CORDERO-LOPEZ_41541', 6.1, 54.0, 3.0),
    ('CORONILLA CONTRERAS UKRANIO', 'CORONILLA CONTRERAS UKRANIO', 'https://www.misprofesores.com/profesores/UKRANIO-CORONILLA_26980', 6.5, 57.0, 4.2),
    ('CORREA COYAC DAVID', 'CORREA COYAC DAVID', 'https://www.misprofesores.com/profesores/David-Correa-Coyac_177040', 7.9, 70.0, 2.0),
    ('CORTÉS DÁVALOS ANDRÉS', 'CORTES DAVALOS ANDRES', 'https://www.misprofesores.com/profesores/Andres-Cortes-Davalos_182249', 7.5, 50.0, 3.0),
    ('CORTEZ DUARTE NIDIA ASUNCIÓN', 'CORTEZ DUARTE NIDIA ASUNCION', 'https://www.misprofesores.com/profesores/Nidia-Asuncion-Cortes-Duarte_35872', 7.1, 66.0, 3.1),
    ('CRUZ CARLIN EFREN', 'CRUZ CARLIN EFREN', 'https://www.misprofesores.com/profesores/Efren-Cruz-Carlin_166851', 8.9, 89.0, 2.0),
    ('CRUZ LAZARO ING. APOLINAR FRANCISCO', 'CRUZ LAZARO ING. APOLINAR FRANCISCO', 'https://misprofesores.com/profesores/Apolinar-Francisco-Cruz-Lazaro_81603', 8.6, 89.0, 0.4),
    ('CRUZ MEZA MARIA ELENA', 'CRUZ MEZA MARIA ELENA', 'https://www.misprofesores.com/profesores/Maria-Elena-Cruz-Meza_41789', 5.9, 43.0, 3.4),
    ('CRUZ ROJAS JORGE ALBERTO', 'CRUZ ROJAS JORGE ALBERTO', 'https://www.misprofesores.com/profesores/Jorger-Alberto-Cruz-Rojas_148153', 6.5, 56.0, 1.1),
    ('CRUZ TORRES BENJAMIN', 'CRUZ TORRES BENJAMIN', 'https://misprofesores.com/profesores/Benjamin-Cruz-Torres_86105', 7.0, 69.0, 3.3),
    ('DAVALOS LOPEZ JOSE CARLOS', 'DAVALOS LOPEZ JOSE CARLOS', 'https://www.misprofesores.com/profesores/Juan-Jose-Davalos-Lopez_100680', 8.3, 86.0, 3.0),
    ('DE LA O TORRES SAUL', 'DE LA O TORRES SAUL', 'https://misprofesores.com/profesores/Saul-De-la-O-Torres_36965', 7.4, 68.0, 4.3),
    ('DIAZ HUERTA CLAUDIA CELIA', 'DIAZ HUERTA CLAUDIA CELIA', 'https://www.misprofesores.com/profesores/claudia-celia-DIAZ-HUERTA_51280', 8.1, 66.0, 4.1),
    ('DIAZ SANCHEZ HUGO', 'DIAZ SANCHEZ HUGO', 'https://www.misprofesores.com/profesores/Hugo-Diaz-Sanchez_181488', 7.0, 60.0, 3.6),
    ('DIAZ SANTIAGO RICARDO FELIPE', 'DIAZ SANTIAGO RICARDO FELIPE', 'https://www.misprofesores.com/profesores/Ricardo-Felipe-Diaz-de-Santiago_22498', 7.2, 72.0, 2.1),
    ('DIAZ SANTIAGO SANDRA', 'DIAZ SANTIAGO SANDRA', 'https://www.misprofesores.com/profesores/Sandra-Diaz_72290', 8.6, 88.0, 3.6),
    ('DIAZ TOALA IVAN', 'DIAZ TOALA IVAN', 'https://www.misprofesores.com/profesores/IVAN-DIAZ-TOALA_40755', 8.7, 85.0, 3.3),
    ('DOMINGUEZ HERNANDEZ SAMUEL', 'DOMINGUEZ HERNANDEZ SAMUEL', 'https://www.misprofesores.com/profesores/Samuel-Dominguez-Hernandez_179045', 7.4, 78.0, 2.2),
    ('DONG _ SHIHAI', 'DONG _ SHIHAI', NULL, NULL, NULL, NULL),
    ('DORANTES CORDERO MARTHA MARGARITA', 'DORANTES CORDERO MARTHA MARGARITA', 'https://www.misprofesores.com/profesores/MARTHA-MARGARITA-DORANTES-CORDERO_182002', 9.8, 100.0, 0.0),
    ('DORANTES VILLA CLAUDIA JISELA', 'DORANTES VILLA CLAUDIA JISELA', 'https://www.misprofesores.com/profesores/Claudia-Jisela-Dorantes-Villa_36840', 6.7, 57.0, 3.1),
    ('DURÀN CAMARILLO EDMUNDO RENÈ', 'DURAN CAMARILLO EDMUNDO RENE', 'https://www.misprofesores.com/profesores/Edmundo-Rene-Duran-Camarillo_38205', 6.4, 61.0, 3.8),
    ('ENRIQUEZ ZARATE Dr. JOSE ASUNCION', 'ENRIQUEZ ZARATE DR. JOSE ASUNCION', 'https://www.misprofesores.com/profesores/Jose-Asuncion-Enriquez-Zarate_46663', 8.3, 84.0, 1.6),
    ('ESCALANTE NOTARIO ENRIQUE', 'ESCALANTE NOTARIO ENRIQUE', NULL, NULL, NULL, NULL),
    ('ESCAMILLA MIRANDA PATRICIA', 'ESCAMILLA MIRANDA PATRICIA', 'https://www.misprofesores.com/profesores/Patricia-Escamilla-Miranda_120943', 7.4, 65.0, 2.2),
    ('ESPARZA SALINAS ROCÍO', 'ESPARZA SALINAS ROCIO', 'https://misprofesores.com/profesores/Rocio-Esparza-Salinas_176738', 5.7, 33.0, 2.7),
    ('ESQUIVEL CENTENO JOSE ARMANDO', 'ESQUIVEL CENTENO JOSE ARMANDO', 'https://www.misprofesores.com/profesores/Armando-Esquivel-Centeno_18613', 8.3, 85.0, 1.4),
    ('ESTRADA ELIZALDE SERAFIN', 'ESTRADA ELIZALDE SERAFIN', 'https://misprofesores.com/profesores/SERAFIN-ESTRADA-ELIZALDE_32069', 6.7, 69.0, 2.5),
    ('FERNANDEZ VAZQUEZ ALFONSO', 'FERNANDEZ VAZQUEZ ALFONSO', 'https://www.misprofesores.com/profesores/ALFONSO-FERNANDEZ-VAZQUEZ_82880', 7.2, 67.0, 5.3),
    ('FERRER TENORIO JORGE', 'FERRER TENORIO JORGE', 'https://misprofesores.com/profesores/Jorge-Ferrer-Tenorio_38620', 7.6, 68.0, 2.0),
    ('FIGUEROA DEL PRADO FELIPE DE JESUS', 'FIGUEROA DEL PRADO FELIPE DE JESUS', 'https://misprofesores.com/profesores/Felipe-de-Jesus-Figueroa-del-Prado_36947', 7.0, 63.0, 3.6),
    ('FLORES DELGADO RAQUEL', 'FLORES DELGADO RAQUEL', 'https://www.misprofesores.com/profesores/Raquel-FLORES-DELGADO_75786', 6.5, 66.0, 0.7),
    ('FLORES ESTRADA ITURIEL ENRIQUE', 'FLORES ESTRADA ITURIEL ENRIQUE', 'https://misprofesores.com/profesores/ITURIEL-ENRIQUE-FLORES-ESTRADA_154327', 9.0, 75.0, 1.0),
    ('FLORES FUENTES NARIA ADRIANA', 'FLORES FUENTES NARIA ADRIANA', 'https://www.misprofesores.com/profesores/NARIA-ADRIANA-FLORES-FUENTES_38310', 9.2, 94.0, 4.2),
    ('FLORES MERAZ YESICA SONIA', 'FLORES MERAZ YESICA SONIA', 'https://www.misprofesores.com/profesores/YESICA-SONIA-FLORES-MERAZ_161606', 6.9, 58.0, 5.2),
    ('FRANCO MARTINEZ EDGARDO ADRIAN', 'FRANCO MARTINEZ EDGARDO ADRIAN', 'https://www.misprofesores.com/profesores/Edgardo-Adrian-Franco-Martinez_25963', 8.6, 88.0, 3.6),
    ('GALEANA CHAVEZ M. en A.P. MARIA DEL ROSARIO', 'GALEANA CHAVEZ M. EN A.P. MARIA DEL ROSARIO', 'https://www.misprofesores.com/profesores/Maria-del-Rosario-Galenana-Chavez_148068', 9.3, 100.0, 1.6),
    ('GALICIA MEJIA RUBEN', 'GALICIA MEJIA RUBEN', 'https://www.misprofesores.com/profesores/Ruben-Galicia-Mejia_46751', 6.2, 51.0, 2.4),
    ('GALIÑANES RODRIGUEZ MARIA GABRIELA', 'GALINANES RODRIGUEZ MARIA GABRIELA', 'https://www.misprofesores.com/profesores/Maria-Gabriela-Galinanes-Rodriguez_45929', 6.9, 60.0, 3.0),
    ('GARCIA BLANQUEL CLAUDIA', 'GARCIA BLANQUEL CLAUDIA', 'https://misprofesores.com/profesores/Claudia-Garcia-Blanquel_166906', 6.1, 45.0, 4.1),
    ('GARCIA CORTES ROCIO', 'GARCIA CORTES ROCIO', NULL, NULL, NULL, NULL),
    ('GARCIA FLORIANO ANDRES', 'GARCIA FLORIANO ANDRES', 'https://www.misprofesores.com/profesores/Andres-Garcia-Floriano_172614', 9.9, 100.0, 0.4),
    ('GARCIA MENDOZA CONSUELO VARINIA', 'GARCIA MENDOZA CONSUELO VARINIA', 'https://misprofesores.com/profesores/Garcia-Mendoza-Consuelo-Varinia_45930', 7.8, 78.0, 2.4),
    ('GARCIA SALAS HORACIO ALBERTO', 'GARCIA SALAS HORACIO ALBERTO', 'https://misprofesores.com/profesores/Horacio-Garcia-Salas_169337', 3.5, 17.0, 3.7),
    ('GASPAR MEDINA FABIAN', 'GASPAR MEDINA FABIAN', 'https://www.misprofesores.com/profesores/Fabian-Gaspar_114932', 8.7, 79.0, 1.7),
    ('GOMEZ MAYORGA MARGARITA ELIZABETH', 'GOMEZ MAYORGA MARGARITA ELIZABETH', 'https://www.misprofesores.com/profesores/Margarita-Elizabeth-Gomez-Mayorga_35949', 4.3, 32.0, 5.0),
    ('GOMEZ TRESS MARIANA', 'GOMEZ TRESS MARIANA', 'https://www.misprofesores.com/profesores/Mariana-Gomez-Tress_161428', 10.0, 100.0, 0.2),
    ('GONZALEZ ALBARRAN GISELA', 'GONZALEZ ALBARRAN GISELA', 'https://www.misprofesores.com/profesores/GISELA-GONZALEZ-ALBARRAN_38379', 7.9, 84.0, 0.3),
    ('GONZALEZ CASTILLO JESUS ROBERTO', 'GONZALEZ CASTILLO JESUS ROBERTO', 'https://www.misprofesores.com/profesores/Jesus-Roberto-Gonzalez-Castillo_166635', 9.0, 83.0, 2.5),
    ('GONZALEZ CISNEROS ALEJANDRO', 'GONZALEZ CISNEROS ALEJANDRO', 'https://www.misprofesores.com/profesores/Alejandro-Gonzalez-Cisneros_47846', 6.0, 45.0, 3.3),
    ('GONZALEZ RAMIREZ MARKO ALFONSO', 'GONZALEZ RAMIREZ MARKO ALFONSO', 'https://www.misprofesores.com/profesores/MARKO-ALFONSO-GONZALEZ-RAMIREZ_127605', 7.3, 44.0, 2.4),
    ('GONZALEZ TRUJILLO MIGUEL ANGEL', 'GONZALEZ TRUJILLO MIGUEL ANGEL', 'https://misprofesores.com/profesores/Miguel-Gonzales-Trujillo_36809', 6.9, 54.0, 4.9),
    ('GUTIERREZ ALDANA ALFONSO', 'GUTIERREZ ALDANA ALFONSO', 'https://misprofesores.com/profesores/Alfonso-Gutierrez-Aldana_100138', 8.4, 100.0, 4.0),
    ('GUTIERREZ ALDANA EDUARDO', 'GUTIERREZ ALDANA EDUARDO', 'https://misprofesores.com/profesores/Eduardo-Gutierrez-Aldana_40752', 6.7, 60.0, 5.6),
    ('GUTIERREZ GARCIA JUAN JESUS', 'GUTIERREZ GARCIA JUAN JESUS', 'https://misprofesores.com/profesores/JUAN-JESUS-GUTIERREZ-GARCIA_72575', 6.9, 73.0, 3.7),
    ('GUTIERREZ LUQUE DIANA', 'GUTIERREZ LUQUE DIANA', NULL, NULL, NULL, NULL),
    ('GUTIERREZ MEJIA DARWIN', 'GUTIERREZ MEJIA DARWIN', 'https://www.misprofesores.com/profesores/Darwin-Gutierrez-Mejia_32199', 9.1, 95.0, 3.6),
    ('GUZMAN AGUILAR FLORENCIO', 'GUZMAN AGUILAR FLORENCIO', 'https://www.misprofesores.com/profesores/FLORENCIO-GUZMAN-AGUILAR_35905', 7.9, 85.0, 1.6),
    ('GUZMAN FLORES JESSIE PAULINA', 'GUZMAN FLORES JESSIE PAULINA', 'https://www.misprofesores.com/profesores/JESSIE-PAULINA-GUZMAN-FLORES_59069', 6.2, 61.0, 4.3),
    ('HENESTROSA CARRASCO LETICIA', 'HENESTROSA CARRASCO LETICIA', 'https://www.misprofesores.com/profesores/Leticia-Henestrosa-Carrasco_64190', 8.4, 84.0, 3.5),
    ('HERNANDEZ AGUILAR JOSE LUIS', 'HERNANDEZ AGUILAR JOSE LUIS', 'https://www.misprofesores.com/profesores/JOSE-LUIS-HERNANDEZ-AGUILAR_40740', 7.4, 74.0, 4.0),
    ('HERNÀNDEZ CRUZ MACARIO', 'HERNANDEZ CRUZ MACARIO', 'https://misprofesores.com/profesores/Macario-Hernandez_36677', 7.4, 72.0, 1.8),
    ('HERNANDEZ JAIME JOSEFINA', 'HERNANDEZ JAIME JOSEFINA', 'https://misprofesores.com/profesores/josefina-hernandez-jaime_37026', 8.9, 84.0, 2.4),
    ('HERNANDEZ OLVERA LUIS ENRIQUE', 'HERNANDEZ OLVERA LUIS ENRIQUE', 'https://www.misprofesores.com/profesores/Luis-Enrique-Hernandez-Olvera_64460', 6.9, 50.0, 3.9),
    ('HERNANDEZ RUBIO ERIKA', 'HERNANDEZ RUBIO ERIKA', 'https://misprofesores.com/profesores/Ericka-Hernandez-Rubio_36454', 6.8, 66.0, 1.4),
    ('HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS', 'HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS', 'https://www.misprofesores.com/profesores/Jose-Celestino-Elias-Hernandez-Secundino_108386', 7.4, 67.0, 1.3),
    ('HERNANDEZ VASQUEZ CESAR', 'HERNANDEZ VASQUEZ CESAR', 'https://www.misprofesores.com/profesores/CESAR-HERNANDEZ-VASQUEZ_133402', 8.2, 80.0, 4.1),
    ('HERRERA YAÑEZ CRISPIN', 'HERRERA YANEZ CRISPIN', 'https://www.misprofesores.com/profesores/CRISPIN-HERRERA-YANEZ_52816', 5.9, 45.0, 4.1),
    ('HURTADO AVILÉS GABRIEL', 'HURTADO AVILES GABRIEL', 'https://www.misprofesores.com/profesores/Gabriel-Hurtado-Aviles_181032', 7.1, 69.0, 2.6),
    ('IBAÑEZ ZAMORA LUIS ALBERTO', 'IBANEZ ZAMORA LUIS ALBERTO', 'https://misprofesores.com/profesores/Luis-Alberto-Ibanez-Zamora_198906', 9.5, 100.0, 0.0),
    ('JIMENEZ BENITEZ JOSE ALFREDO', 'JIMENEZ BENITEZ JOSE ALFREDO', 'https://www.misprofesores.com/profesores/Jose-Alfredo-Jimenez-Benitez_27484', 8.2, 78.0, 1.7),
    ('JIMENEZ GALAN YASMIN IVETTE', 'JIMENEZ GALAN YASMIN IVETTE', 'https://www.misprofesores.com/profesores/Yasmin-Ivette-Jimenez-Galan_22560', 7.9, 81.0, 2.6),
    ('JIMENEZ RUIZ RENE BALTAZAR', 'JIMENEZ RUIZ RENE BALTAZAR', 'https://www.misprofesores.com/profesores/Rene-Baltazar-Jimenez-Ruiz_80611', 7.2, 67.0, 5.3),
    ('JIMENEZ VILLANUEVA MARTHA PATRICIA', 'JIMENEZ VILLANUEVA MARTHA PATRICIA', 'https://misprofesores.com/profesores/Martha-Patricia-Jimenez-Villanueva_18616', 6.1, 53.0, 3.9),
    ('JUAREZ GAMBINO JOEL OMAR', 'JUAREZ GAMBINO JOEL OMAR', 'https://misprofesores.com/profesores/Joel-Omar-Juarez-Gambino_35906', 8.7, 88.0, 2.6),
    ('JUAREZ LEON CARLOS', 'JUAREZ LEON CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Juarez-Leon_30233', 4.4, 24.0, 6.1),
    ('JUAREZ MARTINEZ GENARO', 'JUAREZ MARTINEZ GENARO', 'https://www.misprofesores.com/profesores/Genaro-Juarez-Martinez_51074', 6.9, 59.0, 3.4),
    ('JUÁREZ MÉNDEZ ANA BELEM', 'JUAREZ MENDEZ ANA BELEM', 'https://www.misprofesores.com/profesores/Ana-Belem-Juarez-Mendez_112059', 8.5, 81.0, 3.2),
    ('JUAREZ RAMIREZ JAZMIN ADRIANA', 'JUAREZ RAMIREZ JAZMIN ADRIANA', 'https://www.misprofesores.com/profesores/Jazmin-Adriana-Juarez-Ramirez_36277', 8.9, 86.0, 2.9),
    ('JURADO JIMENEZ ROBERTO', 'JURADO JIMENEZ ROBERTO', 'https://www.misprofesores.com/profesores/ROBERTO-JURADO-JIMENEZ_25341', 6.1, 47.0, 6.4),
    ('LAZCANO XOXOTLA LAURA', 'LAZCANO XOXOTLA LAURA', 'https://www.misprofesores.com/profesores/Laura-Lazcano-Xoxotla_60404', 6.7, 68.0, 1.6),
    ('LEAL PACHECO CHRISTIAN RENE', 'LEAL PACHECO CHRISTIAN RENE', 'https://www.misprofesores.com/profesores/Cristian-Pacheco_172939', 8.7, 100.0, 2.7),
    ('LEON HERNANDEZ MIGUEL ABEL', 'LEON HERNANDEZ MIGUEL ABEL', 'https://www.misprofesores.com/profesores/Miguel-Abel-Leon-Hernandez_36411', 7.0, 54.0, 4.5),
    ('LERMA MAGAÑA CARLOS', 'LERMA MAGANA CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Lerma-Magana_182102', 7.2, 50.0, 0.7),
    ('LEVARIO MEDINA SERGIO', 'LEVARIO MEDINA SERGIO', 'https://www.misprofesores.com/profesores/Sergio-Levario-Medina_154603', 6.1, 47.0, 3.5),
    ('LINARES VALLEJO ERICK EUGENIO', 'LINARES VALLEJO ERICK EUGENIO', 'https://www.misprofesores.com/profesores/Erick-Eugenio-Linares-Vallejo_35112', 6.4, 51.0, 4.1),
    ('LOPEZ CARRERA BENJAMIN', 'LOPEZ CARRERA BENJAMIN', 'https://www.misprofesores.com/profesores/Benjamin-Lopez-Carrera_41460', 6.6, 64.0, 5.3),
    ('LÓPEZ GÓMEZ ALEJANDRO', 'LOPEZ GOMEZ ALEJANDRO', 'https://misprofesores.com/profesores/Alejandro-Lopez-Gomez_176941', 5.2, 44.0, 6.4),
    ('LOPEZ LEYVA LUIS OCTAVIO', 'LOPEZ LEYVA LUIS OCTAVIO', 'https://www.misprofesores.com/profesores/lUIS-OCTAVIO-LOPEZ-LEIVA_37434', 6.8, 60.0, 4.6),
    ('LOPEZ RODRIGUEZ CLAUDIA ALEJANDRA', 'LOPEZ RODRIGUEZ CLAUDIA ALEJANDRA', 'https://misprofesores.com/profesores/Claudia-Alejandra-Lopez-Rodriguez_23216', 7.9, 83.0, 2.3),
    ('LOPEZ ROJAS ARIEL', 'LOPEZ ROJAS ARIEL', 'https://www.misprofesores.com/profesores/ariel-lopez-rojas_23217', 9.5, 92.0, 1.5),
    ('LOPEZ RUIZ GABRIELA DE JESUS', 'LOPEZ RUIZ GABRIELA DE JESUS', 'https://misprofesores.com/profesores/Gabriela-de%20Jesus-Lopez-Ruiz_47516', 3.7, 11.0, 5.1),
    ('LOPEZ SANCHEZ JOSE MANUEL', 'LOPEZ SANCHEZ JOSE MANUEL', 'https://www.misprofesores.com/profesores/Jose-Manuel-Lopez-Sanchez_161740', 9.0, 93.0, 4.1),
    ('LOYOLA ESPINOSA ARACELI', 'LOYOLA ESPINOSA ARACELI', 'https://www.misprofesores.com/profesores/Araceli-Loyola-Espinoza_134228', 9.3, 100.0, 0.7),
    ('LUCIO PEÑA PERLA CECILIA', 'LUCIO PENA PERLA CECILIA', 'https://www.misprofesores.com/profesores/Perla-Cecilia-Lucio-Pena_178581', 8.4, 80.0, 3.6),
    ('LUNA BENOSO BENJAMIN', 'LUNA BENOSO BENJAMIN', 'https://www.misprofesores.com/profesores/Benjamin-Luna-Benoso_21841', 8.3, 83.0, 4.4),
    ('MALDONADO CASTILLO IDALIA', 'MALDONADO CASTILLO IDALIA', 'https://www.misprofesores.com/profesores/Idalia-Maldonado-Castillo_36341', 7.9, 83.0, 3.9),
    ('MALDONADO MUÑOZ MIGUEL ANGEL', 'MALDONADO MUNOZ MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/Miguel-Angel-Maldonado-Munoz_28269', 8.4, 89.0, 0.6),
    ('MANZANILLA GRANADOS HECTOR MANUEL', 'MANZANILLA GRANADOS HECTOR MANUEL', 'https://www.misprofesores.com/profesores/Hector-Manuel-Manzanilla-Granados_36232', 5.8, 48.0, 3.8),
    ('MARQUEZ ARREGUIN GUILLERMO', 'MARQUEZ ARREGUIN GUILLERMO', 'https://www.misprofesores.com/profesores/Guillermo-Marquez-Arreguin_51117', 7.6, 61.0, 3.3),
    ('MARTINEZ DIAZ JUAN CARLOS', 'MARTINEZ DIAZ JUAN CARLOS', 'https://www.misprofesores.com/profesores/Juan-Carlos-Martinez-Diaz_18615', 7.2, 66.0, 4.6),
    ('MARTÍNEZ GARCÍA CÉSAR RÓMAN', 'MARTINEZ GARCIA CESAR ROMAN', 'https://www.misprofesores.com/profesores/Cesar-Roman-Martinez-Garcia_36418', 9.0, 93.0, 1.1),
    ('MARTINEZ GUERRERO JOSE ALFREDO', 'MARTINEZ GUERRERO JOSE ALFREDO', 'https://www.misprofesores.com/profesores/Jose-Alfredo-Martinez-Guerrero_37501', 6.1, 61.0, 3.5),
    ('MARTÍNEZ HERNÁNDEZ GUADALUPE ANA GABRIELA', 'MARTINEZ HERNANDEZ GUADALUPE ANA GABRIELA', NULL, NULL, NULL, NULL),
    ('MARTINEZ NUÑO JESUS ALFREDO', 'MARTINEZ NUNO JESUS ALFREDO', 'https://www.misprofesores.com/profesores/JESUS-ALFREDO-MARTINEZ-NUNO_30730', 6.1, 61.0, 4.7),
    ('MARTINEZ PERALES JOSE CRUZ', 'MARTINEZ PERALES JOSE CRUZ', 'https://www.misprofesores.com/profesores/Jose-Cruz-Martinez-Perales_46506', 7.4, 73.0, 1.6),
    ('MARTINEZ ROSALES RICARDO', 'MARTINEZ ROSALES RICARDO', 'https://www.misprofesores.com/profesores/Ricardo-Martines-Rosales_69051', 8.1, 89.0, 2.9),
    ('MEDINA MEJIA VIRGINIA', 'MEDINA MEJIA VIRGINIA', 'https://www.misprofesores.com/profesores/Vijinia-Mejia-Medina_24794', 9.4, 96.0, 0.5),
    ('MELARA ABARCA REYNA ELIA', 'MELARA ABARCA REYNA ELIA', 'https://www.misprofesores.com/profesores/Reyna-Elia-Melara-Abarca_46396', 6.9, 53.0, 2.2),
    ('MENDEZ SEGUNDO LAURA', 'MENDEZ SEGUNDO LAURA', 'https://misprofesores.com/profesores/Laura-Mendez-Segundo_46406', 6.6, 55.0, 2.2),
    ('MENDOZA MACIAS ELBA', 'MENDOZA MACIAS ELBA', 'https://www.misprofesores.com/profesores/ELBA-MENDOZA-MACIAS_25993', 8.8, 88.0, 3.5),
    ('MIGUEL PILAR ZELIN', 'MIGUEL PILAR ZELIN', 'https://www.misprofesores.com/profesores/Zelin-Miguel-Pilar_24528', 6.3, 64.0, 3.3),
    ('MOLINA PÉREZ DANIEL', 'MOLINA PEREZ DANIEL', NULL, NULL, NULL, NULL),
    ('MONTIEL SANCHEZ ANGEL SALVADOR', 'MONTIEL SANCHEZ ANGEL SALVADOR', 'https://www.misprofesores.com/profesores/ANGEL-SALVADOR-MONTIEL-SANCHEZ_30899', 7.4, 68.0, 4.1),
    ('MORALES CRUZ JUAN CARLOS', 'MORALES CRUZ JUAN CARLOS', 'https://www.misprofesores.com/profesores/Juan-Carlos-Morales-Cruz_27305', 7.5, 62.0, 3.2),
    ('MORALES GONZALEZ ANGEL', 'MORALES GONZALEZ ANGEL', 'https://www.misprofesores.com/profesores/Angel-Morales_27860', 6.7, 57.0, 4.6),
    ('MORALES GUITRON SANDRA LUZ', 'MORALES GUITRON SANDRA LUZ', 'https://www.misprofesores.com/profesores/SANDRA-LUZ-MORALES-GUITRON_36708', 5.0, 40.0, 2.7),
    ('MORALES RODRIGUEZ URSULA SAMANTHA', 'MORALES RODRIGUEZ URSULA SAMANTHA', 'https://www.misprofesores.com/profesores/URSULA-SAMANTHA-MORALES-RODRIGUEZ_154604', 4.0, 23.0, 5.0),
    ('MORAN RUIZ ROBERTO', 'MORAN RUIZ ROBERTO', NULL, NULL, NULL, NULL),
    ('MORENO CERVANTES AXEL ERNESTO', 'MORENO CERVANTES AXEL ERNESTO', 'https://www.misprofesores.com/profesores/Axel-Ernesto-Moreno-Cervantes_40753', 9.3, 92.0, 1.4),
    ('MORENO GALVAN ELIZABETH', 'MORENO GALVAN ELIZABETH', 'https://misprofesores.com/profesores/ELIZABETH-MORENO-GALVAN_134660', 8.4, 71.0, 1.7),
    ('MOSCOSO MALAGON YOSAFAT', 'MOSCOSO MALAGON YOSAFAT', 'https://www.misprofesores.com/profesores/YOSAFAT-MOSCOSO-MALAGON_32413', 6.9, 54.0, 2.3),
    ('MOSSO GARCIA M. EN C. IVAN GIOVANNY', 'MOSSO GARCIA M. EN C. IVAN GIOVANNY', 'https://misprofesores.com/profesores/Ivan-Giovanny-Mosso-Garcia_30436', 8.2, 82.0, 2.9),
    ('MUJICA ASCENCIO CESAR', 'MUJICA ASCENCIO CESAR', 'https://www.misprofesores.com/profesores/Cesar-Mujica-Ascencio_32134', 5.7, 47.0, 4.6),
    ('MUÑOZ SALAZAR LAURA', 'MUNOZ SALAZAR LAURA', 'https://misprofesores.com/profesores/Laura-Munoz-Salazar_36419', 7.7, 79.0, 2.5),
    ('NAVA LARA JOEL', 'NAVA LARA JOEL', 'https://www.misprofesores.com/profesores/Joel-Nava-Lara_90290', 8.3, 86.0, 3.2),
    ('NÚÑEZ PRADO CÉSAR JESÚS', 'NUNEZ PRADO CESAR JESUS', 'https://www.misprofesores.com/profesores/CESAR-JESUS-NUNEZ-PRADO_173659', 9.5, 100.0, 3.8),
    ('OCOTITLA ROJAS NANCY', 'OCOTITLA ROJAS NANCY', 'https://misprofesores.com/profesores/Nancy-Ocotitla-Rojas_20666', 5.1, 42.0, 3.7),
    ('OJEDA GUILLEN DIDIER', 'OJEDA GUILLEN DIDIER', 'https://misprofesores.com/profesores/DIDIER-OJEDA-GUILLEN_49839', 9.2, 98.0, 3.1),
    ('OJEDA SANTILLAN RODRIGO', 'OJEDA SANTILLAN RODRIGO', 'https://www.misprofesores.com/profesores/Rodrigo-Ojeda-Santillan_172613', 3.2, 23.0, 2.8),
    ('OJEDA SILVA OSCAR ALONSO', 'OJEDA SILVA OSCAR ALONSO', 'https://misprofesores.com/profesores/Oscar-Alonso-Ojeda-Silva_194767', 10.0, 100.0, 0.0),
    ('OLALDE MOGOLLAN NORMA', 'OLALDE MOGOLLAN NORMA', 'https://www.misprofesores.com/profesores/Norma-Olalde-Mogollan_166503', 8.3, 88.0, 0.2),
    ('OLMEDO AGUIRRE JOSE OSCAR', 'OLMEDO AGUIRRE JOSE OSCAR', 'https://misprofesores.com/profesores/Jose-Oscar-Olmedo-Aguirre_191561', 5.0, 100.0, 0.0),
    ('ORTEGA GONZALEZ JEAN MIA', 'ORTEGA GONZALEZ JEAN MIA', 'https://misprofesores.com/profesores/Jean-Ortega-Gonzalez_176691', 7.2, 63.0, 1.7),
    ('ORTEGA GONZALEZ RUBEN', 'ORTEGA GONZALEZ RUBEN', 'https://www.misprofesores.com/profesores/Ruben-Ortega-Gonzalez_51229', 8.1, 73.0, 5.4),
    ('ORTIGOZA CAMPOS M. en C. ANDRES', 'ORTIGOZA CAMPOS M. EN C. ANDRES', 'https://www.misprofesores.com/profesores/Andres-Ortigoza-Campos_41860', 8.4, 88.0, 4.1),
    ('ORTIZ CASTILLO MARCO ANTONIO', 'ORTIZ CASTILLO MARCO ANTONIO', 'https://www.misprofesores.com/profesores/Marco-Antonio-Ortiz-Castillo_186347', 8.3, 80.0, 2.6),
    ('ORTIZ RAMIREZ JOSE ANTONIO', 'ORTIZ RAMIREZ JOSE ANTONIO', 'https://www.misprofesores.com/profesores/JOSE-ANTONIO-ORTIZ-RAMIREZ_40751', 8.6, 89.0, 1.1),
    ('ORTUÑO ARAUJO JESUS', 'ORTUNO ARAUJO JESUS', 'https://www.misprofesores.com/profesores/Jesus-Ortuno-Araujo_38716', 8.3, 85.0, 3.0),
    ('PACHUCA HERRERA YANIRA', 'PACHUCA HERRERA YANIRA', 'https://www.misprofesores.com/profesores/Yanira-Pachuca-Herrera_161429', 8.1, 83.0, 1.6),
    ('PALACIOS SOLANO ROCIO', 'PALACIOS SOLANO ROCIO', 'https://www.misprofesores.com/profesores/Rocio-Solano-Palacios_95392', 7.5, 71.0, 3.6),
    ('PALMA OROZCO ROSAURA', 'PALMA OROZCO ROSAURA', 'https://www.misprofesores.com/profesores/Rosaura-Palma-Orozco_46507', 7.6, 70.0, 1.5),
    ('PAREDES CADENA MYRIAM NOEMI', 'PAREDES CADENA MYRIAM NOEMI', 'https://www.misprofesores.com/profesores/Myriam-Noemi-Paredes-Cadena_113407', 6.8, 46.0, 1.2),
    ('PASTRANA FERNANDEZ CARLOS JESUS', 'PASTRANA FERNANDEZ CARLOS JESUS', 'https://www.misprofesores.com/profesores/Carlos-Jesus-Pastrana-Fernandez_72344?pag=2', 4.7, 30.0, 4.5),
    ('PEREZ DE LOS SANTOS MONDRAGON TANIBET', 'PEREZ DE LOS SANTOS MONDRAGON TANIBET', 'https://www.misprofesores.com/profesores/Mondragon-Tanibet-Perez-de-los-santos_41488', 5.8, 46.0, 4.0),
    ('PEREZ PEREZ JOSE JUAN', 'PEREZ PEREZ JOSE JUAN', 'https://www.misprofesores.com/profesores/Jose-Juan-Perez-Perez_182852', 7.8, 75.0, 1.5),
    ('PEREZ VERA SANDRA MERCEDES', 'PEREZ VERA SANDRA MERCEDES', 'https://misprofesores.com/profesores/Sandra-Mercedes-Perez-Vera_18619', 8.9, 93.0, 1.9),
    ('PESCADOR ROJAS MIRIAM', 'PESCADOR ROJAS MIRIAM', 'https://misprofesores.com/profesores/Miriam-Pescador-Rojas_35950', 7.4, 71.0, 3.2),
    ('PINEDA GUERRERO CARLOS', 'PINEDA GUERRERO CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Pineda-Guerrero_120837', 8.1, 82.0, 3.3),
    ('PORTILLO CEDILLO MANUEL', 'PORTILLO CEDILLO MANUEL', 'https://misprofesores.com/profesores/Manuel-Portillo-Cedillo_191248', 10.0, 100.0, 2.7),
    ('PUEBLA LOMAS JAIME HUGO', 'PUEBLA LOMAS JAIME HUGO', 'https://www.misprofesores.com/profesores/jaime-hugo-puebla-lomas_50910', 6.3, 52.0, 3.9),
    ('QUINTANAR GUZMÁN ANA CRISTINA', 'QUINTANAR GUZMAN ANA CRISTINA', NULL, NULL, NULL, NULL),
    ('QUINTERO TELLEZ ROLANDO', 'QUINTERO TELLEZ ROLANDO', NULL, NULL, NULL, NULL),
    ('RAMIREZ GUZMAN ALICIA MARCELA', 'RAMIREZ GUZMAN ALICIA MARCELA', 'https://misprofesores.com/profesores/Alicia-Marcela-Remirez-Guzman_172787', 10.0, 100.0, 0.0),
    ('RAMIREZ MARTINEZ ELIA TZINDEJHE', 'RAMIREZ MARTINEZ ELIA TZINDEJHE', 'https://misprofesores.com/profesores/Elia-Tzindejhe-Ramirez-Martinez_139668', 8.5, 50.0, 1.0),
    ('RAMIREZ MORALES MARIO AUGUSTO', 'RAMIREZ MORALES MARIO AUGUSTO', 'https://misprofesores.com/profesores/Mario-Augusto-Ramirez_32043', 8.1, 82.0, 4.0),
    ('RAMIREZ ROMERO TONAHTIU ARTURO', 'RAMIREZ ROMERO TONAHTIU ARTURO', 'https://www.misprofesores.com/profesores/TONAHTIU-ARTURO-RAMIREZ-ROMERO_69232', 7.2, 63.0, 4.1),
    ('RAMIREZ TENORIO RAFAEL', 'RAMIREZ TENORIO RAFAEL', 'https://misprofesores.com/profesores/Rafael-Ramirez-Tenorio_36964', 5.9, 34.0, 4.4),
    ('RANGEL NAHUM CARLOS ALEXIS', 'RANGEL NAHUM CARLOS ALEXIS', 'https://misprofesores.com/profesores/Carlos-Alexis-Rangel-Nahum_172668', 3.4, 29.0, 2.3),
    ('RANGEL PÉREZ MARÍA TERESA', 'RANGEL PEREZ MARIA TERESA', 'https://misprofesores.com/profesores/Maria-Teresa-Rangel-Perez_181584', 10.0, 100.0, 0.0),
    ('RESENDIZ MUÑOZ ROCIO', 'RESENDIZ MUNOZ ROCIO', 'https://www.misprofesores.com/profesores/Rocio-Resendiz-Munoz_31944', 5.8, 43.0, 5.1),
    ('REYES BERMEJO TLATOANI DE JESUS', 'REYES BERMEJO TLATOANI DE JESUS', 'https://www.misprofesores.com/profesores/TLATOANI-DE-JESUS-REYES-BERMEJO_31985', 6.4, 48.0, 5.2),
    ('REYES VERA ABDIEL', 'REYES VERA ABDIEL', 'https://www.misprofesores.com/profesores/Abdiel-Reyes-Vera_181487', 6.3, 67.0, 4.0),
    ('RIVERA DE LA ROSA MONICA', 'RIVERA DE LA ROSA MONICA', 'https://www.misprofesores.com/profesores/Monica-Rivera-de-la-Rosa_34427', 5.3, 57.0, 1.8),
    ('ROCHA BERNABE MARÍA DEL ROSARIO', 'ROCHA BERNABE MARIA DEL ROSARIO', 'https://misprofesores.com/profesores/ROSARIO-ROCHA-BERNABE_36705', 7.9, 75.0, 4.1),
    ('RODRIGUEZ CASTILLO MIGUEL ANGEL', 'RODRIGUEZ CASTILLO MIGUEL ANGEL', 'https://www.misprofesores.com/profesores/Miguel-Angel-Rodriguez-Castillo_124446', 8.9, 89.0, 1.4),
    ('RODRIGUEZ JORDAN GABRIEL DE JESUS', 'RODRIGUEZ JORDAN GABRIEL DE JESUS', 'https://www.misprofesores.com/profesores/Gabriel-de-Jesus-Rodriguez-Jordan_165125', 6.9, 50.0, 2.3),
    ('RODRIGUEZ ORDAZ MARISOL', 'RODRIGUEZ ORDAZ MARISOL', 'https://www.misprofesores.com/profesores/Marisol-Rodriguez-Ordaz_107759', 6.3, 55.0, 1.9),
    ('RODRIGUEZ SARABIA TANIA', 'RODRIGUEZ SARABIA TANIA', 'https://www.misprofesores.com/profesores/TANIA-RODRIGUEZ-SARABIA_100422', 5.2, 36.0, 2.0),
    ('RODRIGUEZ VILLARREAL JOSE GREGORIO', 'RODRIGUEZ VILLARREAL JOSE GREGORIO', 'https://www.misprofesores.com/profesores/Jose-Gregorio-Rodriguez_173007', 7.8, 75.0, 4.0),
    ('ROJAS MEXICANO ISMAEL', 'ROJAS MEXICANO ISMAEL', 'https://www.misprofesores.com/profesores/Ismael-Rojas-Mexicano_27473', 6.8, 70.0, 1.0),
    ('ROMÁN GODÍNEZ RODRIGO FRANCISCO', 'ROMAN GODINEZ RODRIGO FRANCISCO', 'https://www.misprofesores.com/profesores/Rodrigo-Francisco-Roman-Godinez_181435', 7.3, 67.0, 3.8),
    ('ROMERO HERRERA RODOLFO', 'ROMERO HERRERA RODOLFO', 'https://www.misprofesores.com/profesores/rodolfo-romero-herrera_56142', 5.9, 46.0, 3.6),
    ('ROSAS CARRILLO ARY SHARED', 'ROSAS CARRILLO ARY SHARED', 'https://www.misprofesores.com/profesores/Ary-Shared-Rosas-Castillo_166948', 7.2, 67.0, 1.7),
    ('ROSAS TRIGUEROS JORGE LUIS', 'ROSAS TRIGUEROS JORGE LUIS', 'https://www.misprofesores.com/profesores/Jorge-Luis-Rosas-Mendoza_43076', NULL, NULL, NULL),
    ('RUEDA MELENDEZ JOSE MARCO ANTONIO', 'RUEDA MELENDEZ JOSE MARCO ANTONIO', 'https://misprofesores.com/profesores/MARCO-ANTONIO-RUEDA-MELENDEZ_36697', 7.3, 68.0, 2.2),
    ('RUIZ LEDESMA ELENA FABIOLA', 'RUIZ LEDESMA ELENA FABIOLA', 'https://www.misprofesores.com/profesores/Elena-Fabiola-Ruiz-Ledesma_18618', 7.4, 69.0, 3.1),
    ('SALAS RAMIREZ ISRAEL', 'SALAS RAMIREZ ISRAEL', 'https://misprofesores.com/profesores/Israel-Salas-Ramirez_156308', 7.7, 100.0, 1.0),
    ('SALAZAR RAMIREZ MANUEL', 'SALAZAR RAMIREZ MANUEL', 'https://www.misprofesores.com/profesores/Manuel-Salazar-Ramirez_46659', 7.8, 81.0, 2.8),
    ('SALAZAR URBINA ALVARO', 'SALAZAR URBINA ALVARO', 'https://misprofesores.com/profesores/ALVARO-SALAZAR-URBINA_191568', 6.0, 100.0, 4.0),
    ('SALDÍVAR ALMOREJO MARÍA MAGDALENA', 'SALDIVAR ALMOREJO MARIA MAGDALENA', 'https://www.misprofesores.com/profesores/Maria-Magdalena-Saldivar-Almorejo_177039', 2.4, 0.0, 2.8),
    ('SALINAS CALLEJAS MARÍA DE LOURDES', 'SALINAS CALLEJAS MARIA DE LOURDES', 'https://www.misprofesores.com/profesores/Maria-de-lourdes-callejas-salinas_182584', 8.2, 100.0, 0.0),
    ('SALINAS HERNANDEZ ENCARNACION', 'SALINAS HERNANDEZ ENCARNACION', 'https://www.misprofesores.com/profesores/encarnacion-salinas-hernandez_43174', 6.6, 54.0, 5.7),
    ('SANCHEZ ARROYO JOSE EMILIO', 'SANCHEZ ARROYO JOSE EMILIO', 'https://www.misprofesores.com/profesores/Jose-Emilio-Sanchez-Arroyo_134871', 3.6, 20.0, 3.7),
    ('SANCHEZ BRITO MIGUEL', 'SANCHEZ BRITO MIGUEL', 'https://www.misprofesores.com/profesores/Miguel-Sanchez-Brito_154593', 5.5, 25.0, 5.7),
    ('SANCHEZ CRUZ VIRGINIA', 'SANCHEZ CRUZ VIRGINIA', 'https://www.misprofesores.com/profesores/VIRGINIA-SANCHEZ-CRUZ_32050', 6.1, 51.0, 3.3),
    ('SANCHEZ GARCIA LUZ MARIA', 'SANCHEZ GARCIA LUZ MARIA', 'https://www.misprofesores.com/profesores/Luz-Maria-Sanchez-Garcia_41700', 7.6, 69.0, 1.5),
    ('SANCHEZ GARFIAS Dr. FLAVIO ARTURO', 'SANCHEZ GARFIAS DR. FLAVIO ARTURO', 'https://misprofesores.com/profesores/FLAVIO-ARTURO-SANCHEZ-GARFIAS_40748', 7.8, 75.0, 2.2),
    ('SANCHEZ JUAREZ JOSE', 'SANCHEZ JUAREZ JOSE', 'https://www.misprofesores.com/profesores/Jose-Sanchez-Juarez_105323', 7.7, 100.0, 0.7),
    ('SANCHEZ MANILLA ANGELES ALEJANDRA', 'SANCHEZ MANILLA ANGELES ALEJANDRA', 'https://misprofesores.com/profesores/SANCHEZ-MANILLA-ANGELES-ALEJANDRA_177416', 8.4, 100.0, 2.0),
    ('SANCHEZ MORENO ADRIANA DE LA P', 'SANCHEZ MORENO ADRIANA DE LA P', 'https://www.misprofesores.com/profesores/Adriana-Sanchez-Moreno_38715', 9.4, 94.0, 0.9),
    ('SANCHEZ PALACIOS MARIA SUSANA', 'SANCHEZ PALACIOS MARIA SUSANA', 'https://www.misprofesores.com/profesores/Maria-Susana-Sanchez-Palacios_42022', 5.5, 43.0, 3.7),
    ('SANCHEZ QUINTANILLA GILBERTO', 'SANCHEZ QUINTANILLA GILBERTO', 'https://www.misprofesores.com/profesores/Gilberto-Sanchez-Quintanilla_36963', 6.1, 45.0, 4.9),
    ('SANCHEZ VARGAS PERLA REBECA', 'SANCHEZ VARGAS PERLA REBECA', 'https://www.misprofesores.com/profesores/Sanchez-Vargas-Perla-Rebeca_92539', 7.7, 84.0, 3.3),
    ('SANCHEZ VELEZ RICARDO', 'SANCHEZ VELEZ RICARDO', 'https://www.misprofesores.com/profesores/Ricardo-Sanchez-Velez_166082', 4.9, 27.0, 5.1),
    ('SANTIAGO VALENTIN ERIC', 'SANTIAGO VALENTIN ERIC', 'https://www.misprofesores.com/profesores/Eric-Santiago-Valentin_166233', 8.9, 81.0, 2.8),
    ('SANTILLAN LUNA RAUL', 'SANTILLAN LUNA RAUL', 'https://www.misprofesores.com/profesores/Raul-Santillan-Luna_56290', 7.6, 78.0, 2.9),
    ('SERRANO ROMERO CLAUDIA WENDY', 'SERRANO ROMERO CLAUDIA WENDY', 'https://misprofesores.com/profesores/Claudia-Wendy-Serrano-Romero_189554', 6.7, 67.0, 2.7),
    ('SERRANO TALAMANTES J. FELIX', 'SERRANO TALAMANTES J. FELIX', 'https://misprofesores.com/profesores/J.-FELIX-SERRANO-TALAMANTES_46875', 6.4, 54.0, 3.1),
    ('SILVA MARTINEZ JORGE JAVIER', 'SILVA MARTINEZ JORGE JAVIER', 'https://www.misprofesores.com/profesores/Jorge-Javier-Silva-Martinez_32563', 9.5, 94.0, 1.3),
    ('SILVA SANCHEZ CARLOS', 'SILVA SANCHEZ CARLOS', 'https://www.misprofesores.com/profesores/Carlos-Silva_28421', 6.8, 44.0, 4.9),
    ('SOLORZA GUZMAN MISAEL', 'SOLORZA GUZMAN MISAEL', 'https://www.misprofesores.com/profesores/Misael-Solorza-Guzman_32991', 4.0, 11.0, 5.7),
    ('SOSA ADAN FANNY', 'SOSA ADAN FANNY', 'https://misprofesores.com/profesores/Fanny-Adan-Sosa_135983', 8.8, 88.0, 1.6),
    ('SOTO RAMOS MANUEL ALEJANDRO', 'SOTO RAMOS MANUEL ALEJANDRO', 'https://www.misprofesores.com/profesores/MANUEL-ALEJANDRO-SOTO-RAMOS_28304', 7.3, 78.0, 2.8),
    ('SUAREZ CASTAÑON MIGUEL SANTIAGO', 'SUAREZ CASTANON MIGUEL SANTIAGO', 'https://misprofesores.com/profesores/MIGUEL-SANTIAGO-SUAREZ-CASTANON_33039', 7.4, 68.0, 3.5),
    ('TECLA PARRA ROBERTO', 'TECLA PARRA ROBERTO', 'https://www.misprofesores.com/profesores/Roberto-Tecla-Parra_32018', 7.2, 79.0, 1.5),
    ('TELLEZ BARRERA JUAN CARLOS', 'TELLEZ BARRERA JUAN CARLOS', 'https://www.misprofesores.com/profesores/Juan-Carlos-Tellez-Barrera_113020', 8.6, 82.0, 2.1),
    ('TELLEZ REYES MA. DEL SOCORRO', 'TELLEZ REYES MA. DEL SOCORRO', 'https://www.misprofesores.com/profesores/Maria-del-Socorro-Tellez-Reyes_108013', 9.6, 100.0, 0.2),
    ('TENORIO MARRON MARCO ANTONIO', 'TENORIO MARRON MARCO ANTONIO', 'https://www.misprofesores.com/profesores/Marco-Antonio-Marron-Tenorio_154635', 9.3, 100.0, 1.1),
    ('TESTA NAVA ALEXIS', 'TESTA NAVA ALEXIS', 'https://www.misprofesores.com/profesores/Alexis-Testa-Navas_113459', 5.7, 45.0, 5.1),
    ('TORRES GONZALEZ ENRIQUE', 'TORRES GONZALEZ ENRIQUE', 'https://www.misprofesores.com/profesores/ENRIQUE-TORRES-GONZALEZ_36707', 7.1, 64.0, 0.9),
    ('TORRES RUIZ MIGUEL JESUS', 'TORRES RUIZ MIGUEL JESUS', 'https://misprofesores.com/profesores/Miguel-Jesus-Torres-Ruiz_181485', 9.5, 100.0, 1.0),
    ('URIARTE ARCIA ABRIL VALERIA', 'URIARTE ARCIA ABRIL VALERIA', 'https://misprofesores.com/profesores/Abril-Valeria-Uriarte-Arcia_161631', 9.0, 89.0, 1.1),
    ('VASQUEZ GÓMEZ JUAN IRVING', 'VASQUEZ GOMEZ JUAN IRVING', 'https://misprofesores.com/profesores/Juan-Irving-Vasquez-Gomez_170853', 8.4, 63.0, 2.0),
    ('VAZQUEZ ARREGUIN ROBERTO', 'VAZQUEZ ARREGUIN ROBERTO', 'https://www.misprofesores.com/profesores/Roberto-Vazquez-Arreguin_36420', 6.9, 68.0, 2.1),
    ('VAZQUEZ GONZALEZ LEONOR', 'VAZQUEZ GONZALEZ LEONOR', 'https://misprofesores.com/profesores/Leonor-Vazquez-Gonzalez_36229', 8.0, 91.0, 3.3),
    ('VAZQUEZ ORTIZ MIJAIL', 'VAZQUEZ ORTIZ MIJAIL', 'https://www.misprofesores.com/profesores/Mijail-Vazquez-Ortiz_80630', 7.6, 75.0, 3.8),
    ('VELEZ SALDAÑA ULISES', 'VELEZ SALDANA ULISES', 'https://www.misprofesores.com/profesores/Ulises-Velez-Saldana_31636', 6.1, 47.0, 5.7),
    ('VERA HERNANDEZ GUMERSINDO', 'VERA HERNANDEZ GUMERSINDO', 'https://misprofesores.com/profesores/Gumersindo-Vera-Hernandez_41486', 8.0, 81.0, 1.4),
    ('VILLEGAS NAVARRETE SONIA', 'VILLEGAS NAVARRETE SONIA', 'https://www.misprofesores.com/profesores/Sonia-Villegas-Navarrete_54380', 8.4, 86.0, 2.0),
    ('VIVEROS VELA KARINA', 'VIVEROS VELA KARINA', 'https://www.misprofesores.com/profesores/Karina-Viveros-Vela_18612', 8.3, 86.0, 3.6),
    ('ZAGAL FLORES ROBERTO ESWART', 'ZAGAL FLORES ROBERTO ESWART', 'https://misprofesores.com/profesores/ROBERTO-ESWART-ZAGAL-FLORES_28303', 7.7, 83.0, 3.2),
    ('ZARATE CARDENAS ALEJANDRO', 'ZARATE CARDENAS ALEJANDRO', 'https://www.misprofesores.com/profesores/Alejandro-Zarate-Cardenas_126790', 7.4, 86.0, 1.0)
ON CONFLICT (nombre_norm) DO NOTHING;

-- --- Ofertas y sus sesiones -----------------------------------------
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM1', 'A101', (SELECT id FROM profesor WHERE nombre_norm = 'RUEDA MELENDEZ JOSE MARCO ANTONIO'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM1', 'A102', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ VILLANUEVA MARTHA PATRICIA'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM1', 'A103', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM1', 'A104', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA GUILLEN DIDIER'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM1', 'A105', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ CRUZ MACARIO'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM2', 'A101', (SELECT id FROM profesor WHERE nombre_norm = 'ALCANTARA MENDEZ ALBERTO JESUS'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM2', 'A102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ PALACIOS MARIA SUSANA'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (2, 3), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM2', 'A103', (SELECT id FROM profesor WHERE nombre_norm = 'QUINTANAR GUZMAN ANA CRISTINA'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM2', 'A104', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ARREGUIN ROBERTO'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AM2', 'A105', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ CASTILLO MARCO ANTONIO'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV1', 'A101', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ GARCIA JUAN JESUS'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV1', 'A102', (SELECT id FROM profesor WHERE nombre_norm = 'PACHUCA HERRERA YANIRA'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV1', 'A103', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ TRESS MARIANA'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV1', 'A104', (SELECT id FROM profesor WHERE nombre_norm = 'LEVARIO MEDINA SERGIO'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV1', 'A105', (SELECT id FROM profesor WHERE nombre_norm = 'RANGEL NAHUM CARLOS ALEXIS'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV2', 'A101', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ CASTILLO MARCO ANTONIO'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV2', 'A102', (SELECT id FROM profesor WHERE nombre_norm = 'MONTIEL SANCHEZ ANGEL SALVADOR'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV2', 'A103', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV2', 'A104', (SELECT id FROM profesor WHERE nombre_norm = 'JURADO JIMENEZ ROBERTO'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1AV2', 'A105', (SELECT id FROM profesor WHERE nombre_norm = 'RANGEL NAHUM CARLOS ALEXIS'), '1', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM1', 'B101', (SELECT id FROM profesor WHERE nombre_norm = 'FIGUEROA DEL PRADO FELIPE DE JESUS'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM1', 'B102', (SELECT id FROM profesor WHERE nombre_norm = 'HERRERA YANEZ CRISPIN'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM1', 'B103', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ LUQUE DIANA'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM1', 'B104', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ARREGUIN ROBERTO'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM1', 'B105', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS HERNANDEZ ENCARNACION'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM1', 'B106', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ PERALES JOSE CRUZ'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM2', 'B101', (SELECT id FROM profesor WHERE nombre_norm = 'SUAREZ CASTANON MIGUEL SANTIAGO'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM2', 'B102', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ VILLANUEVA MARTHA PATRICIA'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (2, 4), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM2', 'B103', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM2', 'B104', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA GUILLEN DIDIER'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM2', 'B105', (SELECT id FROM profesor WHERE nombre_norm = 'MUNOZ SALAZAR LAURA'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BM2', 'B106', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ CRUZ VIRGINIA'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV1', 'B101', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ GARCIA JUAN JESUS'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV1', 'B102', (SELECT id FROM profesor WHERE nombre_norm = 'LUCIO PENA PERLA CECILIA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV1', 'B103', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV1', 'B104', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MERAZ YESICA SONIA'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV1', 'B105', (SELECT id FROM profesor WHERE nombre_norm = 'LEVARIO MEDINA SERGIO'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV1', 'B106', (SELECT id FROM profesor WHERE nombre_norm = 'ESTRADA ELIZALDE SERAFIN'), '1', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV2', 'B101', (SELECT id FROM profesor WHERE nombre_norm = 'DE LA O TORRES SAUL'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV2', 'B102', (SELECT id FROM profesor WHERE nombre_norm = 'NAVA LARA JOEL'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 5), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV2', 'B103', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ TRESS MARIANA'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV2', 'B104', (SELECT id FROM profesor WHERE nombre_norm = 'LEVARIO MEDINA SERGIO'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV2', 'B105', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 5), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1BV2', 'B106', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ PERALES JOSE CRUZ'), '1', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM1', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'RESENDIZ MUNOZ ROCIO'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM1', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ GONZALEZ LEONOR'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM1', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES FUENTES NARIA ADRIANA'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM1', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ VILLARREAL JOSE GREGORIO'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM1', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ MORENO ADRIANA DE LA P'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM2', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'PAREDES CADENA MYRIAM NOEMI'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM2', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ PALACIOS MARIA SUSANA'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (3, 4), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM2', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VARGAS PERLA REBECA'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM2', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VELEZ RICARDO'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM2', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '1', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM3', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'FRANCO MARTINEZ EDGARDO ADRIAN'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM3', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VARGAS PERLA REBECA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (4, 4), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM3', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'ARCOS DIAZ ELSA LETICIA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM3', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ TRUJILLO MIGUEL ANGEL'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM3', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM4', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'FIGUEROA DEL PRADO FELIPE DE JESUS'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM4', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'MOSSO GARCIA M. EN C. IVAN GIOVANNY'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (2, 4), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM4', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VARGAS PERLA REBECA'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM4', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ CARRERA BENJAMIN'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM4', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ REYES MA. DEL SOCORRO'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM5', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'RESENDIZ MUNOZ ROCIO'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM5', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VARGAS PERLA REBECA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM5', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES VILLA CLAUDIA JISELA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM5', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VELEZ RICARDO'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM5', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ REYES MA. DEL SOCORRO'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM6', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'DAVALOS LOPEZ JOSE CARLOS'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM6', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'HERRERA YANEZ CRISPIN'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM6', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES VILLA CLAUDIA JISELA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM6', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VELEZ RICARDO'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM6', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'ARREDONDO SANCHEZ ANA LAURA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM7', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'DAVALOS LOPEZ JOSE CARLOS'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM7', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'REYES BERMEJO TLATOANI DE JESUS'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (2, 2), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM7', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ VELEZ RICARDO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM7', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ VILLARREAL JOSE GREGORIO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM8', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES FUENTES NARIA ADRIANA'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CM9', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA BLANQUEL CLAUDIA'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV1', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'ROMAN GODINEZ RODRIGO FRANCISCO'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV1', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'BUITRON DAMASO ISRAEL'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (2, 8), (3, 8), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV1', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV1', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'MANZANILLA GRANADOS HECTOR MANUEL'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV1', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'RANGEL PEREZ MARIA TERESA'), '1', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV2', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ ROMERO TONAHTIU ARTURO'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV2', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'LUCIO PENA PERLA CECILIA'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (2, 9), (4, 6), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV2', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV2', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'MANZANILLA GRANADOS HECTOR MANUEL'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV2', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'LAZCANO XOXOTLA LAURA'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV3', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ GARFIAS DR. FLAVIO ARTURO'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV3', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'LUCIO PENA PERLA CECILIA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 6), (2, 7), (3, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV3', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SOLORZA GUZMAN MISAEL'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV3', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'LEON HERNANDEZ MIGUEL ABEL'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV3', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'LAZCANO XOXOTLA LAURA'), '1', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV4', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV4', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'MONTIEL SANCHEZ ANGEL SALVADOR'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (2, 5), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV4', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'JURADO JIMENEZ ROBERTO'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV4', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ HUERTA CLAUDIA CELIA'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV4', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ TRESS MARIANA'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV5', 'C101', (SELECT id FROM profesor WHERE nombre_norm = 'SANTILLAN LUNA RAUL'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (2, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV5', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'BUITRON DAMASO ISRAEL'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 9), (3, 9), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV5', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'DOMINGUEZ HERNANDEZ SAMUEL'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV5', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ HUERTA CLAUDIA CELIA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV5', 'C105', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '1', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV6', 'C102', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MERAZ YESICA SONIA'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV6', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'SOLORZA GUZMAN MISAEL'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV6', 'C104', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '1', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '1CV7', 'C103', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANCHEZ HUGO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM1', 'A201', (SELECT id FROM profesor WHERE nombre_norm = 'SUAREZ CASTANON MIGUEL SANTIAGO'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM1', 'A202', (SELECT id FROM profesor WHERE nombre_norm = 'ARCOS DIAZ ELSA LETICIA'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM1', 'A203', (SELECT id FROM profesor WHERE nombre_norm = 'ORTEGA GONZALEZ JEAN MIA'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM1', 'A204', (SELECT id FROM profesor WHERE nombre_norm = 'CARBALLO JIMENEZ JUAN MANUEL'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (4, 4), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM1', 'A205', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ TENORIO RAFAEL'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM2', 'A201', (SELECT id FROM profesor WHERE nombre_norm = 'RUEDA MELENDEZ JOSE MARCO ANTONIO'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM2', 'A202', (SELECT id FROM profesor WHERE nombre_norm = 'REYES BERMEJO TLATOANI DE JESUS'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM2', 'A203', (SELECT id FROM profesor WHERE nombre_norm = 'ORTEGA GONZALEZ JEAN MIA'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM2', 'A204', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ GONZALEZ LEONOR'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (3, 4), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AM2', 'A205', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ TENORIO RAFAEL'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV1', 'A201', (SELECT id FROM profesor WHERE nombre_norm = 'PORTILLO CEDILLO MANUEL'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV1', 'A202', (SELECT id FROM profesor WHERE nombre_norm = 'ORTUNO ARAUJO JESUS'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV1', 'A203', (SELECT id FROM profesor WHERE nombre_norm = 'MORAN RUIZ ROBERTO'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV1', 'A204', (SELECT id FROM profesor WHERE nombre_norm = 'DOMINGUEZ HERNANDEZ SAMUEL'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (2, 5), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV1', 'A205', (SELECT id FROM profesor WHERE nombre_norm = 'VILLEGAS NAVARRETE SONIA'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV2', 'A201', (SELECT id FROM profesor WHERE nombre_norm = 'CARMONA GARCIA ENRIQUE ALFONSO'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV2', 'A202', (SELECT id FROM profesor WHERE nombre_norm = 'ORTUNO ARAUJO JESUS'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2AV2', 'A204', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MERAZ YESICA SONIA'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 5), (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM1', 'B201', (SELECT id FROM profesor WHERE nombre_norm = 'RUEDA MELENDEZ JOSE MARCO ANTONIO'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM1', 'B202', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ CISNEROS ALEJANDRO'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM1', 'B203', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR SANCHEZ FERNANDO'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM1', 'B204', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ VASQUEZ CESAR'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM1', 'B205', (SELECT id FROM profesor WHERE nombre_norm = 'VERA HERNANDEZ GUMERSINDO'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM1', 'B206', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ JAIME JOSEFINA'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM2', 'B201', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '1', '114')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM2', 'B202', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ SANCHEZ JOSE MANUEL'), '1', '114')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM2', 'B203', (SELECT id FROM profesor WHERE nombre_norm = 'MUJICA ASCENCIO CESAR'), '1', '114')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM2', 'B204', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ VASQUEZ CESAR'), '1', '114')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM2', 'B205', (SELECT id FROM profesor WHERE nombre_norm = 'VERA HERNANDEZ GUMERSINDO'), '1', '114')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BM2', 'B206', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ JAIME JOSEFINA'), '1', '114')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV1', 'B201', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ ROMERO TONAHTIU ARTURO'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV1', 'B202', (SELECT id FROM profesor WHERE nombre_norm = 'LEAL PACHECO CHRISTIAN RENE'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV1', 'B203', (SELECT id FROM profesor WHERE nombre_norm = 'BARRON VERA JOSUE EMANUEL'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV1', 'B204', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV1', 'B205', (SELECT id FROM profesor WHERE nombre_norm = 'OLALDE MOGOLLAN NORMA'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV1', 'B206', (SELECT id FROM profesor WHERE nombre_norm = 'ESTRADA ELIZALDE SERAFIN'), '1', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV2', 'B202', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2BV2', 'B204', (SELECT id FROM profesor WHERE nombre_norm = 'LEON HERNANDEZ MIGUEL ABEL'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM1', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM1', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN AGUILAR FLORENCIO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM1', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'VIVEROS VELA KARINA'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM1', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS HERNANDEZ ENCARNACION'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM1', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'ARREDONDO SANCHEZ ANA LAURA'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM1', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO MARRUFO JUAN ANTONIO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM2', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'FRANCO MARTINEZ EDGARDO ADRIAN'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM2', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GONZALEZ ANGEL'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM2', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'RUIZ LEDESMA ELENA FABIOLA'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM2', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM2', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'OLALDE MOGOLLAN NORMA'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM2', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'GALINANES RODRIGUEZ MARIA GABRIELA'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM3', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'FRANCO MARTINEZ EDGARDO ADRIAN'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM3', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ SANCHEZ JOSE MANUEL'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM3', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM3', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CORREA COYAC DAVID'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (4, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM3', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ ARROYO JOSE EMILIO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM3', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO MUNOZ MIGUEL ANGEL'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM4', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM4', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ CISNEROS ALEJANDRO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM4', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM4', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'MUNOZ SALAZAR LAURA'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (2, 4), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM4', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ ARROYO JOSE EMILIO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM4', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'TORRES GONZALEZ ENRIQUE'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM5', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM5', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'CANEDO SUAREZ LETICIA'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM5', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CEBALLOS SEBASTIAN RICARDO'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM5', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'CENTENO ARRAZOLA MARIA SOLEDAD'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM5', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'TORRES GONZALEZ ENRIQUE'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM6', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM6', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GONZALEZ ANGEL'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM6', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'VIVEROS VELA KARINA'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM6', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ MORENO ADRIANA DE LA P'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CM6', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO MARRUFO JUAN ANTONIO'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV1', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'CARMONA GARCIA ENRIQUE ALFONSO'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV1', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ MEJIA DARWIN'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV1', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ LEON CARLOS'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV1', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'ESQUIVEL CENTENO JOSE ARMANDO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (2, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV1', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ PERALES JOSE CRUZ'), '1', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV2', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MENDEZ ANA BELEM'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV2', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'NAVA LARA JOEL'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV2', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ LEON CARLOS'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV2', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'CORREA COYAC DAVID'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (4, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV2', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CABRERA CHAVEZ GLORIA LOURDES'), '1', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV3', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ CASTILLO MARCO ANTONIO'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV3', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'NAVA LARA JOEL'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV3', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV3', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'DOMINGUEZ HERNANDEZ SAMUEL'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (4, 4), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV3', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SILVA OSCAR ALONSO'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV3', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'VILLEGAS NAVARRETE SONIA'), '1', '012')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV4', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'MOSCOSO MALAGON YOSAFAT'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV4', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ VILLARREAL JOSE GREGORIO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV4', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ ROJAS JORGE ALBERTO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV4', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'LEVARIO MEDINA SERGIO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV4', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SILVA OSCAR ALONSO'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV4', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'CABRERA CHAVEZ GLORIA LOURDES'), '1', '013')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV5', 'C201', (SELECT id FROM profesor WHERE nombre_norm = 'CARMONA GARCIA ENRIQUE ALFONSO'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV5', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MERAZ YESICA SONIA'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV5', 'C203', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV5', 'C204', (SELECT id FROM profesor WHERE nombre_norm = 'ESQUIVEL CENTENO JOSE ARMANDO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8), (5, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV5', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV5', 'C206', (SELECT id FROM profesor WHERE nombre_norm = 'ESTRADA ELIZALDE SERAFIN'), '1', '014')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV6', 'C202', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ MEJIA DARWIN'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '2CV6', 'C205', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM1', 'A301', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ GARCIA LUZ MARIA'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM1', 'A302', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR VELAZQUEZ DANIEL'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM1', 'A303', (SELECT id FROM profesor WHERE nombre_norm = 'VELEZ SALDANA ULISES'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM1', 'A304', (SELECT id FROM profesor WHERE nombre_norm = 'PACHUCA HERRERA YANIRA'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 2), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM1', 'A305', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ ALDANA EDUARDO'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 5), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM1', 'A306', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ CRUZ VIRGINIA'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM2', 'A301', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM2', 'A302', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ MORALES MARIO AUGUSTO'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM2', 'A303', (SELECT id FROM profesor WHERE nombre_norm = 'OCOTITLA ROJAS NANCY'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM2', 'A304', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ RAMIREZ JAZMIN ADRIANA'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM2', 'A305', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIGOZA CAMPOS M. EN C. ANDRES'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (3, 5), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AM2', 'A306', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ JAIME JOSEFINA'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AV1', 'A301', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AV1', 'A302', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AV1', 'A303', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AV1', 'A304', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AV1', 'A305', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (3, 5), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AV1', 'A306', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES DELGADO RAQUEL'), '2', '203')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3AV2', 'A303', (SELECT id FROM profesor WHERE nombre_norm = 'CATALAN SALGADO EDGAR ARMANDO'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM1', 'B301', (SELECT id FROM profesor WHERE nombre_norm = 'FRANCO MARTINEZ EDGARDO ADRIAN'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM1', 'B302', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ JUAREZ JOSE'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM1', 'B303', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM1', 'B304', (SELECT id FROM profesor WHERE nombre_norm = 'CHAVARRIA BAEZ LORENA'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM1', 'B305', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ RODRIGUEZ CLAUDIA ALEJANDRA'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM1', 'B306', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ ALBARRAN GISELA'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM2', 'B301', (SELECT id FROM profesor WHERE nombre_norm = 'LUNA BENOSO BENJAMIN'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM2', 'B302', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES RODRIGUEZ URSULA SAMANTHA'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM2', 'B303', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA BLANQUEL CLAUDIA'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM2', 'B304', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ RUBIO ERIKA'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM2', 'B305', (SELECT id FROM profesor WHERE nombre_norm = 'TESTA NAVA ALEXIS'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BM2', 'B306', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ MARTINEZ ELIA TZINDEJHE'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV1', 'B301', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA FLORIANO ANDRES'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV1', 'B302', (SELECT id FROM profesor WHERE nombre_norm = 'DE LA O TORRES SAUL'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV1', 'B303', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV1', 'B304', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV1', 'B305', (SELECT id FROM profesor WHERE nombre_norm = 'BARRALES LOPEZ ANA LUZ'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV1', 'B306', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ VERA SANDRA MERCEDES'), '2', '204')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV2', 'B301', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV2', 'B303', (SELECT id FROM profesor WHERE nombre_norm = 'ZARATE CARDENAS ALEJANDRO'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV2', 'B304', (SELECT id FROM profesor WHERE nombre_norm = 'CATALAN SALGADO EDGAR ARMANDO'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3BV2', 'B305', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ RUIZ RENE BALTAZAR'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM1', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO RICARDO FELIPE'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM1', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'DAVALOS LOPEZ JOSE CARLOS'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM1', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA MARTINEZ JORGE JAVIER'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM1', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'TESTA NAVA ALEXIS'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM1', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'ALCANTARA MENDEZ ALBERTO JESUS'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM1', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'OCOTITLA ROJAS NANCY'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM1', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'GALINANES RODRIGUEZ MARIA GABRIELA'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM2', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO RICARDO FELIPE'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM2', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ CASTILLO MIGUEL ANGEL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM2', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'MIGUEL PILAR ZELIN'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM2', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM2', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'CANCINO CALDERON SERGIO'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM2', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'CHAVARRIA BAEZ LORENA'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM2', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'AGUSTIN DOMINGUEZ VERONICA'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM3', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO SANDRA'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM3', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'CORTES DAVALOS ANDRES'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM3', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA MARTINEZ JORGE JAVIER'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM3', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM3', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'FIGUEROA DEL PRADO FELIPE DE JESUS'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM3', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'GALEANA CHAVEZ M. EN A.P. MARIA DEL ROSARIO'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM3', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'MENDOZA MACIAS ELBA'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM4', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ GARCIA LUZ MARIA'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM4', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ JUAREZ JOSE'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM4', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'CARBALLO JIMENEZ JUAN MANUEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM4', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'MUJICA ASCENCIO CESAR'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM4', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'ALMAZAN FARFAN ROCIO'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM4', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'MELARA ABARCA REYNA ELIA'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM4', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'MENDOZA MACIAS ELBA'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM5', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ CASTILLO MIGUEL ANGEL'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CM5', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'ALMAZAN FARFAN ROCIO'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV1', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA FLORIANO ANDRES'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV1', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV1', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SALAZAR RAMIREZ MANUEL'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV1', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'SOTO RAMOS MANUEL ALEJANDRO'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV1', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GUERRERO JOSE ALFREDO'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV1', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV1', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES DELGADO RAQUEL'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV2', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MENDEZ ANA BELEM'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV2', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV2', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'SALAZAR RAMIREZ MANUEL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV2', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'SANTILLAN LUNA RAUL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV2', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV2', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'GALINANES RODRIGUEZ MARIA GABRIELA'), '2', '207')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV3', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV3', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES RODRIGUEZ URSULA SAMANTHA'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV3', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ CASTILLO JESUS ROBERTO'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV3', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV3', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'SANTILLAN LUNA RAUL'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV3', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'GALEANA CHAVEZ M. EN A.P. MARIA DEL ROSARIO'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV3', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '2', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV4', 'C301', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA FLORIANO ANDRES'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV4', 'C302', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ HERNANDEZ GUADALUPE ANA GABRIELA'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV4', 'C303', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV4', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'BARRON VERA JOSUE EMANUEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV4', 'C305', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ORTIZ MIJAIL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV4', 'C306', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV4', 'C307', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '2', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '3CV5', 'C304', (SELECT id FROM profesor WHERE nombre_norm = 'BARRALES LOPEZ ANA LUZ'), '1', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM1', 'A401', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM1', 'A402', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ TORRES BENJAMIN'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM1', 'A403', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ GOMEZ ALEJANDRO'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM1', 'A404', (SELECT id FROM profesor WHERE nombre_norm = 'SALAZAR URBINA ALVARO'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 4), (3, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM1', 'A405', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ RAMIREZ JAZMIN ADRIANA'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM2', 'A401', (SELECT id FROM profesor WHERE nombre_norm = 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM2', 'A402', (SELECT id FROM profesor WHERE nombre_norm = 'IBANEZ ZAMORA LUIS ALBERTO'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM2', 'A403', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AM2', 'A406', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ ALBARRAN GISELA'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AV1', 'A401', (SELECT id FROM profesor WHERE nombre_norm = 'SOTO RAMOS MANUEL ALEJANDRO'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AV1', 'A402', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ TORRES BENJAMIN'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AV1', 'A403', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GUITRON SANDRA LUZ'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AV1', 'A404', (SELECT id FROM profesor WHERE nombre_norm = 'BOTELLO CASTILLO ALEJANDRO'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (2, 5), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AV1', 'A405', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 5), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4AV1', 'A406', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM1', 'B401', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ CRUZ MACARIO'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM1', 'B402', (SELECT id FROM profesor WHERE nombre_norm = 'CHAVEZ LIMA EDUARDO'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM1', 'B403', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ CARRERA BENJAMIN'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM1', 'B404', (SELECT id FROM profesor WHERE nombre_norm = 'OLMEDO AGUIRRE JOSE OSCAR'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM1', 'B405', (SELECT id FROM profesor WHERE nombre_norm = 'MENDEZ SEGUNDO LAURA'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM1', 'B406', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ MEZA MARIA ELENA'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM2', 'B401', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ CRUZ MACARIO'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM2', 'B402', (SELECT id FROM profesor WHERE nombre_norm = 'CHAVEZ LIMA EDUARDO'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM2', 'B403', (SELECT id FROM profesor WHERE nombre_norm = 'AVILA SANCHEZ CRISTHIAN ALEJANDRO'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM2', 'B404', (SELECT id FROM profesor WHERE nombre_norm = 'ENRIQUEZ ZARATE DR. JOSE ASUNCION'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM2', 'B405', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ RUIZ GABRIELA DE JESUS'), '2', '002')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BM2', 'B406', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ MEZA MARIA ELENA'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BV1', 'B401', (SELECT id FROM profesor WHERE nombre_norm = 'CATALAN SALGADO EDGAR ARMANDO'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BV1', 'B402', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BV1', 'B403', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ CASTILLO JESUS ROBERTO'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BV1', 'B404', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS CALLEJAS MARIA DE LOURDES'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BV1', 'B405', (SELECT id FROM profesor WHERE nombre_norm = 'MELARA ABARCA REYNA ELIA'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4BV1', 'B406', (SELECT id FROM profesor WHERE nombre_norm = 'DE LA O TORRES SAUL'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM1', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MARTINEZ GENARO'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM1', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GARCIA CESAR ROMAN'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM1', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN AGUILAR FLORENCIO'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM1', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'TESTA NAVA ALEXIS'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM1', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'DURAN CAMARILLO EDMUNDO RENE'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM1', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM1', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'QUINTERO TELLEZ ROLANDO'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM2', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MARTINEZ GENARO'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM2', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'CANEDO SUAREZ LETICIA'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM2', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ TRUJILLO MIGUEL ANGEL'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM2', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'MUJICA ASCENCIO CESAR'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM2', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ DIAZ JUAN CARLOS'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM2', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'RIVERA DE LA ROSA MONICA'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM2', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'FRANCO MARTINEZ EDGARDO ADRIAN'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM3', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM3', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GARCIA CESAR ROMAN'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM3', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES ESPINOSA LUIS MOCTEZUMA'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM3', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'GALICIA MEJIA RUBEN'), '2', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM3', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ BARRERA JUAN CARLOS'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM3', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA CORTES ROCIO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM4', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'ALBORTANTE MORATO CECILIA'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM4', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES ESPINOSA LUIS MOCTEZUMA'), '2', '206')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM4', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ RODRIGUEZ CLAUDIA ALEJANDRA'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM4', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'DURAN CAMARILLO EDMUNDO RENE'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM4', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'ESCAMILLA MIRANDA PATRICIA'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM4', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'IBANEZ ZAMORA LUIS ALBERTO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM5', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'RUIZ LEDESMA ELENA FABIOLA'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM5', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ DIAZ JUAN CARLOS'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM5', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'ESCAMILLA MIRANDA PATRICIA'), '1', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM6', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GARCIA CESAR ROMAN'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CM6', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ARREGUIN ROBERTO'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV1', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'MOSCOSO MALAGON YOSAFAT'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV1', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'MONTIEL SANCHEZ ANGEL SALVADOR'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV1', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES MERAZ YESICA SONIA'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV1', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'PASTRANA FERNANDEZ CARLOS JESUS'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV1', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'VAZQUEZ ORTIZ MIJAIL'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV1', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'VELEZ SALDANA ULISES'), '2', '003')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV1', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'SALAS RAMIREZ ISRAEL'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV2', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'CAMACHO VAZQUEZ VANESSA ALEJANDRA'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV2', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ NUNO JESUS ALFREDO'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV2', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO MARTINEZ MIGUEL ANGEL'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV2', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ AGUILAR JOSE LUIS'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV2', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GUITRON SANDRA LUZ'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV2', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ BENITEZ JOSE ALFREDO'), '2', '004')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV3', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'CAMACHO VAZQUEZ VANESSA ALEJANDRA'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV3', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ VILLARREAL JOSE GREGORIO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV3', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ LEYVA LUIS OCTAVIO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV3', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GUERRERO JOSE ALFREDO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV3', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'SOTO RAMOS MANUEL ALEJANDRO'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV3', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ DE LOS SANTOS MONDRAGON TANIBET'), '2', '005')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV4', 'C401', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV4', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'LEAL PACHECO CHRISTIAN RENE'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV4', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'CEBALLOS SEBASTIAN RICARDO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV4', 'C404', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ LEYVA LUIS OCTAVIO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV4', 'C405', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ GUERRERO JOSE ALFREDO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV4', 'C406', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS CALLEJAS MARIA DE LOURDES'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV4', 'C407', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ BENITEZ JOSE ALFREDO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV5', 'C402', (SELECT id FROM profesor WHERE nombre_norm = 'SANTIAGO VALENTIN ERIC'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '4CV5', 'C403', (SELECT id FROM profesor WHERE nombre_norm = 'LEAL PACHECO CHRISTIAN RENE'), '2', '007')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AM1', 'A501', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA MENDOZA CONSUELO VARINIA'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AM1', 'A502', (SELECT id FROM profesor WHERE nombre_norm = 'REYES VERA ABDIEL'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AM1', 'A503', (SELECT id FROM profesor WHERE nombre_norm = 'BOTELLO CASTILLO ALEJANDRO'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AM1', 'A504', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ GOMEZ ALEJANDRO'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AM1', 'A505', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANCHEZ HUGO'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (2, 5), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AM1', 'A506', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ GUZMAN ALICIA MARCELA'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AV1', 'A501', (SELECT id FROM profesor WHERE nombre_norm = 'MOLINA PEREZ DANIEL'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AV1', 'A502', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES ESTRADA ITURIEL ENRIQUE'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AV1', 'A503', (SELECT id FROM profesor WHERE nombre_norm = 'ZAGAL FLORES ROBERTO ESWART'), '2', '205')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AV1', 'A504', (SELECT id FROM profesor WHERE nombre_norm = 'RANGEL NAHUM CARLOS ALEXIS'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (4, 4), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AV1', 'A505', (SELECT id FROM profesor WHERE nombre_norm = 'ROMAN GODINEZ RODRIGO FRANCISCO'), '1', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (3, 4), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5AV1', 'A506', (SELECT id FROM profesor WHERE nombre_norm = 'SALDIVAR ALMOREJO MARIA MAGDALENA'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM1', 'B501', (SELECT id FROM profesor WHERE nombre_norm = 'REYES VERA ABDIEL'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM1', 'B502', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO TALAMANTES J. FELIX'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM1', 'B503', (SELECT id FROM profesor WHERE nombre_norm = 'LUNA BENOSO BENJAMIN'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM1', 'B504', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO CABRERA GELACIO'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM1', 'B505', (SELECT id FROM profesor WHERE nombre_norm = 'ROSAS TRIGUEROS JORGE LUIS'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM1', 'B506', (SELECT id FROM profesor WHERE nombre_norm = 'MORENO GALVAN ELIZABETH'), '4', '010')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM2', 'B501', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA MENDOZA CONSUELO VARINIA'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM2', 'B502', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO TALAMANTES J. FELIX'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM2', 'B503', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ GARCIA LUZ MARIA'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM2', 'B504', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ ALDANA ALFONSO'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM2', 'B505', (SELECT id FROM profesor WHERE nombre_norm = 'PESCADOR ROJAS MIRIAM'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BM2', 'B506', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA SALAS HORACIO ALBERTO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BV1', 'B501', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ GARFIAS DR. FLAVIO ARTURO'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BV1', 'B502', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GUITRON SANDRA LUZ'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BV1', 'B503', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ OLVERA LUIS ENRIQUE'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BV1', 'B504', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ TOALA IVAN'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BV1', 'B505', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ MARTINEZ GENARO'), '1', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5BV1', 'B506', (SELECT id FROM profesor WHERE nombre_norm = 'FLORES ESTRADA ITURIEL ENRIQUE'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM1', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIGOZA CAMPOS M. EN C. ANDRES'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM1', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'PUEBLA LOMAS JAIME HUGO'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM1', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ MAYORGA MARGARITA ELIZABETH'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM1', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ORTEGA GONZALEZ RUBEN'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM1', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ RUIZ GABRIELA DE JESUS'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM1', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'AGUSTIN DOMINGUEZ VERONICA'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM1', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'HENESTROSA CARRASCO LETICIA'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM2', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM2', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ TOALA IVAN'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM2', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'LERMA MAGANA CARLOS'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM2', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ROCHA BERNABE MARIA DEL ROSARIO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM2', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'ROJAS MEXICANO ISMAEL'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM2', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN FLORES JESSIE PAULINA'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM2', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'ALCARAZ TORRES JUAN JESUS'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM3', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ JUAREZ JOSE'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM3', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'LERMA MAGANA CARLOS'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM3', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'MUJICA ASCENCIO CESAR'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM3', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'CANCINO CALDERON SERGIO'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM3', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO CASTILLO IDALIA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM3', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'AGUSTIN DOMINGUEZ VERONICA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM3', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'ALCARAZ TORRES JUAN JESUS'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM4', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'TECLA PARRA ROBERTO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM4', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'GUTIERREZ ALDANA EDUARDO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM4', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'GOMEZ MAYORGA MARGARITA ELIZABETH'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM4', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ALCANTARA MENDEZ ALBERTO JESUS'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM4', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'VELEZ SALDANA ULISES'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM4', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN FLORES JESSIE PAULINA'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM4', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'CORTEZ DUARTE NIDIA ASUNCION'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM5', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ TOALA IVAN'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM5', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'CASTILLO CABRERA GELACIO'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CM5', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ QUINTANILLA GILBERTO'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV1', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'ROMAN GODINEZ RODRIGO FRANCISCO'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV1', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'ARZATE GORDILLO JACQUELINE'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV1', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'PASTRANA FERNANDEZ CARLOS JESUS'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV1', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ AGUILAR JOSE LUIS'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV1', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV1', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'CABRERA CHAVEZ GLORIA LOURDES'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV1', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ QUINTANILLA GILBERTO'), '3', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV2', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ BRITO MIGUEL'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV2', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'FERNANDEZ VAZQUEZ ALFONSO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV2', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'IBANEZ ZAMORA LUIS ALBERTO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV2', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES DE ANDA ISMAEL'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV2', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV2', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA SANCHEZ CARLOS'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV2', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'HENESTROSA CARRASCO LETICIA'), '3', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV3', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'PORTILLO CEDILLO MANUEL'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV3', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'ARZATE GORDILLO JACQUELINE'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV3', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'LINARES VALLEJO ERICK EUGENIO'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV3', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'ROCHA BERNABE MARIA DEL ROSARIO'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV3', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'CALDERON SAMBARINO MARIA JULIA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV3', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'HENESTROSA CARRASCO LETICIA'), '3', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV4', 'C501', (SELECT id FROM profesor WHERE nombre_norm = 'CARMONA GARCIA ENRIQUE ALFONSO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV4', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'LINARES VALLEJO ERICK EUGENIO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV4', 'C503', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES CRUZ JUAN CARLOS'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV4', 'C504', (SELECT id FROM profesor WHERE nombre_norm = 'CERVANTES DE ANDA ISMAEL'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV4', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV4', 'C506', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ ORDAZ MARISOL'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV4', 'C507', (SELECT id FROM profesor WHERE nombre_norm = 'PUEBLA LOMAS JAIME HUGO'), '3', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV5', 'C502', (SELECT id FROM profesor WHERE nombre_norm = 'LINARES VALLEJO ERICK EUGENIO'), '2', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '5CV5', 'C505', (SELECT id FROM profesor WHERE nombre_norm = 'ROSAS CARRILLO ARY SHARED'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AM1', 'A601', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ GAMBINO JOEL OMAR'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AM1', 'A602', (SELECT id FROM profesor WHERE nombre_norm = 'SANCHEZ MANILLA ANGELES ALEJANDRA'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AM1', 'A603', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA BLANQUEL CLAUDIA'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AM1', 'A604', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA BLANQUEL CLAUDIA'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AM1', 'A620', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ GOMEZ ALEJANDRO'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AM1', 'A627', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA CORTES ROCIO'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AM2', 'A626', (SELECT id FROM profesor WHERE nombre_norm = 'TORRES RUIZ MIGUEL JESUS'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AV1', 'A601', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ CASTILLO MARCO ANTONIO'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AV1', 'A602', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ HERNANDEZ GUADALUPE ANA GABRIELA'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AV1', 'A603', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANCHEZ HUGO'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AV1', 'A604', (SELECT id FROM profesor WHERE nombre_norm = 'DONG _ SHIHAI'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AV1', 'A624', (SELECT id FROM profesor WHERE nombre_norm = 'ROSAS CARRILLO ARY SHARED'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6AV1', 'A631', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ JORDAN GABRIEL DE JESUS'), '3', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM1', 'B601', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM1', 'B602', (SELECT id FROM profesor WHERE nombre_norm = 'CAMACHO VAZQUEZ VANESSA ALEJANDRA'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM1', 'B603', (SELECT id FROM profesor WHERE nombre_norm = 'CARRETO ARELLANO CHADWICK'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM1', 'B604', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM1', 'B642', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA SALAS HORACIO ALBERTO'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM1', 'B643', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ CRUZ MACARIO'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM2', 'B601', (SELECT id FROM profesor WHERE nombre_norm = 'IBANEZ ZAMORA LUIS ALBERTO'), '3', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM2', 'B602', (SELECT id FROM profesor WHERE nombre_norm = 'VASQUEZ GOMEZ JUAN IRVING'), '3', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM2', 'B603', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO CASTILLO IDALIA'), '3', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM2', 'B604', (SELECT id FROM profesor WHERE nombre_norm = 'SALDIVAR ALMOREJO MARIA MAGDALENA'), '3', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM2', 'B645', (SELECT id FROM profesor WHERE nombre_norm = 'REYES VERA ABDIEL'), '3', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BM2', 'B650', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO CASTILLO IDALIA'), '3', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BV1', 'B601', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ BENITEZ JOSE ALFREDO'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BV1', 'B602', (SELECT id FROM profesor WHERE nombre_norm = 'DE LA O TORRES SAUL'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BV1', 'B603', (SELECT id FROM profesor WHERE nombre_norm = 'BLANCO ALMAZAN IVAN EDUARDO'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BV1', 'B604', (SELECT id FROM profesor WHERE nombre_norm = 'SALDIVAR ALMOREJO MARIA MAGDALENA'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BV1', 'B641', (SELECT id FROM profesor WHERE nombre_norm = 'PAREDES CADENA MYRIAM NOEMI'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6BV1', 'B648', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ TORRES BENJAMIN'), '3', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM1', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR VELAZQUEZ DANIEL'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM1', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'AGUILAR SANCHEZ FERNANDO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM1', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MARQUEZ ARREGUIN GUILLERMO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM1', 'C610', (SELECT id FROM profesor WHERE nombre_norm = 'CORTEZ DUARTE NIDIA ASUNCION'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM1', 'C616', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM1', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'ROJAS MEXICANO ISMAEL'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM1', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'MORENO CERVANTES AXEL ERNESTO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM2', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'ROMERO HERRERA RODOLFO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM2', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM2', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MARQUEZ ARREGUIN GUILLERMO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM2', 'C605', (SELECT id FROM profesor WHERE nombre_norm = 'CORDERO LOPEZ MARTHA ROSA'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM2', 'C607', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ BARRERA JUAN CARLOS'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM2', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'CORDERO LOPEZ MARTHA ROSA'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM2', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'MORENO CERVANTES AXEL ERNESTO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM3', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ CARLIN EFREN'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM3', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM3', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM3', 'C604', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM3', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'ROJAS MEXICANO ISMAEL'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM3', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM4', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ RUIZ GABRIELA DE JESUS'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM4', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'HERNANDEZ SECUNDINO JOSE CELESTINO ELIAS'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM4', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM4', 'C611', (SELECT id FROM profesor WHERE nombre_norm = 'REYES VERA ABDIEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM4', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'VELEZ SALDANA ULISES'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM4', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM5', 'C606', (SELECT id FROM profesor WHERE nombre_norm = 'MIGUEL PILAR ZELIN'), '1', '214')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CM5', 'C608', (SELECT id FROM profesor WHERE nombre_norm = 'ALEMAN ARCE MIGUEL ANGEL'), '1', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV1', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ RUIZ GABRIELA DE JESUS'), '3', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV1', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ PEREZ JOSE JUAN'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV1', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'LOPEZ ROJAS ARIEL'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV1', 'C609', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV1', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ RAMIREZ MARKO ALFONSO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV1', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'SALAS RAMIREZ ISRAEL'), '2', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV2', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA FLORIANO ANDRES'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV2', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ RUIZ RENE BALTAZAR'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV2', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MEDINA MEJIA VIRGINIA'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV2', 'C614', (SELECT id FROM profesor WHERE nombre_norm = 'URIARTE ARCIA ABRIL VALERIA'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV2', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ RAMIREZ MARKO ALFONSO'), '3', '211')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV2', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'SALAS RAMIREZ ISRAEL'), '2', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV3', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'CAMACHO VAZQUEZ VANESSA ALEJANDRA'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV3', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'LINARES VALLEJO ERICK EUGENIO'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV3', 'C603', (SELECT id FROM profesor WHERE nombre_norm = 'MEDINA MEJIA VIRGINIA'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV3', 'C613', (SELECT id FROM profesor WHERE nombre_norm = 'PALMA OROZCO ROSAURA'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV3', 'C618', (SELECT id FROM profesor WHERE nombre_norm = 'SALINAS CALLEJAS MARIA DE LOURDES'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 9), (3, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV3', 'C619', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ DE LOS SANTOS MONDRAGON TANIBET'), '3', '212')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV4', 'C601', (SELECT id FROM profesor WHERE nombre_norm = 'ESCALANTE NOTARIO ENRIQUE'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (3, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV4', 'C602', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES CRUZ JUAN CARLOS'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV4', 'C610', (SELECT id FROM profesor WHERE nombre_norm = 'PORTILLO CEDILLO MANUEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '6CV4', 'C612', (SELECT id FROM profesor WHERE nombre_norm = 'MOLINA PEREZ DANIEL'), '3', '213')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AM1', 'A701', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AM1', 'A702', (SELECT id FROM profesor WHERE nombre_norm = 'REYES VERA ABDIEL'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AM1', 'A704', (SELECT id FROM profesor WHERE nombre_norm = 'GUZMAN FLORES JESSIE PAULINA'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (3, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AM1', 'A722', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA SALAS HORACIO ALBERTO'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AM1', 'A728', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AV1', 'A701', (SELECT id FROM profesor WHERE nombre_norm = 'RANGEL NAHUM CARLOS ALEXIS'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AV1', 'A702', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ CASTILLO MARCO ANTONIO'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AV1', 'A704', (SELECT id FROM profesor WHERE nombre_norm = 'PALACIOS SOLANO ROCIO'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (3, 5), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AV1', 'A725', (SELECT id FROM profesor WHERE nombre_norm = 'ROSAS TRIGUEROS JORGE LUIS'), '3', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AV1', 'A729', (SELECT id FROM profesor WHERE nombre_norm = 'PAREDES CADENA MYRIAM NOEMI'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7AV2', 'A721', (SELECT id FROM profesor WHERE nombre_norm = 'ROMAN GODINEZ RODRIGO FRANCISCO'), '3', '210')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BM1', 'B702', (SELECT id FROM profesor WHERE nombre_norm = 'NUNEZ PRADO CESAR JESUS'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BM1', 'B703', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ ORDAZ MARISOL'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BM1', 'B746', (SELECT id FROM profesor WHERE nombre_norm = 'ROMAN GODINEZ RODRIGO FRANCISCO'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BM1', 'B752', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BV1', 'B702', (SELECT id FROM profesor WHERE nombre_norm = 'CARMONA GARCIA ENRIQUE ALFONSO'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BV1', 'B703', (SELECT id FROM profesor WHERE nombre_norm = 'SILVA SANCHEZ CARLOS'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BV1', 'B747', (SELECT id FROM profesor WHERE nombre_norm = 'GARCIA SALAS HORACIO ALBERTO'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7BV1', 'B749', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ CASTILLO MARCO ANTONIO'), '4', '009')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM1', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CARRETO ARELLANO CHADWICK'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM1', 'C706', (SELECT id FROM profesor WHERE nombre_norm = 'TELLEZ BARRERA JUAN CARLOS'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM1', 'C709', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANTIAGO SANDRA'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM1', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'RIVERA DE LA ROSA MONICA'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM1', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ ROSALES RICARDO'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1), (5, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM2', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CORONILLA CONTRERAS UKRANIO'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM2', 'C704', (SELECT id FROM profesor WHERE nombre_norm = 'ENRIQUEZ ZARATE DR. JOSE ASUNCION'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM2', 'C707', (SELECT id FROM profesor WHERE nombre_norm = 'LERMA MAGANA CARLOS'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM2', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'RIVERA DE LA ROSA MONICA'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM2', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ ROSALES RICARDO'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM3', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CORONILLA CONTRERAS UKRANIO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM3', 'C710', (SELECT id FROM profesor WHERE nombre_norm = 'JUAREZ GAMBINO JOEL OMAR'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM3', 'C713', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ MEZA MARIA ELENA'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM3', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM3', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'TENORIO MARRON MARCO ANTONIO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM4', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'CORONILLA CONTRERAS UKRANIO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM4', 'C705', (SELECT id FROM profesor WHERE nombre_norm = 'MARTINEZ HERNANDEZ GUADALUPE ANA GABRIELA'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM4', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'CIFUENTES ALVAREZ ALEJANDRO SIGFRIDO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM4', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'TENORIO MARRON MARCO ANTONIO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CM5', 'C715', (SELECT id FROM profesor WHERE nombre_norm = 'DIAZ SANCHEZ HUGO'), '2', '006')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV1', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'OJEDA SANTILLAN RODRIGO'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV1', 'C711', (SELECT id FROM profesor WHERE nombre_norm = 'ROSAS CARRILLO ARY SHARED'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV1', 'C712', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ CARLIN EFREN'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV1', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'MORALES GUITRON SANDRA LUZ'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV1', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'SOTO RAMOS MANUEL ALEJANDRO'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV2', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV2', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ RAMIREZ JOSE ANTONIO'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV2', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '108')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV3', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV3', 'C709', (SELECT id FROM profesor WHERE nombre_norm = 'CORTEZ DUARTE NIDIA ASUNCION'), '4', '008')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV3', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'ORTIZ RAMIREZ JOSE ANTONIO'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV3', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'GASPAR MEDINA FABIAN'), '4', '109')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV4', 'C702', (SELECT id FROM profesor WHERE nombre_norm = 'PINEDA GUERRERO CARLOS'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9), (4, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV4', 'C703', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ SARABIA TANIA'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV4', 'C708', (SELECT id FROM profesor WHERE nombre_norm = 'PALACIOS SOLANO ROCIO'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV4', 'C717', (SELECT id FROM profesor WHERE nombre_norm = 'HURTADO AVILES GABRIEL'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6), (5, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '7CV4', 'C718', (SELECT id FROM profesor WHERE nombre_norm = 'GASPAR MEDINA FABIAN'), '4', '110')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8AM1', 'A801', (SELECT id FROM profesor WHERE nombre_norm = 'RAMIREZ MARTINEZ ELIA TZINDEJHE'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8AM1', 'A802', (SELECT id FROM profesor WHERE nombre_norm = 'MENDOZA MACIAS ELBA'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (3, 3), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8AV1', 'A801', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 5), (2, 5), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8AV1', 'A802', (SELECT id FROM profesor WHERE nombre_norm = 'PAREDES CADENA MYRIAM NOEMI'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8), (5, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM1', 'B801', (SELECT id FROM profesor WHERE nombre_norm = 'DURAN CAMARILLO EDMUNDO RENE'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (5, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM1', 'B801', (SELECT id FROM profesor WHERE nombre_norm = 'RESENDIZ MUNOZ ROCIO'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM1', 'B801', (SELECT id FROM profesor WHERE nombre_norm = 'FIGUEROA DEL PRADO FELIPE DE JESUS'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM1', 'B802', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO MUNOZ MIGUEL ANGEL'), '4', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM1', 'B804', (SELECT id FROM profesor WHERE nombre_norm = 'ESPARZA SALINAS ROCIO'), '4', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM2', 'B801', (SELECT id FROM profesor WHERE nombre_norm = 'BAUTISTA ROSALES SANDRA IVETTE'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM2', 'B801', (SELECT id FROM profesor WHERE nombre_norm = 'ALMAZAN FARFAN ROCIO'), NULL, NULL)
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 1), (4, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM2', 'B802', (SELECT id FROM profesor WHERE nombre_norm = 'RODRIGUEZ ORDAZ MARISOL'), '4', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BM2', 'B804', (SELECT id FROM profesor WHERE nombre_norm = 'ESPARZA SALINAS ROCIO'), '4', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BV1', 'B802', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '3', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8BV1', 'B804', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 9), (3, 9)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM1', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'GONZALEZ ALBARRAN GISELA'), '4', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM1', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO MUNOZ MIGUEL ANGEL'), '4', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 1), (3, 1), (5, 1)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM1', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '4', '209')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM2', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'FERRER TENORIO JORGE'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (2, 2), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM2', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'MALDONADO MUNOZ MIGUEL ANGEL'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 2), (3, 2), (4, 2)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM2', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM3', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'FERRER TENORIO JORGE'), '4', '208')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (4, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM3', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'LOYOLA ESPINOSA ARACELI'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 4), (3, 5)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM4', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'FERRER TENORIO JORGE'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 4), (3, 4), (4, 4)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM4', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'SOSA ADAN FANNY'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 3), (3, 3), (5, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CM4', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'OLALDE MOGOLLAN NORMA'), '2', '202')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 3), (4, 3)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV1', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'CRUZ LAZARO ING. APOLINAR FRANCISCO'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV1', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'SOSA ADAN FANNY'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6), (5, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV1', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'DORANTES CORDERO MARTHA MARGARITA'), '4', '113')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV2', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ VERA SANDRA MERCEDES'), '4', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 8), (2, 7), (4, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV2', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'VILLEGAS NAVARRETE SONIA'), '4', '011')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV2', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '4', '112')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 6), (3, 6)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV3', 'C802', (SELECT id FROM profesor WHERE nombre_norm = 'PEREZ VERA SANDRA MERCEDES'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (2, 8), (3, 8), (5, 8)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV3', 'C803', (SELECT id FROM profesor WHERE nombre_norm = 'JIMENEZ GALAN YASMIN IVETTE'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 7), (3, 7), (4, 7)) AS s(dia, bloque);
WITH o AS (INSERT INTO oferta (periodo, grupo, materia, profesor, edificio, salon)
VALUES ('27/1', '8CV3', 'C805', (SELECT id FROM profesor WHERE nombre_norm = 'SERRANO ROMERO CLAUDIA WENDY'), '4', '111')
  RETURNING id)
INSERT INTO sesion (oferta, dia, bloque) SELECT o.id, s.dia, s.bloque FROM o, (VALUES (1, 6), (4, 6)) AS s(dia, bloque);

-- --- Cupos e inscritos ----------------------------------------------
INSERT INTO cupo (periodo, grupo, materia, cupo, inscritos) VALUES
('27/1', '1AM1', 'A101', 33, 33),
('27/1', '1AM1', 'A102', 29, 29),
('27/1', '1AM1', 'A103', 28, 28),
('27/1', '1AM1', 'A104', 36, 36),
('27/1', '1AM1', 'A105', 30, 30),
('27/1', '1AM2', 'A101', 32, 32),
('27/1', '1AM2', 'A102', 36, 36),
('27/1', '1AM2', 'A103', 31, 31),
('27/1', '1AM2', 'A104', 37, 37),
('27/1', '1AM2', 'A105', 29, 29),
('27/1', '1AV1', 'A101', 31, 31),
('27/1', '1AV1', 'A102', 28, 28),
('27/1', '1AV1', 'A103', 35, 35),
('27/1', '1AV1', 'A104', 32, 32),
('27/1', '1AV1', 'A105', 26, 26),
('27/1', '1AV2', 'A101', 24, 24),
('27/1', '1AV2', 'A102', 32, 32),
('27/1', '1AV2', 'A103', 23, 23),
('27/1', '1AV2', 'A104', 7, 7),
('27/1', '1AV2', 'A105', 22, 22),
('27/1', '1BM1', 'B101', 36, 36),
('27/1', '1BM1', 'B102', 37, 37),
('27/1', '1BM1', 'B103', 36, 36),
('27/1', '1BM1', 'B104', 37, 37),
('27/1', '1BM1', 'B105', 28, 28),
('27/1', '1BM1', 'B106', 34, 34),
('27/1', '1BM2', 'B101', 34, 34),
('27/1', '1BM2', 'B102', 33, 33),
('27/1', '1BM2', 'B103', 32, 32),
('27/1', '1BM2', 'B104', 37, 37),
('27/1', '1BM2', 'B105', 36, 36),
('27/1', '1BM2', 'B106', 30, 30),
('27/1', '1BV1', 'B101', 37, 37),
('27/1', '1BV1', 'B102', 35, 35),
('27/1', '1BV1', 'B103', 27, 27),
('27/1', '1BV1', 'B104', 26, 26),
('27/1', '1BV1', 'B105', 19, 19),
('27/1', '1BV1', 'B106', 23, 23),
('27/1', '1BV2', 'B101', 30, 30),
('27/1', '1BV2', 'B102', 30, 30),
('27/1', '1BV2', 'B103', 23, 23),
('27/1', '1BV2', 'B104', 29, 29),
('27/1', '1BV2', 'B105', 23, 23),
('27/1', '1BV2', 'B106', 22, 22),
('27/1', '1CM1', 'C101', 36, 36),
('27/1', '1CM1', 'C102', 36, 36),
('27/1', '1CM1', 'C103', 38, 38),
('27/1', '1CM1', 'C104', 35, 35),
('27/1', '1CM1', 'C105', 38, 38),
('27/1', '1CM2', 'C101', 38, 38),
('27/1', '1CM2', 'C102', 37, 37),
('27/1', '1CM2', 'C103', 37, 37),
('27/1', '1CM2', 'C104', 36, 36),
('27/1', '1CM2', 'C105', 37, 37),
('27/1', '1CM3', 'C101', 38, 38),
('27/1', '1CM3', 'C102', 38, 38),
('27/1', '1CM3', 'C103', 37, 37),
('27/1', '1CM3', 'C104', 36, 36),
('27/1', '1CM3', 'C105', 38, 38),
('27/1', '1CM4', 'C101', 37, 37),
('27/1', '1CM4', 'C102', 38, 38),
('27/1', '1CM4', 'C103', 37, 37),
('27/1', '1CM4', 'C104', 38, 38),
('27/1', '1CM4', 'C105', 37, 37),
('27/1', '1CM5', 'C101', 36, 36),
('27/1', '1CM5', 'C102', 38, 38),
('27/1', '1CM5', 'C103', 36, 36),
('27/1', '1CM5', 'C104', 38, 38),
('27/1', '1CM5', 'C105', 36, 36),
('27/1', '1CM6', 'C101', 32, 32),
('27/1', '1CM6', 'C102', 31, 31),
('27/1', '1CM6', 'C103', 32, 32),
('27/1', '1CM6', 'C104', 32, 32),
('27/1', '1CM6', 'C105', 32, 32),
('27/1', '1CM7', 'C101', 35, 35),
('27/1', '1CM7', 'C102', 35, 35),
('27/1', '1CM7', 'C103', 37, 37),
('27/1', '1CM7', 'C104', 37, 37),
('27/1', '1CM8', 'C103', 37, 37),
('27/1', '1CM9', 'C103', 16, 16),
('27/1', '1CV1', 'C101', 29, 29),
('27/1', '1CV1', 'C102', 18, 18),
('27/1', '1CV1', 'C103', 35, 35),
('27/1', '1CV1', 'C104', 29, 29),
('27/1', '1CV1', 'C105', 25, 25),
('27/1', '1CV2', 'C101', 33, 33),
('27/1', '1CV2', 'C102', 36, 36),
('27/1', '1CV2', 'C103', 30, 30),
('27/1', '1CV2', 'C104', 33, 33),
('27/1', '1CV2', 'C105', 31, 31),
('27/1', '1CV3', 'C101', 36, 36),
('27/1', '1CV3', 'C102', 36, 36),
('27/1', '1CV3', 'C103', 33, 33),
('27/1', '1CV3', 'C104', 26, 26),
('27/1', '1CV3', 'C105', 31, 31),
('27/1', '1CV4', 'C101', 33, 33),
('27/1', '1CV4', 'C102', 38, 38),
('27/1', '1CV4', 'C103', 24, 24),
('27/1', '1CV4', 'C104', 33, 33),
('27/1', '1CV4', 'C105', 30, 30),
('27/1', '1CV5', 'C101', 31, 31),
('27/1', '1CV5', 'C102', 17, 17),
('27/1', '1CV5', 'C103', 35, 35),
('27/1', '1CV5', 'C104', 36, 36),
('27/1', '1CV5', 'C105', 30, 30),
('27/1', '1CV6', 'C102', 39, 39),
('27/1', '1CV6', 'C103', 18, 18),
('27/1', '1CV6', 'C104', 38, 38),
('27/1', '1CV7', 'C103', 38, 38),
('27/1', '2AM1', 'A201', 36, 23),
('27/1', '2AM1', 'A202', 36, 37),
('27/1', '2AM1', 'A203', 36, 32),
('27/1', '2AM1', 'A204', 36, 21),
('27/1', '2AM1', 'A205', 36, 32),
('27/1', '2AM2', 'A201', 36, 35),
('27/1', '2AM2', 'A202', 36, 25),
('27/1', '2AM2', 'A203', 36, 34),
('27/1', '2AM2', 'A204', 36, 35),
('27/1', '2AM2', 'A205', 36, 35),
('27/1', '2AV1', 'A201', 36, 37),
('27/1', '2AV1', 'A202', 36, 37),
('27/1', '2AV1', 'A203', 36, 33),
('27/1', '2AV1', 'A204', 36, 35),
('27/1', '2AV1', 'A205', 36, 21),
('27/1', '2AV2', 'A201', 36, 21),
('27/1', '2AV2', 'A202', 36, 25),
('27/1', '2AV2', 'A204', 36, 6),
('27/1', '2BM1', 'B201', 36, 36),
('27/1', '2BM1', 'B202', 36, 36),
('27/1', '2BM1', 'B203', 36, 38),
('27/1', '2BM1', 'B204', 36, 36),
('27/1', '2BM1', 'B205', 36, 34),
('27/1', '2BM1', 'B206', 36, 36),
('27/1', '2BM2', 'B201', 36, 37),
('27/1', '2BM2', 'B202', 36, 36),
('27/1', '2BM2', 'B203', 36, 32),
('27/1', '2BM2', 'B204', 36, 34),
('27/1', '2BM2', 'B205', 36, 33),
('27/1', '2BM2', 'B206', 36, 35),
('27/1', '2BV1', 'B201', 36, 22),
('27/1', '2BV1', 'B202', 36, 31),
('27/1', '2BV1', 'B203', 36, 27),
('27/1', '2BV1', 'B204', 36, 36),
('27/1', '2BV1', 'B205', 36, 32),
('27/1', '2BV1', 'B206', 36, 37),
('27/1', '2BV2', 'B202', 36, 15),
('27/1', '2BV2', 'B204', 36, 8),
('27/1', '2CM1', 'C201', 36, 36),
('27/1', '2CM1', 'C202', 36, 39),
('27/1', '2CM1', 'C203', 36, 36),
('27/1', '2CM1', 'C204', 36, 33),
('27/1', '2CM1', 'C205', 36, 37),
('27/1', '2CM1', 'C206', 36, 37),
('27/1', '2CM2', 'C201', 36, 37),
('27/1', '2CM2', 'C202', 36, 34),
('27/1', '2CM2', 'C203', 36, 35),
('27/1', '2CM2', 'C204', 36, 38),
('27/1', '2CM2', 'C205', 36, 37),
('27/1', '2CM2', 'C206', 36, 36),
('27/1', '2CM3', 'C201', 36, 36),
('27/1', '2CM3', 'C202', 36, 38),
('27/1', '2CM3', 'C203', 36, 36),
('27/1', '2CM3', 'C204', 36, 38),
('27/1', '2CM3', 'C205', 36, 26),
('27/1', '2CM3', 'C206', 36, 38),
('27/1', '2CM4', 'C201', 36, 32),
('27/1', '2CM4', 'C202', 36, 35),
('27/1', '2CM4', 'C203', 36, 38),
('27/1', '2CM4', 'C204', 36, 36),
('27/1', '2CM4', 'C205', 36, 29),
('27/1', '2CM4', 'C206', 36, 36),
('27/1', '2CM5', 'C201', 36, 35),
('27/1', '2CM5', 'C202', 36, 32),
('27/1', '2CM5', 'C204', 36, 34),
('27/1', '2CM5', 'C205', 36, 35),
('27/1', '2CM5', 'C206', 36, 32),
('27/1', '2CM6', 'C201', 36, 36),
('27/1', '2CM6', 'C202', 36, 34),
('27/1', '2CM6', 'C203', 36, 37),
('27/1', '2CM6', 'C205', 36, 37),
('27/1', '2CM6', 'C206', 36, 36),
('27/1', '2CV1', 'C201', 36, 36),
('27/1', '2CV1', 'C202', 36, 36),
('27/1', '2CV1', 'C203', 36, 34),
('27/1', '2CV1', 'C204', 36, 38),
('27/1', '2CV1', 'C206', 36, 30),
('27/1', '2CV2', 'C201', 36, 36),
('27/1', '2CV2', 'C202', 36, 35),
('27/1', '2CV2', 'C203', 36, 19),
('27/1', '2CV2', 'C204', 36, 36),
('27/1', '2CV2', 'C206', 36, 36),
('27/1', '2CV3', 'C201', 36, 37),
('27/1', '2CV3', 'C202', 36, 37),
('27/1', '2CV3', 'C203', 36, 39),
('27/1', '2CV3', 'C204', 36, 35),
('27/1', '2CV3', 'C205', 36, 29),
('27/1', '2CV3', 'C206', 36, 16),
('27/1', '2CV4', 'C201', 36, 30),
('27/1', '2CV4', 'C202', 36, 36),
('27/1', '2CV4', 'C203', 36, 35),
('27/1', '2CV4', 'C204', 36, 20),
('27/1', '2CV4', 'C205', 36, 29),
('27/1', '2CV4', 'C206', 36, 35),
('27/1', '2CV5', 'C201', 36, 35),
('27/1', '2CV5', 'C202', 36, 14),
('27/1', '2CV5', 'C203', 36, 38),
('27/1', '2CV5', 'C204', 36, 37),
('27/1', '2CV5', 'C205', 36, 31),
('27/1', '2CV5', 'C206', 36, 36),
('27/1', '2CV6', 'C202', 36, 36),
('27/1', '2CV6', 'C205', 36, 37),
('27/1', '3AM1', 'A301', 36, 35),
('27/1', '3AM1', 'A302', 36, 37),
('27/1', '3AM1', 'A303', 36, 31),
('27/1', '3AM1', 'A304', 36, 31),
('27/1', '3AM1', 'A305', 36, 37),
('27/1', '3AM1', 'A306', 36, 34),
('27/1', '3AM2', 'A301', 36, 39),
('27/1', '3AM2', 'A302', 36, 38),
('27/1', '3AM2', 'A303', 36, 36),
('27/1', '3AM2', 'A304', 36, 36),
('27/1', '3AM2', 'A305', 36, 37),
('27/1', '3AM2', 'A306', 36, 36),
('27/1', '3AV1', 'A301', 36, 10),
('27/1', '3AV1', 'A302', 36, 7),
('27/1', '3AV1', 'A303', 36, 37),
('27/1', '3AV1', 'A304', 36, 30),
('27/1', '3AV1', 'A305', 36, 38),
('27/1', '3AV1', 'A306', 36, 32),
('27/1', '3AV2', 'A303', 18, 8),
('27/1', '3BM1', 'B301', 36, 38),
('27/1', '3BM1', 'B302', 36, 36),
('27/1', '3BM1', 'B303', 36, 37),
('27/1', '3BM1', 'B304', 36, 32),
('27/1', '3BM1', 'B305', 36, 36),
('27/1', '3BM1', 'B306', 36, 37),
('27/1', '3BM2', 'B301', 35, 25),
('27/1', '3BM2', 'B302', 36, 34),
('27/1', '3BM2', 'B303', 36, 12),
('27/1', '3BM2', 'B304', 36, 36),
('27/1', '3BM2', 'B305', 35, 16),
('27/1', '3BM2', 'B306', 36, 29),
('27/1', '3BV1', 'B301', 36, 34),
('27/1', '3BV1', 'B302', 36, 19),
('27/1', '3BV1', 'B303', 36, 15),
('27/1', '3BV1', 'B304', 36, 16),
('27/1', '3BV1', 'B305', 36, 18),
('27/1', '3BV1', 'B306', 36, 21),
('27/1', '3BV2', 'B301', 36, 4),
('27/1', '3BV2', 'B303', 36, 36),
('27/1', '3BV2', 'B304', 18, 3),
('27/1', '3BV2', 'B305', 36, 13),
('27/1', '3CM1', 'C301', 36, 36),
('27/1', '3CM1', 'C302', 36, 37),
('27/1', '3CM1', 'C303', 36, 36),
('27/1', '3CM1', 'C304', 36, 36),
('27/1', '3CM1', 'C305', 36, 38),
('27/1', '3CM1', 'C306', 36, 36),
('27/1', '3CM1', 'C307', 36, 37),
('27/1', '3CM2', 'C301', 36, 36),
('27/1', '3CM2', 'C302', 36, 38),
('27/1', '3CM2', 'C303', 36, 38),
('27/1', '3CM2', 'C304', 36, 38),
('27/1', '3CM2', 'C305', 36, 36),
('27/1', '3CM2', 'C306', 36, 33),
('27/1', '3CM2', 'C307', 36, 38),
('27/1', '3CM3', 'C301', 36, 35),
('27/1', '3CM3', 'C302', 36, 36),
('27/1', '3CM3', 'C303', 36, 36),
('27/1', '3CM3', 'C304', 36, 38),
('27/1', '3CM3', 'C305', 36, 36),
('27/1', '3CM3', 'C306', 36, 36),
('27/1', '3CM3', 'C307', 36, 37),
('27/1', '3CM4', 'C301', 36, 36),
('27/1', '3CM4', 'C302', 36, 37),
('27/1', '3CM4', 'C303', 36, 36),
('27/1', '3CM4', 'C304', 36, 38),
('27/1', '3CM4', 'C305', 36, 37),
('27/1', '3CM4', 'C306', 36, 38),
('27/1', '3CM4', 'C307', 36, 37),
('27/1', '3CM5', 'C301', 36, 38),
('27/1', '3CM5', 'C305', 36, 36),
('27/1', '3CV1', 'C301', 36, 38),
('27/1', '3CV1', 'C302', 36, 36),
('27/1', '3CV1', 'C303', 36, 33),
('27/1', '3CV1', 'C304', 36, 36),
('27/1', '3CV1', 'C305', 36, 35),
('27/1', '3CV1', 'C306', 36, 38),
('27/1', '3CV1', 'C307', 36, 38),
('27/1', '3CV2', 'C301', 36, 36),
('27/1', '3CV2', 'C302', 36, 7),
('27/1', '3CV2', 'C303', 36, 31),
('27/1', '3CV2', 'C305', 36, 32),
('27/1', '3CV2', 'C306', 36, 40),
('27/1', '3CV2', 'C307', 36, 37),
('27/1', '3CV3', 'C301', 33, 5),
('27/1', '3CV3', 'C302', 36, 23),
('27/1', '3CV3', 'C303', 36, 25),
('27/1', '3CV3', 'C304', 36, 38),
('27/1', '3CV3', 'C305', 36, 24),
('27/1', '3CV3', 'C306', 36, 36),
('27/1', '3CV3', 'C307', 36, 37),
('27/1', '3CV4', 'C301', 36, 36),
('27/1', '3CV4', 'C302', 36, 36),
('27/1', '3CV4', 'C303', 36, 38),
('27/1', '3CV4', 'C304', 36, 36),
('27/1', '3CV4', 'C305', 36, 26),
('27/1', '3CV4', 'C306', 36, 30),
('27/1', '3CV4', 'C307', 36, 38),
('27/1', '3CV5', 'C304', 36, 25),
('27/1', '4AM1', 'A401', 36, 36),
('27/1', '4AM1', 'A402', 36, 36),
('27/1', '4AM1', 'A403', 36, 18),
('27/1', '4AM1', 'A404', 36, 37),
('27/1', '4AM1', 'A405', 36, 36),
('27/1', '4AM2', 'A401', 36, 14),
('27/1', '4AM2', 'A402', 36, 8),
('27/1', '4AM2', 'A403', 36, 24),
('27/1', '4AM2', 'A406', 36, 30),
('27/1', '4AV1', 'A401', 36, 36),
('27/1', '4AV1', 'A402', 36, 35),
('27/1', '4AV1', 'A403', 36, 38),
('27/1', '4AV1', 'A404', 35, 27),
('27/1', '4AV1', 'A405', 36, 34),
('27/1', '4AV1', 'A406', 36, 36),
('27/1', '4BM1', 'B401', 36, 37),
('27/1', '4BM1', 'B402', 36, 22),
('27/1', '4BM1', 'B403', 36, 35),
('27/1', '4BM1', 'B404', 35, 25),
('27/1', '4BM1', 'B405', 36, 33),
('27/1', '4BM1', 'B406', 36, 30),
('27/1', '4BM2', 'B401', 36, 22),
('27/1', '4BM2', 'B402', 36, 9),
('27/1', '4BM2', 'B403', 36, 37),
('27/1', '4BM2', 'B404', 36, 31),
('27/1', '4BM2', 'B405', 36, 5),
('27/1', '4BM2', 'B406', 35, 27),
('27/1', '4BV1', 'B401', 36, 14),
('27/1', '4BV1', 'B402', 36, 38),
('27/1', '4BV1', 'B403', 36, 21),
('27/1', '4BV1', 'B404', 36, 15),
('27/1', '4BV1', 'B405', 36, 34),
('27/1', '4BV1', 'B406', 36, 17),
('27/1', '4CM1', 'C401', 36, 15),
('27/1', '4CM1', 'C402', 36, 38),
('27/1', '4CM1', 'C403', 36, 38),
('27/1', '4CM1', 'C404', 36, 36),
('27/1', '4CM1', 'C405', 36, 36),
('27/1', '4CM1', 'C406', 36, 36),
('27/1', '4CM1', 'C407', 36, 38),
('27/1', '4CM2', 'C401', 36, 9),
('27/1', '4CM2', 'C402', 36, 36),
('27/1', '4CM2', 'C403', 36, 18),
('27/1', '4CM2', 'C404', 36, 34),
('27/1', '4CM2', 'C405', 36, 35),
('27/1', '4CM2', 'C406', 36, 35),
('27/1', '4CM2', 'C407', 36, 36),
('27/1', '4CM3', 'C401', 36, 38),
('27/1', '4CM3', 'C402', 36, 38),
('27/1', '4CM3', 'C403', 36, 31),
('27/1', '4CM3', 'C404', 36, 36),
('27/1', '4CM3', 'C405', 36, 38),
('27/1', '4CM3', 'C407', 36, 37),
('27/1', '4CM4', 'C401', 36, 38),
('27/1', '4CM4', 'C403', 36, 36),
('27/1', '4CM4', 'C404', 36, 36),
('27/1', '4CM4', 'C405', 36, 36),
('27/1', '4CM4', 'C406', 36, 36),
('27/1', '4CM4', 'C407', 36, 29),
('27/1', '4CM5', 'C402', 36, 38),
('27/1', '4CM5', 'C405', 36, 27),
('27/1', '4CM5', 'C406', 35, 35),
('27/1', '4CM6', 'C402', 36, 37),
('27/1', '4CM6', 'C403', 36, 36),
('27/1', '4CV1', 'C401', 36, 37),
('27/1', '4CV1', 'C402', 36, 37),
('27/1', '4CV1', 'C403', 36, 20),
('27/1', '4CV1', 'C404', 36, 35),
('27/1', '4CV1', 'C405', 36, 36),
('27/1', '4CV1', 'C406', 36, 6),
('27/1', '4CV1', 'C407', 36, 33),
('27/1', '4CV2', 'C401', 36, 39),
('27/1', '4CV2', 'C403', 36, 35),
('27/1', '4CV2', 'C404', 36, 37),
('27/1', '4CV2', 'C405', 36, 37),
('27/1', '4CV2', 'C406', 36, 19),
('27/1', '4CV2', 'C407', 36, 20),
('27/1', '4CV3', 'C401', 36, 38),
('27/1', '4CV3', 'C402', 36, 37),
('27/1', '4CV3', 'C404', 36, 25),
('27/1', '4CV3', 'C405', 36, 13),
('27/1', '4CV3', 'C406', 36, 35),
('27/1', '4CV3', 'C407', 36, 19),
('27/1', '4CV4', 'C401', 36, 25),
('27/1', '4CV4', 'C402', 36, 36),
('27/1', '4CV4', 'C403', 36, 32),
('27/1', '4CV4', 'C404', 36, 10),
('27/1', '4CV4', 'C405', 36, 23),
('27/1', '4CV4', 'C406', 36, 36),
('27/1', '4CV4', 'C407', 36, 35),
('27/1', '4CV5', 'C402', 36, 37),
('27/1', '4CV5', 'C403', 36, 32),
('27/1', '5AM1', 'A501', 35, 36),
('27/1', '5AM1', 'A502', 35, 26),
('27/1', '5AM1', 'A503', 36, 25),
('27/1', '5AM1', 'A504', 36, 33),
('27/1', '5AM1', 'A505', 36, 34),
('27/1', '5AM1', 'A506', 36, 38),
('27/1', '5AV1', 'A501', 34, 32),
('27/1', '5AV1', 'A502', 36, 20),
('27/1', '5AV1', 'A503', 35, 35),
('27/1', '5AV1', 'A504', 36, 36),
('27/1', '5AV1', 'A505', 36, 36),
('27/1', '5AV1', 'A506', 36, 33),
('27/1', '5BM1', 'B501', 36, 15),
('27/1', '5BM1', 'B502', 36, 37),
('27/1', '5BM1', 'B503', 36, 35),
('27/1', '5BM1', 'B504', 36, 35),
('27/1', '5BM1', 'B505', 36, 35),
('27/1', '5BM1', 'B506', 36, 37),
('27/1', '5BM2', 'B501', 36, 38),
('27/1', '5BM2', 'B502', 36, 35),
('27/1', '5BM2', 'B503', 36, 36),
('27/1', '5BM2', 'B504', 36, 21),
('27/1', '5BM2', 'B505', 35, 34),
('27/1', '5BM2', 'B506', 36, 33),
('27/1', '5BV1', 'B501', 36, 16),
('27/1', '5BV1', 'B502', 36, 16),
('27/1', '5BV1', 'B503', 36, 27),
('27/1', '5BV1', 'B504', 36, 35),
('27/1', '5BV1', 'B505', 36, 7),
('27/1', '5BV1', 'B506', 36, 16),
('27/1', '5CM1', 'C501', 36, 35),
('27/1', '5CM1', 'C502', 36, 29),
('27/1', '5CM1', 'C503', 36, 25),
('27/1', '5CM1', 'C504', 36, 34),
('27/1', '5CM1', 'C505', 36, 16),
('27/1', '5CM1', 'C506', 36, 36),
('27/1', '5CM1', 'C507', 36, 36),
('27/1', '5CM2', 'C501', 36, 38),
('27/1', '5CM2', 'C502', 36, 38),
('27/1', '5CM2', 'C503', 36, 37),
('27/1', '5CM2', 'C504', 36, 26),
('27/1', '5CM2', 'C505', 36, 37),
('27/1', '5CM2', 'C506', 36, 31),
('27/1', '5CM2', 'C507', 36, 36),
('27/1', '5CM3', 'C501', 36, 37),
('27/1', '5CM3', 'C502', 36, 37),
('27/1', '5CM3', 'C503', 36, 28),
('27/1', '5CM3', 'C504', 36, 33),
('27/1', '5CM3', 'C505', 36, 35),
('27/1', '5CM3', 'C506', 36, 39),
('27/1', '5CM3', 'C507', 36, 37),
('27/1', '5CM4', 'C501', 36, 38),
('27/1', '5CM4', 'C502', 36, 6),
('27/1', '5CM4', 'C503', 36, 35),
('27/1', '5CM4', 'C504', 36, 36),
('27/1', '5CM4', 'C505', 36, 20),
('27/1', '5CM4', 'C506', 36, 29),
('27/1', '5CM4', 'C507', 36, 34),
('27/1', '5CM5', 'C502', 36, 35),
('27/1', '5CM5', 'C503', 36, 39),
('27/1', '5CM5', 'C507', 36, 17),
('27/1', '5CV1', 'C501', 36, 38),
('27/1', '5CV1', 'C502', 35, 37),
('27/1', '5CV1', 'C503', 36, 19),
('27/1', '5CV1', 'C504', 36, 35),
('27/1', '5CV1', 'C505', 36, 36),
('27/1', '5CV1', 'C506', 36, 35),
('27/1', '5CV1', 'C507', 36, 37),
('27/1', '5CV2', 'C501', 33, 10),
('27/1', '5CV2', 'C502', 36, 25),
('27/1', '5CV2', 'C503', 35, 37),
('27/1', '5CV2', 'C504', 36, 28),
('27/1', '5CV2', 'C505', 36, 36),
('27/1', '5CV2', 'C506', 36, 8),
('27/1', '5CV2', 'C507', 36, 36),
('27/1', '5CV3', 'C501', 36, 38),
('27/1', '5CV3', 'C502', 35, 37),
('27/1', '5CV3', 'C503', 36, 38),
('27/1', '5CV3', 'C504', 36, 13),
('27/1', '5CV3', 'C506', 36, 11),
('27/1', '5CV3', 'C507', 36, 36),
('27/1', '5CV4', 'C501', 36, 32),
('27/1', '5CV4', 'C502', 36, 39),
('27/1', '5CV4', 'C503', 36, 34),
('27/1', '5CV4', 'C504', 36, 36),
('27/1', '5CV4', 'C505', 36, 17),
('27/1', '5CV4', 'C506', 36, 38),
('27/1', '5CV4', 'C507', 36, 22),
('27/1', '5CV5', 'C502', 36, 38),
('27/1', '5CV5', 'C505', 36, 35),
('27/1', '6AM1', 'A601', 36, 36),
('27/1', '6AM1', 'A602', 36, 28),
('27/1', '6AM1', 'A603', 36, 31),
('27/1', '6AM1', 'A604', 35, 27),
('27/1', '6AM1', 'A620', 35, 17),
('27/1', '6AM1', 'A627', 35, 34),
('27/1', '6AM2', 'A626', 36, 24),
('27/1', '6AV1', 'A601', 35, 38),
('27/1', '6AV1', 'A602', 35, 30),
('27/1', '6AV1', 'A603', 35, 36),
('27/1', '6AV1', 'A604', 35, 37),
('27/1', '6AV1', 'A624', 36, 36),
('27/1', '6AV1', 'A631', 36, 28),
('27/1', '6BM1', 'B601', 36, 37),
('27/1', '6BM1', 'B602', 36, 37),
('27/1', '6BM1', 'B603', 35, 32),
('27/1', '6BM1', 'B604', 36, 36),
('27/1', '6BM1', 'B642', 36, 24),
('27/1', '6BM1', 'B643', 35, 37),
('27/1', '6BM2', 'B601', 34, 21),
('27/1', '6BM2', 'B602', 35, 30),
('27/1', '6BM2', 'B603', 36, 34),
('27/1', '6BM2', 'B604', 35, 33),
('27/1', '6BM2', 'B645', 34, 11),
('27/1', '6BM2', 'B650', 35, 32),
('27/1', '6BV1', 'B601', 36, 35),
('27/1', '6BV1', 'B602', 36, 37),
('27/1', '6BV1', 'B603', 36, 25),
('27/1', '6BV1', 'B604', 36, 18),
('27/1', '6BV1', 'B641', 36, 33),
('27/1', '6BV1', 'B648', 35, 35),
('27/1', '6CM1', 'C601', 36, 35),
('27/1', '6CM1', 'C602', 36, 38),
('27/1', '6CM1', 'C603', 36, 35),
('27/1', '6CM1', 'C610', 36, 35),
('27/1', '6CM1', 'C616', 36, 38),
('27/1', '6CM1', 'C618', 36, 35),
('27/1', '6CM1', 'C619', 34, 35),
('27/1', '6CM2', 'C601', 36, 30),
('27/1', '6CM2', 'C602', 35, 37),
('27/1', '6CM2', 'C603', 36, 37),
('27/1', '6CM2', 'C605', 36, 38),
('27/1', '6CM2', 'C607', 36, 36),
('27/1', '6CM2', 'C618', 36, 20),
('27/1', '6CM2', 'C619', 36, 33),
('27/1', '6CM3', 'C601', 34, 35),
('27/1', '6CM3', 'C602', 35, 35),
('27/1', '6CM3', 'C603', 35, 37),
('27/1', '6CM3', 'C604', 36, 37),
('27/1', '6CM3', 'C618', 36, 38),
('27/1', '6CM3', 'C619', 36, 33),
('27/1', '6CM4', 'C601', 36, 23),
('27/1', '6CM4', 'C602', 36, 36),
('27/1', '6CM4', 'C603', 36, 38),
('27/1', '6CM4', 'C611', 36, 30),
('27/1', '6CM4', 'C618', 36, 19),
('27/1', '6CM4', 'C619', 36, 35),
('27/1', '6CM5', 'C606', 36, 37),
('27/1', '6CM5', 'C608', 36, 38),
('27/1', '6CV1', 'C601', 33, 15),
('27/1', '6CV1', 'C602', 36, 37),
('27/1', '6CV1', 'C603', 36, 37),
('27/1', '6CV1', 'C609', 36, 38),
('27/1', '6CV1', 'C618', 36, 38),
('27/1', '6CV1', 'C619', 36, 38),
('27/1', '6CV2', 'C601', 35, 38),
('27/1', '6CV2', 'C602', 36, 31),
('27/1', '6CV2', 'C603', 36, 38),
('27/1', '6CV2', 'C614', 36, 37),
('27/1', '6CV2', 'C618', 36, 37),
('27/1', '6CV2', 'C619', 36, 38),
('27/1', '6CV3', 'C601', 36, 37),
('27/1', '6CV3', 'C602', 36, 39),
('27/1', '6CV3', 'C603', 36, 36),
('27/1', '6CV3', 'C613', 36, 38),
('27/1', '6CV3', 'C618', 36, 36),
('27/1', '6CV3', 'C619', 36, 35),
('27/1', '6CV4', 'C601', 35, 35),
('27/1', '6CV4', 'C602', 36, 34),
('27/1', '6CV4', 'C610', 36, 40),
('27/1', '6CV4', 'C612', 36, 37),
('27/1', '7AM1', 'A701', 35, 34),
('27/1', '7AM1', 'A702', 36, 24),
('27/1', '7AM1', 'A704', 35, 25),
('27/1', '7AM1', 'A722', 35, 15),
('27/1', '7AM1', 'A728', 36, 36),
('27/1', '7AV1', 'A701', 36, 37),
('27/1', '7AV1', 'A702', 35, 38),
('27/1', '7AV1', 'A704', 35, 39),
('27/1', '7AV1', 'A725', 36, 36),
('27/1', '7AV1', 'A729', 36, 38),
('27/1', '7AV2', 'A721', 36, 29),
('27/1', '7AX1', 'A703', 250, 0),
('27/1', '7BM1', 'B702', 36, 34),
('27/1', '7BM1', 'B703', 36, 36),
('27/1', '7BM1', 'B746', 36, 37),
('27/1', '7BM1', 'B752', 36, 22),
('27/1', '7BV1', 'B702', 36, 38),
('27/1', '7BV1', 'B703', 36, 35),
('27/1', '7BV1', 'B747', 36, 33),
('27/1', '7BV1', 'B749', 36, 32),
('27/1', '7BX1', 'B701', 255, 0),
('27/1', '7CM1', 'C702', 35, 34),
('27/1', '7CM1', 'C706', 36, 28),
('27/1', '7CM1', 'C709', 36, 36),
('27/1', '7CM1', 'C717', 36, 35),
('27/1', '7CM1', 'C718', 36, 36),
('27/1', '7CM2', 'C702', 36, 23),
('27/1', '7CM2', 'C704', 36, 34),
('27/1', '7CM2', 'C707', 36, 35),
('27/1', '7CM2', 'C717', 36, 36),
('27/1', '7CM2', 'C718', 36, 14),
('27/1', '7CM3', 'C702', 36, 29),
('27/1', '7CM3', 'C710', 35, 37),
('27/1', '7CM3', 'C713', 36, 15),
('27/1', '7CM3', 'C717', 35, 14),
('27/1', '7CM3', 'C718', 33, 32),
('27/1', '7CM4', 'C702', 36, 30),
('27/1', '7CM4', 'C705', 34, 37),
('27/1', '7CM4', 'C717', 35, 27),
('27/1', '7CM4', 'C718', 36, 35),
('27/1', '7CM5', 'C715', 35, 25),
('27/1', '7CV1', 'C702', 36, 35),
('27/1', '7CV1', 'C711', 35, 33),
('27/1', '7CV1', 'C712', 34, 34),
('27/1', '7CV1', 'C717', 36, 38),
('27/1', '7CV1', 'C718', 35, 33),
('27/1', '7CV2', 'C702', 36, 36),
('27/1', '7CV2', 'C717', 36, 35),
('27/1', '7CV2', 'C718', 36, 31),
('27/1', '7CV3', 'C702', 34, 34),
('27/1', '7CV3', 'C709', 36, 39),
('27/1', '7CV3', 'C717', 36, 36),
('27/1', '7CV3', 'C718', 36, 38),
('27/1', '7CV4', 'C702', 33, 33),
('27/1', '7CV4', 'C703', 36, 35),
('27/1', '7CV4', 'C708', 36, 39),
('27/1', '7CV4', 'C717', 35, 37),
('27/1', '7CV4', 'C718', 34, 34),
('27/1', '7CX1', 'C701', 255, 0),
('27/1', '7CX2', 'C701', 255, 0),
('27/1', '8AM1', 'A801', 36, 31),
('27/1', '8AM1', 'A802', 36, 15),
('27/1', '8AV1', 'A801', 36, 35),
('27/1', '8AV1', 'A802', 36, 31),
('27/1', '8AX1', 'A803', 255, 0),
('27/1', '8BM1', 'B801', 36, 29),
('27/1', '8BM1', 'B802', 36, 28),
('27/1', '8BM1', 'B804', 36, 26),
('27/1', '8BM2', 'B801', 36, 13),
('27/1', '8BM2', 'B802', 36, 22),
('27/1', '8BM2', 'B804', 36, 16),
('27/1', '8BV1', 'B802', 36, 36),
('27/1', '8BV1', 'B804', 36, 35),
('27/1', '8BX1', 'B801', 255, 0),
('27/1', '8CM1', 'C802', 36, 34),
('27/1', '8CM1', 'C803', 36, 33),
('27/1', '8CM1', 'C805', 36, 21),
('27/1', '8CM2', 'C802', 36, 31),
('27/1', '8CM2', 'C803', 35, 34),
('27/1', '8CM2', 'C805', 36, 24),
('27/1', '8CM3', 'C802', 36, 18),
('27/1', '8CM3', 'C805', 36, 28),
('27/1', '8CM4', 'C802', 34, 32),
('27/1', '8CM4', 'C803', 36, 35),
('27/1', '8CM4', 'C805', 36, 35),
('27/1', '8CV1', 'C802', 36, 37),
('27/1', '8CV1', 'C803', 36, 37),
('27/1', '8CV1', 'C805', 36, 36),
('27/1', '8CV2', 'C802', 34, 33),
('27/1', '8CV2', 'C803', 36, 38),
('27/1', '8CV2', 'C805', 36, 36),
('27/1', '8CV3', 'C802', 36, 36),
('27/1', '8CV3', 'C803', 36, 38),
('27/1', '8CV3', 'C805', 36, 35),
('27/1', '8CX2', 'C801', 255, 0);


-- >>> 12-demo.sql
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


-- >>> 13-materias-descripciones.sql
-- =====================================================================
--  Gestorix · 13-materias-descripciones.sql · descripciones y PDFs de materias
-- =====================================================================

UPDATE materia SET descripcion = 'Programa aplicaciones a partir de sentencias de control, funciones, apuntadores y archivos.

I. Programación Estructurada
II. Apuntadores, tipos de Datos Estructurados y funciones
III. Manejo de Memoria Dinámica y Archivos', descripcion_fuente = NULL, pdf = 'materias/A101.pdf' WHERE clave = 'A101';
UPDATE materia SET descripcion = 'Plantea algoritmos matemáticos y estructuras discretas con base en sus propiedades y argumentos válidos con lenguaje formal.

I. Lógica
II. Teoría de Conjuntos y
III. Números Enteros
IV. Estructuras Discretas para la Computación', descripcion_fuente = NULL, pdf = 'materias/A102.pdf' WHERE clave = 'A102';
UPDATE materia SET descripcion = 'Emplea la expresión oral y escrita asertiva en diferentes contextos y audiencias de acuerdo con las características de la comunicación en el siglo XXI.

I. Comunicación asertiva
II. Comunicación oral
III. Comunicación escrita
IV. Comunicación en el siglo XXI', descripcion_fuente = NULL, pdf = 'materias/A103.pdf' WHERE clave = 'A103';
UPDATE materia SET descripcion = 'Resuelve problemas de ingeniería a partir del cálculo diferencial e integral.

I. Funciones algebraicas y trascendentes
II. Límites de funciones y continuidad
III. Derivada y sus aplicaciones
IV. Técnicas de integración
V. La integral definida y sus aplicaciones', descripcion_fuente = NULL, pdf = 'materias/A104.pdf' WHERE clave = 'A104';
UPDATE materia SET descripcion = 'Explica la importancia de la ciencia de datos a partir de sus campos de acción, áreas de aplicación y tendencias.

I. Contextualización histórica de la Ciencia de datos
II. Campos y recursos
III. Áreas de aplicación
IV. Tendencias', descripcion_fuente = NULL, pdf = 'materias/A105.pdf' WHERE clave = 'A105';
UPDATE materia SET descripcion = 'Utiliza algoritmos y estructuras de datos con base en sus órdenes de complejidad y características.

I. Algoritmos fundamentales
II. Estructuras de datos lineales
III. Estructuras de datos no lineales', descripcion_fuente = NULL, pdf = 'materias/A201.pdf' WHERE clave = 'A201';
UPDATE materia SET descripcion = 'Aplica los métodos de eliminación de Gauss-Jordan matricial a partir de las transformaciones lineales, los espacios vectoriales, valores y vectores propios.

I. Sistemas de Ecuaciones Lineales
II. Espacios Vectoriales
III. Transformaciones Lineales
IV. Valores y Vectores Propios', descripcion_fuente = NULL, pdf = 'materias/A202.pdf' WHERE clave = 'A202';
UPDATE materia SET descripcion = 'Valora las implicaciones éticas del ejercicio profesional de la ciencia de datos y su impacto social, a partir del desarrollo histórico del conocimiento, la evolución científica y tecnológica, así como el marco regulatorio de la disciplina.

I. Desarrollo histórico del conocimiento científico y tecnológico
II. Revoluciones Industriales: tecnología e impacto
III. Ética en la ciencia de datos y su función social
IV. Marco regulatorio de la Ciencia de Datos
V. Ciencia de datos, productividad y sustentabilidad', descripcion_fuente = NULL, pdf = 'materias/A203.pdf' WHERE clave = 'A203';
UPDATE materia SET descripcion = 'Resuelve problemas de ingeniería con base en las derivadas parciales e integrales múltiples.

I. Vectores y funciones vectoriales
II. Derivadas parciales
III. Integrales múltiples
IV. Teoremas de integración', descripcion_fuente = NULL, pdf = 'materias/A204.pdf' WHERE clave = 'A204';
UPDATE materia SET descripcion = 'Examina las economías nacional e internacional con base en los enfoques micro y macroeconómico, así como la economía circular y la sustentabilidad.

I. Economía
II. Microeconomía
III. Teoría del Mercado
IV. Macroeconomía
V. Economía Internacional y sustentabilidad', descripcion_fuente = NULL, pdf = 'materias/A205.pdf' WHERE clave = 'A205';
UPDATE materia SET descripcion = 'Determina el algoritmo más adecuado en la solución de un problema a partir de las estrategias de diseño y la complejidad algorítmica.

I. Contextualización y notaciones
II. Estrategias de diseño deterministas
III. Estrategias de diseño no deterministas
IV. Introducción a la teoría de la complejidad', descripcion_fuente = NULL, pdf = 'materias/A301.pdf' WHERE clave = 'A301';
UPDATE materia SET descripcion = 'Programa técnicas estadísticas con Lenguaje R a partir de análisis exploratorios, técnicas y métodos de modelados.

I. Programación orientada al manejo de datos en Lenguaje R
II. Análisis exploratorio de datos
III. Técnicas y métodos de modelado', descripcion_fuente = NULL, pdf = 'materias/A302.pdf' WHERE clave = 'A302';
UPDATE materia SET descripcion = 'Construye modelos y bases de datos a partir de sus metodologías de diseño, sistemas gestores y el lenguaje SQL.

I. Sistemas de bases de datos
II. Modelado de bases de datos
III. Modelo Relacional
IV. Normalización y diseño de Bases de Datos
V. Lenguaje SQL', descripcion_fuente = NULL, pdf = 'materias/A303.pdf' WHERE clave = 'A303';
UPDATE materia SET descripcion = 'Construye modelos de probabilidad a partir de axiomas, variables aleatorias y sus funciones de distribución.

I. Probabilidad axiomática
II. Comportamiento asintótico de variables aleatorias
III. Modelación con funciones de distribución de probabilidad
IV. Modelación probabilista', descripcion_fuente = NULL, pdf = 'materias/A304.pdf' WHERE clave = 'A304';
UPDATE materia SET descripcion = 'Resuelve problemas complejos con base en algoritmos de métodos numéricos de ecuaciones lineales, no lineales y diferenciales, de derivación e integración, de álgebra lineal, de interpolación y de aproximación.

I. Solución de ecuaciones de una variable
II. Derivación e integración numérica
III. Solución de ecuaciones diferenciales ordinarias
IV. Álgebra lineal numérica
V. Interpolación y aproximación', descripcion_fuente = NULL, pdf = 'materias/A305.pdf' WHERE clave = 'A305';
UPDATE materia SET descripcion = 'Determina estados financieros pro forma y proyectos de inversión con base en las Normas de Información Financiera (NIF), el valor del dinero en el tiempo, la planeación y sus métodos de evaluación.

I. La empresa y su contexto
II. Importancia y utilización de la información financiera
III. Análisis financiero
IV. Estados financieros proforma
V. Métodos de evaluación de proyectos de inversión', descripcion_fuente = NULL, pdf = 'materias/A306.pdf' WHERE clave = 'A306';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones Web a partir del manejo de las diferentes arquitecturas, patrones de diseño y buenas prácticas.

I. Contextualización y arquitecturas de desarrollo Web
II. Sistemas y aplicaciones del lado del servidor
III. Sistemas y aplicaciones del lado del cliente
IV. Manejo y operación de servidores y servicios', descripcion_fuente = NULL, pdf = 'materias/A401.pdf' WHERE clave = 'A401';
UPDATE materia SET descripcion = 'Construye sistemas de cómputo de alto rendimiento a partir de los modelos, arquitecturas y actividades del Paralelismo, Sistemas distribuidos y GRID

I. Arquitecturas de Cómputo de Alto Desempeño
II. Cómputo Paralelo
III. Sistemas Distribuidos
IV. Arquitecturas de cómputo en Malla (GRID)', descripcion_fuente = NULL, pdf = 'materias/A402.pdf' WHERE clave = 'A402';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones de análisis de datos a partir de su adquisición, preprocesamiento, y extracción de conocimiento.

I. Programación con Lenguaje Python
II. Adquisición y almacenamiento de Datos
III. Aprendizaje automático', descripcion_fuente = NULL, pdf = 'materias/A403.pdf' WHERE clave = 'A403';
UPDATE materia SET descripcion = 'Construye sistemas de soporte de decisión a partir de bases de datos no relacionales, tecnologías OLAP y bancos de datos.

I. Sistemas de Soporte de Decisión y almacenes de datos
II. Diseño de almacenes y bancos de datos
III. Diseño de cubos OLAP
IV. Bases de datos no relacionales', descripcion_fuente = NULL, pdf = 'materias/A404.pdf' WHERE clave = 'A404';
UPDATE materia SET descripcion = 'Construye modelos estadísticos a partir de la inferencia paramétrica, no paramétrica, causal y la regresión.

I. Estadística descriptiva
II. Inferencia estadística paramétrica
III. Estadística no paramétrica
IV. Regresión
V. Inferencia causal', descripcion_fuente = NULL, pdf = 'materias/A405.pdf' WHERE clave = 'A405';
UPDATE materia SET descripcion = 'Aplica modelos y estrategias de liderazgo personal en las relaciones colaborativas y en la toma de decisiones con base en sus principios, procedimientos y tecnología.

I. Principios del liderazgo
II. Interacción e influencia en relaciones colaborativas
III. Conocimiento y tecnologías para la toma de decisiones
IV. Liderazgo adaptativo para el desarrollo de talento', descripcion_fuente = NULL, pdf = 'materias/A406.pdf' WHERE clave = 'A406';
UPDATE materia SET descripcion = 'Propone una máquina de aprendizaje con base en los tipos de aprendizaje, algoritmos y medidas de desempeño.

I. Inteligencia artificial y sus aplicaciones
II. Aprendizaje supervisado
III. Aprendizaje no supervisado
IV. Modelos de predicción', descripcion_fuente = NULL, pdf = 'materias/A501.pdf' WHERE clave = 'A501';
UPDATE materia SET descripcion = 'Aplica técnicas a datos recolectados a partir de su preprocesamiento, análisis y visualización.

I. Datos y preprocesamiento de datos
II. Visualización de datos
III. Correlación', descripcion_fuente = NULL, pdf = 'materias/A502.pdf' WHERE clave = 'A502';
UPDATE materia SET descripcion = 'Implementa procesos de minería de datos con base en los modelos de datos, el procesamiento analítico en línea y las técnicas de minado de datos.

I. Gestión de cubos OLAP
II. El proceso de minado de datos
III. Técnicas de minería de datos
IV. Plataformas para el proceso de minería de datos', descripcion_fuente = NULL, pdf = 'materias/A503.pdf' WHERE clave = 'A503';
UPDATE materia SET descripcion = 'Construye modelos estocásticos a partir de caminatas aleatorias, cadenas de Markov y procesos de Poisson.

I. Descripción de procesos estocásticos
II. Caminatas aleatorias y movimiento browniano
III. Procesos de Poisson
IV. Cadenas de Markov
V. Modelos de decisión estocásticos', descripcion_fuente = NULL, pdf = 'materias/A504.pdf' WHERE clave = 'A504';
UPDATE materia SET descripcion = 'Resuelve problemas de optimización y teoría de la información a partir de técnicas algorítmicas de problemas lineales y no lineales y la entropía.

I. Optimización lineal
II. Optimización no lineal
III. Teoría de la información', descripcion_fuente = NULL, pdf = 'materias/A505.pdf' WHERE clave = 'A505';
UPDATE materia SET descripcion = 'Aplica métodos y técnicas de investigación documental y de campo, a partir de procedimientos sistemáticos aplicables a la formulación y desarrollo de trabajos de investigación.

I. Metodología de la investigación en ingeniería
II. El desarrollo de la investigación
III. Divulgación de la investigación científica', descripcion_fuente = NULL, pdf = 'materias/A506.pdf' WHERE clave = 'A506';
UPDATE materia SET descripcion = 'Descubre aspectos relevantes de textos con base la normalización, procesamiento semántico, clasificación y agrupamiento, análisis de personalidad, opinión y relación con otros tipos de datos y extracción de información.

I. Contextualización y normalización de textos
II. Procesamiento semántico de texto
III. Clasificación y agrupamiento de textos
IV. Análisis de personalidad y opinión
V. Análisis de textos en relación con otros tipos de datos', descripcion_fuente = NULL, pdf = 'materias/A601.pdf' WHERE clave = 'A601';
UPDATE materia SET descripcion = 'Desarrolla sistemas de analítica avanzados de datos con base en Modelos de regresión avanzados, clasificación y agrupamiento.

I. Modelos de regresión avanzados
II. Clasificación
III. Modelos de agrupamiento en la analítica avanzada', descripcion_fuente = NULL, pdf = 'materias/A602.pdf' WHERE clave = 'A602';
UPDATE materia SET descripcion = 'Realiza predicciones en el análisis de conjuntos de datos a partir de modelos de regresión y clasificación y estrategias de modelado.

I. Estrategias para el modelado predictivo
II. Modelos predictivos de regresión
III. Modelos predictivos de clasificación', descripcion_fuente = NULL, pdf = 'materias/A603.pdf' WHERE clave = 'A603';
UPDATE materia SET descripcion = 'Evalúa series de tiempo de datos con base en modelos estadísticos.

I. Características de series de tiempo
II. Procesos lineales en tiempo discreto
III. Análisis espectral y filtrado', descripcion_fuente = NULL, pdf = 'materias/A604.pdf' WHERE clave = 'A604';
UPDATE materia SET descripcion = 'Profundiza en lo visto en Estadística: modelos de regresión, análisis multivariado, diseño de experimentos e inferencia para analizar datos complejos.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A620.pdf' WHERE clave = 'A620';
UPDATE materia SET descripcion = 'Optativa de contenido variable: estudia técnicas recientes o especializadas de inteligencia artificial aplicadas a la ciencia de datos. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A721.pdf' WHERE clave = 'A621';
UPDATE materia SET descripcion = 'Optativa de contenido variable sobre aprendizaje profundo: arquitecturas recientes de redes neuronales y sus aplicaciones. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A722.pdf' WHERE clave = 'A622';
UPDATE materia SET descripcion = 'Optativa de contenido variable sobre procesamiento de lenguaje natural: modelos y técnicas recientes para analizar y generar texto. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A723.pdf' WHERE clave = 'A623';
UPDATE materia SET descripcion = 'Aplica herramientas computacionales a datos biológicos: bases de datos de secuencias, alineamiento de secuencias de ADN y proteínas, y análisis básicos de genómica.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A624.pdf' WHERE clave = 'A624';
UPDATE materia SET descripcion = 'Continuación de Bioinformática básica: análisis de datos genómicos a gran escala, filogenia, estructura de proteínas y aprendizaje automático aplicado a datos biológicos.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A725.pdf' WHERE clave = 'A625';
UPDATE materia SET descripcion = 'Captura, almacena, analiza y visualiza datos geoespaciales: datos raster y vectoriales, sistemas de coordenadas y análisis espacial con herramientas de sistemas de información geográfica.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A626.pdf' WHERE clave = 'A626';
UPDATE materia SET descripcion = 'Identifica amenazas y vulnerabilidades de los sistemas de información y aplica controles para proteger los datos: criptografía básica, seguridad en redes y gestión de riesgos.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A627.pdf' WHERE clave = 'A627';
UPDATE materia SET descripcion = 'Continuación de Ciberseguridad: protege datos personales y sensibles con base en la legislación mexicana de protección de datos, técnicas de anonimización y buenas prácticas de privacidad.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A728.pdf' WHERE clave = 'A628';
UPDATE materia SET descripcion = 'Propone proyectos y modelos de negocio con base en los principios y fundamentos del emprendimiento e innovación tecnológica.

I. Innovación
II. Innovación tecnológica
III. Emprendimiento
IV. Emprendimiento tecnológico
V. Plan de Negocio', descripcion_fuente = 'Programa oficial de la misma unidad de aprendizaje en IIA 2020 (B740); el PDF de LCD es un escaneo sin texto.', pdf = 'materias/A729.pdf' WHERE clave = 'A629';
UPDATE materia SET descripcion = 'Conoce el marco legal de la propiedad intelectual e industrial en México (derechos de autor, patentes, marcas y secretos industriales) y cómo proteger y registrar el software, los datos y las innovaciones tecnológicas.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A630.pdf' WHERE clave = 'A630';
UPDATE materia SET descripcion = 'Construye modelos de simulación de sistemas: generación de números aleatorios, simulación Monte Carlo y de eventos discretos, y análisis de sus resultados.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A631.pdf' WHERE clave = 'A631';
UPDATE materia SET descripcion = 'Continuación de Simulación básica: modelos de simulación más complejos (dinámica de sistemas, basados en agentes), su validación y su uso para tomar decisiones.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A732.pdf' WHERE clave = 'A632';
UPDATE materia SET descripcion = 'Maneja las capas de presentación de plataformas de grandes volúmenes de datos a partir de sus principios.

I. Principios de grandes volúmenes de datos
II. Plataformas de grandes volúmenes de datos
III. Capas de presentación', descripcion_fuente = NULL, pdf = 'materias/A701.pdf' WHERE clave = 'A701';
UPDATE materia SET descripcion = 'Propone modelos econométricos con base en la valoración de los métodos predictivos.

I. Estrategias para los Modelos Econométricos
II. Análisis de los supuestos del modelo clásico
III. Modelos predictivos de clasificación', descripcion_fuente = NULL, pdf = 'materias/A702.pdf' WHERE clave = 'A702';
UPDATE materia SET descripcion = 'Desarrolla la primera fase de un proyecto científico o tecnológico en cómputo viable y factible con base en metodologías y técnicas de desarrollo de sistemas.

I. Planeación de proyecto
II. Análisis y diseño
III. Prototipos', descripcion_fuente = NULL, pdf = 'materias/A703.pdf' WHERE clave = 'A703';
UPDATE materia SET descripcion = 'Planea, ejecuta y controla proyectos de tecnologías de la información: alcance, tiempos, costos, riesgos y calidad, con metodologías tradicionales y ágiles.', descripcion_fuente = 'Investigación propia; materia del 7.º semestre de LCD 2020 (mapa curricular de ESCOM): https://www.escom.ipn.mx/htmls/oferta/mapaCurrLCD2020.php', pdf = 'materias/A704.pdf' WHERE clave = 'A704';
UPDATE materia SET descripcion = 'Profundiza en lo visto en Estadística: modelos de regresión, análisis multivariado, diseño de experimentos e inferencia para analizar datos complejos.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A620.pdf' WHERE clave = 'A720';
UPDATE materia SET descripcion = 'Optativa de contenido variable: estudia técnicas recientes o especializadas de inteligencia artificial aplicadas a la ciencia de datos. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A721.pdf' WHERE clave = 'A721';
UPDATE materia SET descripcion = 'Optativa de contenido variable sobre aprendizaje profundo: arquitecturas recientes de redes neuronales y sus aplicaciones. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A722.pdf' WHERE clave = 'A722';
UPDATE materia SET descripcion = 'Optativa de contenido variable sobre procesamiento de lenguaje natural: modelos y técnicas recientes para analizar y generar texto. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A723.pdf' WHERE clave = 'A723';
UPDATE materia SET descripcion = 'Aplica herramientas computacionales a datos biológicos: bases de datos de secuencias, alineamiento de secuencias de ADN y proteínas, y análisis básicos de genómica.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A624.pdf' WHERE clave = 'A724';
UPDATE materia SET descripcion = 'Continuación de Bioinformática básica: análisis de datos genómicos a gran escala, filogenia, estructura de proteínas y aprendizaje automático aplicado a datos biológicos.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A725.pdf' WHERE clave = 'A725';
UPDATE materia SET descripcion = 'Captura, almacena, analiza y visualiza datos geoespaciales: datos raster y vectoriales, sistemas de coordenadas y análisis espacial con herramientas de sistemas de información geográfica.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A626.pdf' WHERE clave = 'A726';
UPDATE materia SET descripcion = 'Identifica amenazas y vulnerabilidades de los sistemas de información y aplica controles para proteger los datos: criptografía básica, seguridad en redes y gestión de riesgos.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A627.pdf' WHERE clave = 'A727';
UPDATE materia SET descripcion = 'Continuación de Ciberseguridad: protege datos personales y sensibles con base en la legislación mexicana de protección de datos, técnicas de anonimización y buenas prácticas de privacidad.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A728.pdf' WHERE clave = 'A728';
UPDATE materia SET descripcion = 'Propone proyectos y modelos de negocio con base en los principios y fundamentos del emprendimiento e innovación tecnológica.

I. Innovación
II. Innovación tecnológica
III. Emprendimiento
IV. Emprendimiento tecnológico
V. Plan de Negocio', descripcion_fuente = 'Programa oficial de la misma unidad de aprendizaje en IIA 2020 (B740); el PDF de LCD es un escaneo sin texto.', pdf = 'materias/A729.pdf' WHERE clave = 'A729';
UPDATE materia SET descripcion = 'Conoce el marco legal de la propiedad intelectual e industrial en México (derechos de autor, patentes, marcas y secretos industriales) y cómo proteger y registrar el software, los datos y las innovaciones tecnológicas.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A630.pdf' WHERE clave = 'A730';
UPDATE materia SET descripcion = 'Construye modelos de simulación de sistemas: generación de números aleatorios, simulación Monte Carlo y de eventos discretos, y análisis de sus resultados.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A631.pdf' WHERE clave = 'A731';
UPDATE materia SET descripcion = 'Continuación de Simulación básica: modelos de simulación más complejos (dinámica de sistemas, basados en agentes), su validación y su uso para tomar decisiones.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas LCD 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularLCD2020_optativas.pdf', pdf = 'materias/A732.pdf' WHERE clave = 'A732';
UPDATE materia SET descripcion = 'Desarrolla habilidades personales, sociales y directivas en la integración de equipos directivos, con base en una visión estratégica de liderazgo y de toma de decisiones.

I. Fundamentos de la alta dirección y planeación estratégica
II. Habilidades personales y sociales para la alta dirección
III. Habilidades directivas', descripcion_fuente = 'Programa oficial de la misma unidad de aprendizaje en IIA 2020 (B804), idéntico al de ISC 2020 (C805); el PDF de LCD es un escaneo sin texto.', pdf = 'materias/A801.pdf' WHERE clave = 'A801';
UPDATE materia SET descripcion = 'Gestiona organizaciones de innovación tecnológica con base en las competencias gerenciales.

I. Aspectos básicos de la gestión empresarial
II. Gestión estratégica en las empresas de innovación tecnológica
III. Gestión operativa de la empresa
IV. Gestión del capital humano y la calidad
V. Tendencias en la gestión empresarial', descripcion_fuente = 'Programa oficial de la misma unidad de aprendizaje en IIA 2020 (B802), idéntico al de ISC 2020 (C803); el PDF de LCD es un escaneo sin texto.', pdf = 'materias/A802.pdf' WHERE clave = 'A802';
UPDATE materia SET descripcion = 'Implementa un proyecto científico o tecnológico en cómputo, con base en técnicas y herramientas de desarrollo, y en la documentación sistemática.

I. Implementación y pruebas
II. Integración y resultados
III. Presentación y defensa del proyecto', descripcion_fuente = NULL, pdf = 'materias/A803.pdf' WHERE clave = 'A803';
UPDATE materia SET descripcion = 'Programa aplicaciones a partir de sentencias de control, funciones, apuntadores y archivos.

I. Programación Estructurada
II. Apuntadores, tipos de Datos Estructurados y funciones
III. Manejo de Memoria Dinámica y Archivos', descripcion_fuente = NULL, pdf = 'materias/B101.pdf' WHERE clave = 'B101';
UPDATE materia SET descripcion = 'Plantea algoritmos matemáticos y estructuras discretas con base en sus propiedades y argumentos válidos con lenguaje formal.

I. Lógica
II. Teoría de Conjuntos y
III. Números Enteros
III. Estructuras Discretas para la Computación', descripcion_fuente = NULL, pdf = 'materias/B102.pdf' WHERE clave = 'B102';
UPDATE materia SET descripcion = 'Emplea la expresión oral y escrita asertiva en diferentes contextos y audiencias de acuerdo con las características de la comunicación en el siglo XXI.

I. Comunicación asertiva
II. Comunicación oral
III. Comunicación escrita
IV. Comunicación en el siglo XXI', descripcion_fuente = NULL, pdf = 'materias/B103.pdf' WHERE clave = 'B103';
UPDATE materia SET descripcion = 'Resuelve problemas de ingeniería a partir del cálculo diferencial e integral.

I. Funciones algebraicas y trascendentes
II. Límites de funciones y continuidad
III. Derivada y sus aplicaciones
IV. Técnicas de integración
V. La integral definida y sus aplicaciones', descripcion_fuente = NULL, pdf = 'materias/B104.pdf' WHERE clave = 'B104';
UPDATE materia SET descripcion = 'Aplica la mecánica y el electromagnetismo a problemas teóricos a partir de sus principios teóricos básicos.

I. Mecánica
II. Electrostática
III. Magnetismo', descripcion_fuente = NULL, pdf = 'materias/B105.pdf' WHERE clave = 'B105';
UPDATE materia SET descripcion = 'Examina las economías nacional e internacional con base en los enfoques micro y macroeconómico, así como la economía circular y la sustentabilidad.

I. Economía
II. Microeconomía
III. Teoría del Mercado
IV. Macroeconomía
V. Economía Internacional y sustentabilidad', descripcion_fuente = NULL, pdf = 'materias/B106.pdf' WHERE clave = 'B106';
UPDATE materia SET descripcion = 'Utiliza algoritmos y estructuras de datos con base en sus órdenes de complejidad y características.

I. Algoritmos fundamentales
II. Estructuras de datos lineales
III. Estructuras de datos no lineales', descripcion_fuente = NULL, pdf = 'materias/B201.pdf' WHERE clave = 'B201';
UPDATE materia SET descripcion = 'Aplica los métodos de eliminación de Gauss-Jordan matricial a partir de las transformaciones lineales, los espacios vectoriales, valores y vectores propios.

I. Sistemas de Ecuaciones Lineales
II. Espacios Vectoriales
III. Transformaciones Lineales
IV. Valores y Vectores Propios', descripcion_fuente = NULL, pdf = 'materias/B202.pdf' WHERE clave = 'B202';
UPDATE materia SET descripcion = 'Construye sistemas lógicos combinacionales y de memoria a partir de su representación Booleana, los lenguajes de descripción de hardware y dispositivos reconfigurables.

I. Principios del diseño de Sistemas Digitales
II. Tecnología y lenguajes de programación de dispositivos reconfigurables
III. Lógica combinacional
IV. Elementos básicos de memoria digital', descripcion_fuente = NULL, pdf = 'materias/B203.pdf' WHERE clave = 'B203';
UPDATE materia SET descripcion = 'Resuelve problemas de ingeniería con base en las derivadas parciales e integrales múltiples.

I. Vectores y funciones vectoriales
II. Derivadas parciales
III. Integrales múltiples
IV. Teoremas de integración', descripcion_fuente = NULL, pdf = 'materias/B204.pdf' WHERE clave = 'B204';
UPDATE materia SET descripcion = 'Valora las implicaciones éticas y el impacto social del ejercicio profesional de la Ingeniería en Inteligencia Artificial, a partir del desarrollo histórico del conocimiento, la evolución científica y tecnológica, así como el marco regulatorio de la disciplina.

I. Desarrollo histórico del conocimiento científico y tecnológico
II. Revoluciones Industriales: tecnología e impacto
III. Ingeniería y sociedad
IV. Ética e ingeniería en inteligencia artificial
V. Inteligencia artificial, productividad y sustentabilidad', descripcion_fuente = NULL, pdf = 'materias/B205.pdf' WHERE clave = 'B205';
UPDATE materia SET descripcion = 'Determina estados financieros pro forma y proyectos de inversión con base en las Normas de Información Financiera (NIF), el valor del dinero en el tiempo, la planeación y sus métodos de evaluación.

I. La empresa y su contexto
II. Importancia y utilización de la información financiera
III. Análisis financiero
IV. Estados financieros proforma
V. Métodos de evaluación de proyectos de inversión', descripcion_fuente = NULL, pdf = 'materias/B206.pdf' WHERE clave = 'B206';
UPDATE materia SET descripcion = 'Determina el algoritmo más adecuado en la solución de problemas a partir de las estrategias de diseño y la complejidad algorítmica.

I. Contextualización y notaciones
II. Estrategias de diseño deterministas
III. Estrategias de diseño no deterministas
IV. Introducción a la teoría de la complejidad', descripcion_fuente = NULL, pdf = 'materias/B301.pdf' WHERE clave = 'B301';
UPDATE materia SET descripcion = 'Crea soluciones computacionales con base en los fundamentos y técnicas de diferentes lenguajes de programación y sus paradigmas.

I. Introducción a los lenguajes de programación y sus paradigmas
II. Programación Orientada a Objetos
III. III. Lenguajes multiparadigma y de uso específico', descripcion_fuente = NULL, pdf = 'materias/B302.pdf' WHERE clave = 'B302';
UPDATE materia SET descripcion = 'Soluciona problemas de ecuaciones diferenciales de primer orden y de orden superior a través de las transformadas de Laplace y Fourier y de otras metodologías.

I. Ecuaciones diferenciales de primer orden
II. Ecuaciones diferenciales de orden superior
III. Transformada de Laplace
IV. Transformada de Fourier', descripcion_fuente = NULL, pdf = 'materias/B303.pdf' WHERE clave = 'B303';
UPDATE materia SET descripcion = 'Construye modelos y bases de datos a partir de metodologías de diseño, sistemas gestores de bases de datos y el lenguaje SQL.

I. Sistemas de bases de datos
II. Modelado de bases de datos
III. Modelo relacional
IV. Diseño de bases de datos relacionales y normalización
V. Lenguaje SQL', descripcion_fuente = NULL, pdf = 'materias/B304.pdf' WHERE clave = 'B304';
UPDATE materia SET descripcion = 'Diseña sistemas digitales secuenciales y de memoria a partir de máquinas deterministas y lenguajes de descripción de hardware.

I. Registros
II. Diseño de sistemas digitales
III. Contadores
IV. Memorias
V. V. Máquina de estado algorítmica', descripcion_fuente = NULL, pdf = 'materias/B305.pdf' WHERE clave = 'B305';
UPDATE materia SET descripcion = 'Aplica modelos y estrategias de liderazgo personal en las relaciones colaborativas y en la toma de decisiones con base en sus principios, procedimientos y tecnología.

I. Principios del liderazgo
II. Interacción e influencia en relaciones colaborativas
III. Conocimiento y tecnologías para la toma de decisiones
IV. Liderazgo adaptativo para el desarrollo de talento', descripcion_fuente = NULL, pdf = 'materias/B306.pdf' WHERE clave = 'B306';
UPDATE materia SET descripcion = 'Diseña sistemas inteligentes a partir de algoritmos de aprendizaje, modelos de representación de conocimiento y aprendizaje de máquina.

I. Inteligencia artificial
II. Algoritmos de búsqueda
III. Modelos de representación del conocimiento
IV. Aprendizaje de máquina', descripcion_fuente = NULL, pdf = 'materias/B401.pdf' WHERE clave = 'B401';
UPDATE materia SET descripcion = 'Construye modelos estadísticos y probabilísticos a partir de la inferencia estadística paramétrica, regresión e inferencia causal.

I. Estadística descriptiva
II. Probabilidad
III. Inferencia estadística paramétrica
IV. Regresión
V. Inferencia causal', descripcion_fuente = NULL, pdf = 'materias/B402.pdf' WHERE clave = 'B402';
UPDATE materia SET descripcion = 'Aplica métodos y modelos matemáticos a partir de funciones de variable compleja y vectoriales, de la descomposición y análisis de matrices y de los principios de entropía e información mutua.

I. Variable compleja, sus funciones y series
II. Optimización de función vectorial
III. Algebra lineal avanzada
IV. Teoría de la información', descripcion_fuente = NULL, pdf = 'materias/B403.pdf' WHERE clave = 'B403';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones Web a partir de las diferentes arquitecturas, patrones de diseño y buenas prácticas.

I. Contextualización y arquitecturas de desarrollo Web
II. Desarrollo de aplicaciones del lado del servidor
III. Desarrollo del lado cliente
IV. Manejo y operación de servidores y servicios', descripcion_fuente = NULL, pdf = 'materias/B404.pdf' WHERE clave = 'B404';
UPDATE materia SET descripcion = 'Diseña sistemas de información a partir de las metodologías de análisis, modelado de sistemas, las herramientas de diseño estático y dinámico de sistema.

I. Metodologías de desarrollo y modelado de sistemas
II. Análisis para el desarrollo de sistemas
III. Diseño estático de sistema
IV. Diseño dinámico de sistema', descripcion_fuente = NULL, pdf = 'materias/B405.pdf' WHERE clave = 'B405';
UPDATE materia SET descripcion = 'Aplica diferentes técnicas en el procesamiento de imágenes digitales con base en los tipos de imágenes y modelos de color.

I. Imágenes digitales
II. Transformaciones básicas
III. Transformaciones de vecindad
IV. Morfología matemática
V. Modificación de la imagen en el dominio de la frecuencia', descripcion_fuente = NULL, pdf = 'materias/B406.pdf' WHERE clave = 'B406';
UPDATE materia SET descripcion = 'Implementa sistemas de aprendizaje automatizado a partir de sus principios, algoritmos y análisis de complejidad.

I. Principios del aprendizaje de máquina
II. Algoritmos para tareas descriptivas
III. Algoritmos para tareas predictivas
IV. Aprendizaje de series de tiempo
V. Programación dinámica y aprendizaje por refuerzo', descripcion_fuente = NULL, pdf = 'materias/B501.pdf' WHERE clave = 'B501';
UPDATE materia SET descripcion = 'Implementa sistemas de visión artificial con base en los algoritmos de segmentación de zonas de interés, extracción de características y reconocimiento.

I. Fundamentos de visión artificial
II. Segmentación
III. Reconocimiento de objetos en la imagen
IV. Visión en múltiples dimensiones
V. Seguimiento de movimiento', descripcion_fuente = NULL, pdf = 'materias/B502.pdf' WHERE clave = 'B502';
UPDATE materia SET descripcion = 'Aplica los fundamentos y aplicaciones de la Teoría de la Computación a partir de la teoría de autómatas, expresiones regulares y lenguaje y máquina de Turing.

I. Autómatas finitos
II. Lenguajes y expresiones regulares
III. Autómatas de Pila
IV. Máquina de Turing', descripcion_fuente = NULL, pdf = 'materias/B503.pdf' WHERE clave = 'B503';
UPDATE materia SET descripcion = 'Analizar señales y sistemas discretos con base en la transformada de Fourier, Z y Wavelet para su implementación computacional.

I. Señales y Sistemas discretos
II. Análisis de Fourier en tiempo discreto
III. Transformada Z
IV. Filtros digitales
V. Tópicos especiales', descripcion_fuente = NULL, pdf = 'materias/B504.pdf' WHERE clave = 'B504';
UPDATE materia SET descripcion = 'Implementa soluciones a problemas con base en algoritmos bioinspirados.

I. Introducción algoritmos bioinspirados
II. Cómputo evolutivo 1: Algoritmos genéticos
III. Cómputo evolutivo 2: Programación genética
IV. Autómatas celulares
V. Inteligencia de enjambre', descripcion_fuente = NULL, pdf = 'materias/B505.pdf' WHERE clave = 'B505';
UPDATE materia SET descripcion = 'Aplica las tecnologías de lenguaje natural a partir de los procesos de normalización de textos, procesamiento semántico de textos, extracción de información, análisis de personalidad y opinión, de diálogo y traducción automática.

I. Contextualización y normalización de textos
II. Procesamiento semántico de textos y extracción de información
III. Análisis de personalidad y opinión
IV. Sistemas de diálogo
V. Traducción automática', descripcion_fuente = NULL, pdf = 'materias/B506.pdf' WHERE clave = 'B506';
UPDATE materia SET descripcion = 'Diseña aplicaciones paralelas con base en el cómputo paralelo.

I. Acercamiento al cómputo paralelo
II. Diseño y análisis de programas paralelos
III. Programación paralela en sistemas de memoria compartida
IV. Programación paralela en sistemas distribuidos
V. Programación basada en flujo de datos', descripcion_fuente = NULL, pdf = 'materias/B601.pdf' WHERE clave = 'B601';
UPDATE materia SET descripcion = 'Evalúa modelos de redes neuronales con base en la aplicación, la arquitectura, el modo de aprendizaje y su desempeño.

I. Fundamentos de redes neurales
II. El perceptrón
III. Modelos supervisados
IV. Modelos no supervisados
V. Redes neuronales profundas', descripcion_fuente = NULL, pdf = 'materias/B602.pdf' WHERE clave = 'B602';
UPDATE materia SET descripcion = 'Aplica la ingeniería de software en el desarrollo y gestión de proyectos a partir de las metodologías, los procesos y técnicas de aseguramiento de la calidad.

I. La ingeniería de software y su importancia
II. Proceso de gestión de proyectos
III. Metodologías de gestión de proyectos
IV. Calidad y normas de calidad
V. Otras temáticas de la ingeniería de software', descripcion_fuente = NULL, pdf = 'materias/B603.pdf' WHERE clave = 'B603';
UPDATE materia SET descripcion = 'Aplica métodos y técnicas de investigación documental y de campo, a partir de procedimientos sistemáticos aplicables a la formulación y desarrollo de trabajos de investigación.

I. Metodología de la investigación científica
II. El protocolo de investigación
III. Comunicación y divulgación científica', descripcion_fuente = NULL, pdf = 'materias/B604.pdf' WHERE clave = 'B604';
UPDATE materia SET descripcion = 'Propone proyectos y modelos de negocio con base en los principios y fundamentos del emprendimiento e innovación tecnológica.

I. Innovación
II. Innovación tecnológica
III. Emprendimiento
IV. Emprendimiento tecnológico
V. Plan de Negocio', descripcion_fuente = NULL, pdf = 'materias/B740.pdf' WHERE clave = 'B640';
UPDATE materia SET descripcion = 'Conoce el marco legal de la propiedad intelectual e industrial en México (derechos de autor, patentes, marcas y secretos industriales) y cómo proteger y registrar el software y las innovaciones tecnológicas.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B641.pdf' WHERE clave = 'B641';
UPDATE materia SET descripcion = 'Propone sistemas de procesamiento de lenguaje natural a partir de la clasificación y agrupación de textos, emisión de respuestas a preguntas, recomendaciones y la detección de autoría o plagio de textos.

I. Aplicaciones de clasificación y agrupamiento de textos
II. Aplicaciones de recomendación basadas en personalidad y opinión
III. Aplicaciones de análisis semántico de lenguaje natural
IV. Aplicaciones de análisis de textos en lenguaje natural
V. Aplicaciones de generación de textos en lenguaje natural', descripcion_fuente = NULL, pdf = 'materias/B642.pdf' WHERE clave = 'B642';
UPDATE materia SET descripcion = 'Selecciona un simulador de sistemas multiagentes con base en su objetivo, desempeño y las teorías de agentes.

I. Inteligencia Artificial distribuida
II. Teoría de agentes
III. Implementación de sistemas multiagentes
IV. Simuladores de sistemas multiagentes', descripcion_fuente = NULL, pdf = 'materias/B643.pdf' WHERE clave = 'B643';
UPDATE materia SET descripcion = 'Continuación de Sistemas multiagentes: diseña e implementa aplicaciones en las que varios agentes inteligentes se coordinan, negocian o compiten (simulación, robótica, logística, mercados) sobre plataformas de agentes.', descripcion_fuente = 'Investigación propia a partir del programa oficial de Sistemas multiagentes, que la marca como su consecuente: https://www.escom.ipn.mx/docs/oferta/uaoIIA2020/sistemasMultiagentes_IIA2020.pdf', pdf = 'materias/B744.pdf' WHERE clave = 'B644';
UPDATE materia SET descripcion = 'Diseña procesos de minería de datos con base en los modelos, el pre-procesamiento de datos, las técnicas y plataformas de minado.

I. El proceso de minado de datos
II. Preprocesamiento de datos
III. Técnicas de minería de datos
IV. Plataformas para el proceso de minería de datos', descripcion_fuente = NULL, pdf = 'materias/B645.pdf' WHERE clave = 'B645';
UPDATE materia SET descripcion = 'Maneja grandes volúmenes de datos: sus principios, las plataformas para almacenarlos y procesarlos, y cómo presentar los resultados.

I. Principios de grandes volúmenes de datos
II. Plataformas de grandes volúmenes de datos
III. Capas de presentación', descripcion_fuente = 'Temas del programa oficial de Big Data en ISC 2020 (C703) y LCD 2020 (A701), que coinciden; el propósito es orientativo. El PDF de IIA es un escaneo sin texto.', pdf = 'materias/B746.pdf' WHERE clave = 'B646';
UPDATE materia SET descripcion = 'Optativa de contenido variable: estudia técnicas recientes o especializadas de inteligencia artificial que no cubren las materias obligatorias. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B747.pdf' WHERE clave = 'B647';
UPDATE materia SET descripcion = 'Implementa tecnologías de nube en sistemas informáticos a partir de sus tipos, configuración y criterios de seguridad.

I. Primer acercamiento al cómputo en la nube
II. Configuración e implantación de una nube
III. Seguridad en las nubes informáticas', descripcion_fuente = NULL, pdf = 'materias/B648.pdf' WHERE clave = 'B648';
UPDATE materia SET descripcion = 'Programa robots móviles: modelado de su movimiento, sensores y actuadores, localización, construcción de mapas y planeación de trayectorias, con simuladores y herramientas de robótica.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B749.pdf' WHERE clave = 'B649';
UPDATE materia SET descripcion = 'Diseña mecanismos de interacción en sistemas de computadora usables con base en el entendimiento de la tecnología y percepción humana.

I. Fundamentos de la interacción humano máquina
II. Proceso de diseño de interfaces humano máquina
III. Interacciones basadas en lenguaje natural
IV. Interacciones basadas en visión de computadora
V. Otros tipos de interacciones', descripcion_fuente = NULL, pdf = 'materias/B650.pdf' WHERE clave = 'B650';
UPDATE materia SET descripcion = 'Construye aplicaciones de programación de dispositivos móviles a partir de la ingeniería de software, patrones de diseño, criterios de usabilidad y manejo de frameworks.

I. Ingeniería de software para dispositivos móviles
II. Desarrollo de aplicaciones Android
III. Desarrollo de aplicaciones iOS
IV. Desarrollo de aplicaciones multiplataforma', descripcion_fuente = NULL, pdf = 'materias/B651.pdf' WHERE clave = 'B651';
UPDATE materia SET descripcion = 'Lleva modelos de inteligencia artificial a dispositivos con recursos limitados (microcontroladores y tarjetas embebidas): optimización y despliegue de modelos, lectura de sensores e inferencia en el propio dispositivo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B752.pdf' WHERE clave = 'B652';
UPDATE materia SET descripcion = 'Desarrolla la primera fase de un proyecto científico o tecnológico en cómputo viable y factible con base en metodologías y técnicas de desarrollo de sistemas.

I. Planeación de proyecto
II. Análisis y diseño
III. Prototipos', descripcion_fuente = NULL, pdf = 'materias/B701.pdf' WHERE clave = 'B701';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones de reconocimiento de voz a partir de patrones estadísticos y redes neuronales.

I. Análisis de voz
II. Procesamiento de señales acústicas
III. Reconocimiento automático de voz', descripcion_fuente = NULL, pdf = 'materias/B702.pdf' WHERE clave = 'B702';
UPDATE materia SET descripcion = 'Aplica la formulación y evaluación de proyectos a partir de sus principios, práctica y la legislación vigente.

I. Planteamiento del proyecto
II. Evaluación de un proyecto
III. Desarrollo de un proyecto', descripcion_fuente = NULL, pdf = 'materias/B703.pdf' WHERE clave = 'B703';
UPDATE materia SET descripcion = 'Propone proyectos y modelos de negocio con base en los principios y fundamentos del emprendimiento e innovación tecnológica.

I. Innovación
II. Innovación tecnológica
III. Emprendimiento
IV. Emprendimiento tecnológico
V. Plan de Negocio', descripcion_fuente = NULL, pdf = 'materias/B740.pdf' WHERE clave = 'B740';
UPDATE materia SET descripcion = 'Conoce el marco legal de la propiedad intelectual e industrial en México (derechos de autor, patentes, marcas y secretos industriales) y cómo proteger y registrar el software y las innovaciones tecnológicas.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B641.pdf' WHERE clave = 'B741';
UPDATE materia SET descripcion = 'Propone sistemas de procesamiento de lenguaje natural a partir de la clasificación y agrupación de textos, emisión de respuestas a preguntas, recomendaciones y la detección de autoría o plagio de textos.

I. Aplicaciones de clasificación y agrupamiento de textos
II. Aplicaciones de recomendación basadas en personalidad y opinión
III. Aplicaciones de análisis semántico de lenguaje natural
IV. Aplicaciones de análisis de textos en lenguaje natural
V. Aplicaciones de generación de textos en lenguaje natural', descripcion_fuente = NULL, pdf = 'materias/B642.pdf' WHERE clave = 'B742';
UPDATE materia SET descripcion = 'Selecciona un simulador de sistemas multiagentes con base en su objetivo, desempeño y las teorías de agentes.

I. Inteligencia Artificial distribuida
II. Teoría de agentes
III. Implementación de sistemas multiagentes
IV. Simuladores de sistemas multiagentes', descripcion_fuente = NULL, pdf = 'materias/B643.pdf' WHERE clave = 'B743';
UPDATE materia SET descripcion = 'Continuación de Sistemas multiagentes: diseña e implementa aplicaciones en las que varios agentes inteligentes se coordinan, negocian o compiten (simulación, robótica, logística, mercados) sobre plataformas de agentes.', descripcion_fuente = 'Investigación propia a partir del programa oficial de Sistemas multiagentes, que la marca como su consecuente: https://www.escom.ipn.mx/docs/oferta/uaoIIA2020/sistemasMultiagentes_IIA2020.pdf', pdf = 'materias/B744.pdf' WHERE clave = 'B744';
UPDATE materia SET descripcion = 'Diseña procesos de minería de datos con base en los modelos, el pre-procesamiento de datos, las técnicas y plataformas de minado.

I. El proceso de minado de datos
II. Preprocesamiento de datos
III. Técnicas de minería de datos
IV. Plataformas para el proceso de minería de datos', descripcion_fuente = NULL, pdf = 'materias/B645.pdf' WHERE clave = 'B745';
UPDATE materia SET descripcion = 'Maneja grandes volúmenes de datos: sus principios, las plataformas para almacenarlos y procesarlos, y cómo presentar los resultados.

I. Principios de grandes volúmenes de datos
II. Plataformas de grandes volúmenes de datos
III. Capas de presentación', descripcion_fuente = 'Temas del programa oficial de Big Data en ISC 2020 (C703) y LCD 2020 (A701), que coinciden; el propósito es orientativo. El PDF de IIA es un escaneo sin texto.', pdf = 'materias/B746.pdf' WHERE clave = 'B746';
UPDATE materia SET descripcion = 'Optativa de contenido variable: estudia técnicas recientes o especializadas de inteligencia artificial que no cubren las materias obligatorias. Los temas los define la academia en cada periodo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B747.pdf' WHERE clave = 'B747';
UPDATE materia SET descripcion = 'Implementa tecnologías de nube en sistemas informáticos a partir de sus tipos, configuración y criterios de seguridad.

I. Primer acercamiento al cómputo en la nube
II. Configuración e implantación de una nube
III. Seguridad en las nubes informáticas', descripcion_fuente = NULL, pdf = 'materias/B648.pdf' WHERE clave = 'B748';
UPDATE materia SET descripcion = 'Programa robots móviles: modelado de su movimiento, sensores y actuadores, localización, construcción de mapas y planeación de trayectorias, con simuladores y herramientas de robótica.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B749.pdf' WHERE clave = 'B749';
UPDATE materia SET descripcion = 'Diseña mecanismos de interacción en sistemas de computadora usables con base en el entendimiento de la tecnología y percepción humana.

I. Fundamentos de la interacción humano máquina
II. Proceso de diseño de interfaces humano máquina
III. Interacciones basadas en lenguaje natural
IV. Interacciones basadas en visión de computadora
V. Otros tipos de interacciones', descripcion_fuente = NULL, pdf = 'materias/B650.pdf' WHERE clave = 'B750';
UPDATE materia SET descripcion = 'Construye aplicaciones de programación de dispositivos móviles a partir de la ingeniería de software, patrones de diseño, criterios de usabilidad y manejo de frameworks.

I. Ingeniería de software para dispositivos móviles
II. Desarrollo de aplicaciones Android
III. Desarrollo de aplicaciones iOS
IV. Desarrollo de aplicaciones multiplataforma', descripcion_fuente = NULL, pdf = 'materias/B651.pdf' WHERE clave = 'B751';
UPDATE materia SET descripcion = 'Lleva modelos de inteligencia artificial a dispositivos con recursos limitados (microcontroladores y tarjetas embebidas): optimización y despliegue de modelos, lectura de sensores e inferencia en el propio dispositivo.', descripcion_fuente = 'Investigación propia; materia confirmada en el mapa curricular de optativas IIA 2020 de ESCOM: https://www.escom.ipn.mx/docs/oferta/mapaCurricularIIA2020_optativas.pdf', pdf = 'materias/B752.pdf' WHERE clave = 'B752';
UPDATE materia SET descripcion = 'Implementa un proyecto científico o tecnológico en cómputo, con base en técnicas y herramientas de desarrollo, y en la documentación sistemática.

I. Implementación y pruebas
II. Integración y resultados
III. Presentación y defensa del proyecto', descripcion_fuente = NULL, pdf = 'materias/B801.pdf' WHERE clave = 'B801';
UPDATE materia SET descripcion = 'Gestiona organizaciones de innovación tecnológica con base en las competencias gerenciales.

I. Aspectos básicos de la gestión empresarial
II. Gestión estratégica en las empresas de innovación tecnológica
III. Gestión operativa de la empresa
IV. Gestión del capital humano y la calidad
V. Tendencias en la gestión empresarial', descripcion_fuente = NULL, pdf = 'materias/B802.pdf' WHERE clave = 'B802';
UPDATE materia SET descripcion = 'Desarrolla habilidades personales, sociales y directivas en la integración de equipos directivos, con base en una visión estratégica de liderazgo y de toma de decisiones.

I. Fundamentos de la alta dirección y planeación estratégica
II. Habilidades personales y sociales para la alta dirección
III. Habilidades directivas', descripcion_fuente = NULL, pdf = 'materias/B804.pdf' WHERE clave = 'B804';
UPDATE materia SET descripcion = 'Programa aplicaciones a partir de sentencias de control, funciones, apuntadores y archivos.

I. Programación Estructurada
II. Apuntadores, tipos de Datos Estructurados y funciones
III. Manejo de Memoria Dinámica y Archivos', descripcion_fuente = NULL, pdf = 'materias/C101.pdf' WHERE clave = 'C101';
UPDATE materia SET descripcion = 'Plantea algoritmos matemáticos y estructuras discretas con base en sus propiedades y argumentos válidos con lenguaje formal.

I. Lógica
II. Teoría de Conjuntos y
III. Números Enteros
III. Estructuras Discretas para la Computación', descripcion_fuente = NULL, pdf = 'materias/C102.pdf' WHERE clave = 'C102';
UPDATE materia SET descripcion = 'Soluciona problemas del área de la ingeniería a partir del cálculo diferencial y técnicas de integración.

I. Funciones algebraicas y trascendentes
II. Límites de funciones y continuidad
III. Derivada y optimización
IV. Técnicas de integración', descripcion_fuente = NULL, pdf = 'materias/C103.pdf' WHERE clave = 'C103';
UPDATE materia SET descripcion = 'Resuelve problemas geométricos y físicos a partir del estudio de las propiedades de los vectores, las funciones vectoriales en el espacio tridimensional y los teoremas integrales de Gauss, Green y Stokes.

I. El Espacio Euclidiano R3
II. Cálculo diferencial vectorial
III. Cálculo integral vectorial', descripcion_fuente = NULL, pdf = 'materias/C104.pdf' WHERE clave = 'C104';
UPDATE materia SET descripcion = 'Presenta discursos con base en la comunicación oral, escrita y su contexto.

I. La comunicación para el siglo
XXI. II. Comunicación escrita
III. Comunicación oral', descripcion_fuente = NULL, pdf = 'materias/C105.pdf' WHERE clave = 'C105';
UPDATE materia SET descripcion = 'Utiliza algoritmos y estructuras de datos con base en sus órdenes de complejidad y características.

I. Algoritmos fundamentales
II. Estructuras de datos lineales
III. Estructuras de datos no lineales', descripcion_fuente = NULL, pdf = 'materias/C201.pdf' WHERE clave = 'C201';
UPDATE materia SET descripcion = 'Aplica los métodos de eliminación de Gauss-Jordan matricial con pivoteo a partir de las transformaciones lineales, los espacios vectoriales, valores y vectores propios.

I. Sistemas de Ecuaciones Lineales
II. Espacios Vectoriales
III. Transformaciones Lineales
IV. Valores y Vectores Propios', descripcion_fuente = NULL, pdf = 'materias/C202.pdf' WHERE clave = 'C202';
UPDATE materia SET descripcion = 'Resuelve problemas de ingeniería a partir del cálculo diferencial e integral.

I. La integral definida y sus aplicaciones
II. Formas Indeterminadas e integrales impropias
III. Sucesiones y series
IV. Series de potencia', descripcion_fuente = NULL, pdf = 'materias/C203.pdf' WHERE clave = 'C203';
UPDATE materia SET descripcion = 'Aplica la mecánica y el electromagnetismo a problemas teóricos a partir de sus principios teóricos básicos.

I. Mecánica
II. Electrostática
III. Magnetismo', descripcion_fuente = NULL, pdf = 'materias/C204.pdf' WHERE clave = 'C204';
UPDATE materia SET descripcion = 'Explica el papel de la ingeniería en la sociedad a partir de la historia del conocimiento humano, su relación con la ciencia y tecnología, sus implicaciones éticas y el impacto ambiental.

I. Desarrollo histórico del conocimiento científico y tecnológico
II. Revoluciones Industriales
III. Ingeniería y sociedad
IV. Ética e ingeniería
V. Ingeniería, productividad y sustentabilidad', descripcion_fuente = NULL, pdf = 'materias/C205.pdf' WHERE clave = 'C205';
UPDATE materia SET descripcion = 'Analiza la toma de decisiones económicas con base en su entorno nacional e internacional.

I. Fundamentos de la Economía
II. Microeconomía: teoría del comportamiento del consumidor y del productor
III. Teoría del mercado: oferta, demanda y precio
IV. Macroeconomía: indicadores, variables y política económica
V. Economía internacional y sustentabilidad', descripcion_fuente = NULL, pdf = 'materias/C206.pdf' WHERE clave = 'C206';
UPDATE materia SET descripcion = 'Evalúa la resolución de problemas computacionales con base en las técnicas de análisis de complejidad y las estrategias de diseño de algoritmos.

I. Análisis de complejidad computacional
II. Estrategias de diseño de algoritmos
III. Problemas NP', descripcion_fuente = NULL, pdf = 'materias/C301.pdf' WHERE clave = 'C301';
UPDATE materia SET descripcion = 'Crea soluciones computacionales con base en los fundamentos y técnicas de diferentes lenguajes de programación y sus paradigmas.

I. Introducción a los lenguajes de programación y sus paradigmas
II. Programación Orientada a Objetos
III. Lenguajes multiparadigma y de uso específico', descripcion_fuente = NULL, pdf = 'materias/C302.pdf' WHERE clave = 'C302';
UPDATE materia SET descripcion = 'Resuelve problemas de circuitos eléctricos y de otros sistemas dinámicos a partir de ecuaciones diferenciales ordinarias.

I. Introducción a las ecuaciones diferenciales
II. Ecuaciones diferenciales de primer orden
III. Ecuaciones diferenciales lineales de segundo orden y orden superior
IV. Transformada de Laplace', descripcion_fuente = NULL, pdf = 'materias/C303.pdf' WHERE clave = 'C303';
UPDATE materia SET descripcion = 'Implementa sistemas lógicos combinacionales y de memoria a partir de su representación Booleana, los lenguajes de descripción de hardware y dispositivos reconfigurables.

I. Principios del diseño de sistemas digitales
II. Tecnología y lenguajes de programación de dispositivos reconfigurables
III. Lógica combinacional
IV. Elementos básicos de memoria digital', descripcion_fuente = NULL, pdf = 'materias/C304.pdf' WHERE clave = 'C304';
UPDATE materia SET descripcion = 'Resuelve problemas de circuitos eléctricos de acuerdo a las técnicas de análisis, teoremas de aplicación y mediciones en laboratorio.

I. Fundamentos de circuitos eléctricos
II. Análisis de circuitos en corriente directa
III. Análisis de circuitos en el dominio de la frecuencia', descripcion_fuente = NULL, pdf = 'materias/C305.pdf' WHERE clave = 'C305';
UPDATE materia SET descripcion = 'Implementa bases de datos a partir de los diferentes modelos de datos.

I. Introducción a las bases de datos
II. Modelo entidad – relación
III. Modelo relacional
IV. Álgebra y cálculo relacional
V. Lenguaje SQL', descripcion_fuente = NULL, pdf = 'materias/C306.pdf' WHERE clave = 'C306';
UPDATE materia SET descripcion = 'Utiliza las herramientas matemáticas y financieras a partir de la información generada en la empresa.

I. La empresa y su entorno
II. Importancia y utilización de la información financiera
III. Análisis de la información financiera
IV. Elementos de matemáticas financieras y la planeación financiera
V. Métodos de evaluación de proyectos de inversión', descripcion_fuente = NULL, pdf = 'materias/C307.pdf' WHERE clave = 'C307';
UPDATE materia SET descripcion = 'Construye soluciones a problemas computacionales con base en los modelos de cómputo para lenguajes regulares, lenguajes independientes del contexto y la noción de computabilidad.

I. Lenguajes regulares
II. Lenguajes independientes del contexto
III. Computabilidad', descripcion_fuente = NULL, pdf = 'materias/C401.pdf' WHERE clave = 'C401';
UPDATE materia SET descripcion = 'Analiza matemáticamente los problemas aleatorios y sus resultados a partir de los elementos de probabilidad.

I. Elementos de probabilidad
II. Variables aleatorias discretas y continuas
III. Distribuciones de probabilidad para variables discretas y continuas
IV. Distribución de varias variables aleatorias
V. Estadística paramétrica usando estimación y prueba de hipótesis', descripcion_fuente = NULL, pdf = 'materias/C402.pdf' WHERE clave = 'C402';
UPDATE materia SET descripcion = 'Obtiene las bases matemáticas de la teoría de variable compleja y el análisis de Fourier a partir de teoremas y propiedades fundamentales.

I. Operaciones con números complejos y derivación de funciones de variable compleja
II. Integración de funciones de variable compleja
III. Series y transformadas de Fourier', descripcion_fuente = NULL, pdf = 'materias/C403.pdf' WHERE clave = 'C403';
UPDATE materia SET descripcion = 'Diseña sistemas digitales secuenciales y de memoria a partir de máquinas deterministas y lenguajes de descripción de hardware.

I. Registros
II. Diseño de sistemas digitales
III. Contadores
IV. Memorias
V. Máquina de estado algorítmica', descripcion_fuente = NULL, pdf = 'materias/C404.pdf' WHERE clave = 'C404';
UPDATE materia SET descripcion = 'Resuelve circuitos con dispositivos electrónicos con base en sus características eléctricas, sus aplicaciones y las leyes que los fundamentan.

I. Dispositivos semiconductores
II. Amplificadores operacionales
III. Filtros activos', descripcion_fuente = NULL, pdf = 'materias/C405.pdf' WHERE clave = 'C405';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones Web con base en las tecnologías HTML, XML, Java, JavaScript, AJAX, un framework JavaScript y la conexión a bases de datos.

I. Aspectos básicos del desarrollo de aplicaciones Web
II. Páginas Web con HTML
III. Java Servlets
IV. Lenguaje de Marcado eXtensible (XML)
V. Hojas de estilo en cascada
VI. JavaScript y AJAX', descripcion_fuente = NULL, pdf = 'materias/C406.pdf' WHERE clave = 'C406';
UPDATE materia SET descripcion = 'Propone soluciones a las necesidades de sistemas computacionales actuales a partir del funcionamiento del sistema operativo.

I. Estructura de un sistema operativo
II. Administración de procesos
III. Administración de memoria
IV. Sistema de archivos
V. Dispositivos de entrada y salida
VI. Seguridad y virtualización', descripcion_fuente = NULL, pdf = 'materias/C407.pdf' WHERE clave = 'C407';
UPDATE materia SET descripcion = 'Desarrolla un compilador con base en el uso de generadores de analizadores léxicos y sintácticos e infraestructuras de desarrollo de compiladores.

I. Arquitectura de los compiladores
II. Analizador léxico
III. Analizador sintáctico
IV. Aplicaciones de los compiladores', descripcion_fuente = NULL, pdf = 'materias/C501.pdf' WHERE clave = 'C501';
UPDATE materia SET descripcion = 'Diseña aplicaciones eficientes en el procesamiento digital de señales en tiempo y frecuencia a partir de la teoría de análisis de señales y sistemas.

I. Señales y Sistemas
II. Análisis de Fourier en tiempo discreto
III. Transformada Z
IV. Filtros Digitales
V. Transformada Wavelets', descripcion_fuente = NULL, pdf = 'materias/C502.pdf' WHERE clave = 'C502';
UPDATE materia SET descripcion = 'Implementa un procesador de arquitectura RISC con base en un lenguaje de descripción de hardware (HDL) y dispositivos reconfigurables del tipo FPGA.

I. Organización y arquitectura de computadoras
II. Arquitectura del conjunto de instrucciones de RISC
III. Diseño e implementación de un procesador monociclo de arquitectura RISC
IV. Segmentación de la ruta de datos de un procesador RISC
V. Organización del sistema de memoria', descripcion_fuente = NULL, pdf = 'materias/C503.pdf' WHERE clave = 'C503';
UPDATE materia SET descripcion = 'Construye sistemas de medición y control a partir de sensores, acondicionamiento e instrumentación electrónica.

I. Sensores y Acondicionamiento de señales
II. Convertidores
III. Sistemas de control
IV. Introducción a los sistemas de medición virtual', descripcion_fuente = NULL, pdf = 'materias/C504.pdf' WHERE clave = 'C504';
UPDATE materia SET descripcion = 'Desarrolla un sistema de cómputo con base en el análisis de requerimientos y técnicas de diseño.

I. Fundamentos de análisis y diseño de sistemas
II. El proceso de análisis del sistema
III. Técnicas de modelado del sistema
IV. El proceso de diseño del sistema
V. Codificación y pruebas del sistema', descripcion_fuente = NULL, pdf = 'materias/C505.pdf' WHERE clave = 'C505';
UPDATE materia SET descripcion = 'Evalúa proyectos informáticos a partir de su entorno, fases de formulación, innovación, gestión y viabilidad financiera.

I. Aspectos generales de un proyecto y el análisis del entorno
II. Innovación y la gestión del mercado
III. Gestión técnica y ambiental del proyecto
IV. Gestión del presupuesto del proyecto
V. Evaluación financiera del proyecto', descripcion_fuente = NULL, pdf = 'materias/C506.pdf' WHERE clave = 'C506';
UPDATE materia SET descripcion = 'Diseña las topologías lógica y física de una red de área local a partir de sus fundamentos, técnicas de transmisión de datos, capas de acceso a la red, Internet y transporte.

I. Fundamentos de redes
II. Transmisión de datos
III. Capa de Acceso a la Red
IV. Capa de Internet
V. Capa de Transporte', descripcion_fuente = NULL, pdf = 'materias/C507.pdf' WHERE clave = 'C507';
UPDATE materia SET descripcion = 'Desarrolla sistemas inteligentes a partir de algoritmos de aprendizaje, modelos de representación de conocimiento y el aprendizaje de máquina.

I. Inteligencia artificial
II. Algoritmos de búsqueda
III. Modelos de representación del conocimiento
IV. Aprendizaje de máquina
V. Algoritmos bioinspirados', descripcion_fuente = NULL, pdf = 'materias/C601.pdf' WHERE clave = 'C601';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones embebidas y de procesamiento digital de señales a partir de los diversos recursos periféricos de un sistema en chip, lenguaje ensamblador y un lenguaje de alto nivel.

I. Arquitectura del sistema en chip
II. Periféricos básicos del sistema en chip
III. Interfaces de comunicación del sistema en chip
IV. Convertidor analógico digital
V. Sistemas operativos de tiempo real en sistemas en chip', descripcion_fuente = NULL, pdf = 'materias/C602.pdf' WHERE clave = 'C602';
UPDATE materia SET descripcion = 'Desarrolla planes de acción relacionados con el área de sistemas computacionales en cualquier giro de empresa, a partir de la optimización de los recursos, el uso de la metodología de métodos cuantitativos, criterios de sustentabilidad, e indicadores de toma de decisiones.

I. Estructura de los métodos cuantitativos para la toma de decisiones
II. Fundamentos teóricos de la Programación Lineal
III. Análisis de dualidad y sensibilidad
IV. Modelos de redes y de transporte
V. Logística y control de modelos de inventarios', descripcion_fuente = NULL, pdf = 'materias/C603.pdf' WHERE clave = 'C603';
UPDATE materia SET descripcion = 'Desarrolla modelos y bases de datos no relacionales a partir de las diferentes metodologías de diseño.

I. Fundamentos de las bases de datos no relacionales
II. Bases de Datos Key Value
III. Bases de datos de documentos
IV. Bases de datos de columnas
V. Bases de datos de grafos', descripcion_fuente = NULL, pdf = 'materias/C604.pdf' WHERE clave = 'C604';
UPDATE materia SET descripcion = 'Desarrolla productos de software que cumplan con los estándares y normas de calidad de software.

I. Conceptos básicos de calidad de software
II. Aseguramiento de la calidad basado en el producto de software
III. Estándares de calidad aplicados en la construcción de software basado en el servicio
IV. Aplicación de las normas ISO, IEEE, ISTQB en el desarrollo de software
V. Patrones de diseño para el aseguramiento de calidad del software', descripcion_fuente = NULL, pdf = 'materias/C605.pdf' WHERE clave = 'C605';
UPDATE materia SET descripcion = 'Construye modelos estadísticos de síntesis de información a partir de herramientas estadísticas.

I. Estadística descriptiva e inferencial
II. Regresión
III. Procesos estocásticos aleatorios y series de tiempo
IV. Patrones de puntos espaciales', descripcion_fuente = NULL, pdf = 'materias/C606.pdf' WHERE clave = 'C606';
UPDATE materia SET descripcion = 'Implementa sistemas de instrumentación virtual a partir de la programación gráfica.

I. Sistemas de adquisición de datos virtuales
II. Programación gráfica para virtualización de instrumentos
III. Estructuras de control del lenguaje G
IV. Tipos de datos estructurados y visualización de datos
V. Programación modular', descripcion_fuente = NULL, pdf = 'materias/C607.pdf' WHERE clave = 'C607';
UPDATE materia SET descripcion = 'Implementa aplicaciones de sistemas embebidos con base en sus periféricos y el sistema operativo Linux.

I. Fundamentos de sistemas embebidos
II. Sistemas operativos basados en Linux para sistemas embebidos
III. Programación de periféricos en sistemas embebidos basados en Linux
IV. Sistema de arranque en sistemas operativos basados en Linux
V. Personalización del sistema operativo basado en Linux', descripcion_fuente = NULL, pdf = 'materias/C608.pdf' WHERE clave = 'C608';
UPDATE materia SET descripcion = 'Implementa mecanismos de seguridad informática a partir de medidas y controles de monitorización, dispositivos de conectividad y arquitecturas de seguridad.

I. Seguridad ofensiva
II. Seguridad defensiva
III. Administración de la seguridad
IV. Monitorización y arquitecturas de seguridad', descripcion_fuente = NULL, pdf = 'materias/C609.pdf' WHERE clave = 'C609';
UPDATE materia SET descripcion = 'Construye aplicaciones criptográficas con base en algoritmos, primitivas y servicios existentes de la criptografía de clave secreta y pública.

I. Fundamentos de criptografía
II. Criptografía de clave secreta
III. Integridad
IV. Criptografía de clave pública', descripcion_fuente = NULL, pdf = 'materias/C610.pdf' WHERE clave = 'C610';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones de aprendizaje automático con base en los clasificadores lineales, no lineales y clustering.

I. Fundamentos del aprendizaje automático
II. Clasificación basada en las técnicas de las redes Bayesianas
III. Clasificadores lineales
IV. Clasificadores no lineales
V. Análisis de clústers (Clustering)', descripcion_fuente = NULL, pdf = 'materias/C611.pdf' WHERE clave = 'C611';
UPDATE materia SET descripcion = 'Evalúa la solución a problemas computables con base en los algoritmos genéticos.

I. CONCEPTOS GENERALES
II. REPRESENTACIÓN DE SOLUCIONES Y OPERADORES GENÉTICOS
III. PROBLEMAS DEL MUNDO REAL Y', descripcion_fuente = NULL, pdf = 'materias/C612.pdf' WHERE clave = 'C612';
UPDATE materia SET descripcion = 'Implementa soluciones a problemas de visualización y representación gráfica con base en técnicas de graficación por computadora.

I. Fundamentos de graficación y algoritmos básicos
II. Representaciones espaciales e iluminación
III. Modelado paramétrico y aplicaciones', descripcion_fuente = NULL, pdf = 'materias/C613.pdf' WHERE clave = 'C613';
UPDATE materia SET descripcion = 'Realiza una modelación computacional de sistemas complejos a partir de la programación de sistemas discretos, autómatas celulares y sistemas multiagentes.

I. Sistemas discretos
II. Dinámica de autómatas celulares
III. Sistemas multiagentes', descripcion_fuente = NULL, pdf = 'materias/C615.pdf' WHERE clave = 'C615';
UPDATE materia SET descripcion = 'Construye proyectos de innovación tecnológica con base en los procesos de transferencia de tecnología establecidos en materia de legislación nacional e internacional vigentes.

I. La innovación tecnológica
II. Estrategia de innovación tecnológica
III. Cooperación estratégica tecnológica
IV. Proceso de transferencia de tecnología
V. Protección estratégica tecnológica
VI. Nuevos productos: Creación, marketing y comercialización', descripcion_fuente = NULL, pdf = 'materias/C616.pdf' WHERE clave = 'C616';
UPDATE materia SET descripcion = 'Aplica los métodos de una tecnología disruptiva con base en sus fundamentos teóricos.

I. Estado actual de la tecnología disruptiva
II. Fundamentos teóricos de la tecnología disruptiva
III. Limitaciones, oportunidades y retos', descripcion_fuente = NULL, pdf = 'materias/C617.pdf' WHERE clave = 'C617';
UPDATE materia SET descripcion = 'Elabora un proyecto de software con base en una metodología de ingeniería de software.

I. Fundamentos
II. Diseño y construcción
III. Pruebas de software
IV. Calidad y modelos de madurez', descripcion_fuente = NULL, pdf = 'materias/C618.pdf' WHERE clave = 'C618';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones de red, con base en interfaces de programación y arquitectura de comunicaciones, con alto nivel de calidad y eficiencia.

I. Sockets bloqueantes
II. Arquitectura multihilos para servidores
III. Sockets no bloqueantes
IV. Protocolos de la capa de aplicación
V. Invocación a métodos remotos
VI. Aplicaciones P2P', descripcion_fuente = NULL, pdf = 'materias/C619.pdf' WHERE clave = 'C619';
UPDATE materia SET descripcion = 'Desarrolla la primera fase de un proyecto científico o tecnológico en cómputo viable y factible con base en metodologías y técnicas de desarrollo de sistemas.

I. Planeación de proyecto
II. Análisis y diseño
III. Prototipos', descripcion_fuente = NULL, pdf = 'materias/C701.pdf' WHERE clave = 'C701';
UPDATE materia SET descripcion = 'Diseña soluciones tecnológicas confiables y escalables con base en servicios basados en cómputo en la nube.

I. Antecedentes del cómputo en la nube
II. Aspectos básicos del cómputo en la nube
III. Servicios distribuidos
IV. Seguridad en la nube
V. Servicios web y microservicios', descripcion_fuente = NULL, pdf = 'materias/C702.pdf' WHERE clave = 'C702';
UPDATE materia SET descripcion = 'Aplica los principios y presentación de grandes volúmenes de datos de acuerdo con el gobierno de datos, la inteligencia artificial, la analítica empresarial, la narrativa y la ciencia de datos.

I. Principios de grandes volúmenes de datos
II. Plataformas de grandes volúmenes de datos
III. Capas de presentación', descripcion_fuente = NULL, pdf = 'materias/C703.pdf' WHERE clave = 'C703';
UPDATE materia SET descripcion = '. Desarrolla aplicaciones web a partir de las diversas arquitecturas, patrones de diseño y buenas prácticas de desarrollo de software.

I. Arquitecturas de desarrollo web
II. Desarrollo de API´s y servicios web
III. Desarrollo de aplicaciones del lado del servidor
IV. Desarrollo de aplicaciones del lado del cliente
V. Servidores y contenedores de aplicación en la nube', descripcion_fuente = NULL, pdf = 'materias/C704.pdf' WHERE clave = 'C704';
UPDATE materia SET descripcion = 'Desarrolla proyectos estructurados a partir de las técnicas de minería de datos CRISP-DM o SEMMA.

I. Gestión de cubos OLAP
II. Fundamentos y técnicas de minería de datos estadísticas
III. Fundamentos estadísticos
IV. Clasificación
V. Agrupamiento (Clúster)', descripcion_fuente = NULL, pdf = 'materias/C705.pdf' WHERE clave = 'C705';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones de adquisición de datos en el monitoreo y control de variables de proceso con base en lenguajes de programación G y comunicaciones industriales.

I. Sistemas de adquisición de datos
II. Control de instrumentos
III. Proyectos integradores con programación G
IV. Comunicaciones industriales', descripcion_fuente = NULL, pdf = 'materias/C706.pdf' WHERE clave = 'C706';
UPDATE materia SET descripcion = 'Implementa sistemas de sensores y actuadores a partir de estándares de red orientados al internet de las cosas.

I. Fundamentos teóricos del internet de las cosas
II. Sensores, actuadores y conectividad
III. Estándares de red orientados a Internet de las Cosas
IV. Administración de servicios', descripcion_fuente = NULL, pdf = 'materias/C707.pdf' WHERE clave = 'C707';
UPDATE materia SET descripcion = 'Diseña un modelo de gobierno y seguridad de tecnología de la información a partir de los marcos de trabajo COBIT 2019, PMBOK, ITIL V.4, ISO 27000, ISO 22301.

I. Modelos de Gobierno Corporativo y de Tecnología
II. Gestión financiera de proyectos de Tecnología de Información (TI)
III. Gestión de Tecnologías de Información
IV. Seguridad de la información
V. Gestión de riesgos de Tecnología de Información', descripcion_fuente = NULL, pdf = 'materias/C708.pdf' WHERE clave = 'C708';
UPDATE materia SET descripcion = 'Crea soluciones a problemas de seguridad de la información a partir de la criptografía basada en curvas elípticas, protocolos de seguridad y criptografía en dispositivos con recursos limitados.

I. Criptografía basada en curvas elípticas
II. Protocolos de seguridad que utilizan primitivas criptográficas
III. Criptografía para dispositivos con recursos limitados', descripcion_fuente = NULL, pdf = 'materias/C709.pdf' WHERE clave = 'C709';
UPDATE materia SET descripcion = 'Aplica el procesamiento de lenguaje natural a partir de los procesos de normalización de textos, extracción de información, clasificación de textos, análisis de opinión y sistemas de diálogo.

I. Contextualización y normalización del texto
II. Representación del texto y extracción de información
III. Clasificación y agrupamiento de textos
IV. Análisis de opinión y detección de emociones
V. Sistemas de diálogo', descripcion_fuente = NULL, pdf = 'materias/C710.pdf' WHERE clave = 'C710';
UPDATE materia SET descripcion = 'Construye aplicaciones de bioinformática con base en el análisis de secuencias biológicas y la representación computacional del flujo de información de cadenas peptídicas a estructura tridimensional con función biológica y la simulación de su dinámica.

I. Bioinformática estructural
II. Análisis de secuencias biológicas
III. Bioinformática aplicada', descripcion_fuente = NULL, pdf = 'materias/C711.pdf' WHERE clave = 'C711';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones de realidad virtual y aumentada con base en las tecnologías y los principios de funcionamiento y programación.

I. Antecedentes y tecnologías para realidad virtual y aumentada
II. Programación de los sistemas de realidad virtual y aumentada
III. Aplicaciones de los sistemas de realidad virtual y aumentada', descripcion_fuente = NULL, pdf = 'materias/C712.pdf' WHERE clave = 'C712';
UPDATE materia SET descripcion = 'Implementa soluciones a problemas de procesamiento, extracción e interpretación de imágenes digitales con base en técnicas de análisis de imágenes.

I. Fundamentos del análisis de imágenes
II. Transformaciones de imágenes digitales
III. Extracción y etiquetado de regiones de interés
IV. Aprendizaje automatizado para imágenes', descripcion_fuente = NULL, pdf = 'materias/C713.pdf' WHERE clave = 'C713';
UPDATE materia SET descripcion = 'Modela computacionalmente las características de un sistema complejo con base en un análisis de su dinámica no lineal y el comportamiento estocástico fuera del equilibrio.

I. Fundamentos teóricos de sistemas complejos
II. Mecánica estadística fuera del equilibrio
III. Dinámica no lineal', descripcion_fuente = NULL, pdf = 'materias/C714.pdf' WHERE clave = 'C714';
UPDATE materia SET descripcion = 'Aplica los métodos de evaluación económica de las diferentes alternativas de inversión con base en la factibilidad económica de las mismas.

I. Conceptualización de la ingeniería económica
II. Valor del dinero en el tiempo
III. Evaluación de alternativas económicas
IV. Depreciación, impuestos y financiamiento en la evaluación económica
V. Efectos de la inflación en la evaluación económica', descripcion_fuente = NULL, pdf = 'materias/C715.pdf' WHERE clave = 'C715';
UPDATE materia SET descripcion = 'Implementa soluciones de software con base en los métodos, técnicas y herramientas de desarrollo de la tecnología disruptiva elegida y sus inconvenientes económicos, tecnológicos y éticos.

I. Ámbitos de aplicación de la tecnología disruptiva
II. Métodos, técnicas y herramientas de desarrollo
III. Inconvenientes económicos, tecnológicos y éticos', descripcion_fuente = NULL, pdf = 'materias/C716.pdf' WHERE clave = 'C716';
UPDATE materia SET descripcion = 'Desarrolla aplicaciones móviles nativas escalables, seguras y confiables con base en los componentes de la plataforma de desarrollo Android alimentada por fuentes de datos locales y remotos.

I. Aspectos básicos en el desarrollo de aplicaciones móviles
II. Estructura y componentes de la interfaz de usuario
III. Almacenamiento y manejo de datos
IV. Servicios y comunicaciones
V. Publicación y API’s', descripcion_fuente = NULL, pdf = 'materias/C717.pdf' WHERE clave = 'C717';
UPDATE materia SET descripcion = 'Implementa servicios de red de computadoras, con base en las mejores prácticas de administración y monitorización.

I. Fundamentos de los servicios de red
II. Temas avanzados de conectividad
III. SNMP, monitoreo y calidad
IV. Implementación de los servicios de red
V. Gestión de la seguridad y el desempeño', descripcion_fuente = NULL, pdf = 'materias/C718.pdf' WHERE clave = 'C718';
UPDATE materia SET descripcion = 'Implementa un proyecto científico o tecnológico en cómputo, con base en técnicas y herramientas de desarrollo, y en la documentación sistemática.

I. Implementación y pruebas
II. Integración y resultados
III. Presentación y defensa del proyecto final', descripcion_fuente = NULL, pdf = 'materias/C801.pdf' WHERE clave = 'C801';
UPDATE materia SET descripcion = 'Evalúa el desarrollo personal en una organización, con base en los principios del liderazgo personal y social.

I. Fundamentos teóricos del liderazgo
II. Conceptualización de la gestión del liderazgo y desarrollo humano
III. Liderazgo social', descripcion_fuente = NULL, pdf = 'materias/C802.pdf' WHERE clave = 'C802';
UPDATE materia SET descripcion = 'Gestiona organizaciones de innovación tecnológica con base en las competencias gerenciales.

I. Aspectos básicos de la gestión empresarial
II. Gestión estratégica en las empresas de innovación tecnológica
III. Gestión operativa de la empresa
IV. Gestión del capital humano y la calidad
V. Tendencias en la gestión empresarial', descripcion_fuente = NULL, pdf = 'materias/C803.pdf' WHERE clave = 'C803';
UPDATE materia SET descripcion = 'Desarrolla habilidades personales, sociales y directivas en la integración de equipos directivos, con base en una visión estratégica de liderazgo y de toma de decisiones.

I. Fundamentos de la alta dirección y planeación estratégica
II. Habilidades personales y sociales para la alta dirección
III. Habilidades directivas', descripcion_fuente = NULL, pdf = 'materias/C805.pdf' WHERE clave = 'C805';



