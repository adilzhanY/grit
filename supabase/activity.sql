-- Optional: the PC's Activity page on the phone.
-- Unlike the rest of grit these rows hold the names of the apps and websites used on the PC,
-- so they stay on the PC until this table exists. Run supabase/schema.sql first.
-- Run this in the Supabase dashboard: SQL Editor -> New query -> paste -> Run. Re-running is safe.
-- To take it back: drop table public.activity;

create table if not exists public.activity (
  user_id    uuid        not null references auth.users(id) on delete cascade,
  id         text        not null,
  data       jsonb       not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  deleted    boolean     not null default false,
  primary key (user_id, id)
);
create index if not exists activity_user_updated_idx on public.activity (user_id, updated_at);

alter table public.activity enable row level security;
drop policy if exists "own rows" on public.activity;
create policy "own rows" on public.activity
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop trigger if exists set_updated_at on public.activity;
create trigger set_updated_at before insert or update on public.activity
  for each row execute function public.set_updated_at();
