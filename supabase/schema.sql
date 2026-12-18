create table if not exists public.prizes (
  id bigint generated always as identity primary key,
  name text not null unique,
  initial_stock integer not null check (initial_stock >= 0),
  remaining_stock integer not null check (remaining_stock >= 0 and remaining_stock <= initial_stock)
);

create table if not exists public.participants (
  id uuid primary key default gen_random_uuid(),
  display_name text not null,
  normalized_name text not null unique,
  prize_id bigint references public.prizes (id),
  created_at timestamptz not null default now()
);

alter table public.participants
  alter column prize_id drop not null;

alter table public.prizes enable row level security;
alter table public.participants enable row level security;

create table if not exists public.event_settings (
  id smallint primary key default 1 check (id = 1),
  registrations_open boolean not null default true,
  draw_completed boolean not null default false,
  drawn_at timestamptz
);

insert into public.event_settings (id)
values (1)
on conflict (id) do nothing;

create table if not exists public.admin_users (
  github_username text primary key,
  github_email text,
  created_at timestamptz not null default now()
);

alter table public.admin_users
  add column if not exists github_email text;

insert into public.admin_users (github_username)
values ('ugolopez')
on conflict (github_username) do nothing;

alter table public.event_settings enable row level security;
alter table public.admin_users enable row level security;

revoke all on public.prizes, public.participants, public.event_settings, public.admin_users from anon, authenticated;

insert into public.prizes (name, initial_stock, remaining_stock)
values
  ('Zaino', 1, 1),
  ('Felpa', 1, 1),
  ('Polo', 1, 1),
  ('T-shirt', 1, 1),
  ('Penna', 2, 2)
on conflict (name) do nothing;

create or replace function public.workshop_status()
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'remaining_gifts', (select coalesce(sum(p.remaining_stock), 0) from public.prizes as p),
    'participants_count', (select count(*) from public.participants),
    'total_gifts', (select coalesce(sum(p.initial_stock), 0) from public.prizes as p),
    'registrations_open', s.registrations_open,
    'draw_completed', s.draw_completed
  )
  from public.event_settings as s
  where s.id = 1;
$$;

create or replace function public.prize_list()
returns table(name text, quantity integer)
language sql
security definer
set search_path = ''
as $$
  select prize.name,
         case when settings.draw_completed then prize.remaining_stock else prize.initial_stock end
  from public.prizes as prize
  cross join public.event_settings as settings
  where settings.id = 1
    and (case when settings.draw_completed then prize.remaining_stock else prize.initial_stock end) > 0
  order by prize.name;
$$;

create or replace function public.register_participant(p_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_display_name text;
  v_normalized_name text;
  v_existing boolean := false;
  v_already_registered boolean := false;
begin
  v_display_name := btrim(regexp_replace(coalesce(p_name, ''), '[[:space:]]+', ' ', 'g'));
  v_normalized_name := lower(v_display_name);

  if char_length(v_display_name) < 2 or char_length(v_display_name) > 60 then
    raise exception 'Il nome deve contenere da 2 a 60 caratteri';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  if not exists (
    select 1 from public.event_settings
    where id = 1 and registrations_open and not draw_completed
  ) then
    raise exception 'Le iscrizioni sono chiuse';
  end if;

  select exists(
    select 1 from public.participants where normalized_name = v_normalized_name
  ) into v_existing;

  if v_existing then
    v_already_registered := true;
  else
    insert into public.participants (display_name, normalized_name)
    values (v_display_name, v_normalized_name);
  end if;

  return jsonb_build_object(
    'already_registered', v_already_registered,
    'participants_count', (select count(*) from public.participants),
    'total_gifts', (select coalesce(sum(initial_stock), 0) from public.prizes),
    'remaining_gifts', (select coalesce(sum(initial_stock), 0) from public.prizes),
    'registrations_open', true,
    'draw_completed', false
  );
end;
$$;

create or replace function public.participant_result(p_name text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'draw_completed', s.draw_completed,
    'gift_name', (
      select p.name
      from public.participants as attendee
      join public.prizes as p on p.id = attendee.prize_id
      where attendee.normalized_name = lower(btrim(regexp_replace(coalesce(p_name, ''), '[[:space:]]+', ' ', 'g')))
    )
  )
  from public.event_settings as s
  where s.id = 1;
$$;

create or replace function public.is_platform_admin()
returns boolean
language sql
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.admin_users as admin
    where auth.uid() is not null
      and lower(admin.github_username) = 'ugolopez'
      and lower(admin.github_username) in (
        lower(coalesce(auth.jwt()->'user_metadata'->>'user_name', '')),
        lower(coalesce(auth.jwt()->'user_metadata'->>'preferred_username', ''))
      )
      and lower(coalesce(admin.github_email, '')) = lower(coalesce(auth.jwt()->>'email', ''))
  );
$$;

grant select on public.participants to authenticated;

do $$
begin
  if not exists (
    select 1
    from pg_catalog.pg_policies
    where schemaname = 'public'
      and tablename = 'participants'
      and policyname = 'admin_realtime_participants_select'
  ) then
    create policy admin_realtime_participants_select
      on public.participants
      for select
      to authenticated
      using (public.is_platform_admin());
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_publication
    where pubname = 'supabase_realtime'
  ) then
    raise exception 'La pubblicazione Supabase Realtime non è disponibile';
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'participants'
  ) then
    alter publication supabase_realtime add table public.participants;
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1
    from pg_catalog.pg_policies
    where schemaname = 'realtime'
      and tablename = 'messages'
      and policyname = 'admin_receive_participant_changes'
  ) then
    create policy admin_receive_participant_changes
      on realtime.messages
      for select
      to authenticated
      using (
        realtime.topic() = 'participants'
        and public.is_platform_admin()
      );
  end if;
end;
$$;

create or replace function public.broadcast_participant_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform realtime.send(
    payload => '{}'::jsonb,
    event => 'participant_change',
    topic => 'participants',
    private => true
  );
  return null;
end;
$$;

drop trigger if exists participants_realtime_broadcast on public.participants;
create trigger participants_realtime_broadcast
after insert or update or delete on public.participants
for each row
execute function public.broadcast_participant_changes();

create or replace function public.admin_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  return (
    select jsonb_build_object(
      'participants_count', (select count(*) from public.participants),
      'total_gifts', (select coalesce(sum(initial_stock), 0) from public.prizes),
      'registrations_open', s.registrations_open,
      'draw_completed', s.draw_completed
    )
    from public.event_settings as s
    where s.id = 1
  );
end;
$$;

drop function if exists public.set_registration_state(boolean);

create or replace function public.set_registration_state(
  p_open boolean,
  p_clear_participants boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  if p_open is null or p_clear_participants is null then
    raise exception 'Stato delle iscrizioni non valido';
  end if;

  if p_clear_participants and not p_open then
    raise exception 'I partecipanti possono essere cancellati solo riaprendo le iscrizioni';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  if exists (
    select 1 from public.event_settings
    where id = 1 and draw_completed
  ) then
    raise exception 'Non è possibile modificare le iscrizioni dopo il sorteggio';
  end if;

  if p_open and p_clear_participants then
    delete from public.participants
    where id is not null;
    update public.prizes
    set remaining_stock = initial_stock
    where remaining_stock is distinct from initial_stock;
  end if;

  update public.event_settings
  set registrations_open = p_open
  where id = 1;

  return jsonb_build_object(
    'registrations_open', p_open,
    'participants_count', (select count(*) from public.participants)
  );
end;
$$;

create or replace function public.admin_results()
returns table(display_name text, gift_name text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  return query
  select attendee.display_name, prize.name
  from public.participants as attendee
  left join public.prizes as prize on prize.id = attendee.prize_id
  order by attendee.display_name;
end;
$$;

create or replace function public.run_draw()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_participants integer;
  v_units integer;
  v_assigned integer;
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  select count(*) into v_participants from public.participants;
  select coalesce(sum(initial_stock), 0) into v_units from public.prizes;

  if exists (
    select 1 from public.event_settings
    where id = 1 and draw_completed
  ) then
    raise exception 'Il sorteggio è già stato completato';
  end if;

  if v_participants = 0 then
    raise exception 'Non ci sono partecipanti da sorteggiare';
  end if;

  if exists (
    select 1 from public.event_settings
    where id = 1 and registrations_open
  ) then
    raise exception 'Chiudi le iscrizioni prima di effettuare il sorteggio';
  end if;

  if v_participants > v_units then
    raise exception 'Ci sono più partecipanti (%) dei premi disponibili (%)', v_participants, v_units;
  end if;

  update public.participants
  set prize_id = null
  where prize_id is not null;

  update public.prizes
  set remaining_stock = initial_stock
  where remaining_stock is distinct from initial_stock;

  with shuffled_participants as (
    select id, row_number() over (order by pg_catalog.random()) as rn
    from public.participants
  ),
  prize_units as (
    select prize.id as prize_id,
           row_number() over (order by pg_catalog.random()) as rn
    from public.prizes as prize
    cross join lateral pg_catalog.generate_series(1, prize.initial_stock) as unit
  )
  update public.participants as attendee
  set prize_id = unit.prize_id
  from shuffled_participants as shuffled
  join prize_units as unit on unit.rn = shuffled.rn
  where attendee.id = shuffled.id;

  get diagnostics v_assigned = row_count;

  update public.prizes as prize
  set remaining_stock = prize.initial_stock - (
    select count(*) from public.participants as attendee
    where attendee.prize_id = prize.id
  )
  where prize.remaining_stock is distinct from (
    prize.initial_stock - (
      select count(*) from public.participants as attendee
      where attendee.prize_id = prize.id
    )
  );

  update public.event_settings
  set registrations_open = false,
      draw_completed = true,
      drawn_at = pg_catalog.now()
  where id = 1;

  return jsonb_build_object(
    'assigned_count', v_assigned,
    'draw_completed', true,
    'warning', case
      when v_participants < v_units
      then 'Ci sono meno iscritti dei premi disponibili'
      else null
    end
  );
end;
$$;

create or replace function public.reset_workshop()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  if not exists (
    select 1 from public.event_settings
    where id = 1 and draw_completed
  ) then
    raise exception 'Il reset è disponibile solo dopo il sorteggio';
  end if;

  delete from public.participants
  where id is not null;

  update public.prizes
  set remaining_stock = initial_stock
  where remaining_stock is distinct from initial_stock;

  update public.event_settings
  set registrations_open = true,
      draw_completed = false,
      drawn_at = null
  where id = 1;

  return jsonb_build_object(
    'registrations_open', true,
    'draw_completed', false,
    'participants_count', 0
  );
end;
$$;

revoke all on function public.workshop_status() from public, anon, authenticated;
revoke all on function public.prize_list() from public, anon, authenticated;
revoke all on function public.register_participant(text) from public, anon, authenticated;
revoke all on function public.participant_result(text) from public, anon, authenticated;
revoke all on function public.is_platform_admin() from public, anon, authenticated;
revoke all on function public.admin_status() from public, anon, authenticated;
revoke all on function public.admin_results() from public, anon, authenticated;
revoke all on function public.run_draw() from public, anon, authenticated;
revoke all on function public.reset_workshop() from public, anon, authenticated;
revoke all on function public.set_registration_state(boolean, boolean) from public, anon, authenticated;
drop function if exists public.register_and_assign(text);
grant execute on function public.workshop_status() to anon, authenticated;
grant execute on function public.prize_list() to anon, authenticated;
grant execute on function public.register_participant(text) to anon, authenticated;
grant execute on function public.participant_result(text) to anon, authenticated;
grant execute on function public.admin_status() to authenticated;
grant execute on function public.admin_results() to authenticated;
grant execute on function public.run_draw() to authenticated;
grant execute on function public.reset_workshop() to authenticated;
grant execute on function public.set_registration_state(boolean, boolean) to authenticated;
