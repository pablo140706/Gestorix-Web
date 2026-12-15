-- =====================================================================
--  Gestorix · Especialización ISA (d, t) de materia en subtipos
-- =====================================================================
--  Garantiza en PostgreSQL la conversión del EER:
--    materia -> ISA (d, t) -> materia_obligatoria / materia_optativa
--  - Totalidad: materia.tipo CHECK (tipo IN ('OBL', 'OPT')) + trigger
--  - Disjunción: CHECK (tipo = 'OBL') vs CHECK (tipo = 'OPT') +
--    FOREIGN KEY (clave, tipo) REFERENCES materia (clave, tipo)
-- =====================================================================

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'materia_clave_tipo_uk'
    ) THEN
        ALTER TABLE materia
            ADD CONSTRAINT materia_clave_tipo_uk UNIQUE (clave, tipo);
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS materia_obligatoria (
    clave      VARCHAR(5)  PRIMARY KEY,
    tipo       CHAR(3)     NOT NULL DEFAULT 'OBL' CHECK (tipo = 'OBL'),
    sin_clase  BOOLEAN     NOT NULL DEFAULT false,
    orden      SMALLINT,
    FOREIGN KEY (clave, tipo) REFERENCES materia (clave, tipo) ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE TABLE IF NOT EXISTS materia_optativa (
    clave      VARCHAR(5)  PRIMARY KEY,
    tipo       CHAR(3)     NOT NULL DEFAULT 'OPT' CHECK (tipo = 'OPT'),
    nombre_en  TEXT,
    se_ofrece  BOOLEAN     NOT NULL DEFAULT true,
    FOREIGN KEY (clave, tipo) REFERENCES materia (clave, tipo) ON DELETE CASCADE ON UPDATE CASCADE
);

INSERT INTO materia_obligatoria (clave, tipo, sin_clase, orden)
SELECT clave, tipo, sin_clase, orden
FROM materia
WHERE tipo = 'OBL'
ON CONFLICT (clave) DO UPDATE
SET sin_clase = EXCLUDED.sin_clase,
    orden     = EXCLUDED.orden;

INSERT INTO materia_optativa (clave, tipo, nombre_en, se_ofrece)
SELECT clave, tipo, nombre_en, se_ofrece
FROM materia
WHERE tipo = 'OPT'
ON CONFLICT (clave) DO UPDATE
SET nombre_en = EXCLUDED.nombre_en,
    se_ofrece = EXCLUDED.se_ofrece;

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

DROP TRIGGER IF EXISTS trg_sync_materia_subtipo ON materia;
CREATE TRIGGER trg_sync_materia_subtipo
AFTER INSERT OR UPDATE ON materia
FOR EACH ROW EXECUTE FUNCTION sync_materia_subtipo();
