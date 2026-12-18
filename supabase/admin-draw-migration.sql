begin;

alter table public.participants
  alter column prize_id drop not null;

alter table public.participants
  add column if not exists display_name text,
  add column if not exists normalized_name text;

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

revoke all on public.event_settings, public.admin_users from anon, authenticated;

update public.event_settings
set draw_completed = case
      when exists (
        select 1 from public.participants
        where prize_id is not null
      ) then true
      else false
    end,
    drawn_at = case
      when exists (
        select 1 from public.participants
        where prize_id is not null
      ) then pg_catalog.now()
      else null
    end
where id = 1;

commit;
