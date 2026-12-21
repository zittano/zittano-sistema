-- Claves del Bot Zittano (Google y Brevo). Solo las lee la función del bot con service role.
create table if not exists public.bot_config (
  clave text primary key,
  valor text not null,
  updated_at timestamptz not null default now(),
  updated_by text
);
alter table public.bot_config enable row level security;
revoke all on public.bot_config from anon, authenticated;
comment on table public.bot_config is 'Claves del Bot Zittano. Sin políticas: solo service role (función bot-zittano).';
