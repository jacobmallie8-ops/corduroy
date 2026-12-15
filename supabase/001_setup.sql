-- Corduroy database setup
-- Paste this whole file into Supabase: SQL Editor > New query > Run.
-- Run it once on a fresh project.
--
-- What it creates
--   profiles      one row per skier, private to them
--   ski_days      each logged day, private to the skier
--   crews         a group of friends with a join code
--   crew_members  who is in each crew (real skiers and the captain's guests)
--   crew_scores   one posted day per skier per crew day
--
-- The hidden leaderboard is enforced here on the server. Until the captain
-- reveals, the database only returns a skier's own score. Crews, members and
-- scores can only be created or changed through the functions at the bottom,
-- which check who is calling.

-------------------------------------------------------------------------------
-- Tables
-------------------------------------------------------------------------------

create table public.profiles (
  id          uuid primary key references auth.users (id) on delete cascade,
  nick        text not null default 'Skier' check (char_length(nick) between 1 and 24),
  units       text not null default 'imperial' check (units in ('imperial', 'metric')),
  height_cm   numeric check (height_cm between 90 and 240),
  weight_kg   numeric check (weight_kg between 20 and 250),
  age         int check (age between 5 and 100),
  ability     text check (ability in ('none', 'beginner', 'intermediate', 'expert', 'double', 'park')),
  gear        jsonb not null default '{}'::jsonb,
  resort_id   text,
  updated_at  timestamptz not null default now()
);

create table public.ski_days (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  day_date    date not null,
  resort_id   text not null,
  events      jsonb not null default '[]'::jsonb,
  summary     jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index ski_days_user_date on public.ski_days (user_id, day_date desc);

create table public.crews (
  code         text primary key check (code ~ '^[A-Z0-9]{5}$'),
  name         text not null check (char_length(name) between 1 and 40),
  mode         text not null check (mode in ('individual', 'captain')),
  captain_id   uuid not null references auth.users (id) on delete cascade,
  resort_id    text not null,
  round        int not null default 1 check (round >= 1),
  status       text not null default 'open' check (status in ('open', 'revealed')),
  created_at   timestamptz not null default now(),
  revealed_at  timestamptz
);
create index crews_captain on public.crews (captain_id);

create table public.crew_members (
  crew_code  text not null references public.crews (code) on delete cascade,
  member_id  text not null,               -- the skier's user id, or g_... for a guest
  user_id    uuid references auth.users (id) on delete cascade,  -- empty for guests
  nick       text not null check (char_length(nick) between 1 and 24),
  guest      boolean not null default false,
  weight_kg  numeric check (weight_kg between 20 and 250),
  age        int check (age between 5 and 100),
  ability    text check (ability in ('none', 'beginner', 'intermediate', 'expert', 'double', 'park')),
  joined_at  timestamptz not null default now(),
  primary key (crew_code, member_id),
  check ((guest and user_id is null) or (not guest and user_id is not null and member_id = user_id::text))
);
create index crew_members_user on public.crew_members (user_id);

create table public.crew_scores (
  crew_code  text not null,
  round      int not null,
  member_id  text not null,
  strain     numeric not null check (strain between 0 and 100),
  kcal       numeric not null default 0 check (kcal >= 0),
  vert_m     numeric not null default 0 check (vert_m >= 0),
  dist_m     numeric not null default 0 check (dist_m >= 0),
  runs       int not null default 0 check (runs >= 0),
  detail     jsonb not null default '{}'::jsonb,   -- time split, levels, strain curve
  posted_by  uuid not null references auth.users (id) on delete cascade,
  posted_at  timestamptz not null default now(),
  primary key (crew_code, round, member_id),
  foreign key (crew_code, member_id) references public.crew_members (crew_code, member_id) on delete cascade
);

-------------------------------------------------------------------------------
-- Helpers used by the access rules
-------------------------------------------------------------------------------

create function public.is_crew_member(p_code text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.crew_members m
    where m.crew_code = p_code and m.user_id = (select auth.uid())
  );
$$;

create function public.can_see_score(p_code text, p_round int, p_member text, p_by uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.crews c
    join public.crew_members m on m.crew_code = c.code and m.user_id = (select auth.uid())
    where c.code = p_code
      and (
        p_member = (select auth.uid())::text      -- my own score
        or p_by = (select auth.uid())             -- a score I posted (captain mode)
        or p_round < c.round                      -- an earlier crew day
        or (p_round = c.round and c.status = 'revealed')
      )
  );
$$;

-------------------------------------------------------------------------------
-- Access rules (row level security)
-------------------------------------------------------------------------------

alter table public.profiles     enable row level security;
alter table public.ski_days     enable row level security;
alter table public.crews        enable row level security;
alter table public.crew_members enable row level security;
alter table public.crew_scores  enable row level security;

-- Profiles and days: only the owner.
create policy "own profile read"   on public.profiles for select to authenticated using (id = (select auth.uid()));
create policy "own profile update" on public.profiles for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

create policy "own days read"   on public.ski_days for select to authenticated using (user_id = (select auth.uid()));
create policy "own days add"    on public.ski_days for insert to authenticated with check (user_id = (select auth.uid()));
create policy "own days change" on public.ski_days for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "own days remove" on public.ski_days for delete to authenticated using (user_id = (select auth.uid()));

-- Crews: members can see their crews. Only the captain can delete one.
create policy "members see crew"    on public.crews for select to authenticated using (public.is_crew_member(code));
create policy "captain deletes crew" on public.crews for delete to authenticated using (captain_id = (select auth.uid()));

-- Members: crewmates can see each other. You can rename or remove yourself.
-- The captain can remove anyone except themself.
create policy "crewmates see members" on public.crew_members for select to authenticated using (public.is_crew_member(crew_code));
create policy "rename myself" on public.crew_members for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "leave or remove" on public.crew_members for delete to authenticated using (
  (user_id = (select auth.uid()) and not exists (select 1 from public.crews c where c.code = crew_code and c.captain_id = (select auth.uid())))
  or exists (select 1 from public.crews c where c.code = crew_code and c.captain_id = (select auth.uid()) and member_id <> (select auth.uid())::text)
);

-- Scores: hidden until the reveal. Writes go through post_score().
create policy "scores after reveal" on public.crew_scores for select to authenticated
  using (public.can_see_score(crew_code, round, member_id, posted_by));

-------------------------------------------------------------------------------
-- New skier: create an empty profile at sign up
-------------------------------------------------------------------------------

create function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id) values (new.id) on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-------------------------------------------------------------------------------
-- Crew actions
-------------------------------------------------------------------------------

-- Create a crew and join it as captain. Returns the join code.
create function public.create_crew(
  p_name text, p_mode text, p_resort_id text,
  p_nick text, p_weight_kg numeric default null, p_age int default null, p_ability text default null)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_code text;
  v_abc constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  i int;
begin
  if v_uid is null then raise exception 'sign_in_required'; end if;
  if (select count(*) from public.crews where captain_id = v_uid) >= 25 then
    raise exception 'too_many_crews';
  end if;
  loop
    v_code := '';
    for i in 1..5 loop
      v_code := v_code || substr(v_abc, 1 + floor(random() * length(v_abc))::int, 1);
    end loop;
    exit when not exists (select 1 from public.crews where code = v_code);
  end loop;
  insert into public.crews (code, name, mode, captain_id, resort_id)
    values (v_code, btrim(p_name), p_mode, v_uid, p_resort_id);
  insert into public.crew_members (crew_code, member_id, user_id, nick, guest, weight_kg, age, ability)
    values (v_code, v_uid::text, v_uid, btrim(p_nick), false, p_weight_kg, p_age, p_ability);
  return v_code;
end;
$$;

-- Join a crew by its code. Joining again just updates your details.
create function public.join_crew(
  p_code text, p_nick text, p_weight_kg numeric default null, p_age int default null, p_ability text default null)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_code text := upper(btrim(p_code));
begin
  if v_uid is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from public.crews where code = v_code) then
    raise exception 'crew_not_found';
  end if;
  if not exists (select 1 from public.crew_members where crew_code = v_code and user_id = v_uid)
     and (select count(*) from public.crew_members where crew_code = v_code) >= 30 then
    raise exception 'crew_full';
  end if;
  insert into public.crew_members (crew_code, member_id, user_id, nick, guest, weight_kg, age, ability)
    values (v_code, v_uid::text, v_uid, btrim(p_nick), false, p_weight_kg, p_age, p_ability)
    on conflict (crew_code, member_id) do update
      set nick = excluded.nick, weight_kg = excluded.weight_kg, age = excluded.age, ability = excluded.ability;
  return v_code;
end;
$$;

-- Captain mode: add a guest skier who has no account. Returns the guest's member id.
create function public.add_guest(
  p_code text, p_nick text, p_weight_kg numeric, p_age int, p_ability text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_id text := 'g_' || substr(md5(random()::text || clock_timestamp()::text), 1, 10);
begin
  if not exists (select 1 from public.crews where code = p_code and captain_id = v_uid and mode = 'captain') then
    raise exception 'captain_only';
  end if;
  if (select count(*) from public.crew_members where crew_code = p_code) >= 30 then
    raise exception 'crew_full';
  end if;
  insert into public.crew_members (crew_code, member_id, user_id, nick, guest, weight_kg, age, ability)
    values (p_code, v_id, null, btrim(p_nick), true, p_weight_kg, p_age, p_ability);
  return v_id;
end;
$$;

-- Post a day for the current crew day. You can post for yourself. In captain
-- mode the captain can post for anyone in the crew. Locked after the reveal.
create function public.post_score(
  p_code text, p_member_id text, p_strain numeric, p_kcal numeric, p_vert_m numeric,
  p_dist_m numeric, p_runs int, p_detail jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  c public.crews;
begin
  select * into c from public.crews where code = p_code;
  if not found or not public.is_crew_member(p_code) then raise exception 'not_in_crew'; end if;
  if not exists (select 1 from public.crew_members where crew_code = p_code and member_id = p_member_id) then
    raise exception 'unknown_member';
  end if;
  if p_member_id <> v_uid::text and not (c.mode = 'captain' and c.captain_id = v_uid) then
    raise exception 'not_allowed';
  end if;
  if c.status <> 'open' then raise exception 'already_revealed'; end if;
  if pg_column_size(p_detail) > 20000 then raise exception 'detail_too_large'; end if;
  insert into public.crew_scores (crew_code, round, member_id, strain, kcal, vert_m, dist_m, runs, detail, posted_by)
    values (p_code, c.round, p_member_id, p_strain, p_kcal, p_vert_m, p_dist_m, p_runs, coalesce(p_detail, '{}'::jsonb), v_uid)
    on conflict (crew_code, round, member_id) do update
      set strain = excluded.strain, kcal = excluded.kcal, vert_m = excluded.vert_m, dist_m = excluded.dist_m,
          runs = excluded.runs, detail = excluded.detail, posted_by = excluded.posted_by, posted_at = now();
end;
$$;

-- Who has posted for the current crew day, without showing any scores.
create function public.crew_progress(p_code text)
returns table (member_id text, posted boolean)
language sql stable security definer set search_path = '' as $$
  select m.member_id,
         exists (select 1 from public.crew_scores s
                 where s.crew_code = m.crew_code and s.member_id = m.member_id and s.round = c.round)
  from public.crew_members m
  join public.crews c on c.code = m.crew_code
  where m.crew_code = p_code and public.is_crew_member(p_code);
$$;

-- Captain reveals the leaderboard. Needs at least two posted days.
create function public.reveal_crew(p_code text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  c public.crews;
begin
  select * into c from public.crews where code = p_code and captain_id = auth.uid() for update;
  if not found then raise exception 'captain_only'; end if;
  if c.status = 'revealed' then return; end if;
  if (select count(*) from public.crew_scores where crew_code = p_code and round = c.round) < 2 then
    raise exception 'need_two_scores';
  end if;
  update public.crews set status = 'revealed', revealed_at = now() where code = p_code;
end;
$$;

-- Captain starts the next crew day.
create function public.next_crew_day(p_code text)
returns int language plpgsql security definer set search_path = '' as $$
declare
  c public.crews;
begin
  select * into c from public.crews where code = p_code and captain_id = auth.uid() for update;
  if not found then raise exception 'captain_only'; end if;
  if c.status <> 'revealed' then raise exception 'reveal_first'; end if;
  update public.crews set round = round + 1, status = 'open', revealed_at = null where code = p_code;
  return c.round + 1;
end;
$$;

-------------------------------------------------------------------------------
-- Permissions: signed-in skiers only
-------------------------------------------------------------------------------

revoke all on public.profiles, public.ski_days, public.crews, public.crew_members, public.crew_scores
  from anon, authenticated;
revoke execute on all functions in schema public from public, anon, authenticated;

grant select, update on public.profiles to authenticated;
grant select, insert, update, delete on public.ski_days to authenticated;
grant select, delete on public.crews to authenticated;
grant select, delete on public.crew_members to authenticated;
grant update (nick, weight_kg, age, ability) on public.crew_members to authenticated;
grant select on public.crew_scores to authenticated;

grant execute on function
  public.is_crew_member(text),
  public.can_see_score(text, int, text, uuid),
  public.create_crew(text, text, text, text, numeric, int, text),
  public.join_crew(text, text, numeric, int, text),
  public.add_guest(text, text, numeric, int, text),
  public.post_score(text, text, numeric, numeric, numeric, numeric, int, jsonb),
  public.crew_progress(text),
  public.reveal_crew(text),
  public.next_crew_day(text)
to authenticated;

-------------------------------------------------------------------------------
-- Live updates for crews (the reveal, new members, who has posted)
-------------------------------------------------------------------------------

alter publication supabase_realtime add table public.crews, public.crew_members, public.crew_scores;
