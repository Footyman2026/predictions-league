-- Predictions League (multi-user): database tables and rules
-- Paste this whole file into Supabase > SQL Editor > New query, then press Run.
-- This is for a NEW, separate Supabase project - not the Ethan v Trevor one.

create extension if not exists pgcrypto;

-- ---------- tables ----------
create table if not exists fixtures (
  id          text primary key,              -- e.g. 2026-12-05-middlesbrough-derby-county
  match_date  date not null,                 -- UK date
  kick_off    text,                          -- UK time 'HH:MM', null if not confirmed
  league      text not null,                 -- Premier League, Championship, FA Cup ...
  home        text not null,
  away        text not null,
  home_score  int,
  away_score  int,
  ext_id      bigint unique,                 -- football-data.org match id (filled by the updater)
  updated_at  timestamptz not null default now()
);

create table if not exists profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  display_name  text not null unique check (char_length(display_name) between 2 and 24),
  created_at    timestamptz not null default now()
);

create table if not exists leagues (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 2 and 40),
  code        text not null unique,          -- invite code, e.g. K7PQ2M
  owner_id    uuid not null references profiles(id) on delete cascade,
  created_at  timestamptz not null default now()
);

create table if not exists members (
  league_id  uuid not null references leagues(id) on delete cascade,
  user_id    uuid not null references profiles(id) on delete cascade,
  joined_at  timestamptz not null default now(),
  primary key (league_id, user_id)
);

create table if not exists preds (
  fixture_id  text not null references fixtures(id) on delete cascade,
  user_id     uuid not null references profiles(id) on delete cascade,
  h           int  not null check (h between 0 and 20),
  a           int  not null check (a between 0 and 20),
  updated_at  timestamptz not null default now(),
  primary key (fixture_id, user_id)
);

create table if not exists locks (
  week       date not null,                  -- the Monday of the week
  user_id    uuid not null references profiles(id) on delete cascade,
  locked_at  timestamptz not null default now(),
  primary key (week, user_id)
);

create table if not exists admins (
  email text primary key                     -- site admins: can add fixtures and enter scores
);

create index if not exists preds_user on preds(user_id);
create index if not exists members_user on members(user_id);

-- ---------- helpers ----------
create or replace function week_of(d date) returns date
language sql immutable as $$ select (d - (extract(isodow from d)::int - 1))::date $$;

create or replace function kickoff_at(d date, t text) returns timestamptz
language sql stable as $$ select ((d + coalesce(nullif(t,''),'12:00')::time) at time zone 'Europe/London') $$;

create or replace function i_am_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where lower(email) = lower(coalesce(auth.jwt() ->> 'email','')))
$$;

create or replace function has_locked(p_user uuid, p_week date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from locks where user_id = p_user and week = p_week)
$$;

create or replace function shares_league(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select a = b or exists (
    select 1 from members m1 join members m2 on m1.league_id = m2.league_id
    where m1.user_id = a and m2.user_id = b)
$$;

create or replace function in_league(p_league uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from members where league_id = p_league and user_id = auth.uid())
$$;

create or replace function pick_open(p_fixture text, p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from fixtures f
    where f.id = p_fixture and f.home_score is null
      and now() < kickoff_at(f.match_date, f.kick_off)
      and not has_locked(p_user, week_of(f.match_date)))
$$;

-- a pick is visible to its owner; to league-mates once the game has kicked off,
-- or once both of them have locked in that week
create or replace function pick_visible(p_fixture text, p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_user = auth.uid()
      or ( auth.uid() is not null and shares_league(auth.uid(), p_user) and exists (
            select 1 from fixtures f where f.id = p_fixture and (
                 f.home_score is not null
              or now() >= kickoff_at(f.match_date, f.kick_off)
              or ( has_locked(auth.uid(), week_of(f.match_date)) and has_locked(p_user, week_of(f.match_date)) ))))
$$;

-- invite codes: 6 characters, no look-alikes (0/O, 1/I)
create or replace function new_code() returns text
language plpgsql volatile as $$
declare c text; alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  loop
    c := '';
    for i in 1..6 loop c := c || substr(alphabet, 1 + floor(random()*length(alphabet))::int, 1); end loop;
    exit when not exists (select 1 from leagues where code = c);
  end loop;
  return c;
end $$;

-- ---------- actions the website calls ----------
create or replace function create_league(p_name text) returns leagues
language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if not exists (select 1 from profiles where id = auth.uid()) then raise exception 'Choose a display name first'; end if;
  if (select count(*) from leagues where owner_id = auth.uid()) >= 10 then raise exception 'You can run up to 10 leagues'; end if;
  insert into leagues (name, code, owner_id) values (trim(p_name), new_code(), auth.uid()) returning * into l;
  insert into members (league_id, user_id) values (l.id, auth.uid());
  return l;
end $$;

create or replace function join_league(p_code text) returns leagues
language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if not exists (select 1 from profiles where id = auth.uid()) then raise exception 'Choose a display name first'; end if;
  select * into l from leagues where code = upper(trim(p_code));
  if l.id is null then raise exception 'No league has that code'; end if;
  if (select count(*) from members where league_id = l.id) >= 500 then raise exception 'That league is full'; end if;
  insert into members (league_id, user_id) values (l.id, auth.uid()) on conflict do nothing;
  return l;
end $$;

create or replace function am_i_admin() returns boolean
language sql stable security definer set search_path = public as $$ select i_am_admin() $$;

-- ---------- row-level security ----------
alter table fixtures enable row level security;
alter table profiles enable row level security;
alter table leagues  enable row level security;
alter table members  enable row level security;
alter table preds    enable row level security;
alter table locks    enable row level security;
alter table admins   enable row level security;   -- no policies: never readable from the site

drop policy if exists fx_read on fixtures;   create policy fx_read on fixtures for select using (true);
drop policy if exists fx_admin on fixtures;  create policy fx_admin on fixtures for all to authenticated using (i_am_admin()) with check (i_am_admin());

drop policy if exists pf_read on profiles;   create policy pf_read on profiles for select to authenticated using (true);
drop policy if exists pf_ins on profiles;    create policy pf_ins on profiles for insert to authenticated with check (id = auth.uid());
drop policy if exists pf_upd on profiles;    create policy pf_upd on profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists lg_read on leagues;    create policy lg_read on leagues for select to authenticated using (in_league(id));
drop policy if exists lg_upd on leagues;     create policy lg_upd on leagues for update to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
drop policy if exists lg_del on leagues;     create policy lg_del on leagues for delete to authenticated using (owner_id = auth.uid());

drop policy if exists mb_read on members;    create policy mb_read on members for select to authenticated using (in_league(league_id));
drop policy if exists mb_leave on members;   create policy mb_leave on members for delete to authenticated
  using (user_id = auth.uid() or exists (select 1 from leagues l where l.id = league_id and l.owner_id = auth.uid()));

drop policy if exists pr_read on preds;      create policy pr_read on preds for select using (pick_visible(fixture_id, user_id));
drop policy if exists pr_ins on preds;       create policy pr_ins on preds for insert to authenticated
  with check (user_id = auth.uid() and pick_open(fixture_id, user_id));
drop policy if exists pr_upd on preds;       create policy pr_upd on preds for update to authenticated
  using (user_id = auth.uid() and pick_open(fixture_id, user_id))
  with check (user_id = auth.uid() and pick_open(fixture_id, user_id));

drop policy if exists lk_read on locks;      create policy lk_read on locks for select to authenticated using (shares_league(auth.uid(), user_id));
drop policy if exists lk_ins on locks;       create policy lk_ins on locks for insert to authenticated with check (user_id = auth.uid());

grant execute on function create_league(text), join_league(text), am_i_admin() to authenticated;

-- ---------- site admin ----------
-- CHANGE THIS to your own email if different. Admins can add fixtures and enter scores.
insert into admins (email) values ('ethanbrown9825@gmail.com') on conflict do nothing;
