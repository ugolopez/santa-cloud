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
  prize_id bigint not null references public.prizes (id),
  created_at timestamptz not null default now()
);

alter table public.prizes enable row level security;
alter table public.participants enable row level security;

revoke all on public.prizes, public.participants from anon, authenticated;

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
    'remaining_gifts', coalesce(sum(p.remaining_stock), 0),
    'participants_count', (select count(*) from public.participants),
    'total_gifts', coalesce(sum(p.initial_stock), 0)
  )
  from public.prizes as p;
$$;

create or replace function public.register_and_assign(p_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_display_name text;
  v_normalized_name text;
  v_prize_id bigint;
  v_prize_name text;
  v_remaining integer;
  v_total integer;
  v_draw integer;
  v_existing_prize text;
  v_already_registered boolean := false;
begin
  v_display_name := btrim(regexp_replace(coalesce(p_name, ''), '[[:space:]]+', ' ', 'g'));
  v_normalized_name := lower(v_display_name);

  if char_length(v_display_name) < 2 or char_length(v_display_name) > 60 then
    raise exception 'Il nome deve contenere da 2 a 60 caratteri.';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  select p.name
  into v_existing_prize
  from public.participants as attendee
  join public.prizes as p on p.id = attendee.prize_id
  where attendee.normalized_name = v_normalized_name;

  if found then
    v_prize_name := v_existing_prize;
    v_already_registered := true;
  else
    select coalesce(sum(p.remaining_stock), 0)::integer
    into v_total
    from public.prizes as p;

    if v_total = 0 then
      raise exception 'I regali sono esauriti.';
    end if;

    v_draw := floor(pg_catalog.random() * v_total)::integer + 1;

    select available.id, available.name
    into v_prize_id, v_prize_name
    from (
      select
        p.id,
        p.name,
        sum(p.remaining_stock) over (order by p.id) as cumulative_stock
      from public.prizes as p
      where p.remaining_stock > 0
    ) as available
    where available.cumulative_stock >= v_draw
    order by available.cumulative_stock
    limit 1;

    update public.prizes
    set remaining_stock = remaining_stock - 1
    where id = v_prize_id;

    insert into public.participants (display_name, normalized_name, prize_id)
    values (v_display_name, v_normalized_name, v_prize_id);
  end if;

  select coalesce(sum(p.remaining_stock), 0)::integer
  into v_remaining
  from public.prizes as p;

  select coalesce(sum(p.initial_stock), 0)::integer
  into v_total
  from public.prizes as p;

  return jsonb_build_object(
    'gift_name', v_prize_name,
    'already_registered', v_already_registered,
    'remaining_gifts', v_remaining,
    'participants_count', (select count(*) from public.participants),
    'total_gifts', v_total
  );
end;
$$;

revoke all on function public.workshop_status() from public, anon, authenticated;
revoke all on function public.register_and_assign(text) from public, anon, authenticated;
grant execute on function public.workshop_status() to anon, authenticated;
grant execute on function public.register_and_assign(text) to anon, authenticated;
