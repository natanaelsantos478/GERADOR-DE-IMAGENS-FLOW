-- Banco do MERIDIANO (projeto Supabase "SUPREMACY THE GAME"). Mesmo princípio dos jogos online:
-- o que acontece durante a partida fica só na memória; aqui ficam o perfil, um resumo de cada save
-- e o resultado das partidas. O save em si (gzip, ~400 KB) é um arquivo no Storage.

create table public.profiles (
  user_id    uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  nickname   text not null check (char_length(nickname) between 2 and 24),
  settings   jsonb not null default '{}'::jsonb check (pg_column_size(settings) <= 8192),
  created_at timestamptz not null default now()
);

-- 3 espaços por jogador; salvar de novo substitui a linha.
create table public.saves (
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  slot       smallint not null check (slot between 1 and 3),
  country    text not null check (char_length(country) <= 8),
  difficulty text not null check (difficulty in ('sandbox', 'normal', 'hard')),
  game_hours integer not null check (game_hours >= 0),
  size_bytes integer not null check (size_bytes between 1 and 2097152),
  updated_at timestamptz not null default now(),
  primary key (user_id, slot)
);

-- Uma linha por partida terminada; ficam as 100 mais recentes de cada jogador.
create table public.match_results (
  id         bigint generated always as identity primary key,
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  country    text not null check (char_length(country) <= 8),
  difficulty text not null check (difficulty in ('sandbox', 'normal', 'hard')),
  outcome    text not null check (outcome in ('win', 'loss', 'abandoned')),
  game_days  integer not null check (game_days >= 0),
  created_at timestamptz not null default now()
);
create index match_results_user on public.match_results (user_id, id desc);

create function public.trim_match_results() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  delete from public.match_results
   where user_id = new.user_id
     and id not in (select id from public.match_results where user_id = new.user_id order by id desc limit 100);
  return null;
end $$;
create trigger trim_match_results after insert on public.match_results
  for each row execute function public.trim_match_results();

create function public.touch_updated_at() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
create trigger touch_saves before update on public.saves
  for each row execute function public.touch_updated_at();

alter table public.profiles      enable row level security;
alter table public.saves         enable row level security;
alter table public.match_results enable row level security;

revoke all on public.profiles, public.saves, public.match_results from anon, authenticated;
grant select, insert, update, delete on public.profiles, public.saves to authenticated;
grant select, insert, delete on public.match_results to authenticated;

create policy own_profile on public.profiles for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy own_saves on public.saves for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy own_results on public.match_results for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- Arquivos: <uid>/slot-N.atual.json.gz e <uid>/slot-N.anterior.json.gz (no máximo 6 por jogador, 2 MB cada).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('saves', 'saves', false, 2097152, array['application/gzip']);

create policy own_save_files on storage.objects for all to authenticated
  using (bucket_id = 'saves' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (
    bucket_id = 'saves'
    and name ~ ('^' || (select auth.uid())::text || '/slot-[1-3]\.(atual|anterior)\.json\.gz$')
  );
