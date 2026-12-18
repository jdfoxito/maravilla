-- =============================================================================================
-- indices_trabajo.sql  (TRABAJO, una vez despues de cargar las tablas con grupo1/2/3.bat)
--
--   psql -h localhost -U postgres -d devoluciones -f indices_trabajo.sql
--
-- Las tablas que se cargaron con los .sql de pg_dump llegan SIN estadisticas (pg_restore/psql no hacen
-- ANALYZE): el planificador no sabe cuantas filas hay y elige planes malos. Eso es lo que mas pone lento.
-- Este script, que se puede correr las veces que se quiera:
--   1. crea los indices que falten (CREATE INDEX IF NOT EXISTS; si la tabla no existe, la salta),
--      incluido el de trigramas del buscador, que fallo al cargar (pg_trgm en otro esquema);
--   2. ANALYZE de todas las tablas del visor (y de detalles);
--   3. avisa si faltan las vistas mirlo.vd_* (el DROP ... CASCADE de facturas_solicitadas las borra):
--      en ese caso corre instalar_visor.sql.
-- =============================================================================================
\set ON_ERROR_STOP on
\timing on
SET statement_timeout = 0;
SET maintenance_work_mem = '2GB';
SET client_min_messages = notice;

CREATE EXTENSION IF NOT EXISTS pg_trgm;
SELECT quote_ident(n.nspname) AS esquema_trgm
FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
WHERE e.extname = 'pg_trgm'
\gset

-- crea el indice solo si la tabla existe y no tiene YA uno sobre las mismas columnas (con cualquier nombre)
CREATE OR REPLACE FUNCTION pg_temp.idx(tabla text, nombre text, unico boolean, metodo text, cols text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF to_regclass(tabla) IS NULL THEN
        RAISE NOTICE 'no existe %, se salta', tabla;
        RETURN;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_index i
               WHERE i.indrelid = tabla::regclass
                 AND pg_get_indexdef(i.indexrelid) LIKE '%USING ' || metodo || ' (' || split_part(cols, ' ', 1) || '%'
                 AND (pg_get_indexdef(i.indexrelid) LIKE '%(' || cols || ')' OR metodo = 'gin')) THEN
        RAISE NOTICE 'ya esta: % (%)', tabla, cols;
        RETURN;
    END IF;
    RAISE NOTICE 'creando % en % (%)', nombre, tabla, cols;
    EXECUTE format('CREATE %s INDEX %I ON %s USING %s (%s)',
                   CASE WHEN unico THEN 'UNIQUE' ELSE '' END, nombre, tabla, metodo, cols);
END $$;

-- 1. Indices (los mismos nombres que instalar_visor.sql y los scripts de homologacion)
SELECT pg_temp.idx('visormirlo.facturas_solicitadas', 'facturas_solicitadas_idx1', false, 'btree', 'numero_tramite');
SELECT pg_temp.idx('visormirlo.facturas_solicitadas', 'facturas_solicitadas_idx2', false, 'btree', 'clave_acceso');
SELECT pg_temp.idx('visormirlo.facturas_solicitadas', 'facturas_solicitadas_idx3', false, 'btree', 'ruc_proveedor');
SELECT pg_temp.idx('visormirlo.facturas_solicitadas', 'facturas_solicitadas_ux', true, 'btree', 'numero_tramite, clave_acceso');
SELECT pg_temp.idx('visormirlo.beneficiario_solicita', 'beneficiario_solicita_idx1', false, 'btree', 'identificacion_beneficiario');
SELECT pg_temp.idx('visormirlo.tramite_solicitado', 'tramite_solicitado_idx1', false, 'btree', 'identificacion_beneficiario');
SELECT pg_temp.idx('visormirlo.tramite_solicitado', 'tramite_solicitado_idx2', false, 'brin', 'fecha_notificacion');
SELECT pg_temp.idx('visormirlo.tramite_solicitado', 'tramite_solicitado_idx3', false, 'btree', 'anio, mes');
SELECT pg_temp.idx('visormirlo.resumen_productos', 'resumen_productos_idx1', false, 'btree', 'clave_acceso');
SELECT pg_temp.idx('visormirlo.resumen_productos', 'resumen_productos_idx2', false, 'btree', 'descripcion');
SELECT pg_temp.idx('visormirlo.resumen_productos', 'resumen_productos_ruc_descripcion', false, 'btree', 'numero_ruc_emisor, descripcion');
SELECT pg_temp.idx('visormirlo.cel_detalle_factura', 'cel_detalle_factura_idx1', false, 'btree', 'clave_acceso');
SELECT pg_temp.idx('visormirlo.resumen_productos_corta', 'resumen_productos_corta_idx1', false, 'btree', 'anio, mes, tipo_gasto');
SELECT pg_temp.idx('visormirlo.resumen_productos_corta', 'resumen_productos_corta_idx2', false, 'btree', 'descripcion');
SELECT pg_temp.idx('visormirlo.resumen_productos_corta', 'resumen_productos_corta_idx3', false, 'btree', 'tipo_gasto, producto_debio_haber_sido');
SELECT pg_temp.idx('visormirlo.resumen_productos_top', 'resumen_productos_top_ux', true, 'btree', 'anio, mes, tipo_gasto, grupo, puesto');
-- el buscador: el que fallo al cargar (la clase de operador se escribe con el esquema de pg_trgm DE AQUI)
SELECT pg_temp.idx('visormirlo.resumen_productos_descripciones', 'resumen_productos_descripciones_trgm', false, 'gin',
                   'descripcion ' || :'esquema_trgm' || '.gin_trgm_ops');
SELECT pg_temp.idx('visormirlo.productos_clasificados_v8_2', 'productos_clasificados_v8_2_ruc_desc', true, 'btree', 'numero_ruc_emisor, descripcion');
SELECT pg_temp.idx('visormirlo.productos_clasificados_v8_2', 'productos_clasificados_v8_2_id', true, 'btree', 'id');
-- (las PRIMARY KEY de tramite_iva_productos, resumen_productos_descripciones, producto_grupo_v8_2 y
--  generos vienen en el dump; si faltara alguna, la lista del paso 3 la muestra)

-- 2. Estadisticas (lo que mas pesa en la lentitud despues de una carga)
\echo 'ANALYZE de las tablas de visormirlo (las grandes tardan unos minutos)...'
DO $$
DECLARE t record;
BEGIN
    FOR t IN SELECT c.oid::regclass AS tabla
             FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname IN ('visormirlo', 'mirlo') AND c.relkind IN ('r', 'm')
             ORDER BY c.relpages LOOP
        RAISE NOTICE 'ANALYZE %', t.tabla;
        EXECUTE 'ANALYZE ' || t.tabla;
    END LOOP;
END $$;

-- 3. Revision
\echo 'Tablas de visormirlo con mas de 100 mil filas y SIN ningun indice (deberia salir vacio):'
SELECT c.oid::regclass AS tabla, c.reltuples::bigint AS filas_aprox
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'visormirlo' AND c.relkind = 'r' AND c.reltuples > 100000
  AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.oid)
ORDER BY 2 DESC;

\echo 'Vistas del tablero (mirlo.vd_*): si falta alguna o no tiene datos, corre instalar_visor.sql'
SELECT v.nombre, c.relispopulated AS con_datos
FROM (VALUES ('vd_tramite'), ('vd_cubo'), ('vd_gasto'), ('vd_proveedor')) v(nombre)
LEFT JOIN pg_class c ON c.relname = v.nombre
     AND c.relnamespace = (SELECT oid FROM pg_namespace WHERE nspname = 'mirlo');

-- 4. detalles (solo si el clasificador se usa en esta maquina)
\connect detalles
SET maintenance_work_mem = '2GB';
DO $$
BEGIN
    IF to_regclass('public.facturas_especiales_muy_corta_id') IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = 'public.facturas_especiales_muy_corta_id'::regclass
                       AND pg_get_indexdef(i.indexrelid) LIKE '%(numero_ruc_emisor, descripcion)') THEN
            RAISE NOTICE 'creando indice (numero_ruc_emisor, descripcion) en facturas_especiales_muy_corta_id';
            CREATE UNIQUE INDEX ON public.facturas_especiales_muy_corta_id (numero_ruc_emisor, descripcion);
        END IF;
        EXECUTE 'ANALYZE public.facturas_especiales_muy_corta_id';
    END IF;
    IF to_regclass('public.resultados_v8_2') IS NOT NULL THEN
        EXECUTE 'ANALYZE public.resultados_v8_2';
    END IF;
END $$;
\echo 'indices_trabajo.sql terminado.'
