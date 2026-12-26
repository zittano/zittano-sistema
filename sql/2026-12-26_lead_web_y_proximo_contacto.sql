-- Leads desde la web + próximo contacto + motivo obligatorio (pedido de Belu, 26/12/2026)
-- Solo agrega: no borra ni cambia ningún dato existente.
begin;

-- 1) Fecha del próximo contacto
alter table public.leads add column if not exists proximo_contacto date;

-- 2) Candado: ningún lead queda "No avanzó" sin motivo
do $$ begin
  if not exists (select 1 from pg_constraint where conname='leads_no_avanzo_con_motivo' and conrelid='public.leads'::regclass) then
    alter table public.leads add constraint leads_no_avanzo_con_motivo
      check (estado <> 'no_avanzo' or nullif(btrim(motivo),'') is not null);
  end if;
end $$;

-- 3) Formulario de la web: entra a la lista de Yesi, que cobra la consulta y deriva
create or replace function public.web_lead(p_nombre text, p_telefono text, p_necesita text, p_italiano text default null, p_origen text default null, p_pagina text default null, p_pago boolean default false, p_hp text default null)
returns json language plpgsql security definer set search_path to 'public' as $fn$
declare
  v_nom text := left(trim(regexp_replace(coalesce(p_nombre,''), '[<>"`\\{}]', '', 'g')), 120);
  v_dig text := regexp_replace(coalesce(p_telefono,''), '\D', '', 'g');
  v_ori text := left(trim(regexp_replace(coalesce(p_origen,''), '[^[:alnum:] ._/-]', '', 'g')), 80);
  v_pag text := left(regexp_replace(coalesce(p_pagina,''), '[^a-zA-Z0-9/._-]', '', 'g'), 120);
  v_nec text; v_ita text; v_tra text; v_prev record; v_nota text;
begin
  if coalesce(p_hp,'') <> '' then return json_build_object('ok', true); end if;
  if length(v_nom) < 2 then raise exception 'Falta el nombre'; end if;
  if length(v_dig) < 10 or length(v_dig) > 15 then raise exception 'Revisá el WhatsApp'; end if;

  v_nec := case p_necesita when 'ciudadania' then 'Ciudadanía italiana' when 'ciudadano' then 'Pasaporte, AIRE o CIE' when 'actas' then 'Buscar un acta' when 'espana' then 'Homologar título en España' else 'Otro trámite' end;
  v_tra := case p_necesita when 'ciudadania' then 'RECO' when 'ciudadano' then 'AIRE' else 'Otro' end;
  v_ita := case p_italiano when 'padres' then 'padre o madre' when 'abuelos' then 'abuelo o abuela' when 'otro' then 'otro familiar (confirmar parentesco antes de ofrecer la consulta)' when 'ns' then 'no sabe' end;

  perform pg_advisory_xact_lock(hashtext('web_lead'));
  -- mismo número en las últimas 24 h: no se duplica
  if exists(select 1 from leads where derivado_por='Web' and right(regexp_replace(telefono,'\D','','g'),10)=right(v_dig,10) and created_at > now()-interval '24 hours') then
    return json_build_object('ok', true);
  end if;
  if (select count(*) from leads where derivado_por='Web' and created_at > now()-interval '1 hour') >= 40 then
    raise exception 'Probá de nuevo en un rato';
  end if;
  select asignada_a, created_at into v_prev from leads
    where right(regexp_replace(telefono,'\D','','g'),10)=right(v_dig,10) order by created_at desc limit 1;

  v_nota := concat_ws(' · ', 'Pidió: '||v_nec, 'Italiano: '||v_ita, 'Página: '||nullif(v_pag,''), 'Llegó por: '||nullif(v_ori,''),
    case when v_prev.asignada_a is not null then 'Ojo: ya estaba con '||v_prev.asignada_a||' desde el '||to_char(v_prev.created_at,'DD/MM') end);
  insert into leads(nombre, telefono, tramite, canal, nota, asignada_a, derivado_por)
  values (v_nom, case when length(v_dig)=10 then '+549'||v_dig else '+'||v_dig end, v_tra, case when p_pago then 'Pauta' else 'Web' end, v_nota, 'Yesi', 'Web');
  return json_build_object('ok', true);
end $fn$;

-- 4) Lista de la web para Yesi (en Derivar, con su código)
create or replace function public.leads_web_pendientes(p_codigo text)
returns table(id uuid, nombre text, telefono text, tramite text, nota text, created_at timestamptz)
language plpgsql security definer set search_path to 'public' as $fn$
begin
  if not exists(select 1 from zit_secretos where clave='codigo_yesi' and valor=p_codigo) then perform pg_sleep(1); raise exception 'Código incorrecto'; end if;
  return query select l.id, l.nombre, l.telefono, l.tramite, l.nota, l.created_at from leads l
    where l.derivado_por='Web' and l.asignada_a='Yesi' and l.estado='nuevo' order by l.created_at limit 50;
end $fn$;

create or replace function public.lead_web_marcar(p_codigo text, p_id uuid, p_motivo text default null)
returns json language plpgsql security definer set search_path to 'public' as $fn$
declare v_mot text := nullif(left(trim(regexp_replace(coalesce(p_motivo,''), '[<>"`\\{}]', '', 'g')),200),'');
begin
  if not exists(select 1 from zit_secretos where clave='codigo_yesi' and valor=p_codigo) then perform pg_sleep(1); raise exception 'Código incorrecto'; end if;
  update leads set estado = case when v_mot is null then 'contactado' else 'no_avanzo' end, motivo = coalesce(v_mot, motivo),
    contactado_at = coalesce(contactado_at, now()), actualizado_at = now(),
    proximo_contacto = case when v_mot is null then (now() at time zone 'America/Argentina/Buenos_Aires')::date + 2 end
  where id=p_id and derivado_por='Web' and asignada_a='Yesi';
  return json_build_object('ok', found);
end $fn$;

-- 5) Derivar: acepta "Hizo el test" (hoy lo rechaza) y no duplica al que vino por la web
create or replace function public.derivar_lead(p_codigo text, p_nombre text, p_telefono text, p_tramite text, p_canal text, p_nota text, p_para text default 'Auto')
returns json language plpgsql security definer set search_path to 'public' as $fn$
declare
  v_dup record; v_id uuid; v_para text; v_web uuid;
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
  if coalesce(p_canal,'') not in ('Pauta','Instagram','Base','Referido','Tanometro','Web','No sabe') then
    raise exception 'Esta página está desactualizada. Cerrala, abrila de nuevo y elegí de dónde vino el lead.';
  end if;
  if p_para in ('Sofía','Malena') then v_para := p_para; else v_para := public.zit_elegir_profesional(v_tel); end if;

  select id into v_web from leads
  where derivado_por='Web' and asignada_a='Yesi' and estado in ('nuevo','contactado')
    and right(regexp_replace(telefono,'\D','','g'),10) = right(regexp_replace(v_tel,'\D','','g'),10)
  order by created_at desc limit 1;

  select created_at, asignada_a, estado into v_dup from leads
  where right(regexp_replace(telefono,'\D','','g'),10) = right(regexp_replace(v_tel,'\D','','g'),10)
    and id is distinct from v_web
  order by created_at desc limit 1;

  if v_web is not null then
    update leads set nombre=v_nom, tramite=p_tramite, nota=concat_ws(' · ', nullif(v_nota,''), nota), asignada_a=v_para, derivado_por='Yesi',
      estado='nuevo', contactado_at=null, proximo_contacto=null, actualizado_at=now()
    where id=v_web returning id into v_id;
  else
    insert into leads (nombre, telefono, tramite, canal, nota, asignada_a, derivado_por)
    values (v_nom, v_tel, p_tramite, p_canal, nullif(v_nota,''), v_para, 'Yesi')
    returning id into v_id;
  end if;

  return json_build_object('ok', true, 'id', v_id, 'para', v_para,
    'antes', case when v_dup.created_at is null then null
             else json_build_object('fecha', v_dup.created_at, 'para', v_dup.asignada_a, 'estado', v_dup.estado) end);
end $fn$;

-- 6) El reparto 70/30 cuenta solo a Male y Sofi
create or replace function public.zit_elegir_profesional(p_telefono text)
returns text language plpgsql security definer set search_path to 'public' as $fn$
declare v_prev text; v_pct numeric; v_tot int; v_mal int;
begin
  select asignada_a into v_prev from leads
  where right(regexp_replace(telefono,'\D','','g'),10) = right(regexp_replace(coalesce(p_telefono,''),'\D','','g'),10)
    and created_at > now() - interval '60 days' and asignada_a in ('Malena','Sofía')
  order by created_at desc limit 1;
  if v_prev is not null then return v_prev; end if;
  select coalesce(nullif(valor,'')::numeric, 70) / 100 into v_pct from zit_secretos where clave = 'reparto_malena';
  select count(*), count(*) filter (where asignada_a = 'Malena') into v_tot, v_mal
  from leads where created_at >= date_trunc('month', now()) and asignada_a in ('Malena','Sofía');
  if v_mal < coalesce(v_pct, 0.7) * (v_tot + 1) then return 'Malena'; else return 'Sofía'; end if;
end $fn$;

revoke all on function public.web_lead(text,text,text,text,text,text,boolean,text) from public;
revoke all on function public.leads_web_pendientes(text) from public;
revoke all on function public.lead_web_marcar(text,uuid,text) from public;
grant execute on function public.web_lead(text,text,text,text,text,text,boolean,text) to anon, authenticated;
grant execute on function public.leads_web_pendientes(text) to anon, authenticated;
grant execute on function public.lead_web_marcar(text,uuid,text) to anon, authenticated;
commit;
