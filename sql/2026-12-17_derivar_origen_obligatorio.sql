-- 17/12/2026: el origen del lead pasa a ser obligatorio de verdad.
-- Desde el 14/12 la página Derivar pide elegir de dónde vino el lead, pero una
-- versión vieja abierta en otra pestaña seguía mandando 'WhatsApp' por defecto.
-- Ahora la base solo acepta Pauta, Instagram, Base, Referido o No sabe; con
-- cualquier otro valor frena y pide recargar la página.
CREATE OR REPLACE FUNCTION public.derivar_lead(p_codigo text, p_nombre text, p_telefono text, p_tramite text, p_canal text, p_nota text, p_para text DEFAULT 'Auto'::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_dup record; v_id uuid; v_para text;
  v_nom text := left(trim(regexp_replace(coalesce(p_nombre,''), '[<>"`\\{}]', '', 'g')), 120);
  v_tel text := left(regexp_replace(coalesce(p_telefono,''), '[^0-9+]', '', 'g'), 20);
  v_nota text := left(trim(regexp_replace(coalesce(p_nota,''), '[<>"`\\{}]', '', 'g')), 1000);
begin
  if not exists(select 1 from zit_secretos where clave = 'codigo_yesi' and valor = p_codigo) then
    perform pg_sleep(1);
    raise exception 'Código incorrecto';
  end if;
  if v_nom = '' or length(regexp_replace(v_tel,'\D','','g')) < 10 then raise exception 'Faltan nombre o teléfono'; end if;
  if p_tramite not in ('RECO','AIRE','Otro') then p_tramite := 'Otro'; end if;
  if coalesce(p_canal,'') not in ('Pauta','Instagram','Base','Referido','No sabe') then
    raise exception 'Esta página está desactualizada. Cerrala, abrila de nuevo y elegí de dónde vino el lead.';
  end if;
  if p_para in ('Sofía','Malena') then v_para := p_para; else v_para := public.zit_elegir_profesional(v_tel); end if;

  select created_at, asignada_a, estado into v_dup from leads
  where right(regexp_replace(telefono,'\D','','g'),10) = right(regexp_replace(v_tel,'\D','','g'),10)
  order by created_at desc limit 1;

  insert into leads (nombre, telefono, tramite, canal, nota, asignada_a, derivado_por)
  values (v_nom, v_tel, p_tramite, p_canal, nullif(v_nota,''), v_para, 'Yesi')
  returning id into v_id;

  return json_build_object('ok', true, 'id', v_id, 'para', v_para,
    'antes', case when v_dup.created_at is null then null
             else json_build_object('fecha', v_dup.created_at, 'para', v_dup.asignada_a, 'estado', v_dup.estado) end);
end $function$;
