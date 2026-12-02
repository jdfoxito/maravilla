import polars as pl

ruta_archivos = r"D:\joins\totales_facturas_dis_*.txt"

lazy_df = pl.scan_csv(
    ruta_archivos,
    separator="|",
    quote_char='"',
    schema_overrides={
        "RUC_PROVEEDOR": pl.Utf8,
        "CLAVE_ACCESO": pl.Utf8,
        "IDENTIFICACION_BENEFICIARIO": pl.Utf8,
        "VALOR_IVA_SOLICITADO": pl.Utf8,
    },
    encoding="utf8-lossy",
)

resumen_lazy = (
    lazy_df
    .with_columns(
        pl.col("VALOR_IVA_SOLICITADO")
        .str.replace(",", ".")
        .cast(pl.Float64, strict=False)
        .fill_null(0.0)
    )
    .group_by("RUC_PROVEEDOR")
    .agg(
        [
            pl.col("CLAVE_ACCESO").n_unique().alias("TOTAL_CLAVES_DISTINTAS"),
            pl.col("VALOR_IVA_SOLICITADO").sum().round(2).alias("SUMA_IVA_SOLICITADO"),
            pl.col("IDENTIFICACION_BENEFICIARIO")
            .n_unique()
            .alias("TOTAL_BENEFICIARIOS_DISTINTOS"),
        ]
    )
    .sort("SUMA_IVA_SOLICITADO", descending=True)
)

# Parámetro actualizado para Polars 2.0+
df_resultado = resumen_lazy.collect(engine="streaming")

print(df_resultado.head(10))

df_resultado.write_csv(r"D:\joins\resumen_proveedores.csv", separator="|")
print("¡Proceso terminado! Archivo guardado en D:\\joins\\resumen_proveedores.csv")


# --- 5. EXTRACCIÓN DE CLAVES DE ACCESO ÚNICAS (SIN REPETIDAS) ---
print("Extrayendo claves de acceso únicas...")

df_claves = (
    lazy_df
    .select(pl.col("CLAVE_ACCESO").str.strip_chars()) # Quita espacios accidentales
    .drop_nulls()                                    # Quita vacíos
    .unique()                                        # Garantiza 0 repetidas
    .collect(engine="streaming")
)

# Archivo 1: Una clave única por línea, una sola columna (sin encabezado)
ruta_claves_csv = r"D:\joins\claves_de_Acceso.csv"
df_claves.write_csv(ruta_claves_csv, include_header=False)
print(f"Archivo 1 generado: {ruta_claves_csv}")

# Archivo 2: Claves únicas entre comillas dobles y separadas por coma
ruta_claves_oracle = r"D:\joins\claves_para_oracle.txt"
claves_unicas = df_claves["CLAVE_ACCESO"].to_list()

with open(ruta_claves_oracle, "w", encoding="utf-8") as f:
    contenido = ",\n".join(f'"{clave}"' for clave in claves_unicas)
    f.write(contenido)

print(f"Archivo 2 generado: {ruta_claves_oracle}")
print(f"Total de claves únicas exportadas: {len(claves_unicas)}")
