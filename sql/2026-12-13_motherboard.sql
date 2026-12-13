-- Motherboard Zittano: tablero semanal de contenido. Solo lo lee la administradora (Belén).
-- Lo escribe Claude desde la revisión de contenido de los jueves (no hay políticas de escritura para usuarios).
-- Ya aplicado en la base el 13/12/2026.
create table if not exists public.motherboard (
  id text primary key default 'actual',
  data jsonb not null,
  updated_at timestamptz not null default now()
);
alter table public.motherboard enable row level security;
drop policy if exists motherboard_solo_admin_lee on public.motherboard;
create policy motherboard_solo_admin_lee on public.motherboard
  for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.is_admin = true));
revoke all on public.motherboard from anon;
revoke insert, update, delete on public.motherboard from authenticated;
