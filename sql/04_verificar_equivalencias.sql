-- SOLO LECTURA. No vende, repone ni cancela pedidos.
SELECT f.id,f.nombre,f.stock_compartido,f.minimo_equivalente,s.unidades,
 CASE WHEN f.stock_compartido THEN coalesce(s.unidades,0)<=f.minimo_equivalente ELSE false END AS alerta_minimo
 FROM public.plato_familias f LEFT JOIN public.lf_equiv_saldos s ON s.familia_id=f.id ORDER BY f.nombre;
SELECT p.nombre,d.* FROM public.lf_equiv_disponibilidad d JOIN public.platos p ON p.id=d.plato_id ORDER BY p.nombre;
SELECT * FROM public.lf_equiv_consumos WHERE NOT comprobado;
SELECT tgname,pg_get_triggerdef(oid) FROM pg_trigger WHERE tgrelid='public.pedido_detalles'::regclass AND NOT tgisinternal ORDER BY tgname;
SELECT has_table_privilege('anon','public.lf_equiv_saldos','SELECT') AS anon_lee_saldos,
 has_function_privilege('anon','public.lf_equiv_reponer(bigint,date,integer)','EXECUTE') AS anon_repone,
 has_function_privilege('anon','public.lf_web_disponibilidad_v1()','EXECUTE') AS anon_lee_carta;
