create table if not exists public.players (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null default 'Ngư thủ',
  coins integer not null default 0,
  score integer not null default 0,
  caught integer not null default 0,
  rod integer not null default 1,
  location integer not null default 0,
  inventory jsonb not null default '[]'::jsonb,
  quest_date text not null default '',
  quest_count integer not null default 0,
  quest_claimed boolean not null default false,
  updated_at timestamptz not null default now()
);

alter table public.players enable row level security;

create policy "Anyone can see leaderboard"
on public.players for select
to anon, authenticated
using (true);

create policy "Players can create their own profile"
on public.players for insert
to authenticated
with check ((select auth.uid()) = id);

create policy "Players can update their own profile"
on public.players for update
to authenticated
using ((select auth.uid()) = id)
with check ((select auth.uid()) = id);
