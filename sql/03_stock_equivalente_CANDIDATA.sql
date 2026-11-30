-- LA FONDA — equivalencias de producción. CANDIDATA PARA ENTORNO DE PRUEBAS.
-- Requisito: revisar 00_inspeccionar_stock.sql y comprobar que el descuento legado
-- ocurre en un trigger AFTER INSERT ROW de pedido_detalles, no antes ni fuera del INSERT.
-- NO ejecutar en producción sin pruebas de venta, cancelación, reposición y almacén.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL search_path = pg_catalog,public;
DO $$ BEGIN
 IF to_regclass('public.vw_platos_stock_hoy') IS NULL OR to_regclass('public.vw_carta_stock_publico') IS NULL
 OR to_regprocedure('public.agregar_stock_diario(bigint,date,integer)') IS NULL THEN
 RAISE EXCEPTION 'Faltan vistas o agregar_stock_diario; revisar exportación SQL'; END IF;
 IF to_regclass('public.lf_equiv_stock_original') IS NOT NULL THEN RAISE EXCEPTION 'Migración ya instalada; no volver a ejecutar'; END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.pedido_detalles'::regclass AND NOT tgisinternal AND tgenabled IN ('O','A') AND (tgtype & 1)=1 AND (tgtype & 2)=0 AND (tgtype & 4)=4 AND (tgtype & 64)=0 AND NOT tgdeferrable) THEN
 RAISE EXCEPTION 'No se encontró trigger legado AFTER INSERT ROW; revisar mecanismo de descuento'; END IF;
 IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.pedido_detalles'::regclass AND NOT tgisinternal AND (tgtype & 1)=1 AND (tgtype & 4)=4 AND (tgtype & 2)=0 AND (tgdeferrable OR tgname::text COLLATE "C" <= '000_lf_equiv_preparar' OR tgname::text COLLATE "C" >= 'zzzz_lf_equiv_comprobar')) THEN
 RAISE EXCEPTION 'Orden o diferimiento de triggers incompatible'; END IF;
 IF EXISTS (SELECT 1 FROM public.plato_familia_variantes GROUP BY plato_id HAVING count(*)>1) OR EXISTS (SELECT 1 FROM public.plato_stock_diario GROUP BY plato_id,fecha HAVING count(*)>1) THEN
 RAISE EXCEPTION 'Hay duplicados en familias o producción diaria'; END IF;
END $$;
ALTER TABLE public.plato_familias ADD COLUMN stock_compartido boolean NOT NULL DEFAULT false,
 ADD COLUMN minimo_equivalente integer NOT NULL DEFAULT 0 CHECK(minimo_equivalente>=0);
ALTER TABLE public.plato_familia_variantes ADD COLUMN unidades_equivalentes integer CHECK(unidades_equivalentes BETWEEN 1 AND 100000);
-- No se modifica ni se convierte ningún stock histórico al instalar.
CREATE TABLE public.lf_equiv_conversiones (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, fecha date NOT NULL, pedido_detalle_id bigint NOT NULL,
 origen_plato_id bigint NOT NULL, destino_plato_id bigint NOT NULL, cantidad_origen integer NOT NULL CHECK(cantidad_origen>0),
 cantidad_destino integer NOT NULL CHECK(cantidad_destino>0), unidades bigint NOT NULL CHECK(unidades>0), creado_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.lf_equiv_consumos (
 pedido_detalle_id bigint PRIMARY KEY, plato_id bigint NOT NULL, fecha date NOT NULL,
 stock_previo integer NOT NULL, cantidad integer NOT NULL CHECK(cantidad>0), comprobado boolean NOT NULL DEFAULT false);
ALTER TABLE public.lf_equiv_conversiones ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.lf_equiv_consumos ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.lf_equiv_conversiones,public.lf_equiv_consumos FROM PUBLIC,anon,authenticated;
CREATE VIEW public.lf_equiv_miembros AS
 SELECT v.familia_id,v.plato_id,v.unidades_equivalentes AS factor,v.activo AS variante_activa,f.activo AS familia_activa
 FROM public.plato_familia_variantes v JOIN public.plato_familias f ON f.id=v.familia_id
 WHERE f.stock_compartido AND v.unidades_equivalentes IS NOT NULL;
CREATE VIEW public.lf_equiv_saldos AS
 SELECT m.familia_id,coalesce(sum(s.stock_actual::bigint*m.factor) FILTER(WHERE s.activo),0)::bigint AS unidades,
 min(m.factor) AS factor_minimo
 FROM public.lf_equiv_miembros m LEFT JOIN public.plato_stock_diario s ON s.plato_id=m.plato_id AND s.fecha=(now() AT TIME ZONE 'America/Lima')::date
 GROUP BY m.familia_id;
-- Preservar definición de vista existente y columnas, sin asumir su estructura completa.
DO $$ DECLARE definicion text; columnas text; BEGIN
 definicion:=pg_get_viewdef('public.vw_platos_stock_hoy'::regclass,true);
 EXECUTE 'CREATE VIEW public.lf_equiv_stock_original AS '||definicion;
 SELECT string_agg(CASE WHEN attname='stock_disponible' THEN format('CASE WHEN m.plato_id IS NULL THEN o.%I ELSE (CASE WHEN m.variante_activa AND m.familia_activa AND p.disponible THEN least(2147483647::bigint, greatest(0::bigint, s.unidades / m.factor)) ELSE 0 END)::%s END AS %I',attname,format_type(atttypid,atttypmod),attname) ELSE format('o.%I',attname) END,', ' ORDER BY attnum)
 INTO columnas FROM pg_attribute WHERE attrelid='public.vw_platos_stock_hoy'::regclass AND attnum>0 AND NOT attisdropped;
 IF NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.vw_platos_stock_hoy'::regclass AND attname='stock_disponible' AND NOT attisdropped) THEN RAISE EXCEPTION 'Falta stock_disponible'; END IF;
 EXECUTE 'CREATE OR REPLACE VIEW public.vw_platos_stock_hoy AS SELECT '||columnas||' FROM public.lf_equiv_stock_original o LEFT JOIN public.lf_equiv_miembros m ON m.plato_id=o.plato_id LEFT JOIN public.lf_equiv_saldos s ON s.familia_id=m.familia_id LEFT JOIN public.platos p ON p.id=o.plato_id';
END $$;
CREATE VIEW public.lf_equiv_disponibilidad AS
 SELECT p.id AS plato_id, CASE WHEN m.plato_id IS NOT NULL THEN CASE WHEN m.variante_activa AND m.familia_activa AND p.disponible THEN least(2147483647::bigint,greatest(0::bigint,s.unidades/m.factor))::integer ELSE 0 END ELSE coalesce(o.stock_disponible,0)::integer END AS stock_disponible,
 m.familia_id AS grupo_stock,m.factor AS unidades_por_presentacion,s.unidades AS unidades_stock
 FROM public.platos p LEFT JOIN public.lf_equiv_stock_original o ON o.plato_id=p.id LEFT JOIN public.lf_equiv_miembros m ON m.plato_id=p.id LEFT JOIN public.lf_equiv_saldos s ON s.familia_id=m.familia_id;
REVOKE ALL ON public.lf_equiv_stock_original,public.lf_equiv_miembros,public.lf_equiv_saldos,public.lf_equiv_disponibilidad FROM PUBLIC,anon,authenticated;
-- Bloqueo transaccional común: ventas, ajustes, producción, edición de recetas y cambios de familia.
CREATE FUNCTION public.lf_equiv_bloquear() RETURNS void LANGUAGE sql SET search_path=pg_catalog,public AS $$ SELECT pg_advisory_xact_lock(763294812006::bigint) $$;
CREATE FUNCTION public.lf_equiv_lock_trigger() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM public.lf_equiv_bloquear(); RETURN NULL; END $$;
DO $$ DECLARE tabla text; BEGIN FOREACH tabla IN ARRAY ARRAY['pedido_detalles','plato_stock_diario','plato_ingredientes','plato_familia_variantes','plato_familias'] LOOP
 EXECUTE format('CREATE TRIGGER lf_equiv_serializar BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION public.lf_equiv_lock_trigger()',tabla);
END LOOP; END $$;
CREATE FUNCTION public.lf_equiv_recetas_validas(p_familia bigint) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
DECLARE base bigint; factor_base integer; BEGIN
 SELECT plato_id,unidades_equivalentes INTO base,factor_base FROM public.plato_familia_variantes WHERE familia_id=p_familia AND unidades_equivalentes IS NOT NULL ORDER BY unidades_equivalentes,plato_id LIMIT 1;
 IF base IS NULL OR (SELECT count(*) FROM public.plato_familia_variantes WHERE familia_id=p_familia AND unidades_equivalentes IS NOT NULL)<2 THEN RAISE EXCEPTION 'Selecciona por lo menos dos opciones equivalentes'; END IF;
 IF EXISTS(SELECT 1 FROM public.plato_familia_variantes v WHERE v.familia_id=p_familia AND v.unidades_equivalentes IS NOT NULL AND v.unidades_equivalentes%factor_base<>0) THEN RAISE EXCEPTION 'Cada factor debe ser múltiplo del menor (ej. 6,12,24,48)'; END IF;
 IF EXISTS(SELECT 1 FROM public.plato_familia_variantes v CROSS JOIN LATERAL (
 SELECT 1 FROM (SELECT ingrediente_id,cantidad_base FROM public.plato_ingredientes WHERE plato_id=base) b
 FULL JOIN (SELECT ingrediente_id,cantidad_base FROM public.plato_ingredientes WHERE plato_id=v.plato_id) r USING(ingrediente_id)
 WHERE b.ingrediente_id IS NULL OR r.ingrediente_id IS NULL OR b.cantidad_base*v.unidades_equivalentes<>r.cantidad_base*factor_base
 ) diferencia WHERE v.familia_id=p_familia AND v.unidades_equivalentes IS NOT NULL) THEN
 RAISE EXCEPTION 'Recetas incompatibles: ingredientes y cantidades deben ser proporcionales; use stock independiente si no lo son'; END IF;
END $$;
CREATE FUNCTION public.lf_equiv_sin_produccion(p_familia bigint) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.plato_stock_diario s JOIN public.plato_familia_variantes v ON v.plato_id=s.plato_id WHERE v.familia_id=p_familia AND s.fecha=(now() AT TIME ZONE 'America/Lima')::date AND (s.stock_inicial>0 OR s.stock_actual>0)) OR EXISTS(SELECT 1 FROM public.pedido_detalles d JOIN public.pedidos p ON p.id=d.pedido_id JOIN public.plato_familia_variantes v ON v.plato_id=d.plato_id WHERE v.familia_id=p_familia AND p.estado IN ('PENDIENTE','EN_PROCESO','LISTO','TERMINADO')) THEN RAISE EXCEPTION 'Configure equivalencias antes de producir hoy y sin pedidos abiertos'; END IF;
END $$;
CREATE FUNCTION public.lf_equiv_configurar(p_familia bigint,p_compartido boolean,p_minimo integer) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$ DECLARE anterior boolean; BEGIN
 PERFORM public.lf_equiv_bloquear();
 SELECT stock_compartido INTO STRICT anterior FROM public.plato_familias WHERE id=p_familia FOR UPDATE;
 IF p_minimo IS NULL OR p_minimo<0 OR p_compartido IS NULL THEN RAISE EXCEPTION 'Configuración inválida'; END IF;
 IF anterior IS DISTINCT FROM p_compartido THEN
 PERFORM public.lf_equiv_sin_produccion(p_familia);
 IF p_compartido THEN PERFORM public.lf_equiv_recetas_validas(p_familia); END IF;
 END IF;
 UPDATE public.plato_familias SET stock_compartido=p_compartido,minimo_equivalente=p_minimo,updated_at=now() WHERE id=p_familia;
END $$;
CREATE FUNCTION public.lf_equiv_factor(p_plato bigint,p_factor integer) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$ DECLARE f bigint; compartido boolean; actual integer; BEGIN
 PERFORM public.lf_equiv_bloquear();
 SELECT v.familia_id,v.unidades_equivalentes,p.stock_compartido INTO STRICT f,actual,compartido FROM public.plato_familia_variantes v JOIN public.plato_familias p ON p.id=v.familia_id WHERE v.plato_id=p_plato;
 IF actual IS NOT DISTINCT FROM p_factor THEN RETURN; END IF;
 IF compartido THEN RAISE EXCEPTION 'Desactiva el stock compartido antes de modificar factores'; END IF;
 PERFORM public.lf_equiv_sin_produccion(f);
 UPDATE public.plato_familia_variantes SET unidades_equivalentes=p_factor WHERE plato_id=p_plato;
END $$;
-- Prohíbe modificar recetas de cualquier miembro si ya se produjo una presentación hoy.
CREATE FUNCTION public.lf_equiv_proteger_miembro() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.plato_familias WHERE id=OLD.familia_id AND stock_compartido) THEN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Desactiva stock compartido antes de eliminar una variante'; END IF;
 IF NEW.familia_id IS DISTINCT FROM OLD.familia_id OR NEW.plato_id IS DISTINCT FROM OLD.plato_id OR NEW.unidades_equivalentes IS DISTINCT FROM OLD.unidades_equivalentes THEN RAISE EXCEPTION 'Desactiva stock compartido antes de cambiar una equivalencia'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;
CREATE TRIGGER lf_equiv_proteger_miembro BEFORE UPDATE OR DELETE ON public.plato_familia_variantes FOR EACH ROW EXECUTE FUNCTION public.lf_equiv_proteger_miembro();
CREATE FUNCTION public.lf_equiv_proteger_receta() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$ DECLARE idpl bigint; f bigint; BEGIN
 FOR idpl IN SELECT DISTINCT x FROM unnest(ARRAY[CASE WHEN TG_OP<>'INSERT' THEN OLD.plato_id END,CASE WHEN TG_OP<>'DELETE' THEN NEW.plato_id END]) x WHERE x IS NOT NULL LOOP
 SELECT familia_id INTO f FROM public.lf_equiv_miembros WHERE plato_id=idpl;
 IF f IS NOT NULL THEN PERFORM public.lf_equiv_sin_produccion(f); END IF;
 END LOOP;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;
CREATE TRIGGER lf_equiv_proteger_receta BEFORE INSERT OR UPDATE OR DELETE ON public.plato_ingredientes FOR EACH ROW EXECUTE FUNCTION public.lf_equiv_proteger_receta();
CREATE FUNCTION public.lf_equiv_reponer(p_plato bigint,p_fecha date,p_cantidad integer) RETURNS integer LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$ DECLARE f bigint; antes integer; despues integer; resultado integer; BEGIN
 PERFORM public.lf_equiv_bloquear();
 IF p_fecha IS DISTINCT FROM (now() AT TIME ZONE 'America/Lima')::date OR p_cantidad IS NULL OR p_cantidad<=0 THEN RAISE EXCEPTION 'Reposición inválida'; END IF;
 SELECT familia_id INTO f FROM public.lf_equiv_miembros WHERE plato_id=p_plato;
 IF f IS NOT NULL THEN PERFORM public.lf_equiv_recetas_validas(f); END IF;
 SELECT coalesce((SELECT stock_actual FROM public.plato_stock_diario WHERE plato_id=p_plato AND fecha=p_fecha),0) INTO antes;
 SELECT public.agregar_stock_diario(p_plato,p_fecha,p_cantidad) INTO resultado;
 IF f IS NOT NULL THEN
 SELECT stock_actual INTO despues FROM public.plato_stock_diario WHERE plato_id=p_plato AND fecha=p_fecha AND activo;
 IF despues IS DISTINCT FROM antes+p_cantidad THEN RAISE EXCEPTION 'La reposición legada no produjo el incremento esperado'; END IF;
 IF (SELECT count(DISTINCT s.inventario_reservado) FROM public.plato_stock_diario s JOIN public.lf_equiv_miembros m ON m.plato_id=s.plato_id WHERE m.familia_id=f AND s.fecha=p_fecha AND s.activo AND s.stock_actual>0)>1 THEN RAISE EXCEPTION 'Stock compartido con reservas de almacén incompatibles'; END IF;
 END IF;
 RETURN resultado;
END $$;
-- Convertir físicamente existencias ya producidas, sin volver a descontar ingredientes.
-- Se mueve inicial y actual por igual, conservando el número vendido por variante.
CREATE FUNCTION public.lf_equiv_transferir(p_origen bigint,p_destino bigint,p_cant_origen integer,p_cant_destino integer,p_detalle bigint,p_fecha date) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
DECLARE o public.plato_stock_diario%ROWTYPE; d public.plato_stock_diario%ROWTYPE; fo integer; fd integer; familia_o bigint; familia_d bigint;
BEGIN
 IF p_origen=p_destino OR p_cant_origen<=0 OR p_cant_destino<=0 THEN RAISE EXCEPTION 'Conversión inválida'; END IF;
 SELECT familia_id,factor INTO STRICT familia_o,fo FROM public.lf_equiv_miembros WHERE plato_id=p_origen;
 SELECT familia_id,factor INTO STRICT familia_d,fd FROM public.lf_equiv_miembros WHERE plato_id=p_destino;
 IF familia_o<>familia_d OR p_cant_origen::bigint*fo<>p_cant_destino::bigint*fd THEN RAISE EXCEPTION 'Conversión no conserva unidades'; END IF;
 SELECT * INTO STRICT o FROM public.plato_stock_diario WHERE plato_id=p_origen AND fecha=p_fecha FOR UPDATE;
 IF NOT o.activo OR o.stock_actual<p_cant_origen OR o.stock_inicial<p_cant_origen THEN RAISE EXCEPTION 'Stock insuficiente para convertir'; END IF;
 SELECT * INTO d FROM public.plato_stock_diario WHERE plato_id=p_destino AND fecha=p_fecha FOR UPDATE;
 IF FOUND THEN
 IF NOT d.activo OR (d.stock_inicial>0 AND d.inventario_reservado IS DISTINCT FROM o.inventario_reservado) THEN RAISE EXCEPTION 'Estado de producción/reserva incompatible; revisar inventario'; END IF;
 UPDATE public.plato_stock_diario SET stock_actual=stock_actual+p_cant_destino,stock_inicial=stock_inicial+p_cant_destino,inventario_reservado=o.inventario_reservado,updated_at=now() WHERE id=d.id;
 ELSE INSERT INTO public.plato_stock_diario(plato_id,fecha,stock_inicial,stock_actual,activo,inventario_reservado) VALUES(p_destino,p_fecha,p_cant_destino,p_cant_destino,true,o.inventario_reservado); END IF;
 UPDATE public.plato_stock_diario SET stock_actual=stock_actual-p_cant_origen,stock_inicial=stock_inicial-p_cant_origen,updated_at=now() WHERE id=o.id;
 INSERT INTO public.lf_equiv_conversiones(fecha,pedido_detalle_id,origen_plato_id,destino_plato_id,cantidad_origen,cantidad_destino,unidades) VALUES(p_fecha,p_detalle,p_origen,p_destino,p_cant_origen,p_cant_destino,p_cant_origen::bigint*fo);
END $$;
CREATE FUNCTION public.lf_equiv_preparar_venta() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE m record; base record; donante record; hoy date:=(now() AT TIME ZONE 'America/Lima')::date; actual integer; saldo bigint; falta bigint; base_actual bigint; tomar integer;
BEGIN
 SELECT * INTO m FROM public.lf_equiv_miembros WHERE plato_id=NEW.plato_id;
 IF NOT FOUND THEN RETURN NEW; END IF;
 PERFORM public.lf_equiv_bloquear(); PERFORM public.lf_equiv_recetas_validas(m.familia_id);
 IF NOT m.variante_activa OR NOT m.familia_activa OR NOT EXISTS(SELECT 1 FROM public.platos WHERE id=NEW.plato_id AND disponible) OR NEW.cantidad IS NULL OR NEW.cantidad<=0 THEN RAISE EXCEPTION 'Plato % no disponible',NEW.plato_id; END IF;
 SELECT unidades INTO saldo FROM public.lf_equiv_saldos WHERE familia_id=m.familia_id;
 IF saldo<NEW.cantidad::bigint*m.factor THEN RAISE EXCEPTION 'Stock compartido insuficiente para plato %',NEW.plato_id; END IF;
 SELECT coalesce((SELECT stock_actual FROM public.plato_stock_diario WHERE plato_id=NEW.plato_id AND fecha=hoy AND activo),0) INTO actual;
 IF actual<NEW.cantidad THEN
 SELECT * INTO base FROM public.lf_equiv_miembros WHERE familia_id=m.familia_id ORDER BY factor,plato_id LIMIT 1;
 falta:=(NEW.cantidad-actual)::bigint*m.factor/base.factor;
 SELECT coalesce((SELECT stock_actual FROM public.plato_stock_diario WHERE plato_id=base.plato_id AND fecha=hoy AND activo),0) INTO base_actual;
 IF base.plato_id=NEW.plato_id THEN base_actual:=0; END IF;
 FOR donante IN SELECT v.plato_id,v.factor,s.stock_actual FROM public.lf_equiv_miembros v JOIN public.plato_stock_diario s ON s.plato_id=v.plato_id WHERE v.familia_id=m.familia_id AND v.plato_id NOT IN(base.plato_id,NEW.plato_id) AND s.fecha=hoy AND s.activo AND s.stock_actual>0 ORDER BY v.factor DESC,v.plato_id LOOP
 EXIT WHEN base_actual>=falta;
 tomar:=least(donante.stock_actual, (falta-base_actual+donante.factor/base.factor-1)/(donante.factor/base.factor))::integer;
 PERFORM public.lf_equiv_transferir(donante.plato_id,base.plato_id,tomar,(tomar::bigint*donante.factor/base.factor)::integer,NEW.id,hoy);
 base_actual:=base_actual+tomar::bigint*donante.factor/base.factor;
 END LOOP;
 IF base_actual<falta THEN RAISE EXCEPTION 'Stock compartido no convertible para plato %',NEW.plato_id; END IF;
 IF base.plato_id<>NEW.plato_id THEN PERFORM public.lf_equiv_transferir(base.plato_id,NEW.plato_id,falta::integer,NEW.cantidad-actual,NEW.id,hoy); END IF;
 END IF;
 SELECT stock_actual INTO STRICT actual FROM public.plato_stock_diario WHERE plato_id=NEW.plato_id AND fecha=hoy AND activo;
 INSERT INTO public.lf_equiv_consumos(pedido_detalle_id,plato_id,fecha,stock_previo,cantidad) VALUES(NEW.id,NEW.plato_id,hoy,actual,NEW.cantidad);
 RETURN NEW;
END $$;
CREATE FUNCTION public.lf_equiv_comprobar_venta() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE c public.lf_equiv_consumos%ROWTYPE; actual integer; BEGIN
 SELECT * INTO c FROM public.lf_equiv_consumos WHERE pedido_detalle_id=NEW.id;
 IF NOT FOUND THEN RETURN NEW; END IF;
 SELECT stock_actual INTO actual FROM public.plato_stock_diario WHERE plato_id=c.plato_id AND fecha=c.fecha AND activo;
 IF actual IS DISTINCT FROM c.stock_previo-c.cantidad THEN RAISE EXCEPTION 'Stock: descuento legado incompatible para plato %; pedido revertido',NEW.plato_id; END IF;
 UPDATE public.lf_equiv_consumos SET comprobado=true WHERE pedido_detalle_id=NEW.id; RETURN NEW;
END $$;
CREATE TRIGGER "000_lf_equiv_preparar" AFTER INSERT ON public.pedido_detalles FOR EACH ROW EXECUTE FUNCTION public.lf_equiv_preparar_venta();
CREATE TRIGGER zzzz_lf_equiv_comprobar AFTER INSERT ON public.pedido_detalles FOR EACH ROW EXECUTE FUNCTION public.lf_equiv_comprobar_venta();
-- Las líneas enviadas no se modifican en Desktop; bloquear cambios de cantidad/plato
-- para shared hasta verificar mecanismos de edición/reversión del servidor real.
CREATE FUNCTION public.lf_equiv_linea_inmutable() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$ BEGIN
 IF (NEW.plato_id IS DISTINCT FROM OLD.plato_id OR NEW.cantidad IS DISTINCT FROM OLD.cantidad) AND EXISTS(SELECT 1 FROM public.lf_equiv_miembros WHERE plato_id IN(OLD.plato_id,NEW.plato_id)) THEN RAISE EXCEPTION 'Stock compartido: no se modifica una línea enviada; cancele por el flujo autorizado'; END IF; RETURN NEW; END $$;
CREATE TRIGGER lf_equiv_linea_inmutable BEFORE UPDATE OF plato_id,cantidad ON public.pedido_detalles FOR EACH ROW EXECUTE FUNCTION public.lf_equiv_linea_inmutable();
-- Mantener nombre RPC existente. Sólo disponibilidad y metadatos públicos de carta.
CREATE OR REPLACE FUNCTION public.lf_web_disponibilidad_v1() RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',p.id,'stock_hoy',CASE WHEN d.grupo_stock IS NOT NULL THEN d.stock_disponible ELSE coalesce(o.stock_hoy,0) END,
 'disponible_hoy',CASE WHEN d.grupo_stock IS NOT NULL THEN d.stock_disponible>0 ELSE coalesce(o.disponible_hoy,false) END,
 'grupo_stock',d.grupo_stock,'unidades_por_presentacion',d.unidades_por_presentacion,'unidades_stock',d.unidades_stock,
 'familia_id',v.familia_id,'familia_nombre',f.nombre,'variante_etiqueta',v.etiqueta,'variante_orden',v.orden,
 'familia_publicada',CASE WHEN v.plato_id IS NULL THEN NULL ELSE f.activo AND v.activo END) ORDER BY p.id),'[]'::jsonb)
 FROM public.platos p LEFT JOIN public.vw_carta_stock_publico o ON o.plato_id=p.id
 LEFT JOIN public.lf_equiv_disponibilidad d ON d.plato_id=p.id LEFT JOIN public.plato_familia_variantes v ON v.plato_id=p.id LEFT JOIN public.plato_familias f ON f.id=v.familia_id
 WHERE p.disponible;
$$;
REVOKE ALL ON FUNCTION public.lf_web_disponibilidad_v1() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.lf_web_disponibilidad_v1() TO anon,authenticated;
-- Revocar EXECUTE por defecto de todas las funciones auxiliares; sólo propietario/rol DB autorizado.
DO $$ DECLARE r record; BEGIN FOR r IN SELECT p.oid::regprocedure AS firma FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname LIKE 'lf_equiv_%' LOOP EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon,authenticated',r.firma); END LOOP; END $$;
NOTIFY pgrst,'reload schema';
COMMIT;
