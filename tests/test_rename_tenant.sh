#!/usr/bin/env bash
# Prueba rename_tenant.sql en una BD desechable: TEST_DB=postgresql://… bash tests/test_rename_tenant.sh
set -euo pipefail
cd "$(dirname "$0")/.."
DB="${TEST_DB:?falta TEST_DB (BD desechable)}"
q() { psql "$DB" -qAt -v ON_ERROR_STOP=1 -c "$1"; }
corre() { psql "$DB" -qAt -v esquema=rt -v registro=rt_reg.registry -v producto=x "$@" -f rename_tenant.sql; }
trap 'q "DROP SCHEMA IF EXISTS rt CASCADE; DROP SCHEMA IF EXISTS rt_reg CASCADE" 2>/dev/null' EXIT
q "DROP SCHEMA IF EXISTS rt CASCADE; DROP SCHEMA IF EXISTS rt_reg CASCADE; CREATE SCHEMA rt; CREATE SCHEMA rt_reg;
   CREATE TABLE rt.tenant_config(tenant_id text primary key, ruc text);
   CREATE TABLE rt.venta(id int, tenant_id text);
   CREATE TABLE rt_reg.registry(producto text, tenant_id text);
   INSERT INTO rt.tenant_config VALUES ('1','20123456789'),('2','20999999999');
   INSERT INTO rt.venta VALUES (1,'1'),(2,'1'),(3,'2');
   INSERT INTO rt_reg.registry VALUES ('x','1'),('otro','1');"
ok() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FALLA $1: '$2' ≠ '$3'"; exit 1; }; }
falla() { local d="$1"; shift; if corre "$@" >/dev/null 2>&1; then echo "FALLA $d: debía abortar"; exit 1; else echo "ok   $d"; fi; }
N=20123456789
corre -v viejo=1 -v nuevo=$N >/dev/null
ok "la simulación no cambia nada" "$(q "SELECT count(*) FROM rt.venta WHERE tenant_id='1'")" 2
falla "aborta si el destino no es el RUC" -v viejo=1 -v nuevo=20000000000 -v confirmar=RENAME
q "INSERT INTO rt.venta VALUES (9,'$N')"
falla "aborta si el destino tiene filas" -v viejo=1 -v nuevo=$N -v confirmar=RENAME
q "DELETE FROM rt.venta WHERE id=9"
corre -v viejo=1 -v nuevo=$N -v confirmar=RENAME >/dev/null
ok "mueve las filas" "$(q "SELECT count(*) FROM rt.venta WHERE tenant_id='$N'")" 2
ok "no toca otro tenant" "$(q "SELECT count(*) FROM rt.venta WHERE tenant_id='2'")" 1
ok "registro: solo su producto" "$(q "SELECT string_agg(producto||tenant_id, ',' ORDER BY producto) FROM rt_reg.registry")" "otro1,x$N"
corre -v viejo=$N -v nuevo=1 -v confirmar=RENAME >/dev/null
ok "se revierte" "$(q "SELECT count(*) FROM rt.venta WHERE tenant_id='1'")" 2
