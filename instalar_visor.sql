-- =============================================================================
-- Repositorio Discapacidad · instalar_visor.sql                  (parche VD-07a)
-- UN SOLO ARCHIVO que deja el modulo completo. Se puede ejecutar las veces
-- que se quiera, sin duplicar nada y sin errores:
--
--   psql -d devoluciones -h localhost -U postgres -f instalar_visor.sql
--
-- Que hace, en orden:
--   1. Menu: grupo «Visores», modulo «Repositorio Discapacidad» y opcion
--      «Tablero» (actualiza, no duplica).
--   2. Tablas propias (las crea solo si no existen; NUNCA borra sus datos):
--      visormirlo.generos, visormirlo.resumen_productos, mirlo.vd_estado.
--      Si quedo la tabla foranea/fdw de un parche viejo, la quita.
--      VD-03: anio, mes, valor_iva_solicitado e iva_devuelto pasan de
--      facturas_solicitadas a tramite_solicitado (una vez por tramite). Si la
--      tabla de facturas aun los tiene, los copia al tramite y los quita: no
--      hace falta recargar.
--   3. Indices de las tablas de origen (mismos nombres que la carga Python).
--   4. Vistas mirlo.vd_*: las borra y crea de nuevo (son derivadas: no se
--      pierde nada) en el orden correcto, con sus indices.
--   5. Funcion mirlo.vd_refrescar() y permisos para mirlo_app.
--   6. Genero: copia de registrocivil.public.generos a visormirlo.generos,
--      solo las cedulas de los beneficiarios. Puro psql (\connect y \copy),
--      sin Python ni fdw: deja 2 archivos temporales en la carpeta desde donde
--      corre psql y al final los vacia.
--   7. LLENA las vistas (tarda unos minutos con 26 M de facturas) y muestra
--      un resumen. Al terminar, el tablero ya tiene datos.
--   8. Productos (grafico 8 y buscador): resumen_productos_corta (agrupada) y
--      la vista resumen_productos_claves_cortas. Se rehacen SOLO si cambiaron
--      resumen_productos o los tramites (la primera vez tarda: ~121 M de filas).
--      Para rehacerlas a la fuerza:  psql ... -v rehacer_productos=1 -f instalar_visor.sql
--
-- Pasos lentos: solo se repiten si hace falta (VD-05c).
--   * Las vistas vd_* se crean de nuevo solo si cambio su version (abajo,
--     version_vistas), si falta alguna o con  -v rehacer_vistas=1 ; y se
--     llenan solo si estan vacias o cambiaron los tramites.
--   * Las tablas de productos, igual que antes (huella de los datos), y cada
--     tabla se guarda apenas termina: si algo falla despues, no se rehace.
--
-- Corralo con -d devoluciones. Las bases se llaman devoluciones y
-- registrocivil, en el mismo localhost y con el mismo usuario.
--
-- Reemplaza a 00_menu, 01_generos, 01_generos_fdw, 02_vistas, 03_refresco,
-- 04_producto y 05_indices: borre esos archivos.
-- =============================================================================
\set ON_ERROR_STOP on
SET statement_timeout = 0;            -- solo esta sesion: sin limite
SET maintenance_work_mem = '1GB';     -- solo esta sesion: indices mas rapidos
SET client_min_messages = warning;    -- sin avisos de "ya existe, omitiendo"

-- =============================================================================
-- 0. ¿Hay que rehacer las vistas vd_*?  (version de su definicion)
--    Cambie version_vistas cuando cambie alguna vista del paso 4.
-- =============================================================================
-- VD-06: vd_tramite solo con valor_iva_solicitado > 0 (psql: no poner comentarios en la linea de \set)
\set version_vistas 'VD-06'
CREATE TABLE IF NOT EXISTS mirlo.vd_estado (
    id            smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    refrescado_en timestamptz,
    fuente_max    timestamp,
    fuente_n      bigint,
    duracion_s    numeric(10,1)
);
ALTER TABLE mirlo.vd_estado ADD COLUMN IF NOT EXISTS productos_firma text;
ALTER TABLE mirlo.vd_estado ADD COLUMN IF NOT EXISTS fuente_min timestamp;
ALTER TABLE mirlo.vd_estado ADD COLUMN IF NOT EXISTS vistas_version text;
INSERT INTO mirlo.vd_estado (id) VALUES (1) ON CONFLICT (id) DO NOTHING;
\if :{?rehacer_vistas}
  \set forzar_vistas true
\else
  \set forzar_vistas false
\endif
-- (fuente_min solo la llena la funcion de VD-05: si esta y no hay version
--  guardada, las vistas ya son las de VD-05)
SELECT :'forzar_vistas'::boolean
       OR (SELECT count(*) FROM pg_class
           WHERE oid IN (to_regclass('mirlo.vd_tramite'), to_regclass('mirlo.vd_cubo'),
                         to_regclass('mirlo.vd_gasto'), to_regclass('mirlo.vd_proveedor'))) < 4
       OR to_regclass('mirlo.vd_producto') IS NOT NULL
       OR (SELECT coalesce(vistas_version, CASE WHEN fuente_min IS NOT NULL THEN 'VD-05' END, '')
           FROM mirlo.vd_estado WHERE id = 1) <> :'version_vistas'
       AS rehacer_vistas
\gset

BEGIN;

-- =============================================================================
-- 1. Menu
-- =============================================================================
INSERT INTO mirlo.grupo_modulo (nombre, orden) VALUES ('Visores', 2)
ON CONFLICT (nombre) DO UPDATE SET orden = EXCLUDED.orden;

INSERT INTO mirlo.modulo (codigo, nombre, grupo_id, orden)
SELECT 'visor-discapacidad', 'Repositorio Discapacidad', g.id, 1
FROM mirlo.grupo_modulo g WHERE g.nombre = 'Visores'
ON CONFLICT (codigo) DO UPDATE
   SET nombre = EXCLUDED.nombre, grupo_id = EXCLUDED.grupo_id, orden = EXCLUDED.orden;

-- opciones: se borran y se insertan las de aqui (el modulo no se borra: puede
-- estar asignado a usuarios en mirlo.usuario_modulo)
DELETE FROM mirlo.opcion
WHERE modulo_id = (SELECT id FROM mirlo.modulo WHERE codigo = 'visor-discapacidad');
INSERT INTO mirlo.opcion (modulo_id, codigo, nombre, orden)
SELECT m.id, v.codigo, v.nombre, v.orden
FROM (VALUES ('tablero', 'Tablero', 1)) AS v (codigo, nombre, orden)
JOIN mirlo.modulo m ON m.codigo = 'visor-discapacidad';

-- =============================================================================
-- 2. Tablas propias (nunca se borran sus datos)
-- =============================================================================
-- Primero se quitan las vistas (si se van a rehacer): asi nada depende de
-- las tablas que se ajustan.
\if :rehacer_vistas
DROP MATERIALIZED VIEW IF EXISTS mirlo.vd_producto;
DROP MATERIALIZED VIEW IF EXISTS mirlo.vd_proveedor;
DROP MATERIALIZED VIEW IF EXISTS mirlo.vd_gasto;
DROP MATERIALIZED VIEW IF EXISTS mirlo.vd_cubo;
DROP MATERIALIZED VIEW IF EXISTS mirlo.vd_tramite;
\endif

-- Restos del parche con postgres_fdw (si los hay)
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'visormirlo' AND c.relname = 'generos' AND c.relkind = 'f') THEN
    DROP FOREIGN TABLE visormirlo.generos;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_foreign_server WHERE srvname = 'srv_registrocivil') THEN
    DROP SERVER srv_registrocivil CASCADE;   -- con su mapeo de usuario
  END IF;
END $$;

-- VD-03: los valores del tramite viven en tramite_solicitado, una vez por tramite.
-- Antes iban en cada factura y se repetian. Si facturas_solicitadas aun los
-- tiene (carga vieja), se pasan al tramite con la misma regla que la carga:
--   valor_iva_solicitado = suma de sus facturas (cada clave_acceso una vez)
--   iva_devuelto         = el devuelto del tramite, una vez (max)
--   anio, mes            = periodo de las facturas (el mas reciente)
ALTER TABLE visormirlo.tramite_solicitado
    ADD COLUMN IF NOT EXISTS anio                 smallint,
    ADD COLUMN IF NOT EXISTS mes                  smallint,
    ADD COLUMN IF NOT EXISTS valor_iva_solicitado numeric(18,2),
    ADD COLUMN IF NOT EXISTS iva_devuelto         numeric(18,2);

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'visormirlo' AND table_name = 'facturas_solicitadas'
               AND column_name = 'valor_iva_solicitado') THEN
    RAISE WARNING 'Pasando anio, mes y valores de facturas_solicitadas a tramite_solicitado (unos minutos)...';
    UPDATE visormirlo.tramite_solicitado t
       SET anio                 = v.periodo / 100,
           mes                  = v.periodo % 100,
           valor_iva_solicitado = v.solicitado,
           iva_devuelto         = v.devuelto
      FROM (SELECT numero_tramite,
                   max(periodo)    AS periodo,
                   sum(solicitado) AS solicitado,
                   max(devuelto)   AS devuelto
            FROM (SELECT numero_tramite, clave_acceso,
                         max(CASE WHEN anio BETWEEN 1900 AND 2100 AND mes BETWEEN 1 AND 12
                                  THEN anio * 100 + mes END) AS periodo,
                         max(valor_iva_solicitado)            AS solicitado,
                         max(iva_devuelto)                    AS devuelto
                  FROM visormirlo.facturas_solicitadas
                  GROUP BY numero_tramite, clave_acceso) f
            GROUP BY numero_tramite) v
     WHERE v.numero_tramite = t.numero_tramite;
    ALTER TABLE visormirlo.facturas_solicitadas
        DROP COLUMN IF EXISTS anio,
        DROP COLUMN IF EXISTS mes,
        DROP COLUMN IF EXISTS valor_iva_solicitado,
        DROP COLUMN IF EXISTS iva_devuelto;
  END IF;
END $$;

-- Genero de los beneficiarios: copia de registrocivil.public.generos.
-- La llena el paso 6 de este mismo script.
CREATE TABLE IF NOT EXISTS visormirlo.generos (
    cedula varchar(20) PRIMARY KEY,   -- con el 0 inicial
    genero varchar(16)                -- 1 = Hombre, 2 = Mujer, otro = Sin dato
);

-- Resumen de productos (grafico 8). La llena carga_visor_mirlo.py --que productos.
CREATE TABLE IF NOT EXISTS visormirlo.resumen_productos (
    clave_acceso        VARCHAR(64),
    descripcion         VARCHAR(300),
    cantidad            NUMERIC(18,6),
    iva_base_imponible  NUMERIC(18,2),
    iva_valor_impuesto  NUMERIC(18,2),
    n_lineas            INTEGER
);

-- Estado del refresco (una sola fila)
CREATE TABLE IF NOT EXISTS mirlo.vd_estado (
    id            smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    refrescado_en timestamptz,
    fuente_max    timestamp,
    fuente_n      bigint,
    duracion_s    numeric(10,1)
);
-- Huella de los datos con que se armaron las tablas de productos (paso 8)
ALTER TABLE mirlo.vd_estado ADD COLUMN IF NOT EXISTS productos_firma text;
-- Primera fecha de notificacion: la pantalla muestra «del ... al ...» (VD-05)
ALTER TABLE mirlo.vd_estado ADD COLUMN IF NOT EXISTS fuente_min timestamp;
INSERT INTO mirlo.vd_estado (id) VALUES (1) ON CONFLICT (id) DO NOTHING;


-- =============================================================================
-- 3. Indices de las tablas de origen (mismos nombres que carga_visor_mirlo.py)
-- =============================================================================
CREATE INDEX IF NOT EXISTS facturas_solicitadas_idx1  ON visormirlo.facturas_solicitadas (numero_tramite);
CREATE INDEX IF NOT EXISTS facturas_solicitadas_idx2  ON visormirlo.facturas_solicitadas (clave_acceso);
CREATE INDEX IF NOT EXISTS facturas_solicitadas_idx3  ON visormirlo.facturas_solicitadas (ruc_proveedor);
CREATE INDEX IF NOT EXISTS beneficiario_solicita_idx1 ON visormirlo.beneficiario_solicita (identificacion_beneficiario);
CREATE INDEX IF NOT EXISTS tramite_solicitado_idx1    ON visormirlo.tramite_solicitado (identificacion_beneficiario);
CREATE INDEX IF NOT EXISTS tramite_solicitado_idx2    ON visormirlo.tramite_solicitado USING brin (fecha_notificacion);
CREATE INDEX IF NOT EXISTS tramite_solicitado_idx3    ON visormirlo.tramite_solicitado (anio, mes);
CREATE INDEX IF NOT EXISTS resumen_productos_idx1     ON visormirlo.resumen_productos (clave_acceso);
CREATE INDEX IF NOT EXISTS resumen_productos_idx2     ON visormirlo.resumen_productos (descripcion);
DO $$
BEGIN
  IF to_regclass('visormirlo.cel_detalle_factura') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS cel_detalle_factura_idx1 ON visormirlo.cel_detalle_factura (clave_acceso);
  END IF;
END $$;

\if :rehacer_vistas
-- =============================================================================
-- 4. Vistas materializadas (derivadas: se crean vacias y se llenan en el paso 6)
-- =============================================================================
-- -----------------------------------------------------------------------------
-- vd_tramite: 1 fila por tramite con los atributos del beneficiario
-- -----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW mirlo.vd_tramite AS
WITH fac AS (
    -- Solo se cuentan las facturas: los valores ya vienen una vez por tramite
    -- en tramite_solicitado (VD-03), asi nada se repite ni se multiplica.
    SELECT numero_tramite, count(*) AS n_facturas
    FROM visormirlo.facturas_solicitadas
    GROUP BY numero_tramite
),
ben AS (
    -- Trampa 3: varias filas por persona (una por tipo de gasto). Una sola fila
    -- por persona: la de mayor porcentaje y, a igualdad, mayor edad.
    SELECT DISTINCT ON (identificacion_beneficiario)
           identificacion_beneficiario, edad_solicitante, condicion_solicitante,
           tipo_beneficiario, tipo_discapacidad, porcentaje_discapacidad
    FROM visormirlo.beneficiario_solicita
    ORDER BY identificacion_beneficiario,
             porcentaje_discapacidad DESC NULLS LAST, edad_solicitante DESC NULLS LAST
)
SELECT t.numero_tramite,
       coalesce(extract(year FROM t.fecha_notificacion), 0)::smallint      AS anio,  -- 0 = sin fecha
       coalesce(extract(month FROM t.fecha_notificacion), 0)::smallint     AS mes,
       -- Solo zonas validas («ZONA n» o «NACIONAL»). Una fila corrida en la
       -- carga dejaba aqui un numero de contestacion: va a «SIN ZONA».
       CASE WHEN upper(t.zona_resuelve) LIKE '%ZONA%'
              OR upper(t.zona_resuelve) LIKE '%NACIONAL%'
            THEN upper(trim(t.zona_resuelve))
            ELSE 'SIN ZONA' END                                             AS zona,
       t.identificacion_beneficiario                                        AS identificacion,
       b.edad_solicitante                                                   AS edad,
       CASE WHEN b.edad_solicitante IS NULL THEN 'Sin dato'
            WHEN b.edad_solicitante < 18   THEN '0-17'
            WHEN b.edad_solicitante < 30   THEN '18-29'
            WHEN b.edad_solicitante < 45   THEN '30-44'
            WHEN b.edad_solicitante < 65   THEN '45-64'
            ELSE '65 y más' END                                             AS rango_edad,
       coalesce(nullif(trim(b.condicion_solicitante), ''), 'Sin dato')      AS condicion,
       coalesce(nullif(trim(b.tipo_beneficiario), ''), 'Sin dato')          AS tipo_beneficiario,
       coalesce(nullif(upper(trim(b.tipo_discapacidad)), ''), 'SIN DATO')   AS tipo_discapacidad,
       b.porcentaje_discapacidad                                            AS porcentaje,
       CASE WHEN b.porcentaje_discapacidad IS NULL THEN 'Sin dato'
            WHEN b.porcentaje_discapacidad < 30 THEN 'Menos de 30'
            WHEN b.porcentaje_discapacidad < 50 THEN '30-49'
            WHEN b.porcentaje_discapacidad < 75 THEN '50-74'
            WHEN b.porcentaje_discapacidad < 85 THEN '75-84'
            ELSE '85-100' END                                               AS rango_porcentaje,
       CASE trim(g.genero) WHEN '1' THEN 'Hombre'
                           WHEN '2' THEN 'Mujer'
                           ELSE 'Sin dato' END                              AS genero,
       coalesce(f.n_facturas, 0)                                            AS n_facturas,
       coalesce(t.valor_iva_solicitado, 0)::numeric(18,2)                   AS solicitado,
       coalesce(t.iva_devuelto, 0)::numeric(18,2)                           AS devuelto
FROM visormirlo.tramite_solicitado t
LEFT JOIN fac f ON f.numero_tramite = t.numero_tramite
LEFT JOIN ben b ON b.identificacion_beneficiario = t.identificacion_beneficiario
-- generos.cedula trae el 0 inicial (10 caracteres). lpad(x, 10) completa ceros
-- y, si la identificacion fuera un RUC de 13, la corta a sus 10 primeros.
LEFT JOIN visormirlo.generos g ON g.cedula = lpad(t.identificacion_beneficiario, 10, '0')
-- Regla de Jim (VD-06): solo tramites con valor solicitado mayor a cero. Todas
-- las vistas (cubo, gasto, proveedor) y las tarjetas salen de aqui.
WHERE t.valor_iva_solicitado > 0
WITH NO DATA;

CREATE UNIQUE INDEX ux_vd_tramite ON mirlo.vd_tramite (numero_tramite);
CREATE INDEX ix_vd_tramite_anio_zona ON mirlo.vd_tramite (anio, zona);
CREATE INDEX vd_tramite_ix1 ON mirlo.vd_tramite (anio);   -- el que agrego Jim
-- Resumen (tarjetas): beneficiarios distintos sin leer la tabla entera
CREATE INDEX ix_vd_tramite_anio_zona_ident ON mirlo.vd_tramite (anio, zona, identificacion);

-- -----------------------------------------------------------------------------
-- vd_cubo: vd_tramite ya sumado por todas las dimensiones de los graficos
-- 1, 2, 3, 4, 5 y 10. De ~935 mil filas pasa a unos miles: cada grafico suma
-- este cubo en milisegundos en vez de recorrer todos los tramites.
-- -----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW mirlo.vd_cubo AS
SELECT anio, mes, zona, tipo_discapacidad, rango_edad, rango_porcentaje, condicion, genero,
       count(*)                       AS tramites,
       sum(solicitado)::numeric(18,2) AS solicitado,
       sum(devuelto)::numeric(18,2)   AS devuelto
FROM mirlo.vd_tramite
GROUP BY 1, 2, 3, 4, 5, 6, 7, 8
WITH NO DATA;

CREATE UNIQUE INDEX ux_vd_cubo ON mirlo.vd_cubo
    (anio, mes, zona, tipo_discapacidad, rango_edad, rango_porcentaje, condicion, genero);
CREATE INDEX ix_vd_cubo_anio_zona ON mirlo.vd_cubo (anio, zona);

-- -----------------------------------------------------------------------------
-- vd_gasto y vd_proveedor: por factura, con anio/zona del tramite.
-- VD-03: la factura ya no trae valores; el solicitado y el devuelto del
-- tramite se reparten en partes iguales entre sus facturas (1/n_facturas).
-- Asi la suma de todos los gastos o proveedores da el total del tramite.
-- -----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW mirlo.vd_gasto AS
SELECT t.anio, t.zona,
       coalesce(nullif(upper(trim(f.tipo_gasto)), ''), 'SIN DATO') AS tipo_gasto,
       sum(t.solicitado / t.n_facturas)::numeric(18,2)             AS solicitado,
       sum(t.devuelto / t.n_facturas)::numeric(18,2)               AS devuelto_prorrateado,
       count(*)                                                    AS n_facturas,
       count(DISTINCT f.numero_tramite)                            AS n_tramites
FROM visormirlo.facturas_solicitadas f
JOIN mirlo.vd_tramite t ON t.numero_tramite = f.numero_tramite
GROUP BY 1, 2, 3
WITH NO DATA;

CREATE UNIQUE INDEX ux_vd_gasto ON mirlo.vd_gasto (anio, zona, tipo_gasto);   -- sirve tambien para el filtro anio/zona

CREATE MATERIALIZED VIEW mirlo.vd_proveedor AS
SELECT t.anio, t.zona,
       coalesce(nullif(trim(f.ruc_proveedor), ''), 'SIN RUC')      AS ruc_proveedor,
       sum(t.solicitado / t.n_facturas)::numeric(18,2)             AS solicitado,
       sum(t.devuelto / t.n_facturas)::numeric(18,2)               AS devuelto_prorrateado,
       count(*)                                                    AS n_facturas,
       count(DISTINCT f.numero_tramite)                            AS n_tramites
FROM visormirlo.facturas_solicitadas f
JOIN mirlo.vd_tramite t ON t.numero_tramite = f.numero_tramite
GROUP BY 1, 2, 3
WITH NO DATA;

CREATE UNIQUE INDEX ux_vd_proveedor ON mirlo.vd_proveedor (anio, zona, ruc_proveedor);

-- vd_producto ya no existe (VD-04): el grafico 8 lee visormirlo.resumen_productos_corta (paso 8).

UPDATE mirlo.vd_estado SET vistas_version = :'version_vistas' WHERE id = 1;
\echo 'Vistas vd_* creadas de nuevo (vacias: se llenan en el paso 7).'
\else
\echo 'Vistas vd_* al dia (misma version): no se rehacen.'
\endif

-- =============================================================================
-- 5. Funcion de refresco y permisos
-- =============================================================================
-- Solo el dueno de una vista puede refrescarla: SECURITY DEFINER (corre como
-- postgres) y a mirlo_app solo EXECUTE. Candado (7412, 1): un refresco a la vez.
-- statement_timeout: quien llama lo alarga antes (refresco.py lo hace).
CREATE OR REPLACE FUNCTION mirlo.vd_refrescar(forzar boolean DEFAULT true)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET statement_timeout = '30min'
AS $$
DECLARE
    v_max  timestamp;
    v_min  timestamp;
    v_n    bigint;
    v_est  mirlo.vd_estado%ROWTYPE;
    v_t0   timestamptz := clock_timestamp();
    v_vista text;
BEGIN
    IF NOT pg_try_advisory_xact_lock(7412, 1) THEN
        RETURN 'ocupado';
    END IF;

    -- fecha de corte (badge): solo tramites con solicitado > 0, igual que las vistas
    SELECT max(fecha_notificacion) FILTER (WHERE valor_iva_solicitado > 0),
           min(fecha_notificacion) FILTER (WHERE valor_iva_solicitado > 0),
           count(*) INTO v_max, v_min, v_n
    FROM visormirlo.tramite_solicitado;
    SELECT * INTO v_est FROM mirlo.vd_estado WHERE id = 1;

    IF NOT forzar
       AND v_est.refrescado_en IS NOT NULL
       AND v_est.fuente_max IS NOT DISTINCT FROM v_max
       AND v_est.fuente_n   IS NOT DISTINCT FROM v_n
       -- y ninguna vista quedo vacia (WITH NO DATA) por otro script
       AND NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                       WHERE n.nspname = 'mirlo' AND c.relname LIKE 'vd\_%'
                         AND c.relkind = 'm' AND NOT c.relispopulated) THEN
        RETURN 'sin cambios';
    END IF;

    -- El orden importa: vd_cubo, vd_gasto y vd_proveedor leen vd_tramite.
    FOREACH v_vista IN ARRAY ARRAY['vd_tramite', 'vd_cubo', 'vd_gasto', 'vd_proveedor'] LOOP
        CONTINUE WHEN to_regclass('mirlo.' || v_vista) IS NULL;
        -- CONCURRENTLY no sirve la primera vez (vista vacia, WITH NO DATA)
        IF (SELECT relispopulated FROM pg_class WHERE oid = ('mirlo.' || v_vista)::regclass) THEN
            EXECUTE format('REFRESH MATERIALIZED VIEW CONCURRENTLY mirlo.%I', v_vista);
        ELSE
            EXECUTE format('REFRESH MATERIALIZED VIEW mirlo.%I', v_vista);
        END IF;
    END LOOP;

    UPDATE mirlo.vd_estado
       SET refrescado_en = now(), fuente_max = v_max, fuente_min = v_min, fuente_n = v_n,
           duracion_s = round(extract(epoch FROM clock_timestamp() - v_t0)::numeric, 1)
     WHERE id = 1;

    RETURN format('refrescado: %s tramites en %s s', v_n,
                  round(extract(epoch FROM clock_timestamp() - v_t0)::numeric, 1));
END
$$;

ALTER FUNCTION mirlo.vd_refrescar(boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION mirlo.vd_refrescar(boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION mirlo.vd_refrescar(boolean) TO mirlo_app;

GRANT USAGE ON SCHEMA mirlo TO mirlo_app;
GRANT SELECT ON mirlo.vd_estado, mirlo.vd_tramite, mirlo.vd_cubo, mirlo.vd_gasto,
                mirlo.vd_proveedor TO mirlo_app;

COMMIT;

-- =============================================================================
-- 6. Genero de los beneficiarios (registrocivil -> devoluciones)
--    psql abre otra conexion a la otra base: no hace falta fdw ni dblink.
-- =============================================================================
\echo 'Copiando genero desde registrocivil...'
-- 6a. Cedulas de los beneficiarios (con el 0 inicial, como en registrocivil)
\copy (SELECT DISTINCT lpad(identificacion_beneficiario, 10, '0') FROM visormirlo.tramite_solicitado WHERE identificacion_beneficiario IS NOT NULL) TO 'vd_cedulas.csv' WITH (FORMAT csv)

-- 6b. En registrocivil: el genero solo de esas cedulas
\connect registrocivil
CREATE TEMP TABLE vd_cedulas (cedula varchar(20) PRIMARY KEY);
\copy vd_cedulas FROM 'vd_cedulas.csv' WITH (FORMAT csv)
\copy (SELECT g.cedula, g.genero FROM public.generos g JOIN vd_cedulas c ON c.cedula = g.cedula) TO 'vd_generos.csv' WITH (FORMAT csv)

-- 6c. De vuelta en devoluciones: se reemplaza la copia (borrar e insertar)
\connect devoluciones
SET statement_timeout = 0;
BEGIN;
TRUNCATE visormirlo.generos;
\copy visormirlo.generos (cedula, genero) FROM 'vd_generos.csv' WITH (FORMAT csv)
COMMIT;
ANALYZE visormirlo.generos;

-- 6d. Se vacian los archivos temporales (tienen datos personales)
\copy (SELECT 1 WHERE false) TO 'vd_cedulas.csv'
\copy (SELECT 1 WHERE false) TO 'vd_generos.csv'

-- =============================================================================
-- 7. Llenar las vistas (fuera de la transaccion; unos minutos)
-- =============================================================================
\echo 'Llenando las vistas del visor (solo si estan vacias o cambiaron los tramites)...'
SELECT mirlo.vd_refrescar(false) AS resultado;

\echo 'Resumen:'
SELECT (SELECT count(*) FROM mirlo.vd_tramite)                       AS tramites,
       (SELECT sum(solicitado) FROM mirlo.vd_tramite)                AS solicitado,
       (SELECT sum(devuelto) FROM mirlo.vd_tramite)                  AS devuelto,
       (SELECT count(*) FROM visormirlo.generos)                     AS generos_copiados,
       (SELECT reltuples::bigint FROM pg_class
         WHERE oid = 'visormirlo.resumen_productos'::regclass)        AS filas_productos_aprox;
\echo 'generos_copiados = beneficiarios con genero en registrocivil. Para recopiarlo, vuelva a correr este script.'

-- =============================================================================
-- 8. Productos: grafico 8 (Top 20 con año, mes y tipo de gasto) y buscador
-- =============================================================================
-- Regla de montos (decision de Jim): valor_iva_solicitado e iva_devuelto son
-- del TRAMITE. Para no repetirlos en cada producto se REPARTEN entre los
-- productos del tramite segun el IVA de cada uno:
--     parte = IVA del producto / IVA de todos los productos del tramite
--     (si el tramite no tiene IVA en productos: partes iguales por fila)
-- Asi la suma de los productos de un tramite da su total, sin duplicar.
-- Toda consulta lleva  valor_iva_solicitado > 0.
--
--   visormirlo.tramite_iva_productos            IVA de productos por tramite (~936 mil filas)
--   visormirlo.resumen_productos_claves_cortas  VISTA por clave de acceso (no copia 121 M filas;
--                                               usa los indices de resumen_productos)
--   visormirlo.resumen_productos_corta          TABLA agrupada por descripcion, tipo de gasto,
--                                               anio y mes: la lee el grafico 8
--   visormirlo.resumen_productos_descripciones  descripciones distintas con indice de
--                                               trigramas: el buscador (ilike) responde rapido
-- =============================================================================
SET statement_timeout = 0;
SET work_mem = '256MB';
CREATE EXTENSION IF NOT EXISTS pg_trgm;   -- viene con PostgreSQL (contrib)

-- La extension pg_trgm puede estar en otro esquema (no siempre en public):
-- se busca el suyo y la clase de operador se escribe con ese esquema.
SELECT quote_ident(n.nspname) AS esquema_trgm
FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
WHERE e.extname = 'pg_trgm'
\gset

\if :{?rehacer_productos}
  \set forzar_productos true
\else
  \set forzar_productos false
\endif

SELECT format('%s|%s|%s', (SELECT count(*) FROM visormirlo.resumen_productos),
              (SELECT count(*) FROM visormirlo.tramite_solicitado),
              (SELECT sum(valor_iva_solicitado) FROM visormirlo.tramite_solicitado)) AS firma_nueva
\gset
SELECT :'forzar_productos'::boolean
       OR to_regclass('visormirlo.resumen_productos_corta') IS NULL
       OR coalesce((SELECT productos_firma FROM mirlo.vd_estado WHERE id = 1), '') <> :'firma_nueva'
       AS rehacer
\gset

-- 8a. Lo lento (~121 M de filas): IVA por tramite, vista por clave y tabla corta.
--     Se guarda (COMMIT) apenas termina, con su huella.
\if :rehacer
\echo 'Armando resumen_productos_corta (la primera vez puede tardar bastante)...'
BEGIN;
DROP TABLE IF EXISTS visormirlo.resumen_productos_descripciones;
DROP TABLE IF EXISTS visormirlo.resumen_productos_corta;
DROP VIEW  IF EXISTS visormirlo.resumen_productos_claves_cortas;
DROP TABLE IF EXISTS visormirlo.tramite_iva_productos;
CREATE TABLE visormirlo.tramite_iva_productos AS
SELECT f.numero_tramite,
       sum(greatest(coalesce(p.iva_valor_impuesto, 0), 0)) AS iva_productos,
       count(*)                                            AS n_filas
FROM visormirlo.resumen_productos p
JOIN visormirlo.facturas_solicitadas f USING (clave_acceso)
GROUP BY f.numero_tramite;
ALTER TABLE visormirlo.tramite_iva_productos ADD PRIMARY KEY (numero_tramite);

CREATE VIEW visormirlo.resumen_productos_claves_cortas AS
SELECT p.clave_acceso,
       p.descripcion,
       coalesce(nullif(upper(trim(f.tipo_gasto)), ''), 'SIN DATO')     AS tipo_gasto,
       t.anio,
       t.mes,
       f.numero_tramite,
       p.iva_valor_impuesto                                           AS iva_producto,
       (t.valor_iva_solicitado * x.parte)::numeric(18,4)              AS valor_iva_solicitado,
       (t.iva_devuelto * x.parte)::numeric(18,4)                      AS iva_devuelto,
       t.valor_iva_solicitado                                         AS solicitado_tramite,
       t.iva_devuelto                                                 AS devuelto_tramite
FROM visormirlo.resumen_productos p
JOIN visormirlo.facturas_solicitadas f  ON f.clave_acceso = p.clave_acceso
JOIN visormirlo.tramite_solicitado t    ON t.numero_tramite = f.numero_tramite
JOIN visormirlo.tramite_iva_productos i ON i.numero_tramite = f.numero_tramite
CROSS JOIN LATERAL (
    SELECT CASE WHEN i.iva_productos > 0
                THEN greatest(coalesce(p.iva_valor_impuesto, 0), 0) / i.iva_productos
                ELSE 1.0 / i.n_filas END AS parte
) x
WHERE t.valor_iva_solicitado > 0
  AND p.descripcion IS NOT NULL;

CREATE TABLE visormirlo.resumen_productos_corta AS
SELECT descripcion, tipo_gasto, anio, mes,
       sum(valor_iva_solicitado)::numeric(18,2) AS valor_iva_solicitado,
       sum(iva_devuelto)::numeric(18,2)         AS iva_devuelto,
       sum(iva_producto)::numeric(18,2)         AS iva_producto,
       count(*)                                 AS n_facturas
FROM visormirlo.resumen_productos_claves_cortas
GROUP BY 1, 2, 3, 4;
CREATE INDEX resumen_productos_corta_idx1 ON visormirlo.resumen_productos_corta (anio, mes, tipo_gasto);
CREATE INDEX resumen_productos_corta_idx2 ON visormirlo.resumen_productos_corta (descripcion);

ANALYZE visormirlo.tramite_iva_productos;
ANALYZE visormirlo.resumen_productos_corta;
UPDATE mirlo.vd_estado SET productos_firma = :'firma_nueva' WHERE id = 1;
COMMIT;
\else
\echo 'resumen_productos_corta al dia (sin cambios en los datos): no se rehace.'
\endif

-- 8b. Descripciones distintas para el buscador (rapido: sale de la tabla corta).
--     Se rehace si se rehizo la corta o si falta (p. ej. fallo la vez anterior).
SELECT :'rehacer'::boolean OR to_regclass('visormirlo.resumen_productos_descripciones') IS NULL
       AS rehacer_desc
\gset
\if :rehacer_desc
\echo 'Armando resumen_productos_descripciones (buscador)...'
BEGIN;
DROP TABLE IF EXISTS visormirlo.resumen_productos_descripciones;
CREATE TABLE visormirlo.resumen_productos_descripciones AS
SELECT descripcion, sum(n_facturas) AS n_facturas, sum(valor_iva_solicitado) AS valor_iva_solicitado
FROM visormirlo.resumen_productos_corta
GROUP BY 1;
ALTER TABLE visormirlo.resumen_productos_descripciones ADD PRIMARY KEY (descripcion);
CREATE INDEX resumen_productos_descripciones_trgm
    ON visormirlo.resumen_productos_descripciones USING gin (descripcion :esquema_trgm.gin_trgm_ops);
ANALYZE visormirlo.resumen_productos_descripciones;
COMMIT;
\endif

-- Permisos de la API (siempre, aunque no se rehagan)
GRANT USAGE ON SCHEMA visormirlo TO mirlo_app;
GRANT SELECT ON visormirlo.resumen_productos_corta, visormirlo.resumen_productos_descripciones,
                visormirlo.resumen_productos_claves_cortas,
                visormirlo.tramite_solicitado TO mirlo_app;   -- tramite: combo de años

\echo 'Productos:'
-- solicitado_repartido + solicitado_sin_productos = solicitado_total:
-- los tramites cuyas facturas no tienen detalle en resumen_productos no
-- entran al grafico 8 (no hay productos entre los que repartir).
SELECT (SELECT count(*) FROM visormirlo.resumen_productos_corta)              AS filas_corta,
       (SELECT count(*) FROM visormirlo.resumen_productos_descripciones)      AS descripciones,
       (SELECT sum(valor_iva_solicitado) FROM visormirlo.resumen_productos_corta) AS solicitado_repartido,
       (SELECT sum(t.valor_iva_solicitado) FROM visormirlo.tramite_solicitado t
         WHERE t.valor_iva_solicitado > 0
           AND NOT EXISTS (SELECT 1 FROM visormirlo.tramite_iva_productos i
                           WHERE i.numero_tramite = t.numero_tramite))         AS solicitado_sin_productos,
       (SELECT sum(valor_iva_solicitado) FROM visormirlo.tramite_solicitado
         WHERE valor_iva_solicitado > 0)                                       AS solicitado_total;

-- Si NO ve esta linea al final, el archivo quedo incompleto o mezclado con
-- uno viejo: borrelo y vuelva a copiarlo.
\echo 'instalar_visor.sql (VD-07a) terminado sin errores.'
