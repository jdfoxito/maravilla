#!/usr/bin/env python3
"""
carga_visor_mirlo.py
Carga unificada, con el mismo patron que carga_repositorio.py:
Spark Connect lee y limpia, PostgreSQL COPY escribe.

1) visormirlo  ->  BD devoluciones, esquema visormirlo
   Consolida todos los totales_facturas_dis_*.txt ('|', textos entre comillas, decimal con coma,
   fecha dd/MM/yyyy HH:mm:ss), quita duplicados y reparte en 3 tablas unidas por NUMERO_TRAMITE:

       facturas_solicitadas   1 fila por factura de un tramite
                              (+ numero_tramite, ruc_proveedor y tipo_gasto)
       beneficiario_solicita  datos del beneficiario (se une por identificacion_beneficiario con
                              tramite_solicitado, y de ahi por numero_tramite con las facturas)
       tramite_solicitado     1 fila por tramite (+ identificacion_beneficiario); si un tramite
                              viene con datos distintos, queda la notificacion mas reciente.
                              Aqui van anio, mes, valor_iva_solicitado e iva_devuelto, UNA vez
                              por tramite (antes se repetian en cada factura y las sumas crecian)

2) cedulados   ->  BD registrocivil, esquema public
   select_from_OINFO_OIN_DATOS_REGISTRO_CIV.txt ('|', sin comillas, UTF-8) a
       cedulados2026   las 20 columnas de cedulado20192 (mismo nombre, tipo, orden e indices)
                       + los campos nuevos del archivo 2026
       generos         (cedula, genero)  genero tal cual viene: 1 = hombre, 2 = mujer

3) productos   ->  BD devoluciones, esquema visormirlo
   Las partes del detalle de factura (parte_*.txt, TAB, sin comillas, ~16 GB) de
   NormadosClasificar\\fuente\\partes. Solo entran las lineas de las facturas que estan en
   visormirlo.facturas_solicitadas (por eso corre DESPUES de visormirlo):
       cel_detalle_factura    1 fila por linea de producto (+ iva_tarifa, como carga_repositorio)
       resumen_productos      1 fila por factura y producto (descripcion normalizada):
                              cantidad, base e IVA sumados. Lo usa el grafico 8 del Visor.

Uso:
    python carga_visor_mirlo.py                                   todo, desde ORIGEN_DEFECTO
    python carga_visor_mirlo.py --que visormirlo                  solo las 3 tablas de devoluciones
                                                                  (+ generos); no toca productos
    python carga_visor_mirlo.py --que cedulados                   solo registrocivil
    python carga_visor_mirlo.py --que productos                   solo detalle + resumen de productos
    python carga_visor_mirlo.py --que generos                     solo copia generos -> devoluciones (sin Spark)
    python carga_visor_mirlo.py --que productos --sin-filtro      todas las lineas, sin cruzar facturas
    python carga_visor_mirlo.py --que productos --anexar          reanuda: salta las partes ya cargadas
    python carga_visor_mirlo.py --origen "D:\\...\\tablas"         otra carpeta
    python carga_visor_mirlo.py --limite 100000                   prueba (N filas por archivo)
    python carga_visor_mirlo.py --anexar                          no borra: suma solo lo que no esta
    python carga_visor_mirlo.py --tmp D:\\spark430\\tmp             CSV intermedios fuera de C:
    python carga_visor_mirlo.py --check                           solo cuenta y muestra (sin Spark)
    python carga_visor_mirlo.py --local                           Spark local[*] en vez de Spark Connect

Sin --anexar las tablas se BORRAN y se crean de nuevo (carga completa).
"""
import argparse
import glob
import os
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

# ---------------------------------------------------------------------------
# CONFIGURACION
# ---------------------------------------------------------------------------
SPARK_REMOTE = "sc://127.0.0.1:15002"
ORIGEN_DEFECTO = r"D:\sri\soluciones\devoluciones\ideas\Unificacion\tablas"
PATRON_FACTURAS = "totales_facturas_dis_*.txt"
ARCHIVO_CEDULADOS = "select_from_OINFO_OIN_DATOS_REGISTRO_CIV.txt"
ORIGEN_PRODUCTOS = r"D:\SRI\Soluciones\devoluciones\ideas\NormadosClasificar\fuente\partes"
PATRON_PRODUCTOS = "parte_*.txt"
TARIFAS = [0, 5, 8, 12, 13, 14, 15]
# Si no se pasa --tmp y existe la unidad D:, los CSV intermedios van aqui y no al TEMP de C:
TMP_DEFECTO = r"D:\spark430\tmp"

BD_DEVOLUCIONES = "devoluciones"
ESQUEMA_MIRLO = "visormirlo"
BD_REGISTRO_CIVIL = "registrocivil"
ESQUEMA_RC = "public"

VALORES_NULOS = ["", " ", "NO TIENE", "SIN OBLIGACIONES", "ND", "N/D", "null", "NULL"]
HILOS_COPY = 4   # COPY en paralelo: la tabla no tiene indices durante la carga y Postgres lo aguanta

COLUMNAS_FACTURAS_TXT = [
    "RUC_PROVEEDOR", "ANIO", "MES", "CLAVE_ACCESO", "VALOR_IVA_SOLICITADO", "IVA_DEVUELTO",
    "IDENTIFICACION_BENEFICIARIO", "NOMBRE_BENEFICIARIO", "EDAD_SOLICITANTE",
    "CONDICION_SOLICITANTE", "TIPO_DISCAPACIDAD", "PORCENTAJE_DISCAPACIDAD", "TIPO_BENEFICIARIO",
    "TIPO_GASTO", "NUMERO_TRAMITE", "ZONA_RESUELVE", "NUMERO_CONTESTACION", "FECHA_NOTIFICACION",
]

COLUMNAS_CEDULADOS_TXT = [
    "NUMERO_CEDULA", "NOMBRES_APELLIDOS", "GENERO", "FECHA_NACIMIENTO", "ESTADO_CIVIL",
    "NACIONALIDAD", "NOMBRES_APELLIDOS_CONYUGUE", "FECHA_DEFUNCION", "NUMERO_CEDULA_ORIGINAL",
    "DIGITO_VERIFICADOR", "DESCRIPCION_ESTADO_CIVIL", "CODIGO_CIUDADANIA", "DIA_NACIMIENTO",
    "MES_NACIMIENTO", "ANIO_NACIMIENTO", "CODIGO_LUGAR_NACIMTO_ORIGINAL", "CODIGO_LUGAR_NACIMIENTO",
    "CODIGO_INSTRUCCION", "CODIGO_PROFESION", "NOMBRES_PADRE", "CODIGO_NACIONALIDAD_PADRE",
    "NOMBRES_MADRE", "CODIGO_NACIONALIDAD_MADRE", "DIA_MATRIMONIO", "MES_MATRIMONIO",
    "ANIO_MATRIMONIO", "DIA_FALLECIMIENTO", "MES_FALLECIMIENTO", "ANIO_FALLECIMIENTO",
    "NUMERO_CEDULA_CONYUGE", "NUMERO_CEDULA_MADRE", "NUMERO_CEDULA_PADRE", "GENERO_LEY",
    "FECHA_INSC_GENERO", "COD_PARR_INSC_GENERO", "FECHA_INSC_DEFUNCION",
]

# Cada tabla: su DDL, la llave para --anexar e indices que se crean DESPUES del COPY.
# "llave" = columna indexada que se compara con '='; el resto de columnas en "comparar"
# se compara con IS NOT DISTINCT FROM (NULL = NULL cuenta como igual).
TABLAS_MIRLO = {
    "facturas_solicitadas": dict(
        ddl="""
            numero_tramite        VARCHAR(32),
            ruc_proveedor         VARCHAR(13),
            clave_acceso          VARCHAR(64),
            tipo_gasto            VARCHAR(64)""",
        llave="clave_acceso",
        comparar="todas",
        indices=["(numero_tramite)", "(clave_acceso)", "(ruc_proveedor)"],
        pk=None,
    ),
    "beneficiario_solicita": dict(
        ddl="""
            identificacion_beneficiario VARCHAR(13),
            nombre_beneficiario         VARCHAR(512),
            edad_solicitante            SMALLINT,
            condicion_solicitante       VARCHAR(128),
            tipo_discapacidad           VARCHAR(64),
            porcentaje_discapacidad     NUMERIC(5,2),
            tipo_beneficiario           VARCHAR(128),
            tipo_gasto                  VARCHAR(64)""",
        llave="identificacion_beneficiario",
        comparar="todas",
        indices=["(identificacion_beneficiario)"],
        pk=None,
    ),
    "tramite_solicitado": dict(
        ddl="""
            numero_tramite              VARCHAR(32),
            identificacion_beneficiario VARCHAR(13),
            zona_resuelve               VARCHAR(32),
            numero_contestacion         VARCHAR(64),
            fecha_notificacion          TIMESTAMP,
            anio                        SMALLINT,        -- periodo de las facturas del tramite
            mes                         SMALLINT,
            valor_iva_solicitado        NUMERIC(18,2),   -- suma de sus facturas
            iva_devuelto                NUMERIC(18,2)""",   # una vez por tramite
        llave="numero_tramite",
        comparar="llave",          # un tramite ya cargado no se vuelve a meter
        indices=["(identificacion_beneficiario)", "USING brin (fecha_notificacion)",
                 ("tramite_solicitado_idx3", "(anio, mes)")],
        pk="numero_tramite",
    ),
}

# Primeras 20 columnas = cedulado20192 tal cual, para que las consultas viejas sirvan igual.
DDL_CEDULADOS = """
            cedula             numeric,
            nombre             varchar(1024),
            lugarnacimiento    varchar(512),
            fechanacimiento    varchar(32),
            nacionalidad       varchar(128),
            fechamatrimonio    varchar(32),
            sexo               varchar(16),
            estadocivil        varchar(32),
            conyuge            varchar(1024),
            cedulaconyuge      numeric,
            nombrepadre        varchar(1025),
            cedulapadre        numeric,
            nombremadre        varchar(1026),
            cedulamadre        numeric,
            condicionciudadano varchar(129),
            domicilio          varchar(1024),
            callesdomicilio    text,
            fechadefuncion     varchar(32) default ''::character varying,
            parajaultima       numeric,
            fecha_nm_alta      timestamp(6),
            -- campos nuevos del archivo 2026
            -- anchos holgados: el archivo trae textos donde parecia haber codigos
            -- (genero_ley = "Masculino"); un varchar de mas no ocupa espacio extra en Postgres
            numero_cedula                 varchar(20),   -- texto, con el cero inicial
            codigo_estado_civil           varchar(64),
            numero_cedula_original        varchar(20),
            digito_verificador            varchar(64),
            fecha_nacimiento_d            date,
            codigo_lugar_nacimto_original varchar(128),
            codigo_instruccion            varchar(128),
            codigo_profesion              varchar(128),
            codigo_nacionalidad_padre     varchar(128),
            codigo_nacionalidad_madre     varchar(128),
            genero_ley                    varchar(128),
            fecha_insc_genero             varchar(128),
            cod_parr_insc_genero          varchar(128),
            fecha_insc_defuncion          varchar(128)"""

COLUMNAS_PRODUCTOS_TXT = [
    "CLAVE_ACCESO", "CODIGO_PRINCIPAL", "CODIGO_AUXILIAR", "DESCRIPCION", "CANTIDAD",
    "PRECIO_UNITARIO", "DESCUENTO", "PRECIO_TOTAL_SIN_IMPUESTO", "IVA_BASE_IMPONIBLE",
    "IVA_VALOR_IMPUESTO", "IVA_BASE_MAS_IMPUESTO",
]

TABLAS_PRODUCTOS = {
    "cel_detalle_factura": dict(
        ddl="""
            clave_acceso              VARCHAR(64),
            codigo_principal          VARCHAR(512),
            codigo_auxiliar           VARCHAR(512),
            descripcion               TEXT,
            cantidad                  NUMERIC(18,6),
            precio_unitario           NUMERIC(18,6),
            descuento                 NUMERIC(18,2),
            precio_total_sin_impuesto NUMERIC(18,2),
            iva_base_imponible        NUMERIC(18,2),
            iva_valor_impuesto        NUMERIC(18,2),
            iva_base_mas_impuesto     NUMERIC(18,2),
            iva_tarifa                NUMERIC(5,2),
            archivo                   VARCHAR(64)""",   # parte de origen (para reanudar)
        llave="clave_acceso",
        comparar="todas",
        indices=["(clave_acceso)", "(archivo)"],   # archivo: para borrar una parte al reanudar
        pk=None,
    ),
    # Nombres de columnas iguales a los del detalle: 04_producto.sql del Visor funciona sin cambios.
    "resumen_productos": dict(
        ddl="""
            clave_acceso        VARCHAR(64),
            descripcion         VARCHAR(300),   -- upper, sin espacios dobles, maximo 300
            cantidad            NUMERIC(18,6),
            iva_base_imponible  NUMERIC(18,2),
            iva_valor_impuesto  NUMERIC(18,2),
            n_lineas            INTEGER""",
        llave="clave_acceso",
        comparar="todas",
        indices=["(clave_acceso)", "(descripcion)"],
        pk=None,
    ),
}

TABLAS_RC = {
    "cedulados2026": dict(
        ddl=DDL_CEDULADOS,
        llave="numero_cedula",
        comparar="llave",
        # los mismos 5 indices de cedulado20192 (mismos sufijos) + la cedula en texto
        indices=[("idx__cedulados2026_1", "(cedula)"),
                 ("idx__cedulados2026_10", "USING brin (fecha_nm_alta)"),
                 ("idx__cedulados2026_2", "(cedulaconyuge)"),
                 ("idx__cedulados2026_3", "(cedulapadre)"),
                 ("idx__cedulados2026_4", "(cedulamadre)"),
                 ("idx__cedulados2026_5", "(numero_cedula)")],
        pk=None,
    ),
}


# ---------------------------------------------------------------------------
# PostgreSQL (conexion.py: host autodetectado y credenciales de visormirlo.toml)
# ---------------------------------------------------------------------------
def _conectar(bd):
    """Conexion a la base 'bd' con el conexion.py de esta carpeta (visormirlo.toml)."""
    import conexion
    return conexion.conectar(dbname=bd)


def _ejecutar_sql(bd, sql):
    with _conectar(bd) as conn:
        conn.autocommit = True
        conn.execute(sql)


def _consulta(bd, sql):
    with _conectar(bd) as conn:
        return conn.execute(sql).fetchall()


def _count_tabla(bd, esquema, tabla):
    try:
        return _consulta(bd, f"SELECT COUNT(*) FROM {esquema}.{tabla}")[0][0]
    except Exception:
        return 0


def _copy_psycopg(bd, ruta, esquema, tabla, columnas):
    """COPY masivo de un CSV '|' generado por Spark."""
    cols = ", ".join(f'"{c}"' for c in columnas)
    sql = (f'COPY {esquema}.{tabla} ({cols}) '
           f"FROM STDIN WITH (FORMAT CSV, DELIMITER '|', HEADER true, NULL '')")
    with _conectar(bd) as conn:
        with conn.cursor() as cur, open(ruta, "rb") as f:
            with cur.copy(sql) as cp:
                while chunk := f.read(16 * 1024 * 1024):
                    cp.write(chunk)
            return cur.rowcount


def _tiene_vistas(bd, esquema, tabla):
    """True si alguna vista (o vista materializada) lee la tabla."""
    return _consulta(bd, f"""
        SELECT count(DISTINCT r.ev_class) FROM pg_depend d
        JOIN pg_rewrite r ON r.oid = d.objid
        WHERE d.classid = 'pg_rewrite'::regclass
          AND d.refobjid = to_regclass('{esquema}.{tabla}')
          AND r.ev_class <> d.refobjid""")[0][0] > 0


def _columnas_ddl(ddl):
    """[(nombre, definicion)] de un DDL de TABLAS_* (una columna por linea)."""
    cols = []
    for linea in ddl.splitlines():
        linea = linea.split("--")[0].strip().rstrip(",").strip()
        if linea:
            nombre, definicion = linea.split(None, 1)
            cols.append((nombre.lower(), definicion))
    return cols


# Vistas borradas durante la carga (por un cambio de estructura): al final se avisa
# que hay que correr instalar_visor.sql para recrearlas.
VISTAS_BORRADAS = []


def _vistas_de_columna(bd, esquema, tabla, columna):
    """Vistas (normales o materializadas) que leen esa columna."""
    return [r[0] for r in _consulta(bd, f"""
        SELECT DISTINCT r.ev_class::regclass::text
        FROM pg_depend d
        JOIN pg_rewrite r ON r.oid = d.objid
        JOIN pg_attribute a ON a.attrelid = d.refobjid AND a.attnum = d.refobjsubid
        WHERE d.classid = 'pg_rewrite'::regclass
          AND d.refobjid = to_regclass('{esquema}.{tabla}')
          AND a.attname = '{columna}'
          AND r.ev_class <> d.refobjid
        ORDER BY 1""")]


def _ajustar_columnas(bd, esquema, tabla, info):
    """La tabla ya existe (con vistas encima o para --anexar): deja sus columnas como el DDL.
    Agrega las que faltan y quita las que sobran, asi un cambio de estructura (p. ej. anio y
    mes pasaron de facturas_solicitadas a tramite_solicitado) no obliga a borrar nada a mano."""
    actuales = {r[0] for r in _consulta(bd, f"""
        SELECT attname FROM pg_attribute
        WHERE attrelid = to_regclass('{esquema}.{tabla}') AND attnum > 0 AND NOT attisdropped""")}
    if not actuales:
        return
    nuevas = _columnas_ddl(info["ddl"])
    for nombre, definicion in nuevas:
        if nombre not in actuales:
            print(f"    [..] {esquema}.{tabla}: agrega columna {nombre}")
            _ejecutar_sql(bd, f"ALTER TABLE {esquema}.{tabla} ADD COLUMN {nombre} {definicion}")
    for nombre in sorted(actuales - {n for n, _ in nuevas}):
        print(f"    [..] {esquema}.{tabla}: quita columna {nombre}")
        vistas = _vistas_de_columna(bd, esquema, tabla, nombre)
        if vistas:
            # Las vistas del Repositorio (mirlo.vd_*) son derivadas: se borran aqui y
            # instalar_visor.sql las vuelve a crear y llenar al final.
            print(f"    [..] borra vistas que usan la columna: {', '.join(vistas)} (y las que dependen de ellas)")
            VISTAS_BORRADAS.extend(vistas)
        _ejecutar_sql(bd, f"ALTER TABLE {esquema}.{tabla} DROP COLUMN {nombre} CASCADE")


def _preparar_tabla(bd, esquema, tabla, info, anexar):
    """Sin --anexar: DROP + CREATE sin indices (el COPY va mas rapido sin indices).
    Con --anexar: la tabla queda como esta y se carga a una tabla <tabla>_stg UNLOGGED."""
    _ejecutar_sql(bd, f"CREATE SCHEMA IF NOT EXISTS {esquema}")
    if not anexar:
        if _tiene_vistas(bd, esquema, tabla):
            # Hay vistas que dependen de la tabla (Visor Discapacidad: mirlo.vd_*):
            # DROP fallaria. Se vacia y se quitan indices; la estructura queda igual.
            print(f"    [..] {esquema}.{tabla} tiene vistas: TRUNCATE en vez de DROP")
            _ejecutar_sql(bd, f"TRUNCATE {esquema}.{tabla}")
            _ajustar_columnas(bd, esquema, tabla, info)
            _ejecutar_sql(bd, f"""
                DO $$ DECLARE i regclass; BEGIN
                  ALTER TABLE {esquema}.{tabla} DROP CONSTRAINT IF EXISTS {tabla}_pkey;
                  FOR i IN SELECT indexrelid::regclass FROM pg_index
                           WHERE indrelid = '{esquema}.{tabla}'::regclass LOOP
                    EXECUTE 'DROP INDEX ' || i;
                  END LOOP;
                END $$""")
            return tabla
        _ejecutar_sql(bd, f"DROP TABLE IF EXISTS {esquema}.{tabla}")
        _ejecutar_sql(bd, f"CREATE TABLE {esquema}.{tabla} ({info['ddl']})")
        return tabla
    _ejecutar_sql(bd, f"CREATE TABLE IF NOT EXISTS {esquema}.{tabla} ({info['ddl']})")
    _ajustar_columnas(bd, esquema, tabla, info)
    _crear_indices(bd, esquema, tabla, info)  # por si la tabla es nueva
    stg = f"{tabla}_stg"
    _ejecutar_sql(bd, f"DROP TABLE IF EXISTS {esquema}.{stg}")
    _ejecutar_sql(bd, f"CREATE UNLOGGED TABLE {esquema}.{stg} (LIKE {esquema}.{tabla})")
    return stg


def _anexar_desde_stg(bd, esquema, tabla, info, columnas):
    """Pasa de <tabla>_stg a <tabla> solo las filas que no estan."""
    stg = f"{tabla}_stg"
    llave = info["llave"]
    if info["comparar"] == "todas":
        cond = " AND ".join(
            f"t.{c} = s.{c}" if c == llave else f"t.{c} IS NOT DISTINCT FROM s.{c}"
            for c in columnas)
    else:
        cond = f"t.{llave} = s.{llave}"
    cols = ", ".join(columnas)
    with _conectar(bd) as conn:
        conn.autocommit = True
        cur = conn.execute(f"""
            INSERT INTO {esquema}.{tabla} ({cols})
            SELECT {cols} FROM {esquema}.{stg} s
            WHERE NOT EXISTS (SELECT 1 FROM {esquema}.{tabla} t WHERE {cond})""")
        nuevas = cur.rowcount
        conn.execute(f"DROP TABLE {esquema}.{stg}")
    return nuevas


def _crear_indices(bd, esquema, tabla, info):
    if info["pk"]:
        _ejecutar_sql(bd, f"""
            DO $$ BEGIN
              IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = '{tabla}_pkey') THEN
                ALTER TABLE {esquema}.{tabla} ADD PRIMARY KEY ({info['pk']});
              END IF;
            END $$""")
    for i, idx in enumerate(info["indices"], 1):
        nombre, definicion = idx if isinstance(idx, tuple) else (f"{tabla}_idx{i}", idx)
        _ejecutar_sql(bd, f"CREATE INDEX IF NOT EXISTS {nombre} ON {esquema}.{tabla} {definicion}")
    _ejecutar_sql(bd, f"ANALYZE {esquema}.{tabla}")


def _temporal(tmp_dir):
    """Carpeta temporal que se borra al salir. ignore_cleanup_errors: en Windows Spark (o el
    antivirus) puede tener abierto algun .crc un momento; antes eso tumbaba la carga entera
    con PermissionError despues de copiar todo. Lo que no se pueda borrar queda en --tmp."""
    return tempfile.TemporaryDirectory(dir=tmp_dir, prefix="carga_mirlo_",
                                       ignore_cleanup_errors=True)


def _csv_y_copy(df, bd, esquema, destino, tmp_dir, sangria="    "):
    """Spark escribe CSV en partes -> COPY de cada parte (en paralelo). Devuelve filas copiadas.
    La carpeta temporal se borra al terminar, aunque falle."""
    columnas = df.columns
    with _temporal(tmp_dir) as tmp:
        (df.write.option("delimiter", "|").option("header", "true")
         .option("quote", '"').option("escape", '"').option("nullValue", "")
         .option("encoding", "UTF-8").mode("overwrite").csv(tmp))
        partes = sorted(glob.glob(os.path.join(tmp, "part-*.csv")))
        hechas, filas = 0, 0
        with ThreadPoolExecutor(HILOS_COPY) as pool:
            for n in pool.map(lambda p: _copy_psycopg(bd, p, esquema, destino, columnas), partes):
                hechas += 1
                filas += n or 0
                if hechas % 10 == 0 or hechas == len(partes):
                    print(f"{sangria}[..] COPY {hechas}/{len(partes)}")
    return filas


def _volcar(df, bd, esquema, tabla, info, anexar, tmp_dir):
    """Spark escribe CSV en partes -> COPY de cada parte (en paralelo) -> indices."""
    t0 = time.time()
    columnas = df.columns
    destino = _preparar_tabla(bd, esquema, tabla, info, anexar)
    print(f"\n[..] {bd}.{esquema}.{tabla}")
    _csv_y_copy(df, bd, esquema, destino, tmp_dir)
    if anexar:
        nuevas = _anexar_desde_stg(bd, esquema, tabla, info, columnas)
        print(f"    [..] --anexar: {nuevas:,} filas nuevas")
    else:
        print("    [..] creando indices")
        _crear_indices(bd, esquema, tabla, info)
    print(f"[OK] {esquema}.{tabla}: {_count_tabla(bd, esquema, tabla):,} filas "
          f"en {time.time() - t0:.1f}s")


# ---------------------------------------------------------------------------
# Archivos
# ---------------------------------------------------------------------------
def archivos_de(origen: str, patron: str) -> list:
    """Carpeta -> lo que calce con patron; patron o archivo -> lo que calce. Ordenados."""
    if os.path.isdir(origen):
        return sorted(glob.glob(os.path.join(origen, patron)))
    return sorted(glob.glob(origen))


def _leer(spark, rutas, columnas, encoding, con_comillas, limite, sep="|"):
    from pyspark.sql.types import StructType, StructField, StringType
    # Todo como texto: no se pierden ceros a la izquierda (RUC, cedula, clave de acceso)
    esquema = StructType([StructField(c, StringType(), True) for c in columnas])
    lector = (spark.read
              .option("delimiter", sep)
              .option("header", "true")
              .option("encoding", encoding)
              .option("mode", "PERMISSIVE")
              .schema(esquema))
    if con_comillas:
        lector = lector.option("quote", '"').option("escape", '"')
    else:
        lector = lector.option("quote", "\u0000")   # TXT sin comillas: un " suelto no rompe la fila
    if limite:   # igual que carga_repositorio: N filas POR archivo
        df = None
        for r in rutas:
            parte = lector.csv(r.replace("\\", "/")).limit(limite)
            df = parte if df is None else df.unionByName(parte)
        return df
    return lector.csv([r.replace("\\", "/") for r in rutas])


# ---------------------------------------------------------------------------
# Funciones de limpieza (sin casts sobre texto sin validar: Spark 4 ANSI corta la carga)
# ---------------------------------------------------------------------------
def _f():
    from pyspark.sql import functions as F
    return F


def txt(c):
    F = _f()
    v = F.trim(F.col(c))
    return F.when(v.isin(VALORES_NULOS), F.lit(None)).otherwise(v)


def num(c, precision=18, escala=2):
    """'1,7' -> 1.70 ; lo que no sea numero -> NULL."""
    F = _f()
    from pyspark.sql.types import DecimalType
    v = F.regexp_replace(txt(c), ",", ".")
    return F.when(v.rlike(r"^-?\d+(\.\d+)?$"), v).cast(DecimalType(precision, escala))


def entero(c):
    F = _f()
    v = txt(c)
    return F.when(v.rlike(r"^-?\d{1,9}$"), v).cast("int")


def cedula_num(c):
    """Cedula como numeric (como cedulado20192). '0', vacia o no numerica -> NULL."""
    F = _f()
    from pyspark.sql.types import DecimalType
    v = txt(c)
    return F.when(v.rlike(r"^\d{1,20}$") & ~v.rlike(r"^0+$"), v).cast(DecimalType(20, 0))


def fecha_hora(c, formato):
    """Valida con try_to_timestamp y devuelve TEXTO 'yyyy-MM-dd HH:mm:ss'.
    Texto -> fecha -> texto en la misma zona horaria: la hora llega a Postgres sin correrse."""
    F = _f()
    ts = F.expr(f"try_to_timestamp(nullif(trim(`{c}`), ''), '{formato}')")
    return F.date_format(ts, "yyyy-MM-dd HH:mm:ss")


def fecha_partes(anio, mes, dia):
    """'yyyy-MM-dd' desde 3 columnas; NULL si no hay anio valido."""
    F = _f()
    return F.when(txt(anio).rlike(r"^\d{4}$"),
                  F.concat_ws("-", txt(anio), F.lpad(txt(mes), 2, "0"), F.lpad(txt(dia), 2, "0")))


# ---------------------------------------------------------------------------
# 1) visormirlo
# ---------------------------------------------------------------------------
def cargar_visormirlo(spark, origen, limite, anexar, encoding, tmp_dir):
    from pyspark.sql import Window
    F = _f()
    rutas = archivos_de(origen, PATRON_FACTURAS)
    print("=" * 80)
    print("VISOR MIRLO -> devoluciones.visormirlo")
    print("=" * 80)
    if not rutas:
        print(f"[ERROR] no hay {PATRON_FACTURAS} en: {origen}")
        return 1
    for r in rutas:
        print(f"    {os.path.basename(r)}  ({os.path.getsize(r) / 1e9:.2f} GB)")

    crudo = _leer(spark, rutas, COLUMNAS_FACTURAS_TXT, encoding, True, limite)
    # Algunas filas del TXT traen NUMERO_TRAMITE y ZONA_RESUELVE intercambiados
    # (p. ej. "ZONA 4"|"1130120260747810"): las 18 columnas estan, pero en otro orden.
    # Si el tramite no es numerico y la zona si, se intercambian.
    nt, zr = txt("NUMERO_TRAMITE"), txt("ZONA_RESUELVE")
    cruzada = F.coalesce(~nt.rlike(r"^\d+$") & zr.rlike(r"^\d+$"), F.lit(False))
    crudo = crudo.select(
        *[c for c in crudo.columns if c not in ("NUMERO_TRAMITE", "ZONA_RESUELVE")],
        F.when(cruzada, zr).otherwise(nt).alias("NUMERO_TRAMITE"),
        F.when(cruzada, nt).otherwise(zr).alias("ZONA_RESUELVE"),
        cruzada.alias("_cruzada"),
    )
    zona = txt("ZONA_RESUELVE")
    base = crudo.select(
        F.col("_cruzada"),
        txt("NUMERO_TRAMITE").alias("numero_tramite"),
        txt("RUC_PROVEEDOR").alias("ruc_proveedor"),
        entero("ANIO").alias("anio"),
        entero("MES").alias("mes"),
        F.regexp_replace(txt("CLAVE_ACCESO"), r"\s", "").alias("clave_acceso"),
        num("VALOR_IVA_SOLICITADO").alias("valor_iva_solicitado"),
        num("IVA_DEVUELTO").alias("iva_devuelto"),
        txt("TIPO_GASTO").alias("tipo_gasto"),
        txt("IDENTIFICACION_BENEFICIARIO").alias("identificacion_beneficiario"),
        F.regexp_replace(txt("NOMBRE_BENEFICIARIO"), r"\s+", " ").alias("nombre_beneficiario"),
        entero("EDAD_SOLICITANTE").alias("edad_solicitante"),
        txt("CONDICION_SOLICITANTE").alias("condicion_solicitante"),
        txt("TIPO_DISCAPACIDAD").alias("tipo_discapacidad"),
        num("PORCENTAJE_DISCAPACIDAD", 5, 2).alias("porcentaje_discapacidad"),
        txt("TIPO_BENEFICIARIO").alias("tipo_beneficiario"),
        # zona valida: empieza con ZONA o NACIONAL; cualquier otra cosa queda NULL
        F.when(zona.rlike(r"(?i)^(ZONA|NACIONAL)"), zona).alias("zona_resuelve"),
        txt("NUMERO_CONTESTACION").alias("numero_contestacion"),
        fecha_hora("FECHA_NOTIFICACION", "dd/MM/yyyy HH:mm:ss").alias("fecha_notificacion"),
    )

    # Las 3 tablas salen del mismo consolidado: persist evita leer y limpiar los ~7 GB 3 veces.
    base = base.persist()
    valida = F.coalesce(F.col("numero_tramite").rlike(r"^\d+$"), F.lit(False))
    (reparadas, descartadas), = base.agg(
        F.sum(F.col("_cruzada").cast("int")), F.sum((~valida).cast("int"))).collect()
    print(f"    filas con tramite y zona intercambiados (reparadas): {reparadas or 0:,}")
    print(f"    filas sin numero de tramite valido (descartadas):   {descartadas or 0:,}")
    base = base.filter(valida)

    facturas = base.select(
        "numero_tramite", "ruc_proveedor", "clave_acceso", "tipo_gasto").dropDuplicates()

    # Valores del tramite, UNA vez por tramite (antes iban en cada factura y se repetian):
    #   valor_iva_solicitado = suma de sus facturas, cada clave_acceso una sola vez
    #                          (cada factura trae su propio IVA: 1,63 / 0,15 / 1,49 ...)
    #   iva_devuelto         = el devuelto del tramite; el archivo lo repite en cada factura,
    #                          se toma una vez (max)
    #   anio, mes            = periodo de las facturas (si hay varios, el mas reciente)
    por_factura = base.select("numero_tramite", "clave_acceso", "anio", "mes",
                              "valor_iva_solicitado", "iva_devuelto"
                              ).dropDuplicates(["numero_tramite", "clave_acceso"])
    # periodo aaaamm solo si anio y mes son validos (con ANSI, un anio basura desbordaria)
    periodo = F.when(F.col("anio").between(1900, 2100) & F.col("mes").between(1, 12),
                     F.col("anio") * 100 + F.col("mes"))
    valores = (por_factura.groupBy("numero_tramite").agg(
        F.max(periodo).alias("periodo"),
        F.countDistinct(periodo).alias("n_periodos"),
        F.sum("valor_iva_solicitado").cast("decimal(18,2)").alias("valor_iva_solicitado"),
        F.max("iva_devuelto").alias("iva_devuelto"),
        F.min("iva_devuelto").alias("devuelto_min"))
        .withColumn("anio", F.expr("cast(periodo div 100 AS smallint)"))
        .withColumn("mes", F.expr("cast(periodo % 100 AS smallint)")))

    beneficiarios = base.select(
        "identificacion_beneficiario", "nombre_beneficiario",
        "edad_solicitante", "condicion_solicitante", "tipo_discapacidad",
        "porcentaje_discapacidad", "tipo_beneficiario", "tipo_gasto").dropDuplicates()

    # 1 fila por tramite: row_number() sobre una ventana = "quitar duplicados quedandome con la mejor"
    w = Window.partitionBy("numero_tramite").orderBy(F.col("fecha_notificacion").desc_nulls_last())
    tramites = (base.select("numero_tramite", "identificacion_beneficiario", "zona_resuelve",
                            "numero_contestacion", "fecha_notificacion")
                .withColumn("rn", F.row_number().over(w)).filter("rn = 1").drop("rn"))
    (varios_periodos, devuelto_varia), = valores.agg(
        F.sum((F.col("n_periodos") > 1).cast("int")),
        F.sum((F.col("devuelto_min") != F.col("iva_devuelto")).cast("int"))).collect()
    print(f"    tramites con facturas de varios periodos (queda el mas reciente): {varios_periodos or 0:,}")
    print(f"    tramites con iva_devuelto distinto entre facturas (queda el max): {devuelto_varia or 0:,}")
    tramites = tramites.join(
        valores.select("numero_tramite", "anio", "mes", "valor_iva_solicitado", "iva_devuelto"),
        "numero_tramite", "left")

    for tabla, df in (("facturas_solicitadas", facturas),
                      ("beneficiario_solicita", beneficiarios),
                      ("tramite_solicitado", tramites)):
        _volcar(df, BD_DEVOLUCIONES, ESQUEMA_MIRLO, tabla, TABLAS_MIRLO[tabla], anexar, tmp_dir)
    base.unpersist()

    (tram, sin_fecha, benef, total_iva), = _consulta(BD_DEVOLUCIONES, f"""
        SELECT count(*), count(*) FILTER (WHERE fecha_notificacion IS NULL),
               count(DISTINCT identificacion_beneficiario),
               sum(valor_iva_solicitado)
        FROM {ESQUEMA_MIRLO}.tramite_solicitado""")
    huerfanas = _consulta(BD_DEVOLUCIONES, f"""
        SELECT count(*) FROM {ESQUEMA_MIRLO}.facturas_solicitadas f
        WHERE NOT EXISTS (SELECT 1 FROM {ESQUEMA_MIRLO}.tramite_solicitado t
                          WHERE t.numero_tramite = f.numero_tramite)""")[0][0]
    print("\n" + "=" * 80)
    print(f"[EXITO] tramites: {tram:,}  beneficiarios distintos: {benef:,}")
    print(f"        tramites sin fecha de notificacion valida: {sin_fecha:,}")
    print(f"        facturas sin tramite (deberia ser 0): {huerfanas:,}")
    print(f"        IVA solicitado total: {total_iva:,}")
    for anio, mes, n, iva, dev in _consulta(BD_DEVOLUCIONES, f"""
            SELECT anio, mes, count(*), sum(valor_iva_solicitado), sum(iva_devuelto)
            FROM {ESQUEMA_MIRLO}.tramite_solicitado GROUP BY 1, 2 ORDER BY 1, 2"""):
        periodo = f"{anio}-{mes:02d}" if anio is not None and mes is not None else "sin periodo"
        print(f"        {periodo:11}  tramites {n:>10,}   solicitado {iva or 0:>16,.2f}"
              f"   devuelto {dev or 0:>16,.2f}")
    print("=" * 80)
    return 0


# ---------------------------------------------------------------------------
# 2) cedulados2026 + generos
# ---------------------------------------------------------------------------
def cargar_cedulados(spark, origen, limite, anexar, encoding, tmp_dir):
    F = _f()
    rutas = archivos_de(origen, ARCHIVO_CEDULADOS)
    print("=" * 80)
    print("CEDULADOS -> registrocivil.public.cedulados2026 + generos")
    print("=" * 80)
    if not rutas:
        print(f"[ERROR] no esta {ARCHIVO_CEDULADOS} en: {origen}")
        return 1
    for r in rutas:
        print(f"    {os.path.basename(r)}  ({os.path.getsize(r) / 1e9:.2f} GB)")

    crudo = _leer(spark, rutas, COLUMNAS_CEDULADOS_TXT, encoding, False, limite)
    genero = txt("GENERO")
    ced = crudo.select(
        # ----- columnas de cedulado20192, en su orden -----
        cedula_num("NUMERO_CEDULA").alias("cedula"),
        txt("NOMBRES_APELLIDOS").alias("nombre"),
        txt("CODIGO_LUGAR_NACIMIENTO").alias("lugarnacimiento"),   # el archivo trae el codigo
        txt("FECHA_NACIMIENTO").alias("fechanacimiento"),
        txt("NACIONALIDAD").alias("nacionalidad"),
        fecha_partes("ANIO_MATRIMONIO", "MES_MATRIMONIO", "DIA_MATRIMONIO").alias("fechamatrimonio"),
        genero.alias("sexo"),   # 1 / 2 tal cual: cada aplicacion lo traduce a su gusto
        txt("DESCRIPCION_ESTADO_CIVIL").alias("estadocivil"),
        txt("NOMBRES_APELLIDOS_CONYUGUE").alias("conyuge"),
        cedula_num("NUMERO_CEDULA_CONYUGE").alias("cedulaconyuge"),
        txt("NOMBRES_PADRE").alias("nombrepadre"),
        cedula_num("NUMERO_CEDULA_PADRE").alias("cedulapadre"),
        txt("NOMBRES_MADRE").alias("nombremadre"),
        cedula_num("NUMERO_CEDULA_MADRE").alias("cedulamadre"),
        txt("CODIGO_CIUDADANIA").alias("condicionciudadano"),
        F.lit(None).cast("string").alias("domicilio"),          # no viene en el archivo
        F.lit(None).cast("string").alias("callesdomicilio"),    # no viene en el archivo
        F.coalesce(txt("FECHA_DEFUNCION"),
                   fecha_partes("ANIO_FALLECIMIENTO", "MES_FALLECIMIENTO", "DIA_FALLECIMIENTO"),
                   F.lit("")).alias("fechadefuncion"),          # '' como el default de la tabla vieja
        F.lit(None).cast("string").alias("parajaultima"),       # no viene en el archivo
        F.date_format(F.current_timestamp(), "yyyy-MM-dd HH:mm:ss").alias("fecha_nm_alta"),
        # ----- campos nuevos -----
        txt("NUMERO_CEDULA").alias("numero_cedula"),
        txt("ESTADO_CIVIL").alias("codigo_estado_civil"),
        txt("NUMERO_CEDULA_ORIGINAL").alias("numero_cedula_original"),
        txt("DIGITO_VERIFICADOR").alias("digito_verificador"),
        F.to_date(F.expr("try_to_timestamp(nullif(trim(FECHA_NACIMIENTO), ''), 'yyyy-MM-dd')"))
         .alias("fecha_nacimiento_d"),
        txt("CODIGO_LUGAR_NACIMTO_ORIGINAL").alias("codigo_lugar_nacimto_original"),
        txt("CODIGO_INSTRUCCION").alias("codigo_instruccion"),
        txt("CODIGO_PROFESION").alias("codigo_profesion"),
        txt("CODIGO_NACIONALIDAD_PADRE").alias("codigo_nacionalidad_padre"),
        txt("CODIGO_NACIONALIDAD_MADRE").alias("codigo_nacionalidad_madre"),
        txt("GENERO_LEY").alias("genero_ley"),
        txt("FECHA_INSC_GENERO").alias("fecha_insc_genero"),
        txt("COD_PARR_INSC_GENERO").alias("cod_parr_insc_genero"),
        txt("FECHA_INSC_DEFUNCION").alias("fecha_insc_defuncion"),
    ).filter(F.col("numero_cedula").isNotNull()).dropDuplicates(["numero_cedula"])

    _volcar(ced, BD_REGISTRO_CIVIL, ESQUEMA_RC, "cedulados2026", TABLAS_RC["cedulados2026"],
            anexar, tmp_dir)

    # generos se arma dentro de Postgres desde la tabla ya cargada: no se vuelven a leer los 5 GB
    print("\n[..] generos")
    _ejecutar_sql(BD_REGISTRO_CIVIL, f"DROP TABLE IF EXISTS {ESQUEMA_RC}.generos")
    _ejecutar_sql(BD_REGISTRO_CIVIL, f"""
        CREATE TABLE {ESQUEMA_RC}.generos AS
        SELECT DISTINCT ON (numero_cedula) numero_cedula AS cedula, sexo AS genero
        FROM {ESQUEMA_RC}.cedulados2026
        WHERE numero_cedula IS NOT NULL
        ORDER BY numero_cedula, fecha_nm_alta DESC""")
    _ejecutar_sql(BD_REGISTRO_CIVIL, f"ALTER TABLE {ESQUEMA_RC}.generos ADD PRIMARY KEY (cedula)")
    _ejecutar_sql(BD_REGISTRO_CIVIL, f"ANALYZE {ESQUEMA_RC}.generos")

    print("\n" + "=" * 80)
    print(f"[EXITO] cedulados2026: {_count_tabla(BD_REGISTRO_CIVIL, ESQUEMA_RC, 'cedulados2026'):,}")
    for g, n in _consulta(BD_REGISTRO_CIVIL, f"""
            SELECT coalesce(genero, '(vacio)'), count(*) FROM {ESQUEMA_RC}.generos
            GROUP BY 1 ORDER BY 2 DESC"""):
        print(f"        generos {g:10} {n:>14,}")
    enie = _consulta(BD_REGISTRO_CIVIL, f"""
        SELECT nombre FROM {ESQUEMA_RC}.cedulados2026 WHERE nombre LIKE '%Ñ%' LIMIT 3""")
    print(f"        prueba de Ñ (deben verse bien): {[n for n, in enie]}")
    print("=" * 80)
    return 0


# ---------------------------------------------------------------------------
# 3) productos: cel_detalle_factura + resumen_productos
# ---------------------------------------------------------------------------
def copiar_generos():
    """registrocivil.public.generos -> devoluciones.visormirlo.generos (Visor Discapacidad).

    Las dos bases estan en el mismo PostgreSQL: dos conexiones normales, sin fdw ni
    servidor enlazado. Solo se copian las cedulas de los beneficiarios del visor (~119 mil).
    TRUNCATE + COPY: re-ejecutable y sin duplicados; las vistas mirlo.vd_* siguen en pie.
    """
    t0 = time.time()
    print("\n" + "=" * 80)
    print(f"GENEROS -> {BD_DEVOLUCIONES}.{ESQUEMA_MIRLO}.generos (desde {BD_REGISTRO_CIVIL})")
    print("=" * 80)
    _ejecutar_sql(BD_DEVOLUCIONES, f"""
        CREATE TABLE IF NOT EXISTS {ESQUEMA_MIRLO}.generos (
            cedula varchar(20) PRIMARY KEY, genero varchar(16))""")
    cedulas = [c for (c,) in _consulta(BD_DEVOLUCIONES, f"""
        SELECT DISTINCT lpad(identificacion_beneficiario, 10, '0')
        FROM {ESQUEMA_MIRLO}.tramite_solicitado
        WHERE identificacion_beneficiario IS NOT NULL""")]
    with _conectar(BD_REGISTRO_CIVIL) as rc:
        filas = rc.execute(
            f"SELECT cedula, genero FROM {ESQUEMA_RC}.generos WHERE cedula = ANY(%s)",
            (cedulas,)).fetchall()
    with _conectar(BD_DEVOLUCIONES) as dv:   # al salir del with: COMMIT
        dv.execute(f"TRUNCATE {ESQUEMA_MIRLO}.generos")
        with dv.cursor() as cur, cur.copy(
                f"COPY {ESQUEMA_MIRLO}.generos (cedula, genero) FROM STDIN") as cp:
            for fila in filas:
                cp.write_row(fila)
        # el visor refresca solo en el proximo mantenimiento del procesador
        dv.execute("""
            DO $$ BEGIN
              IF to_regclass('mirlo.vd_estado') IS NOT NULL THEN
                UPDATE mirlo.vd_estado SET fuente_n = NULL;
              END IF;
            END $$""")
    _ejecutar_sql(BD_DEVOLUCIONES, f"ANALYZE {ESQUEMA_MIRLO}.generos")
    print(f"[OK] {ESQUEMA_MIRLO}.generos: {len(filas):,} de {len(cedulas):,} beneficiarios "
          f"con genero en {time.time() - t0:.1f}s")
    for g, n in _consulta(BD_DEVOLUCIONES, f"""
            SELECT coalesce(genero, '(vacio)'), count(*) FROM {ESQUEMA_MIRLO}.generos
            GROUP BY 1 ORDER BY 2 DESC"""):
        print(f"        genero {g:<10} {n:>12,}")
    return 0


def _exportar_claves(ruta):
    """Claves de acceso del visor -> CSV de una columna (COPY TO, sin pasar por Spark JDBC)."""
    sql = (f"COPY (SELECT DISTINCT clave_acceso FROM {ESQUEMA_MIRLO}.facturas_solicitadas "
           f"WHERE clave_acceso IS NOT NULL) TO STDOUT WITH (FORMAT CSV, HEADER true)")
    with _conectar(BD_DEVOLUCIONES) as conn:
        with conn.cursor() as cur, open(ruta, "wb") as f:
            with cur.copy(sql) as cp:
                for bloque in cp:
                    f.write(bloque)


def _tarifa(base, valor):
    """Tarifa vigente mas cercana a valor/base*100 (+-0.6 puntos), igual que carga_repositorio."""
    F = _f()
    from pyspark.sql.types import DecimalType
    pct = F.when(base > 0, valor / base * 100)
    cercana = F.lit(None).cast(DecimalType(5, 2))
    mejor = F.lit(1e9)
    for t in TARIFAS:
        d = F.abs(pct - F.lit(t))
        cercana = F.when(d < mejor, F.lit(t)).otherwise(cercana)
        mejor = F.least(mejor, F.coalesce(d, F.lit(1e9)))
    return (F.when(pct.isNotNull() & (mejor <= 0.6), cercana)
            .when(base == 0, F.lit(0)).cast(DecimalType(5, 2)))


def _detalle_limpio(spark, rutas, encoding, limite, nombre):
    F = _f()
    crudo = _leer(spark, rutas, COLUMNAS_PRODUCTOS_TXT, encoding, False, limite, sep="\t")
    detalle = crudo.select(
        F.regexp_replace(txt("CLAVE_ACCESO"), r"\s", "").alias("clave_acceso"),
        txt("CODIGO_PRINCIPAL").alias("codigo_principal"),
        txt("CODIGO_AUXILIAR").alias("codigo_auxiliar"),
        F.regexp_replace(txt("DESCRIPCION"), r"\s+", " ").alias("descripcion"),
        num("CANTIDAD", 18, 6).alias("cantidad"),
        num("PRECIO_UNITARIO", 18, 6).alias("precio_unitario"),
        num("DESCUENTO").alias("descuento"),
        num("PRECIO_TOTAL_SIN_IMPUESTO").alias("precio_total_sin_impuesto"),
        num("IVA_BASE_IMPONIBLE").alias("iva_base_imponible"),
        num("IVA_VALOR_IMPUESTO").alias("iva_valor_impuesto"),
        num("IVA_BASE_MAS_IMPUESTO").alias("iva_base_mas_impuesto"),
    ).filter(F.col("clave_acceso").isNotNull())
    # La tarifa se calcula en un paso aparte, sobre las columnas YA limpias: si se arma con
    # num(...) adentro, la expresion se repite 7 veces y el codigo que genera Spark pasa de 64 KB
    # (Spark lo avisa con "Code grows beyond 64 KB" y cae a un modo mas lento).
    return (detalle
            .withColumn("iva_tarifa", _tarifa(F.col("iva_base_imponible"), F.col("iva_valor_impuesto")))
            .withColumn("archivo", F.lit(nombre)))


def cargar_productos(spark, origen, limite, anexar, encoding, tmp_dir, sin_filtro=False):
    F = _f()
    rutas = archivos_de(origen, PATRON_PRODUCTOS)
    print("=" * 80)
    print("PRODUCTOS -> devoluciones.visormirlo.cel_detalle_factura + resumen_productos")
    print("=" * 80)
    if not rutas:
        print(f"[ERROR] no hay {PATRON_PRODUCTOS} en: {origen}")
        return 1
    print(f"    {len(rutas)} partes ({sum(os.path.getsize(r) for r in rutas) / 1e9:.2f} GB)")

    det = f"{ESQUEMA_MIRLO}.cel_detalle_factura"
    control = f"{ESQUEMA_MIRLO}.cel_detalle_factura_partes"
    info_det = TABLAS_PRODUCTOS["cel_detalle_factura"]

    # Una parte a la vez (2.4 GB): si Spark se cae, se pierde solo la parte en curso.
    # La tabla de control dice que partes ya entraron completas; con --anexar se saltan.
    if anexar:
        _ejecutar_sql(BD_DEVOLUCIONES, f"CREATE TABLE IF NOT EXISTS {det} ({info_det['ddl']})")
        _ejecutar_sql(BD_DEVOLUCIONES, f"ALTER TABLE {det} ADD COLUMN IF NOT EXISTS archivo VARCHAR(64)")
    else:
        _preparar_tabla(BD_DEVOLUCIONES, ESQUEMA_MIRLO, "cel_detalle_factura", info_det, False)
        _ejecutar_sql(BD_DEVOLUCIONES, f"DROP TABLE IF EXISTS {control}")
    _ejecutar_sql(BD_DEVOLUCIONES, f"""
        CREATE TABLE IF NOT EXISTS {control} (
            archivo VARCHAR(64) PRIMARY KEY, filas BIGINT, segundos NUMERIC(10,1),
            cargado_en TIMESTAMP DEFAULT now())""")
    hechas = {a for (a,) in _consulta(BD_DEVOLUCIONES, f"SELECT archivo FROM {control}")}
    pendientes = [r for r in rutas if os.path.basename(r) not in hechas]
    if hechas:
        print(f"    ya cargadas (se saltan): {len(rutas) - len(pendientes)}; pendientes: {len(pendientes)}")

    # Spark: particiones moderadas y sin broadcast (26 M claves no caben en un broadcast).
    spark.conf.set("spark.sql.shuffle.partitions", "64")
    spark.conf.set("spark.sql.autoBroadcastJoinThreshold", "-1")

    with _temporal(tmp_dir) as tmp_claves:
        claves = None
        if not sin_filtro and pendientes:
            # Claves del visor: COPY -> CSV -> Parquet UNA vez. Cada parte se cruza contra el
            # Parquet (columnar y comprimido), no contra Postgres ni contra el CSV.
            ruta_csv = os.path.join(tmp_claves, "claves.csv")
            ruta_pq = os.path.join(tmp_claves, "claves.parquet").replace("\\", "/")
            _exportar_claves(ruta_csv)
            (spark.read.option("header", "true").csv(ruta_csv.replace("\\", "/"))
             .select("clave_acceso").distinct().write.mode("overwrite").parquet(ruta_pq))
            claves = spark.read.parquet(ruta_pq)
            print(f"    claves del visor listas en Parquet")

        for i, ruta in enumerate(pendientes, 1):
            nombre = os.path.basename(ruta)
            t0 = time.time()
            print(f"\n[{i}/{len(pendientes)}] {nombre} ({os.path.getsize(ruta) / 1e9:.2f} GB)")
            if anexar:
                # si una corrida anterior se cayo a mitad de esta parte, quedan filas sueltas
                _ejecutar_sql(BD_DEVOLUCIONES, f"DELETE FROM {det} WHERE archivo = '{nombre}'")
            detalle = _detalle_limpio(spark, [ruta], encoding, limite, nombre)
            if claves is not None:
                # left_semi = WHERE EXISTS: solo las lineas de facturas del visor
                detalle = detalle.join(claves, "clave_acceso", "left_semi")
            filas = _csv_y_copy(detalle, BD_DEVOLUCIONES, ESQUEMA_MIRLO, "cel_detalle_factura",
                                tmp_dir, sangria="    ")
            seg = time.time() - t0
            _ejecutar_sql(BD_DEVOLUCIONES, f"""
                INSERT INTO {control} (archivo, filas, segundos) VALUES ('{nombre}', {filas}, {seg:.1f})
                ON CONFLICT (archivo) DO UPDATE SET filas = EXCLUDED.filas,
                    segundos = EXCLUDED.segundos, cargado_en = now()""")
            print(f"[OK] {nombre}: {filas:,} lineas en {seg:.1f}s")

    print("\n[..] indices de cel_detalle_factura")
    _crear_indices(BD_DEVOLUCIONES, ESQUEMA_MIRLO, "cel_detalle_factura", info_det)
    print(f"[OK] {det}: {_count_tabla(BD_DEVOLUCIONES, ESQUEMA_MIRLO, 'cel_detalle_factura'):,} filas")

    # resumen_productos se arma en Postgres desde el detalle ya cargado (como generos):
    # siempre completo, porque depende de todo el detalle.
    print(f"\n[..] {ESQUEMA_MIRLO}.resumen_productos")
    t0 = time.time()
    info = TABLAS_PRODUCTOS["resumen_productos"]
    _preparar_tabla(BD_DEVOLUCIONES, ESQUEMA_MIRLO, "resumen_productos", info, False)
    _ejecutar_sql(BD_DEVOLUCIONES, f"""
        INSERT INTO {ESQUEMA_MIRLO}.resumen_productos
        SELECT clave_acceso,
               left(upper(regexp_replace(trim(descripcion), '\\s+', ' ', 'g')), 300),
               sum(cantidad), sum(iva_base_imponible), sum(iva_valor_impuesto), count(*)
        FROM {ESQUEMA_MIRLO}.cel_detalle_factura
        GROUP BY 1, 2""")
    _crear_indices(BD_DEVOLUCIONES, ESQUEMA_MIRLO, "resumen_productos", info)
    print(f"[OK] {ESQUEMA_MIRLO}.resumen_productos: "
          f"{_count_tabla(BD_DEVOLUCIONES, ESQUEMA_MIRLO, 'resumen_productos'):,} filas "
          f"en {time.time() - t0:.1f}s")

    (lineas, con_detalle, sin_iva, iva), = _consulta(BD_DEVOLUCIONES, f"""
        SELECT count(*), count(DISTINCT clave_acceso),
               count(*) FILTER (WHERE iva_tarifa IS NULL), sum(iva_valor_impuesto)
        FROM {ESQUEMA_MIRLO}.cel_detalle_factura""")
    total_fact = _consulta(BD_DEVOLUCIONES, f"""
        SELECT count(DISTINCT clave_acceso) FROM {ESQUEMA_MIRLO}.facturas_solicitadas""")[0][0]
    print("\n" + "=" * 80)
    print(f"[EXITO] lineas de detalle: {lineas:,}   IVA en el detalle: {iva or 0:,.2f}")
    print(f"        facturas del visor con detalle: {con_detalle:,} de {total_fact:,} "
          f"({100 * con_detalle / max(total_fact, 1):.1f}%)")
    print(f"        lineas sin tarifa reconocible: {sin_iva:,}")
    print("        top 10 productos por IVA:")
    for prod, iva_p, n in _consulta(BD_DEVOLUCIONES, f"""
            SELECT descripcion, sum(iva_valor_impuesto), sum(n_lineas)
            FROM {ESQUEMA_MIRLO}.resumen_productos GROUP BY 1 ORDER BY 2 DESC NULLS LAST LIMIT 10"""):
        print(f"          {(prod or '')[:50]:50} {iva_p or 0:>14,.2f}  {n:>12,} lineas")
    print("=" * 80)
    return 0


# ---------------------------------------------------------------------------
def cargar(que, origen, limite=None, anexar=False, encoding="UTF-8", local=False, tmp_dir=None,
           origen_productos=ORIGEN_PRODUCTOS, sin_filtro=False):
    import conexion
    if que == "generos":   # sin Spark: solo dos conexiones a PostgreSQL
        print(f"PostgreSQL: {conexion.resolver_host()}")
        return copiar_generos()
    if tmp_dir is None and os.name == "nt" and os.path.isdir(TMP_DEFECTO[:3]):
        os.makedirs(TMP_DEFECTO, exist_ok=True)   # en D:, no en el TEMP de C:
        tmp_dir = TMP_DEFECTO
    print(f"Temporales: {tmp_dir or tempfile.gettempdir()}")
    if que != "productos":
        print(f"Origen:     {origen}")
    if que in ("todo", "productos"):
        print(f"Productos:  {origen_productos}{'  (todas las lineas)' if sin_filtro else ''}")
    print(f"Spark:      {'local[*]' if local else SPARK_REMOTE}")
    print(f"PostgreSQL: {conexion.resolver_host()}")
    print(f"Modo:       {'ANEXAR (solo filas nuevas)' if anexar else 'COMPLETO (borra y crea)'}\n")

    from pyspark.sql import SparkSession
    t_global = time.time()
    b = SparkSession.builder.appName("CargaVisorMirlo")
    spark = (b.master("local[*]") if local else b.remote(SPARK_REMOTE)).getOrCreate()
    print("[OK] Sesion Spark establecida.")
    rc = 0
    try:
        if que in ("todo", "visormirlo"):
            rc |= cargar_visormirlo(spark, origen, limite, anexar, encoding, tmp_dir)
        if que in ("todo", "cedulados"):
            rc |= cargar_cedulados(spark, origen, limite, anexar, encoding, tmp_dir)
        if que in ("todo", "visormirlo", "cedulados"):
            rc |= copiar_generos()   # beneficiarios o generos cambiaron
        if que in ("todo", "productos"):
            rc |= cargar_productos(spark, origen_productos, limite, anexar, encoding, tmp_dir,
                                   sin_filtro)
    finally:
        spark.stop()
    if VISTAS_BORRADAS:
        print("\n" + "!" * 80)
        print("[AVISO] Se borraron vistas por el cambio de estructura de las tablas:")
        print(f"        {', '.join(sorted(set(VISTAS_BORRADAS)))} (y las que dependian de ellas)")
        print("        Para recrearlas y llenarlas ejecute:")
        print("        psql -d devoluciones -h localhost -U postgres -f instalar_visor.sql")
        print("!" * 80)
    print(f"\nTotal: {time.time() - t_global:.1f}s")
    return rc


# Ancho maximo de cada columna de texto en Postgres (columna del TXT -> varchar(n)).
# --check mide el texto mas largo de cada columna y avisa ANTES de cargar si alguno no cabe,
# en vez de enterarse con un error de COPY a los 10 minutos.
ANCHOS_FACTURAS = {
    "RUC_PROVEEDOR": 13, "CLAVE_ACCESO": 64, "IDENTIFICACION_BENEFICIARIO": 13,
    "NOMBRE_BENEFICIARIO": 512, "CONDICION_SOLICITANTE": 128, "TIPO_DISCAPACIDAD": 64,
    "TIPO_BENEFICIARIO": 128, "TIPO_GASTO": 64, "NUMERO_TRAMITE": 32, "ZONA_RESUELVE": 32,
    "NUMERO_CONTESTACION": 64,
}
ANCHOS_CEDULADOS = {
    # columnas compatibles con cedulado20192 (anchos fijos por la tabla vieja)
    "NOMBRES_APELLIDOS": 1024, "CODIGO_LUGAR_NACIMIENTO": 512, "FECHA_NACIMIENTO": 32,
    "NACIONALIDAD": 128, "GENERO": 16, "DESCRIPCION_ESTADO_CIVIL": 32,
    "NOMBRES_APELLIDOS_CONYUGUE": 1024, "NOMBRES_PADRE": 1025, "NOMBRES_MADRE": 1026,
    "CODIGO_CIUDADANIA": 129, "FECHA_DEFUNCION": 32,
    # campos nuevos
    "NUMERO_CEDULA": 20, "ESTADO_CIVIL": 64, "NUMERO_CEDULA_ORIGINAL": 20,
    "DIGITO_VERIFICADOR": 64, "CODIGO_LUGAR_NACIMTO_ORIGINAL": 128, "CODIGO_INSTRUCCION": 128,
    "CODIGO_PROFESION": 128, "CODIGO_NACIONALIDAD_PADRE": 128, "CODIGO_NACIONALIDAD_MADRE": 128,
    "GENERO_LEY": 128, "FECHA_INSC_GENERO": 128, "COD_PARR_INSC_GENERO": 128,
    "FECHA_INSC_DEFUNCION": 128,
}
ANCHOS_PRODUCTOS = {"CLAVE_ACCESO": 64, "CODIGO_PRINCIPAL": 512, "CODIGO_AUXILIAR": 512}


def _check_archivos(rutas, columnas, encoding, con_comillas, muestra, anchos, sep="|"):
    """Devuelve (filas, columnas que no caben)."""
    total = 0
    largo = {c: (0, "") for c in anchos}   # columna -> (largo maximo, ejemplo)
    pos = {c: columnas.index(c) for c in anchos}
    for ruta in rutas:
        with open(ruta, encoding=encoding, errors="replace") as f:
            def partir(linea):
                p = linea.rstrip("\r\n").split(sep)
                return [x.strip().strip('"') for x in p] if con_comillas else p
            cab = partir(f.readline().lstrip("\ufeff"))
            filas, malas, ejemplos = 0, 0, []
            for linea in f:
                p = partir(linea)
                filas += 1
                if len(p) != len(columnas):
                    malas += 1
                    continue
                if len(ejemplos) < muestra:
                    ejemplos.append(p)
                for c, i in pos.items():
                    n = len(p[i].strip())
                    if n > largo[c][0]:
                        largo[c] = (n, p[i].strip())
        total += filas
        print(f"[OK] {os.path.basename(ruta)}: {filas:,} filas, {len(cab)} columnas"
              f"{'' if cab == columnas else '  [!] titulos distintos: ' + str(cab)}"
              f"{f'  [!] {malas:,} filas con otro numero de columnas' if malas else ''}")
        for p in ejemplos:
            print("     " + " | ".join(x[:22] for x in p[:9]))
    no_caben = []
    print("     ancho maximo encontrado / ancho en Postgres:")
    for c, (n, ej) in largo.items():
        marca = "  [!] NO CABE" if n > anchos[c] else ""
        if marca:
            no_caben.append(c)
        print(f"       {c:32} {n:>5} / {anchos[c]:<5}{marca}  {ej[:40]!r}" if marca or n
              else f"       {c:32} {'vacia':>5}")
    return total, no_caben


def check(que, origen, encoding="UTF-8", muestra=3, origen_productos=ORIGEN_PRODUCTOS):
    """Sin Spark ni base: archivos, filas, columnas y unas filas de muestra."""
    hay, problemas = False, []
    if que in ("todo", "visormirlo"):
        rutas = archivos_de(origen, PATRON_FACTURAS)
        hay |= bool(rutas)
        t, malas = _check_archivos(rutas, COLUMNAS_FACTURAS_TXT, encoding, True, muestra,
                                   ANCHOS_FACTURAS)
        problemas += malas
        print(f"TOTAL facturas: {t:,} filas en {len(rutas)} archivos\n")
    if que in ("todo", "cedulados"):
        rutas = archivos_de(origen, ARCHIVO_CEDULADOS)
        hay |= bool(rutas)
        t, malas = _check_archivos(rutas, COLUMNAS_CEDULADOS_TXT, encoding, False, muestra,
                                   ANCHOS_CEDULADOS)
        problemas += malas
        print(f"TOTAL cedulados: {t:,} filas\n")
    if que in ("todo", "productos"):
        rutas = archivos_de(origen_productos, PATRON_PRODUCTOS)
        hay |= bool(rutas)
        t, malas = _check_archivos(rutas, COLUMNAS_PRODUCTOS_TXT, encoding, False, muestra,
                                   ANCHOS_PRODUCTOS, sep="\t")
        problemas += malas
        print(f"TOTAL productos: {t:,} lineas en {len(rutas)} partes")
    if not hay:
        print(f"[X] no hay archivos en: {origen}")
        return 1
    if problemas:
        print(f"\n[X] no caben en Postgres: {problemas}. Ampliar el varchar antes de cargar.")
        return 1
    print("\n[OK] todo cabe: se puede cargar")
    return 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description="Carga unificada visor Mirlo + cedulados2026 + productos")
    ap.add_argument("--que", choices=["todo", "visormirlo", "cedulados", "productos", "generos"], default="todo")
    ap.add_argument("--origen", default=ORIGEN_DEFECTO, help="carpeta con los .txt")
    ap.add_argument("--origen-productos", default=ORIGEN_PRODUCTOS,
                    help="carpeta con las parte_*.txt del detalle de factura")
    ap.add_argument("--sin-filtro", action="store_true",
                    help="productos: cargar todas las lineas, no solo las facturas del visor")
    ap.add_argument("--limite", type=int, default=None, help="N filas por archivo (prueba)")
    ap.add_argument("--anexar", action="store_true",
                    help="no borra las tablas: carga a una tabla _stg y pasa solo las filas nuevas")
    ap.add_argument("--encoding", default="UTF-8",
                    help="UTF-8 (defecto) o ISO-8859-1 si salen caracteres raros")
    ap.add_argument("--local", action="store_true", help="Spark local[*] en vez de Spark Connect")
    ap.add_argument("--tmp", default=None, help="carpeta para los CSV intermedios (p. ej. D:\\spark430\\tmp); "
                    "por defecto el TEMP del usuario, en C:")
    ap.add_argument("--hilos", type=int, default=HILOS_COPY, help="COPY simultaneos (defecto 4)")
    ap.add_argument("--check", action="store_true", help="solo valida los archivos (sin Spark ni base)")
    a = ap.parse_args()
    HILOS_COPY = a.hilos
    if a.check:
        sys.exit(check(a.que, a.origen, a.encoding, origen_productos=a.origen_productos))
    sys.exit(cargar(a.que, a.origen, a.limite, a.anexar, a.encoding, a.local, a.tmp,
                    a.origen_productos, a.sin_filtro))
