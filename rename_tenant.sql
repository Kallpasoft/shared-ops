-- ============================================================================
-- Renombra un tenant (tenant_id viejo → nuevo) en el schema de un producto, en
-- una sola transacción. Recorre information_schema: cubre TODA columna tenant_id.
--
-- Uso (con el runner de este repo):
--   sql.sh prod rename_tenant.sql -v esquema=<schema> -v viejo=<id> -v nuevo=<RUC> \
--          [-v registro=<schema.tabla> -v producto=<code>] [-v confirmar=RENAME]
--
--   Sin confirmar=RENAME corre completo y hace ROLLBACK (simulación). Ojo: aun así
--   bloquea las filas mientras dura; en prod, solo con el tenant suspendido.
--   registro   tabla compartida (producto, tenant_id) que también apunta al tenant.
--   Rollback   el mismo comando con viejo y nuevo invertidos.
--
-- NO toca rutas de S3 ni secretos: las URLs guardadas siguen sirviendo, y las
-- credenciales por tenant se copian aparte, ANTES de correr esto.
-- ============================================================================
\set ON_ERROR_STOP on
\if :{?registro}
\else
  \set registro ''
\endif
\if :{?producto}
\else
  \set producto ''
\endif
\if :{?confirmar}
\else
  \set confirmar simulacion
\endif

BEGIN;
SET LOCAL lock_timeout = '10s';
SELECT set_config('rename.esquema', :'esquema', true),
       set_config('rename.viejo', :'viejo', true),
       set_config('rename.nuevo', :'nuevo', true),
       set_config('rename.registro', :'registro', true),
       set_config('rename.producto', :'producto', true) \g /dev/null

CREATE TEMP TABLE rename_resumen (tabla text, filas bigint) ON COMMIT DROP;

DO $$
DECLARE
  esq   text := current_setting('rename.esquema');
  v     text := current_setting('rename.viejo');
  n     text := current_setting('rename.nuevo');
  reg   text := current_setting('rename.registro');
  prod  text := current_setting('rename.producto');
  ruc   text;
  r     record;
  filas bigint;
BEGIN
  IF v !~ '^[A-Za-z0-9_-]+$' OR n !~ '^[A-Za-z0-9_-]+$' OR v = n THEN
    RAISE EXCEPTION 'viejo/nuevo inválidos: "%" → "%"', v, n;
  END IF;
  IF (reg = '') <> (prod = '') THEN
    RAISE EXCEPTION 'registro y producto van juntos';
  END IF;
  EXECUTE format('SELECT ruc FROM %I.tenant_config WHERE tenant_id = $1', esq) INTO ruc USING v;
  IF ruc IS NULL THEN
    RAISE EXCEPTION 'no existe el tenant "%" en % (o no tiene RUC)', v, esq;
  END IF;
  -- One of both ids must be the RUC: `nuevo` going forward, `viejo` in a rollback.
  IF ruc NOT IN (v, n) THEN
    RAISE EXCEPTION 'ni "%" ni "%" es el RUC del tenant (%)', v, n, ruc;
  END IF;

  FOR r IN
    SELECT c.table_name AS t, c.column_name AS col
    FROM information_schema.columns c
    JOIN information_schema.tables tb USING (table_schema, table_name)
    WHERE c.table_schema = esq AND tb.table_type = 'BASE TABLE' AND c.column_name ILIKE '%tenant%'
    ORDER BY 1
  LOOP
    IF r.col <> 'tenant_id' THEN
      RAISE EXCEPTION '%.% tiene la columna %, que este script no cubre', esq, r.t, r.col;
    END IF;
    EXECUTE format('SELECT count(*) FROM %I.%I WHERE tenant_id = $1', esq, r.t) INTO filas USING n;
    IF filas > 0 THEN
      RAISE EXCEPTION '%.% ya tiene % filas de "%": el destino debe estar vacío', esq, r.t, filas, n;
    END IF;
    EXECUTE format('UPDATE %I.%I SET tenant_id = $1 WHERE tenant_id = $2', esq, r.t) USING n, v;
    GET DIAGNOSTICS filas = ROW_COUNT;
    IF filas > 0 THEN INSERT INTO rename_resumen VALUES (esq || '.' || r.t, filas); END IF;
  END LOOP;

  IF reg <> '' THEN
    EXECUTE format('UPDATE %s SET tenant_id = $1 WHERE producto = $2 AND tenant_id = $3', reg::regclass)
      USING n, prod, v;
    GET DIAGNOSTICS filas = ROW_COUNT;
    IF filas <> 1 THEN
      RAISE EXCEPTION '% tiene % filas de (%, %): se esperaba 1', reg, filas, prod, v;
    END IF;
    INSERT INTO rename_resumen VALUES (reg, filas);
  END IF;
END $$;

SELECT tabla, filas FROM rename_resumen ORDER BY tabla;

SELECT (:'confirmar' = 'RENAME') AS aplicar \gset
\if :aplicar
COMMIT;
\echo 'COMMIT: tenant renombrado.'
\else
ROLLBACK;
\echo 'SIMULACIÓN: se hizo ROLLBACK. Para aplicar: -v confirmar=RENAME'
\endif
