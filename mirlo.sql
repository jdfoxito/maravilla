--
-- PostgreSQL database dump
--

\restrict 2EpG5pfntiMwtz3cp6cdo3Jx1BNFeamWTyq8WbYqRHMjSafTXKdebKOcXrcH5g7

-- Dumped from database version 18.3
-- Dumped by pg_dump version 18.3

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: mirlo; Type: SCHEMA; Schema: -; Owner: postgres
--

CREATE SCHEMA mirlo;


ALTER SCHEMA mirlo OWNER TO postgres;

--
-- Name: vd_refrescar(boolean); Type: FUNCTION; Schema: mirlo; Owner: postgres
--

CREATE FUNCTION mirlo.vd_refrescar(forzar boolean DEFAULT true) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    SET statement_timeout TO '30min'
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


ALTER FUNCTION mirlo.vd_refrescar(forzar boolean) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: acceso; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.acceso (
    id bigint NOT NULL,
    usuario_id integer,
    username character varying(256) NOT NULL,
    exitoso boolean NOT NULL,
    motivo character varying(40),
    ip character varying(45),
    user_agent character varying(512),
    creado_en timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE mirlo.acceso OWNER TO postgres;

--
-- Name: acceso_id_seq; Type: SEQUENCE; Schema: mirlo; Owner: postgres
--

ALTER TABLE mirlo.acceso ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME mirlo.acceso_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: carga; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.carga (
    id bigint NOT NULL,
    modulo_id smallint NOT NULL,
    opcion character varying(40) NOT NULL,
    usuario_id integer NOT NULL,
    usuario character varying(256) NOT NULL,
    ruc character varying(13),
    parametros jsonb DEFAULT '{}'::jsonb NOT NULL,
    archivo_nombre character varying(255),
    archivo_ruta text,
    archivo_bytes bigint,
    estado character varying(12) DEFAULT 'PENDIENTE'::character varying NOT NULL,
    progreso smallint DEFAULT 0 NOT NULL,
    mensaje character varying(300),
    intentos smallint DEFAULT 0 NOT NULL,
    registros integer,
    validos integer,
    observaciones integer,
    resultado jsonb,
    error text,
    creada_en timestamp with time zone DEFAULT now() NOT NULL,
    iniciada_en timestamp with time zone,
    terminada_en timestamp with time zone,
    actualizada_en timestamp with time zone DEFAULT now() NOT NULL,
    idmemoria integer,
    CONSTRAINT ck_carga_estado CHECK (((estado)::text = ANY (ARRAY[('PENDIENTE'::character varying)::text, ('PROCESANDO'::character varying)::text, ('TERMINADA'::character varying)::text, ('ERROR'::character varying)::text]))),
    CONSTRAINT ck_carga_progreso CHECK (((progreso >= 0) AND (progreso <= 100))),
    CONSTRAINT ck_carga_ruc CHECK (((ruc IS NULL) OR ((ruc)::text ~ '^[0-9]{13}$'::text)))
);


ALTER TABLE mirlo.carga OWNER TO postgres;

--
-- Name: carga_id_seq; Type: SEQUENCE; Schema: mirlo; Owner: postgres
--

ALTER TABLE mirlo.carga ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME mirlo.carga_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: grupo_modulo; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.grupo_modulo (
    id smallint NOT NULL,
    nombre character varying(60) NOT NULL,
    orden smallint NOT NULL,
    activo boolean DEFAULT true NOT NULL
);


ALTER TABLE mirlo.grupo_modulo OWNER TO postgres;

--
-- Name: grupo_modulo_id_seq; Type: SEQUENCE; Schema: mirlo; Owner: postgres
--

ALTER TABLE mirlo.grupo_modulo ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME mirlo.grupo_modulo_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: modulo; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.modulo (
    id smallint NOT NULL,
    codigo character varying(40) NOT NULL,
    nombre character varying(120) NOT NULL,
    grupo_id smallint NOT NULL,
    orden smallint DEFAULT 0 NOT NULL,
    activo boolean DEFAULT true NOT NULL,
    creado_en timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_modulo_codigo CHECK (((codigo)::text ~ '^[a-z0-9-]+$'::text))
);


ALTER TABLE mirlo.modulo OWNER TO postgres;

--
-- Name: modulo_id_seq; Type: SEQUENCE; Schema: mirlo; Owner: postgres
--

ALTER TABLE mirlo.modulo ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME mirlo.modulo_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: opcion; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.opcion (
    id smallint NOT NULL,
    modulo_id smallint NOT NULL,
    codigo character varying(40) NOT NULL,
    nombre character varying(80) NOT NULL,
    orden smallint DEFAULT 0 NOT NULL,
    activo boolean DEFAULT true NOT NULL,
    CONSTRAINT ck_opcion_codigo CHECK (((codigo)::text ~ '^[a-z0-9-]+$'::text))
);


ALTER TABLE mirlo.opcion OWNER TO postgres;

--
-- Name: opcion_id_seq; Type: SEQUENCE; Schema: mirlo; Owner: postgres
--

ALTER TABLE mirlo.opcion ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME mirlo.opcion_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: perfil; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.perfil (
    id smallint NOT NULL,
    codigo character varying(30) NOT NULL,
    nombre character varying(60) NOT NULL,
    nivel smallint NOT NULL
);


ALTER TABLE mirlo.perfil OWNER TO postgres;

--
-- Name: perfil_id_seq; Type: SEQUENCE; Schema: mirlo; Owner: postgres
--

ALTER TABLE mirlo.perfil ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME mirlo.perfil_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: tipo_renta; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.tipo_renta (
    id smallint NOT NULL,
    codigo character varying(40) NOT NULL,
    nombre character varying(80) NOT NULL,
    descripcion character varying(255),
    orden smallint DEFAULT 0 NOT NULL,
    activo boolean DEFAULT true NOT NULL,
    CONSTRAINT ck_tipo_renta_codigo CHECK (((codigo)::text ~ '^[a-z0-9-]+$'::text))
);


ALTER TABLE mirlo.tipo_renta OWNER TO postgres;

--
-- Name: tipo_renta_id_seq; Type: SEQUENCE; Schema: mirlo; Owner: postgres
--

ALTER TABLE mirlo.tipo_renta ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME mirlo.tipo_renta_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: usuario_modulo; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.usuario_modulo (
    usuario_id integer NOT NULL,
    modulo_id smallint NOT NULL,
    perfil_id smallint NOT NULL,
    activo boolean DEFAULT true NOT NULL,
    asignado_en timestamp with time zone DEFAULT now() NOT NULL,
    asignado_por integer
);


ALTER TABLE mirlo.usuario_modulo OWNER TO postgres;

--
-- Name: v_memoria_vigente; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_memoria_vigente AS
 SELECT idmemoria,
    usuario_id,
    ipv4,
    num_retenciones_proce,
    num_retenciones_dupli,
    num_retenciones_excel,
    num_tramites_encontrados,
    num_tramites_objetivos,
    num_declaraciones_subjetivas,
    num_decla_mensual_subjetivas,
    numeros_semestrales_subjetivas,
    num_terceros_subjetivos,
    num_declas_objetivas_mensual,
    num_declas_periodos_analizados,
    num_declaraciones_cumplen,
    num_declaraciones_no_cumplen,
    num_excel_filas,
    num_excel_val_ret_blanks,
    num_excel_val_ret_invalid,
    monto_excel_identificado,
    num_excel_fec_emi_invalid,
    num_excel_num_fails,
    num_providencias,
    time_informe_revision,
    time_procesa_excel,
    time_excel_a_db,
    time_procesa_cadena,
    time_inicia,
    time_elige_declas_nc,
    time_providencia,
    time_graba_cadena,
    time_graba_memoria,
    time_actualiza_memoria,
    time_baja_memoria,
    snt_fecha_ingreso,
    snt_monto_solicitado,
    snt_monto_a_devolver,
    monto_a_devolver_calculado,
    num_fantasmas,
    num_fallecidos,
    num_ffpv,
    snat,
    sadif,
    agrupados,
    supervisor_marca,
    dias_limite,
    dias_atencion,
    num_carga,
    num_reapertura,
    fila,
    contri,
    fecha_analisis,
    usuario,
    numero_tramite,
    estado,
    periodo_inicial,
    periodo_final,
    num_descartados
   FROM public.dev_memoria_casos
  WHERE ((estado)::text IS DISTINCT FROM 'INA'::text);


ALTER VIEW mirlo.v_memoria_vigente OWNER TO postgres;

--
-- Name: v_tablero_analistas; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_tablero_analistas AS
 WITH ta AS (
         SELECT v_memoria_vigente.usuario,
            count(1) AS numero_tramites
           FROM mirlo.v_memoria_vigente
          GROUP BY v_memoria_vigente.usuario
          ORDER BY (count(1)) DESC
         LIMIT 10
        )
 SELECT (a.usuario)::text AS usuario,
    (a.estado)::text AS estado,
    count(1) AS tramites
   FROM (mirlo.v_memoria_vigente a
     JOIN ta b USING (usuario))
  GROUP BY (a.usuario)::text, (a.estado)::text;


ALTER VIEW mirlo.v_tablero_analistas OWNER TO postgres;

--
-- Name: v_tablero_cuadros; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_tablero_cuadros AS
 WITH original AS (
         SELECT ( SELECT count(DISTINCT dev_estadistica_base.contri) AS numero_contri
                   FROM public.dev_estadistica_base) AS numero_contri,
            ( SELECT sum(DISTINCT v_memoria_vigente.monto_a_devolver_calculado) AS monto_a_devolver_calculado
                   FROM mirlo.v_memoria_vigente) AS monto_a_devolver_calculado,
            ( SELECT count(DISTINCT tra_tramites.numero_tramite) AS nuevos
                   FROM tramites.tra_tramites
                  WHERE ((tra_tramites.codigo_estado)::text = ANY (ARRAY[('ASI'::character varying)::text, ('NUE'::character varying)::text]))) AS nuevos,
            ( SELECT sum(DISTINCT dev_estadistica_base.monto_analizar) AS monto_analizar
                   FROM public.dev_estadistica_base) AS monto_analizar
        )
 SELECT monto_a_devolver_calculado AS monto_devolver,
    nuevos AS tramites_nuevos,
    numero_contri AS contribuyentes_analisis,
    monto_analizar
   FROM original;


ALTER VIEW mirlo.v_tablero_cuadros OWNER TO postgres;

--
-- Name: v_tablero_devuelto; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_tablero_devuelto AS
 WITH ta AS (
         SELECT (EXTRACT(year FROM v_memoria_vigente.time_inicia))::integer AS yea,
            (EXTRACT(month FROM v_memoria_vigente.time_inicia))::integer AS mon,
            (sum(v_memoria_vigente.monto_a_devolver_calculado) / (1000000)::numeric) AS monto_devolver
           FROM mirlo.v_memoria_vigente
          WHERE (((v_memoria_vigente.estado)::text <> 'BOR'::text) AND (v_memoria_vigente.time_inicia >= (now() - '3 years'::interval)))
          GROUP BY ((EXTRACT(year FROM v_memoria_vigente.time_inicia))::integer), ((EXTRACT(month FROM v_memoria_vigente.time_inicia))::integer)
        ), tb AS (
         SELECT (EXTRACT(year FROM v_memoria_vigente.time_inicia))::integer AS yea,
            (EXTRACT(month FROM v_memoria_vigente.time_inicia))::integer AS mon,
            (sum(v_memoria_vigente.snt_monto_solicitado) / (1000000)::numeric) AS monto_solicitado
           FROM mirlo.v_memoria_vigente
          WHERE (((v_memoria_vigente.estado)::text <> 'BOR'::text) AND (v_memoria_vigente.time_inicia >= (now() - '3 years'::interval)))
          GROUP BY ((EXTRACT(year FROM v_memoria_vigente.time_inicia))::integer), ((EXTRACT(month FROM v_memoria_vigente.time_inicia))::integer)
        )
 SELECT make_date(a.yea, a.mon, 1) AS periodo,
    b.monto_solicitado AS solicitado,
    a.monto_devolver AS devuelto,
    (b.monto_solicitado - a.monto_devolver) AS brecha
   FROM (ta a
     JOIN tb b USING (yea, mon));


ALTER VIEW mirlo.v_tablero_devuelto OWNER TO postgres;

--
-- Name: v_tablero_empresas; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_tablero_empresas AS
 WITH ta AS (
         SELECT a_1.numero_ruc,
            a_1.razon_social,
            count(a_1.numero_tramite) AS numero_tramites,
            (sum((b_1.monto_solicitado)::double precision) / (1000000)::double precision) AS montosolicitado
           FROM (tramites.tra_tramites a_1
             JOIN tramites.tra_detalles_tramite b_1 USING (id_tramite))
          WHERE (b_1.monto_solicitado IS NOT NULL)
          GROUP BY a_1.numero_ruc, a_1.razon_social
          ORDER BY (sum((b_1.monto_solicitado)::double precision) / (1000000)::double precision) DESC
         LIMIT 100
        ), tb AS (
         SELECT v_memoria_vigente.contri,
            (sum(v_memoria_vigente.monto_a_devolver_calculado) / (1000000)::numeric) AS monto_a_devolver_calculado
           FROM mirlo.v_memoria_vigente
          WHERE ((v_memoria_vigente.estado)::text <> 'BOR'::text)
          GROUP BY v_memoria_vigente.contri
        )
 SELECT (a.numero_ruc)::text AS numero_ruc,
    (a.razon_social)::text AS razon_social,
    a.numero_tramites,
    round((a.montosolicitado)::numeric, 2) AS solicitado,
    round(b.monto_a_devolver_calculado, 2) AS devuelto
   FROM (ta a
     JOIN tb b ON (((a.numero_ruc)::text = (b.contri)::text)))
  ORDER BY (round((a.montosolicitado)::numeric, 2)) DESC
 LIMIT 10;


ALTER VIEW mirlo.v_tablero_empresas OWNER TO postgres;

--
-- Name: v_tablero_horas; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_tablero_horas AS
 SELECT (EXTRACT(dow FROM time_inicia))::integer AS dia,
    (EXTRACT(hour FROM time_inicia))::integer AS hora,
    count(1) AS tramites
   FROM mirlo.v_memoria_vigente
  WHERE (time_inicia IS NOT NULL)
  GROUP BY ((EXTRACT(dow FROM time_inicia))::integer), ((EXTRACT(hour FROM time_inicia))::integer);


ALTER VIEW mirlo.v_tablero_horas OWNER TO postgres;

--
-- Name: v_tablero_ranking; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_tablero_ranking AS
 SELECT b.razon_social,
    sum(DISTINCT a.monto_a_devolver_calculado) AS devuelto
   FROM (mirlo.v_memoria_vigente a
     JOIN rucsri.dev_iva_contris_llegan b ON (((a.contri)::text = b.contri)))
  GROUP BY b.razon_social
  ORDER BY (sum(DISTINCT a.monto_a_devolver_calculado)) DESC
 LIMIT 20;


ALTER VIEW mirlo.v_tablero_ranking OWNER TO postgres;

--
-- Name: v_tablero_zonales; Type: VIEW; Schema: mirlo; Owner: postgres
--

CREATE VIEW mirlo.v_tablero_zonales AS
 WITH zonas AS (
         SELECT DISTINCT dev_usuario_cad_iva.codreg
           FROM public.dev_usuario_cad_iva
          WHERE (dev_usuario_cad_iva.codreg IS NOT NULL)
        ), original AS (
         SELECT b.codreg,
            a.estado,
            (count(1))::integer AS numero
           FROM (mirlo.v_memoria_vigente a
             JOIN public.dev_usuario_cad_iva b ON (((a.usuario)::text = (b.username)::text)))
          GROUP BY b.codreg, a.estado
        )
 SELECT z.codreg AS zonal,
    (dense_rank() OVER (ORDER BY z.codreg))::integer AS orden,
    o.estado,
    (COALESCE(o.numero, 0))::bigint AS tramites
   FROM (zonas z
     LEFT JOIN original o USING (codreg));


ALTER VIEW mirlo.v_tablero_zonales OWNER TO postgres;

--
-- Name: vd_tramite; Type: MATERIALIZED VIEW; Schema: mirlo; Owner: postgres
--

CREATE MATERIALIZED VIEW mirlo.vd_tramite AS
 WITH fac AS (
         SELECT facturas_solicitadas.numero_tramite,
            count(*) AS n_facturas
           FROM visormirlo.facturas_solicitadas
          GROUP BY facturas_solicitadas.numero_tramite
        ), ben AS (
         SELECT DISTINCT ON (beneficiario_solicita.identificacion_beneficiario) beneficiario_solicita.identificacion_beneficiario,
            beneficiario_solicita.edad_solicitante,
            beneficiario_solicita.condicion_solicitante,
            beneficiario_solicita.tipo_beneficiario,
            beneficiario_solicita.tipo_discapacidad,
            beneficiario_solicita.porcentaje_discapacidad
           FROM visormirlo.beneficiario_solicita
          ORDER BY beneficiario_solicita.identificacion_beneficiario, beneficiario_solicita.porcentaje_discapacidad DESC NULLS LAST, beneficiario_solicita.edad_solicitante DESC NULLS LAST
        )
 SELECT t.numero_tramite,
    (COALESCE(EXTRACT(year FROM t.fecha_notificacion), (0)::numeric))::smallint AS anio,
    (COALESCE(EXTRACT(month FROM t.fecha_notificacion), (0)::numeric))::smallint AS mes,
        CASE
            WHEN ((upper((t.zona_resuelve)::text) ~~ '%ZONA%'::text) OR (upper((t.zona_resuelve)::text) ~~ '%NACIONAL%'::text)) THEN upper(TRIM(BOTH FROM t.zona_resuelve))
            ELSE 'SIN ZONA'::text
        END AS zona,
    t.identificacion_beneficiario AS identificacion,
    b.edad_solicitante AS edad,
        CASE
            WHEN (b.edad_solicitante IS NULL) THEN 'Sin dato'::text
            WHEN (b.edad_solicitante < 18) THEN '0-17'::text
            WHEN (b.edad_solicitante < 30) THEN '18-29'::text
            WHEN (b.edad_solicitante < 45) THEN '30-44'::text
            WHEN (b.edad_solicitante < 65) THEN '45-64'::text
            ELSE '65 y mÃ¡s'::text
        END AS rango_edad,
    COALESCE(NULLIF(TRIM(BOTH FROM b.condicion_solicitante), ''::text), 'Sin dato'::text) AS condicion,
    COALESCE(NULLIF(TRIM(BOTH FROM b.tipo_beneficiario), ''::text), 'Sin dato'::text) AS tipo_beneficiario,
    COALESCE(NULLIF(upper(TRIM(BOTH FROM b.tipo_discapacidad)), ''::text), 'SIN DATO'::text) AS tipo_discapacidad,
    b.porcentaje_discapacidad AS porcentaje,
        CASE
            WHEN (b.porcentaje_discapacidad IS NULL) THEN 'Sin dato'::text
            WHEN (b.porcentaje_discapacidad < (30)::numeric) THEN 'Menos de 30'::text
            WHEN (b.porcentaje_discapacidad < (50)::numeric) THEN '30-49'::text
            WHEN (b.porcentaje_discapacidad < (75)::numeric) THEN '50-74'::text
            WHEN (b.porcentaje_discapacidad < (85)::numeric) THEN '75-84'::text
            ELSE '85-100'::text
        END AS rango_porcentaje,
        CASE TRIM(BOTH FROM g.genero)
            WHEN '1'::text THEN 'Hombre'::text
            WHEN '2'::text THEN 'Mujer'::text
            ELSE 'Sin dato'::text
        END AS genero,
    COALESCE(f.n_facturas, (0)::bigint) AS n_facturas,
    (COALESCE(t.valor_iva_solicitado, (0)::numeric))::numeric(18,2) AS solicitado,
    (COALESCE(t.iva_devuelto, (0)::numeric))::numeric(18,2) AS devuelto
   FROM (((visormirlo.tramite_solicitado t
     LEFT JOIN fac f ON (((f.numero_tramite)::text = (t.numero_tramite)::text)))
     LEFT JOIN ben b ON (((b.identificacion_beneficiario)::text = (t.identificacion_beneficiario)::text)))
     LEFT JOIN visormirlo.generos g ON (((g.cedula)::text = lpad((t.identificacion_beneficiario)::text, 10, '0'::text))))
  WHERE (t.valor_iva_solicitado > (0)::numeric)
  WITH NO DATA;


ALTER MATERIALIZED VIEW mirlo.vd_tramite OWNER TO postgres;

--
-- Name: vd_cubo; Type: MATERIALIZED VIEW; Schema: mirlo; Owner: postgres
--

CREATE MATERIALIZED VIEW mirlo.vd_cubo AS
 SELECT anio,
    mes,
    zona,
    tipo_discapacidad,
    rango_edad,
    rango_porcentaje,
    condicion,
    genero,
    count(*) AS tramites,
    (sum(solicitado))::numeric(18,2) AS solicitado,
    (sum(devuelto))::numeric(18,2) AS devuelto
   FROM mirlo.vd_tramite
  GROUP BY anio, mes, zona, tipo_discapacidad, rango_edad, rango_porcentaje, condicion, genero
  WITH NO DATA;


ALTER MATERIALIZED VIEW mirlo.vd_cubo OWNER TO postgres;

--
-- Name: vd_estado; Type: TABLE; Schema: mirlo; Owner: postgres
--

CREATE TABLE mirlo.vd_estado (
    id smallint DEFAULT 1 NOT NULL,
    refrescado_en timestamp with time zone,
    fuente_max timestamp without time zone,
    fuente_n bigint,
    duracion_s numeric(10,1),
    productos_firma text,
    fuente_min timestamp without time zone,
    vistas_version text,
    CONSTRAINT vd_estado_id_check CHECK ((id = 1))
);


ALTER TABLE mirlo.vd_estado OWNER TO postgres;

--
-- Name: vd_gasto; Type: MATERIALIZED VIEW; Schema: mirlo; Owner: postgres
--

CREATE MATERIALIZED VIEW mirlo.vd_gasto AS
 SELECT t.anio,
    t.zona,
    COALESCE(NULLIF(upper(TRIM(BOTH FROM f.tipo_gasto)), ''::text), 'SIN DATO'::text) AS tipo_gasto,
    (sum((t.solicitado / (t.n_facturas)::numeric)))::numeric(18,2) AS solicitado,
    (sum((t.devuelto / (t.n_facturas)::numeric)))::numeric(18,2) AS devuelto_prorrateado,
    count(*) AS n_facturas,
    count(DISTINCT f.numero_tramite) AS n_tramites
   FROM (visormirlo.facturas_solicitadas f
     JOIN mirlo.vd_tramite t ON (((t.numero_tramite)::text = (f.numero_tramite)::text)))
  GROUP BY t.anio, t.zona, COALESCE(NULLIF(upper(TRIM(BOTH FROM f.tipo_gasto)), ''::text), 'SIN DATO'::text)
  WITH NO DATA;


ALTER MATERIALIZED VIEW mirlo.vd_gasto OWNER TO postgres;

--
-- Name: vd_proveedor; Type: MATERIALIZED VIEW; Schema: mirlo; Owner: postgres
--

CREATE MATERIALIZED VIEW mirlo.vd_proveedor AS
 SELECT t.anio,
    t.zona,
    COALESCE(NULLIF(TRIM(BOTH FROM f.ruc_proveedor), ''::text), 'SIN RUC'::text) AS ruc_proveedor,
    (sum((t.solicitado / (t.n_facturas)::numeric)))::numeric(18,2) AS solicitado,
    (sum((t.devuelto / (t.n_facturas)::numeric)))::numeric(18,2) AS devuelto_prorrateado,
    count(*) AS n_facturas,
    count(DISTINCT f.numero_tramite) AS n_tramites
   FROM (visormirlo.facturas_solicitadas f
     JOIN mirlo.vd_tramite t ON (((t.numero_tramite)::text = (f.numero_tramite)::text)))
  GROUP BY t.anio, t.zona, COALESCE(NULLIF(TRIM(BOTH FROM f.ruc_proveedor), ''::text), 'SIN RUC'::text)
  WITH NO DATA;


ALTER MATERIALIZED VIEW mirlo.vd_proveedor OWNER TO postgres;

--
-- Data for Name: acceso; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.acceso (id, usuario_id, username, exitoso, motivo, ip, user_agent, creado_en) FROM stdin;
1	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/153.0.0.0 Safari/537.36	2026-11-16 13:14:08.601424-05
2	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/153.0.0.0 Safari/537.36	2026-11-17 08:38:24.669231-05
3	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-10 14:05:43.488713-05
4	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36 Edg/158.0.0.0	2026-12-10 15:14:02.243063-05
5	\N	JFGARCIA	f	credenciales	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36 Edg/158.0.0.0	2026-12-10 15:30:44.904868-05
6	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36 Edg/158.0.0.0	2026-12-10 15:30:51.055947-05
7	225	JLSALGADOC	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-10 15:37:58.871605-05
8	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36 Edg/158.0.0.0	2026-12-10 15:38:31.323763-05
9	225	JLSALGADOC	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-10 15:41:53.070442-05
10	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:162.0) Gecko/20100101 Firefox/162.0	2026-12-10 15:41:53.353029-05
11	226	gxci010408	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:162.0) Gecko/20100101 Firefox/162.0	2026-12-10 15:54:14.145961-05
12	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:162.0) Gecko/20100101 Firefox/162.0	2026-12-10 15:57:27.634065-05
13	225	JLSALGADOC	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-10 16:17:18.85193-05
14	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:162.0) Gecko/20100101 Firefox/162.0	2026-12-10 16:23:19.021077-05
15	\N	JFGARCIA	f	credenciales	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-10 16:47:05.397743-05
16	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-10 16:47:18.316511-05
17	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-11 06:11:41.664428-05
18	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-11 07:57:59.957858-05
19	225	JLSALGADOC	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-11 08:45:09.685566-05
20	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-11 12:51:45.842011-05
21	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-11 13:02:36.359627-05
22	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-11 15:56:20.417035-05
23	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-11 15:59:11.934781-05
24	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36 Edg/159.0.0.0	2026-12-11 16:32:07.314855-05
25	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36	2026-12-14 14:20:59.785646-05
26	2	JAGJ2307024	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36 Edg/159.0.0.0	2026-12-15 09:59:02.658869-05
27	\N	JFGARCIA	f	credenciales	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36	2026-12-15 12:27:14.801954-05
28	224	JFGARCIA	t	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36	2026-12-15 12:27:23.871378-05
\.


--
-- Data for Name: carga; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.carga (id, modulo_id, opcion, usuario_id, usuario, ruc, parametros, archivo_nombre, archivo_ruta, archivo_bytes, estado, progreso, mensaje, intentos, registros, validos, observaciones, resultado, error, creada_en, iniciada_en, terminada_en, actualizada_en, idmemoria) FROM stdin;
1	1	encadenar	2	JAGJ2307024	1308815453001	{"ruc": "1308815453001", "caso": null, "desde": "2024-01", "hasta": "2026-05", "tramite": null, "adhesivos": ["872623970672", "872641079251", "872658377401", "872671008180", "872682547528", "872696866652", "872709951011", "872721472018", "872733118274", "872741671868", "872753991677", "872768835844", "872788399721", "872807756916", "872827250777", "872842768392", "872857358285", "872873665972", "872890352461", "872904120962", "872918643153", "872930332609", "872943014884", "872962043231", "872978900602", "873001607385", "873023604616", "873041568099", "873056649677"], "frecuencia": "MENSUAL", "periodo_final": "2026-05-31", "tarea_informe": 2, "periodo_inicial": "2024-01-01"}	1308815453001 12_29_13 20240101 20260531 FHLZ211117 44623 LIS.xls	D:\\sri\\soluciones\\devoluciones\\2027\\sri_devs\\backend\\cargas\\cadenas-iva\\2026-11\\00000001_1308815453001_202401_202605_JAGJ2307024_LIS_174449.xls	254976	TERMINADA	100	Procesado	1	38	38	0	{"datos": {}, "exito": true, "novedades": [{"detener": false, "mensaje": "Existe un trámite del contribuyente en el mismo período, de LOOR ZAMBRANO FRANKLIN HUMBERTO, trámite 1090120260898108.", "categoria": "advertencia"}], "estadisticas": {"hoja": "SOCIEDADES O PN OBLIGADOS ", "segundos": 0.39, "guardadas": 38, "idmemoria": 13956, "num_validos": 38, "guardadas_nv": 0, "indice_desde": 22285041, "num_columnas": 8, "num_terceros": 51, "num_tramites": 1, "numero_filas": 38, "num_mensuales": 30, "num_vacios_vr": 0, "pct_vacios_vr": 0.0, "monto_analizar": 18014.25, "num_con_errores": 0, "num_fuera_rango": 0, "num_semestrales": 0, "num_declaraciones": 30, "num_fecha_invalida": 0, "num_vr_no_numericos": 0, "num_no_existen_en_base": 1, "num_otro_contribuyente": 0, "coincidencia_encabezados": "8/8", "num_comprobante_invalido": 0, "num_fisicas_reprocesadas": 0, "num_autorizaciones_propias": 37}}	\N	2026-11-16 12:44:49.435842-05	2026-11-16 12:44:51.344526-05	2026-11-16 12:44:54.184852-05	2026-11-16 12:44:54.184852-05	13956
2	1	informe	2	JAGJ2307024	1308815453001	{"ruc": "1308815453001", "caso": 1, "desde": "2024-01", "hasta": "2026-05"}	\N	\N	\N	TERMINADA	100	Procesado	1	38	38	0	{"datos": {"informe": [{"mes": 1, "anio": 2024, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872623970672", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 2, "anio": 2024, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872641079251", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 3, "anio": 2024, "v_ncf": 0.0, "mayores": 3324.0, "nocruzan": 0.0, "aceptados": 3324.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 3324.0, "no_listado": 0.0, "cruzan_fe_fi": 3324.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872658377401", "aceptados_cadena": 3324.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 3324.0}, {"mes": 4, "anio": 2024, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872671008180", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 5, "anio": 2024, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872682547528", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 6, "anio": 2024, "v_ncf": 0.0, "mayores": 73.5, "nocruzan": 0.0, "aceptados": 105.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 105.0, "no_listado": 0.0, "cruzan_fe_fi": 105.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872696866652", "aceptados_cadena": 73.5, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 73.5}, {"mes": 7, "anio": 2024, "v_ncf": 0.0, "mayores": 105.0, "nocruzan": 0.0, "aceptados": 105.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 105.0, "no_listado": 0.0, "cruzan_fe_fi": 105.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872709951011", "aceptados_cadena": 105.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 105.0}, {"mes": 8, "anio": 2024, "v_ncf": 0.0, "mayores": 105.0, "nocruzan": 0.0, "aceptados": 105.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 105.0, "no_listado": 0.0, "cruzan_fe_fi": 105.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872721472018", "aceptados_cadena": 105.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 105.0}, {"mes": 9, "anio": 2024, "v_ncf": 0.0, "mayores": 105.0, "nocruzan": 0.0, "aceptados": 105.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 105.0, "no_listado": 0.0, "cruzan_fe_fi": 105.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872733118274", "aceptados_cadena": 105.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 105.0}, {"mes": 10, "anio": 2024, "v_ncf": 349.41, "mayores": 454.41, "nocruzan": 349.41, "aceptados": 105.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 454.41, "no_listado": 349.41, "cruzan_fe_fi": 105.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872741671868", "aceptados_cadena": 105.0, "no_cruzaron_sin_obs": 349.41, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 454.41}, {"mes": 11, "anio": 2024, "v_ncf": 0.0, "mayores": 105.0, "nocruzan": 0.0, "aceptados": 105.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 105.0, "no_listado": 0.0, "cruzan_fe_fi": 105.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872753991677", "aceptados_cadena": 105.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 105.0}, {"mes": 12, "anio": 2024, "v_ncf": 0.0, "mayores": 70.0, "nocruzan": 0.0, "aceptados": 70.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 70.0, "no_listado": 0.0, "cruzan_fe_fi": 70.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872768835844", "aceptados_cadena": 70.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 70.0}, {"mes": 1, "anio": 2025, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872788399721", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 2, "anio": 2025, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872807756916", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 3, "anio": 2025, "v_ncf": 0.0, "mayores": 465.88, "nocruzan": 0.0, "aceptados": 698.82, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 698.82, "no_listado": 0.0, "cruzan_fe_fi": 698.82, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872827250777", "aceptados_cadena": 465.88, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 465.88}, {"mes": 4, "anio": 2025, "v_ncf": 0.0, "mayores": 747.89, "nocruzan": 0.0, "aceptados": 747.89, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 747.89, "no_listado": 0.0, "cruzan_fe_fi": 747.89, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872842768392", "aceptados_cadena": 747.89, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 747.89}, {"mes": 5, "anio": 2025, "v_ncf": 0.0, "mayores": 105.0, "nocruzan": 0.0, "aceptados": 105.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 105.0, "no_listado": 0.0, "cruzan_fe_fi": 105.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872857358285", "aceptados_cadena": 105.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 105.0}, {"mes": 6, "anio": 2025, "v_ncf": 0.0, "mayores": 1448.93, "nocruzan": 0.0, "aceptados": 1208.93, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 1208.93, "no_listado": 0.0, "cruzan_fe_fi": 1208.93, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 240.0, "codigo_impuesto": 2011, "numero_adhesivo": "872873665972", "aceptados_cadena": 1208.93, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 1448.93}, {"mes": 7, "anio": 2025, "v_ncf": 0.0, "mayores": 1221.9, "nocruzan": 0.0, "aceptados": 1221.9, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 1221.9, "no_listado": 0.0, "cruzan_fe_fi": 1221.9, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872890352461", "aceptados_cadena": 1221.9, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 1221.9}, {"mes": 8, "anio": 2025, "v_ncf": 0.0, "mayores": 1156.7, "nocruzan": 0.0, "aceptados": 1156.7, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 1156.7, "no_listado": 0.0, "cruzan_fe_fi": 1156.7, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872904120962", "aceptados_cadena": 1156.7, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 1156.7}, {"mes": 9, "anio": 2025, "v_ncf": 0.0, "mayores": 270.0, "nocruzan": 0.0, "aceptados": 270.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 270.0, "no_listado": 0.0, "cruzan_fe_fi": 270.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872918643153", "aceptados_cadena": 270.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 270.0}, {"mes": 10, "anio": 2025, "v_ncf": 0.0, "mayores": 2830.91, "nocruzan": 0.0, "aceptados": 2830.91, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 2830.91, "no_listado": 0.0, "cruzan_fe_fi": 2830.91, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872930332609", "aceptados_cadena": 2830.91, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 2830.91}, {"mes": 11, "anio": 2025, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872943014884", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 12, "anio": 2025, "v_ncf": 0.0, "mayores": 1111.28, "nocruzan": 0.0, "aceptados": 1111.28, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 1111.28, "no_listado": 0.0, "cruzan_fe_fi": 1111.28, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872962043231", "aceptados_cadena": 1111.28, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 1111.28}, {"mes": 1, "anio": 2026, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "872978900602", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 2, "anio": 2026, "v_ncf": 0.0, "mayores": 1410.94, "nocruzan": 0.0, "aceptados": 1410.94, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 1410.94, "no_listado": 0.0, "cruzan_fe_fi": 1410.94, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "873001607385", "aceptados_cadena": 1410.94, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 1410.94}, {"mes": 3, "anio": 2026, "v_ncf": 0.0, "mayores": 1325.97, "nocruzan": 0.0, "aceptados": 1325.97, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 1325.97, "no_listado": 0.0, "cruzan_fe_fi": 1325.97, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "873023604616", "aceptados_cadena": 1325.97, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 1325.97}, {"mes": 4, "anio": 2026, "v_ncf": 0.0, "mayores": 0.0, "nocruzan": 0.0, "aceptados": 0.0, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 0.0, "no_listado": 0.0, "cruzan_fe_fi": 0.0, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "873041568099", "aceptados_cadena": 0.0, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 0.0}, {"mes": 5, "anio": 2026, "v_ncf": 0.0, "mayores": 1552.5, "nocruzan": 0.0, "aceptados": 1552.5, "fantasmas": 0.0, "duplicados": 0, "fallecidos": 0.0, "ingresados": 1552.5, "no_listado": 0.0, "cruzan_fe_fi": 1552.5, "negados_dups": 0.0, "negados_x_any": 0.0, "no_consta_base": 0.0, "codigo_impuesto": 2011, "numero_adhesivo": "873056649677", "aceptados_cadena": 1552.5, "no_cruzaron_sin_obs": 0.0, "diferencia_actualizar": 0.0, "retenciones_fuente_iva": 1552.5}], "novedades": [], "duplicados": [], "ingresados": [{"mes": 3, "anio": 2024, "ingresados": 3324.0}, {"mes": 6, "anio": 2024, "ingresados": 105.0}, {"mes": 7, "anio": 2024, "ingresados": 105.0}, {"mes": 8, "anio": 2024, "ingresados": 105.0}, {"mes": 9, "anio": 2024, "ingresados": 105.0}, {"mes": 10, "anio": 2024, "ingresados": 454.41}, {"mes": 11, "anio": 2024, "ingresados": 105.0}, {"mes": 12, "anio": 2024, "ingresados": 70.0}, {"mes": 3, "anio": 2025, "ingresados": 698.82}, {"mes": 4, "anio": 2025, "ingresados": 747.89}, {"mes": 5, "anio": 2025, "ingresados": 105.0}, {"mes": 6, "anio": 2025, "ingresados": 1208.93}, {"mes": 7, "anio": 2025, "ingresados": 1221.9}, {"mes": 8, "anio": 2025, "ingresados": 1156.7}, {"mes": 9, "anio": 2025, "ingresados": 270.0}, {"mes": 10, "anio": 2025, "ingresados": 2830.91}, {"mes": 12, "anio": 2025, "ingresados": 1111.28}, {"mes": 2, "anio": 2026, "ingresados": 1410.94}, {"mes": 3, "anio": 2026, "ingresados": 1325.97}, {"mes": 5, "anio": 2026, "ingresados": 1552.5}], "longitudes": [20, 1, 37, 0, 0, 0, 1, 1, 0, 37, 20], "num_descartes": 0, "num_duplicados": 0, "longitudcompras": 38, "num_providencias": 1, "num_cargadas_excel": 38, "time_informe_revision": "0:00:00.746571"}, "exito": true, "novedades": [], "estadisticas": {"caso": 1, "segundos": 1.09, "providencias": 1, "tiempo_informe": "0:00:00.746571"}}	\N	2026-11-16 12:44:55.05756-05	2026-11-16 12:44:56.198364-05	2026-11-16 12:44:57.300654-05	2026-11-16 12:44:57.300654-05	\N
\.


--
-- Data for Name: grupo_modulo; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.grupo_modulo (id, nombre, orden, activo) FROM stdin;
1	Transaccionales	1	t
2	Visores	2	t
\.


--
-- Data for Name: modulo; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.modulo (id, codigo, nombre, grupo_id, orden, activo, creado_en) FROM stdin;
1	cadenas-iva	Cadenas de IVA	1	4	t	2026-11-16 12:21:59.389652-05
2	exportadores	Exportadores	1	3	t	2026-11-16 12:21:59.389652-05
3	renta	Renta	1	2	t	2026-11-16 12:21:59.389652-05
4	articulo-73	Artículo 73	1	1	t	2026-11-16 12:21:59.389652-05
5	visor-discapacidad	Repositorio Discapacidad	2	1	t	2026-12-10 13:40:22.797038-05
\.


--
-- Data for Name: opcion; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.opcion (id, modulo_id, codigo, nombre, orden, activo) FROM stdin;
1	1	casos	Revisar casos	2	t
2	1	encadenar	Encadenar	1	t
3	2	casos	Casos	2	t
4	2	carga	Carga	1	t
5	3	casos	Casos	2	t
6	3	carga	Carga	1	t
7	4	casos	Casos	2	t
8	4	carga	Carga	1	t
17	5	tablero	Tablero	1	t
\.


--
-- Data for Name: perfil; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.perfil (id, codigo, nombre, nivel) FROM stdin;
1	ANALISTA	Analista	10
2	TECNICO	Técnico	20
3	SUPERVISOR	Supervisor	50
4	ADMINISTRADOR	Administrador	100
\.


--
-- Data for Name: tipo_renta; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.tipo_renta (id, codigo, nombre, descripcion, orden, activo) FROM stdin;
1	naturales	Personas naturales	Impuesto a la renta de personas naturales	1	t
2	sociedades	Sociedades	Impuesto a la renta de sociedades	2	t
\.


--
-- Data for Name: usuario_modulo; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.usuario_modulo (usuario_id, modulo_id, perfil_id, activo, asignado_en, asignado_por) FROM stdin;
2	1	4	t	2026-11-16 12:40:34.685009-05	\N
1	1	1	t	2026-11-16 12:40:34.685009-05	\N
3	1	3	t	2026-11-16 12:40:34.685009-05	\N
4	1	1	t	2026-11-16 12:40:34.685009-05	\N
5	1	3	t	2026-11-16 12:40:34.685009-05	\N
6	1	1	t	2026-11-16 12:40:34.685009-05	\N
7	1	3	t	2026-11-16 12:40:34.685009-05	\N
8	1	3	f	2026-11-16 12:40:34.685009-05	\N
9	1	3	f	2026-11-16 12:40:34.685009-05	\N
10	1	1	t	2026-11-16 12:40:34.685009-05	\N
11	1	1	t	2026-11-16 12:40:34.685009-05	\N
12	1	1	f	2026-11-16 12:40:34.685009-05	\N
13	1	3	f	2026-11-16 12:40:34.685009-05	\N
14	1	1	t	2026-11-16 12:40:34.685009-05	\N
15	1	1	t	2026-11-16 12:40:34.685009-05	\N
16	1	1	f	2026-11-16 12:40:34.685009-05	\N
17	1	1	t	2026-11-16 12:40:34.685009-05	\N
18	1	1	f	2026-11-16 12:40:34.685009-05	\N
19	1	1	f	2026-11-16 12:40:34.685009-05	\N
20	1	1	f	2026-11-16 12:40:34.685009-05	\N
21	1	1	f	2026-11-16 12:40:34.685009-05	\N
22	1	3	t	2026-11-16 12:40:34.685009-05	\N
23	1	1	t	2026-11-16 12:40:34.685009-05	\N
24	1	1	t	2026-11-16 12:40:34.685009-05	\N
25	1	1	t	2026-11-16 12:40:34.685009-05	\N
26	1	1	t	2026-11-16 12:40:34.685009-05	\N
27	1	1	t	2026-11-16 12:40:34.685009-05	\N
28	1	1	t	2026-11-16 12:40:34.685009-05	\N
29	1	3	t	2026-11-16 12:40:34.685009-05	\N
30	1	1	t	2026-11-16 12:40:34.685009-05	\N
31	1	1	t	2026-11-16 12:40:34.685009-05	\N
32	1	1	t	2026-11-16 12:40:34.685009-05	\N
33	1	1	t	2026-11-16 12:40:34.685009-05	\N
34	1	1	t	2026-11-16 12:40:34.685009-05	\N
35	1	1	t	2026-11-16 12:40:34.685009-05	\N
36	1	3	t	2026-11-16 12:40:34.685009-05	\N
37	1	3	f	2026-11-16 12:40:34.685009-05	\N
38	1	3	f	2026-11-16 12:40:34.685009-05	\N
39	1	1	t	2026-11-16 12:40:34.685009-05	\N
40	1	3	t	2026-11-16 12:40:34.685009-05	\N
41	1	1	t	2026-11-16 12:40:34.685009-05	\N
42	1	3	t	2026-11-16 12:40:34.685009-05	\N
43	1	1	t	2026-11-16 12:40:34.685009-05	\N
44	1	1	t	2026-11-16 12:40:34.685009-05	\N
45	1	1	t	2026-11-16 12:40:34.685009-05	\N
46	1	1	t	2026-11-16 12:40:34.685009-05	\N
47	1	1	t	2026-11-16 12:40:34.685009-05	\N
48	1	1	t	2026-11-16 12:40:34.685009-05	\N
49	1	3	f	2026-11-16 12:40:34.685009-05	\N
50	1	1	t	2026-11-16 12:40:34.685009-05	\N
51	1	1	t	2026-11-16 12:40:34.685009-05	\N
52	1	1	t	2026-11-16 12:40:34.685009-05	\N
53	1	3	t	2026-11-16 12:40:34.685009-05	\N
54	1	1	t	2026-11-16 12:40:34.685009-05	\N
55	1	1	t	2026-11-16 12:40:34.685009-05	\N
56	1	1	t	2026-11-16 12:40:34.685009-05	\N
57	1	3	t	2026-11-16 12:40:34.685009-05	\N
58	1	1	f	2026-11-16 12:40:34.685009-05	\N
59	1	3	f	2026-11-16 12:40:34.685009-05	\N
60	1	3	f	2026-11-16 12:40:34.685009-05	\N
61	1	1	f	2026-11-16 12:40:34.685009-05	\N
62	1	1	t	2026-11-16 12:40:34.685009-05	\N
63	1	1	t	2026-11-16 12:40:34.685009-05	\N
64	1	1	t	2026-11-16 12:40:34.685009-05	\N
65	1	3	f	2026-11-16 12:40:34.685009-05	\N
66	1	1	t	2026-11-16 12:40:34.685009-05	\N
67	1	1	t	2026-11-16 12:40:34.685009-05	\N
68	1	1	f	2026-11-16 12:40:34.685009-05	\N
69	1	1	f	2026-11-16 12:40:34.685009-05	\N
70	1	1	t	2026-11-16 12:40:34.685009-05	\N
71	1	3	t	2026-11-16 12:40:34.685009-05	\N
72	1	1	t	2026-11-16 12:40:34.685009-05	\N
73	1	1	t	2026-11-16 12:40:34.685009-05	\N
74	1	1	t	2026-11-16 12:40:34.685009-05	\N
75	1	1	t	2026-11-16 12:40:34.685009-05	\N
76	1	1	t	2026-11-16 12:40:34.685009-05	\N
77	1	1	t	2026-11-16 12:40:34.685009-05	\N
78	1	3	t	2026-11-16 12:40:34.685009-05	\N
79	1	3	t	2026-11-16 12:40:34.685009-05	\N
80	1	3	f	2026-11-16 12:40:34.685009-05	\N
81	1	3	f	2026-11-16 12:40:34.685009-05	\N
82	1	1	f	2026-11-16 12:40:34.685009-05	\N
83	1	1	t	2026-11-16 12:40:34.685009-05	\N
84	1	1	t	2026-11-16 12:40:34.685009-05	\N
85	1	1	t	2026-11-16 12:40:34.685009-05	\N
86	1	1	t	2026-11-16 12:40:34.685009-05	\N
87	1	1	f	2026-11-16 12:40:34.685009-05	\N
88	1	1	t	2026-11-16 12:40:34.685009-05	\N
89	1	1	t	2026-11-16 12:40:34.685009-05	\N
90	1	3	t	2026-11-16 12:40:34.685009-05	\N
91	1	3	t	2026-11-16 12:40:34.685009-05	\N
92	1	1	t	2026-11-16 12:40:34.685009-05	\N
93	1	3	f	2026-11-16 12:40:34.685009-05	\N
94	1	1	t	2026-11-16 12:40:34.685009-05	\N
95	1	1	t	2026-11-16 12:40:34.685009-05	\N
96	1	1	t	2026-11-16 12:40:34.685009-05	\N
97	1	1	t	2026-11-16 12:40:34.685009-05	\N
98	1	1	t	2026-11-16 12:40:34.685009-05	\N
99	1	1	t	2026-11-16 12:40:34.685009-05	\N
100	1	3	t	2026-11-16 12:40:34.685009-05	\N
101	1	1	t	2026-11-16 12:40:34.685009-05	\N
102	1	1	f	2026-11-16 12:40:34.685009-05	\N
103	1	1	t	2026-11-16 12:40:34.685009-05	\N
104	1	1	t	2026-11-16 12:40:34.685009-05	\N
105	1	1	f	2026-11-16 12:40:34.685009-05	\N
106	1	1	t	2026-11-16 12:40:34.685009-05	\N
107	1	3	t	2026-11-16 12:40:34.685009-05	\N
108	1	3	f	2026-11-16 12:40:34.685009-05	\N
109	1	3	f	2026-11-16 12:40:34.685009-05	\N
110	1	1	t	2026-11-16 12:40:34.685009-05	\N
111	1	1	t	2026-11-16 12:40:34.685009-05	\N
112	1	1	t	2026-11-16 12:40:34.685009-05	\N
113	1	1	t	2026-11-16 12:40:34.685009-05	\N
114	1	1	t	2026-11-16 12:40:34.685009-05	\N
115	1	1	t	2026-11-16 12:40:34.685009-05	\N
116	1	3	t	2026-11-16 12:40:34.685009-05	\N
117	1	3	f	2026-11-16 12:40:34.685009-05	\N
118	1	1	f	2026-11-16 12:40:34.685009-05	\N
119	1	1	t	2026-11-16 12:40:34.685009-05	\N
120	1	1	t	2026-11-16 12:40:34.685009-05	\N
121	1	3	t	2026-11-16 12:40:34.685009-05	\N
122	1	1	t	2026-11-16 12:40:34.685009-05	\N
123	1	1	f	2026-11-16 12:40:34.685009-05	\N
124	1	3	t	2026-11-16 12:40:34.685009-05	\N
125	1	1	f	2026-11-16 12:40:34.685009-05	\N
126	1	1	t	2026-11-16 12:40:34.685009-05	\N
127	1	1	t	2026-11-16 12:40:34.685009-05	\N
128	1	1	t	2026-11-16 12:40:34.685009-05	\N
129	1	1	f	2026-11-16 12:40:34.685009-05	\N
130	1	1	f	2026-11-16 12:40:34.685009-05	\N
131	1	1	t	2026-11-16 12:40:34.685009-05	\N
132	1	1	t	2026-11-16 12:40:34.685009-05	\N
133	1	1	t	2026-11-16 12:40:34.685009-05	\N
134	1	1	t	2026-11-16 12:40:34.685009-05	\N
135	1	1	t	2026-11-16 12:40:34.685009-05	\N
137	1	1	f	2026-11-16 12:40:34.685009-05	\N
138	1	1	f	2026-11-16 12:40:34.685009-05	\N
139	1	1	t	2026-11-16 12:40:34.685009-05	\N
141	1	3	t	2026-11-16 12:40:34.685009-05	\N
142	1	3	t	2026-11-16 12:40:34.685009-05	\N
143	1	1	t	2026-11-16 12:40:34.685009-05	\N
144	1	1	t	2026-11-16 12:40:34.685009-05	\N
145	1	1	t	2026-11-16 12:40:34.685009-05	\N
146	1	1	t	2026-11-16 12:40:34.685009-05	\N
147	1	1	t	2026-11-16 12:40:34.685009-05	\N
148	1	3	t	2026-11-16 12:40:34.685009-05	\N
150	1	1	t	2026-11-16 12:40:34.685009-05	\N
151	1	3	t	2026-11-16 12:40:34.685009-05	\N
153	1	1	t	2026-11-16 12:40:34.685009-05	\N
155	1	1	f	2026-11-16 12:40:34.685009-05	\N
156	1	1	t	2026-11-16 12:40:34.685009-05	\N
157	1	1	t	2026-11-16 12:40:34.685009-05	\N
158	1	1	t	2026-11-16 12:40:34.685009-05	\N
159	1	1	t	2026-11-16 12:40:34.685009-05	\N
160	1	3	f	2026-11-16 12:40:34.685009-05	\N
161	1	1	t	2026-11-16 12:40:34.685009-05	\N
162	1	1	t	2026-11-16 12:40:34.685009-05	\N
163	1	3	t	2026-11-16 12:40:34.685009-05	\N
164	1	1	t	2026-11-16 12:40:34.685009-05	\N
165	1	1	t	2026-11-16 12:40:34.685009-05	\N
167	1	1	f	2026-11-16 12:40:34.685009-05	\N
168	1	1	t	2026-11-16 12:40:34.685009-05	\N
169	1	1	t	2026-11-16 12:40:34.685009-05	\N
170	1	1	t	2026-11-16 12:40:34.685009-05	\N
171	1	3	t	2026-11-16 12:40:34.685009-05	\N
172	1	1	t	2026-11-16 12:40:34.685009-05	\N
173	1	1	t	2026-11-16 12:40:34.685009-05	\N
174	1	1	t	2026-11-16 12:40:34.685009-05	\N
175	1	1	t	2026-11-16 12:40:34.685009-05	\N
176	1	3	t	2026-11-16 12:40:34.685009-05	\N
177	1	1	t	2026-11-16 12:40:34.685009-05	\N
178	1	1	t	2026-11-16 12:40:34.685009-05	\N
179	1	1	t	2026-11-16 12:40:34.685009-05	\N
180	1	1	t	2026-11-16 12:40:34.685009-05	\N
181	1	1	t	2026-11-16 12:40:34.685009-05	\N
182	1	1	t	2026-11-16 12:40:34.685009-05	\N
183	1	1	t	2026-11-16 12:40:34.685009-05	\N
184	1	1	t	2026-11-16 12:40:34.685009-05	\N
185	1	1	t	2026-11-16 12:40:34.685009-05	\N
187	1	1	t	2026-11-16 12:40:34.685009-05	\N
188	1	1	t	2026-11-16 12:40:34.685009-05	\N
189	1	1	t	2026-11-16 12:40:34.685009-05	\N
190	1	3	t	2026-11-16 12:40:34.685009-05	\N
191	1	1	t	2026-11-16 12:40:34.685009-05	\N
192	1	3	t	2026-11-16 12:40:34.685009-05	\N
193	1	1	t	2026-11-16 12:40:34.685009-05	\N
194	1	1	t	2026-11-16 12:40:34.685009-05	\N
195	1	3	t	2026-11-16 12:40:34.685009-05	\N
196	1	3	t	2026-11-16 12:40:34.685009-05	\N
197	1	1	t	2026-11-16 12:40:34.685009-05	\N
198	1	3	t	2026-11-16 12:40:34.685009-05	\N
199	1	3	t	2026-11-16 12:40:34.685009-05	\N
200	1	1	t	2026-11-16 12:40:34.685009-05	\N
201	1	1	t	2026-11-16 12:40:34.685009-05	\N
202	1	1	t	2026-11-16 12:40:34.685009-05	\N
203	1	3	t	2026-11-16 12:40:34.685009-05	\N
204	1	3	t	2026-11-16 12:40:34.685009-05	\N
205	1	3	t	2026-11-16 12:40:34.685009-05	\N
206	1	1	t	2026-11-16 12:40:34.685009-05	\N
207	1	3	t	2026-11-16 12:40:34.685009-05	\N
208	1	1	t	2026-11-16 12:40:34.685009-05	\N
209	1	1	t	2026-11-16 12:40:34.685009-05	\N
210	1	1	t	2026-11-16 12:40:34.685009-05	\N
211	1	3	f	2026-11-16 12:40:34.685009-05	\N
212	1	1	t	2026-11-16 12:40:34.685009-05	\N
213	1	3	t	2026-11-16 12:40:34.685009-05	\N
214	1	1	t	2026-11-16 12:40:34.685009-05	\N
215	1	1	t	2026-11-16 12:40:34.685009-05	\N
216	1	1	t	2026-11-16 12:40:34.685009-05	\N
217	1	1	t	2026-11-16 12:40:34.685009-05	\N
218	1	1	t	2026-11-16 12:40:34.685009-05	\N
219	1	1	t	2026-11-16 12:40:34.685009-05	\N
220	1	1	t	2026-11-16 12:40:34.685009-05	\N
221	1	1	t	2026-11-16 12:40:34.685009-05	\N
222	1	1	t	2026-11-16 12:40:34.685009-05	\N
223	1	1	t	2026-11-16 12:40:34.685009-05	\N
154	1	2	t	2026-11-16 13:36:28.888004-05	2
186	1	2	t	2026-11-16 13:36:30.525914-05	2
224	4	4	t	2026-12-10 15:29:49.961527-05	2
224	3	4	t	2026-12-10 15:29:53.943786-05	2
224	2	4	t	2026-12-10 15:29:55.635477-05	2
224	1	4	t	2026-12-10 15:29:57.352915-05	2
224	5	4	t	2026-12-10 15:29:59.192742-05	2
225	5	4	t	2026-12-10 15:36:12.83568-05	2
225	1	1	t	2026-12-10 15:36:15.539348-05	2
225	2	1	t	2026-12-10 15:36:18.476814-05	2
225	3	1	t	2026-12-10 15:36:20.202572-05	2
225	4	1	t	2026-12-10 15:36:23.655168-05	2
226	5	1	t	2026-12-10 15:53:27.377025-05	224
\.


--
-- Data for Name: vd_estado; Type: TABLE DATA; Schema: mirlo; Owner: postgres
--

COPY mirlo.vd_estado (id, refrescado_en, fuente_max, fuente_n, duracion_s, productos_firma, fuente_min, vistas_version) FROM stdin;
1	2026-12-11 01:08:46.666524-05	2026-12-08 13:40:34	936055	689.6	121607710|26078252|936055|72483400.70|resumen:121607710	2025-11-26 07:54:20	VD-06
\.


--
-- Name: acceso_id_seq; Type: SEQUENCE SET; Schema: mirlo; Owner: postgres
--

SELECT pg_catalog.setval('mirlo.acceso_id_seq', 28, true);


--
-- Name: carga_id_seq; Type: SEQUENCE SET; Schema: mirlo; Owner: postgres
--

SELECT pg_catalog.setval('mirlo.carga_id_seq', 2, true);


--
-- Name: grupo_modulo_id_seq; Type: SEQUENCE SET; Schema: mirlo; Owner: postgres
--

SELECT pg_catalog.setval('mirlo.grupo_modulo_id_seq', 10, true);


--
-- Name: modulo_id_seq; Type: SEQUENCE SET; Schema: mirlo; Owner: postgres
--

SELECT pg_catalog.setval('mirlo.modulo_id_seq', 13, true);


--
-- Name: opcion_id_seq; Type: SEQUENCE SET; Schema: mirlo; Owner: postgres
--

SELECT pg_catalog.setval('mirlo.opcion_id_seq', 17, true);


--
-- Name: perfil_id_seq; Type: SEQUENCE SET; Schema: mirlo; Owner: postgres
--

SELECT pg_catalog.setval('mirlo.perfil_id_seq', 4, true);


--
-- Name: tipo_renta_id_seq; Type: SEQUENCE SET; Schema: mirlo; Owner: postgres
--

SELECT pg_catalog.setval('mirlo.tipo_renta_id_seq', 2, true);


--
-- Name: acceso acceso_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.acceso
    ADD CONSTRAINT acceso_pkey PRIMARY KEY (id);


--
-- Name: carga carga_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.carga
    ADD CONSTRAINT carga_pkey PRIMARY KEY (id);


--
-- Name: grupo_modulo grupo_modulo_nombre_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.grupo_modulo
    ADD CONSTRAINT grupo_modulo_nombre_key UNIQUE (nombre);


--
-- Name: grupo_modulo grupo_modulo_orden_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.grupo_modulo
    ADD CONSTRAINT grupo_modulo_orden_key UNIQUE (orden);


--
-- Name: grupo_modulo grupo_modulo_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.grupo_modulo
    ADD CONSTRAINT grupo_modulo_pkey PRIMARY KEY (id);


--
-- Name: modulo modulo_codigo_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.modulo
    ADD CONSTRAINT modulo_codigo_key UNIQUE (codigo);


--
-- Name: modulo modulo_nombre_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.modulo
    ADD CONSTRAINT modulo_nombre_key UNIQUE (nombre);


--
-- Name: modulo modulo_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.modulo
    ADD CONSTRAINT modulo_pkey PRIMARY KEY (id);


--
-- Name: opcion opcion_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.opcion
    ADD CONSTRAINT opcion_pkey PRIMARY KEY (id);


--
-- Name: perfil perfil_codigo_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.perfil
    ADD CONSTRAINT perfil_codigo_key UNIQUE (codigo);


--
-- Name: perfil perfil_nivel_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.perfil
    ADD CONSTRAINT perfil_nivel_key UNIQUE (nivel);


--
-- Name: perfil perfil_nombre_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.perfil
    ADD CONSTRAINT perfil_nombre_key UNIQUE (nombre);


--
-- Name: perfil perfil_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.perfil
    ADD CONSTRAINT perfil_pkey PRIMARY KEY (id);


--
-- Name: tipo_renta tipo_renta_codigo_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.tipo_renta
    ADD CONSTRAINT tipo_renta_codigo_key UNIQUE (codigo);


--
-- Name: tipo_renta tipo_renta_nombre_key; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.tipo_renta
    ADD CONSTRAINT tipo_renta_nombre_key UNIQUE (nombre);


--
-- Name: tipo_renta tipo_renta_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.tipo_renta
    ADD CONSTRAINT tipo_renta_pkey PRIMARY KEY (id);


--
-- Name: opcion uq_opcion; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.opcion
    ADD CONSTRAINT uq_opcion UNIQUE (modulo_id, codigo);


--
-- Name: usuario_modulo usuario_modulo_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.usuario_modulo
    ADD CONSTRAINT usuario_modulo_pkey PRIMARY KEY (usuario_id, modulo_id);


--
-- Name: vd_estado vd_estado_pkey; Type: CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.vd_estado
    ADD CONSTRAINT vd_estado_pkey PRIMARY KEY (id);


--
-- Name: ix_acceso_fecha; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_acceso_fecha ON mirlo.acceso USING btree (creado_en);


--
-- Name: ix_acceso_usuario_fecha; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_acceso_usuario_fecha ON mirlo.acceso USING btree (usuario_id, creado_en);


--
-- Name: ix_carga_cola; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_carga_cola ON mirlo.carga USING btree (creada_en) WHERE ((estado)::text = 'PENDIENTE'::text);


--
-- Name: ix_carga_idmemoria; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_carga_idmemoria ON mirlo.carga USING btree (idmemoria) WHERE (idmemoria IS NOT NULL);


--
-- Name: ix_carga_modulo_fecha; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_carga_modulo_fecha ON mirlo.carga USING btree (modulo_id, creada_en DESC);


--
-- Name: ix_carga_usuario_fecha; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_carga_usuario_fecha ON mirlo.carga USING btree (usuario_id, creada_en DESC);


--
-- Name: ix_modulo_grupo; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_modulo_grupo ON mirlo.modulo USING btree (grupo_id);


--
-- Name: ix_usuario_modulo_modulo; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_usuario_modulo_modulo ON mirlo.usuario_modulo USING btree (modulo_id);


--
-- Name: ix_vd_cubo_anio_zona; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_vd_cubo_anio_zona ON mirlo.vd_cubo USING btree (anio, zona);


--
-- Name: ix_vd_tramite_anio_zona; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_vd_tramite_anio_zona ON mirlo.vd_tramite USING btree (anio, zona);


--
-- Name: ix_vd_tramite_anio_zona_ident; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX ix_vd_tramite_anio_zona_ident ON mirlo.vd_tramite USING btree (anio, zona, identificacion);


--
-- Name: ux_carga_activa_usuario_modulo; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE UNIQUE INDEX ux_carga_activa_usuario_modulo ON mirlo.carga USING btree (usuario_id, modulo_id) WHERE ((estado)::text = ANY (ARRAY[('PENDIENTE'::character varying)::text, ('PROCESANDO'::character varying)::text]));


--
-- Name: ux_vd_cubo; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE UNIQUE INDEX ux_vd_cubo ON mirlo.vd_cubo USING btree (anio, mes, zona, tipo_discapacidad, rango_edad, rango_porcentaje, condicion, genero);


--
-- Name: ux_vd_gasto; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE UNIQUE INDEX ux_vd_gasto ON mirlo.vd_gasto USING btree (anio, zona, tipo_gasto);


--
-- Name: ux_vd_proveedor; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE UNIQUE INDEX ux_vd_proveedor ON mirlo.vd_proveedor USING btree (anio, zona, ruc_proveedor);


--
-- Name: ux_vd_tramite; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE UNIQUE INDEX ux_vd_tramite ON mirlo.vd_tramite USING btree (numero_tramite);


--
-- Name: vd_tramite_ix1; Type: INDEX; Schema: mirlo; Owner: postgres
--

CREATE INDEX vd_tramite_ix1 ON mirlo.vd_tramite USING btree (anio);


--
-- Name: carga carga_modulo_id_fkey; Type: FK CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.carga
    ADD CONSTRAINT carga_modulo_id_fkey FOREIGN KEY (modulo_id) REFERENCES mirlo.modulo(id);


--
-- Name: modulo modulo_grupo_id_fkey; Type: FK CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.modulo
    ADD CONSTRAINT modulo_grupo_id_fkey FOREIGN KEY (grupo_id) REFERENCES mirlo.grupo_modulo(id);


--
-- Name: opcion opcion_modulo_id_fkey; Type: FK CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.opcion
    ADD CONSTRAINT opcion_modulo_id_fkey FOREIGN KEY (modulo_id) REFERENCES mirlo.modulo(id);


--
-- Name: usuario_modulo usuario_modulo_modulo_id_fkey; Type: FK CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.usuario_modulo
    ADD CONSTRAINT usuario_modulo_modulo_id_fkey FOREIGN KEY (modulo_id) REFERENCES mirlo.modulo(id);


--
-- Name: usuario_modulo usuario_modulo_perfil_id_fkey; Type: FK CONSTRAINT; Schema: mirlo; Owner: postgres
--

ALTER TABLE ONLY mirlo.usuario_modulo
    ADD CONSTRAINT usuario_modulo_perfil_id_fkey FOREIGN KEY (perfil_id) REFERENCES mirlo.perfil(id);


--
-- Name: SCHEMA mirlo; Type: ACL; Schema: -; Owner: postgres
--

GRANT USAGE ON SCHEMA mirlo TO mirlo_app;


--
-- Name: FUNCTION vd_refrescar(forzar boolean); Type: ACL; Schema: mirlo; Owner: postgres
--

REVOKE ALL ON FUNCTION mirlo.vd_refrescar(forzar boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION mirlo.vd_refrescar(forzar boolean) TO mirlo_app;


--
-- Name: TABLE acceso; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT ON TABLE mirlo.acceso TO mirlo_app;


--
-- Name: SEQUENCE acceso_id_seq; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE mirlo.acceso_id_seq TO mirlo_app;


--
-- Name: TABLE carga; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE mirlo.carga TO mirlo_app;


--
-- Name: SEQUENCE carga_id_seq; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE mirlo.carga_id_seq TO mirlo_app;


--
-- Name: TABLE grupo_modulo; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT ON TABLE mirlo.grupo_modulo TO mirlo_app;


--
-- Name: SEQUENCE grupo_modulo_id_seq; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE mirlo.grupo_modulo_id_seq TO mirlo_app;


--
-- Name: TABLE modulo; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE mirlo.modulo TO mirlo_app;


--
-- Name: SEQUENCE modulo_id_seq; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE mirlo.modulo_id_seq TO mirlo_app;


--
-- Name: TABLE opcion; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE mirlo.opcion TO mirlo_app;


--
-- Name: SEQUENCE opcion_id_seq; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE mirlo.opcion_id_seq TO mirlo_app;


--
-- Name: TABLE perfil; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE mirlo.perfil TO mirlo_app;


--
-- Name: SEQUENCE perfil_id_seq; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE mirlo.perfil_id_seq TO mirlo_app;


--
-- Name: TABLE tipo_renta; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT ON TABLE mirlo.tipo_renta TO mirlo_app;


--
-- Name: SEQUENCE tipo_renta_id_seq; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE mirlo.tipo_renta_id_seq TO mirlo_app;


--
-- Name: TABLE usuario_modulo; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.usuario_modulo TO mirlo_app;


--
-- Name: TABLE v_memoria_vigente; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_memoria_vigente TO mirlo_app;


--
-- Name: TABLE v_tablero_analistas; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_tablero_analistas TO mirlo_app;


--
-- Name: TABLE v_tablero_cuadros; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_tablero_cuadros TO mirlo_app;


--
-- Name: TABLE v_tablero_devuelto; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_tablero_devuelto TO mirlo_app;


--
-- Name: TABLE v_tablero_empresas; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_tablero_empresas TO mirlo_app;


--
-- Name: TABLE v_tablero_horas; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_tablero_horas TO mirlo_app;


--
-- Name: TABLE v_tablero_ranking; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_tablero_ranking TO mirlo_app;


--
-- Name: TABLE v_tablero_zonales; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.v_tablero_zonales TO mirlo_app;


--
-- Name: TABLE vd_tramite; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.vd_tramite TO mirlo_app;


--
-- Name: TABLE vd_cubo; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.vd_cubo TO mirlo_app;


--
-- Name: TABLE vd_estado; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.vd_estado TO mirlo_app;


--
-- Name: TABLE vd_gasto; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.vd_gasto TO mirlo_app;


--
-- Name: TABLE vd_proveedor; Type: ACL; Schema: mirlo; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE mirlo.vd_proveedor TO mirlo_app;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: mirlo; Owner: postgres
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA mirlo GRANT SELECT,USAGE ON SEQUENCES TO mirlo_app;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: mirlo; Owner: postgres
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA mirlo GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO mirlo_app;


--
-- Name: vd_tramite; Type: MATERIALIZED VIEW DATA; Schema: mirlo; Owner: postgres
--

REFRESH MATERIALIZED VIEW mirlo.vd_tramite;


--
-- Name: vd_cubo; Type: MATERIALIZED VIEW DATA; Schema: mirlo; Owner: postgres
--

REFRESH MATERIALIZED VIEW mirlo.vd_cubo;


--
-- Name: vd_gasto; Type: MATERIALIZED VIEW DATA; Schema: mirlo; Owner: postgres
--

REFRESH MATERIALIZED VIEW mirlo.vd_gasto;


--
-- Name: vd_proveedor; Type: MATERIALIZED VIEW DATA; Schema: mirlo; Owner: postgres
--

REFRESH MATERIALIZED VIEW mirlo.vd_proveedor;


--
-- PostgreSQL database dump complete
--

\unrestrict 2EpG5pfntiMwtz3cp6cdo3Jx1BNFeamWTyq8WbYqRHMjSafTXKdebKOcXrcH5g7

