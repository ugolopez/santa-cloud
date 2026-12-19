create extension if not exists pg_net with schema extensions;

create table if not exists public.prizes (
  id bigint generated always as identity primary key,
  name text not null unique,
  description text,
  image_path text,
  initial_stock integer not null check (initial_stock >= 0),
  remaining_stock integer not null check (remaining_stock >= 0 and remaining_stock <= initial_stock)
);

alter table public.prizes add column if not exists description text;
alter table public.prizes add column if not exists image_path text;

create table if not exists public.participants (
  id uuid primary key default gen_random_uuid(),
  display_name text not null,
  normalized_name text not null unique,
  prize_id bigint references public.prizes (id),
  prize_claim_status text,
  forfeited_prize_id bigint references public.prizes (id),
  forfeiture_resolution text,
  forfeiture_replacement_id uuid references public.participants (id) on delete set null,
  created_at timestamptz not null default now()
);

alter table public.participants
  add column if not exists prize_claim_status text;
alter table public.participants
  add column if not exists forfeited_prize_id bigint references public.prizes (id);
alter table public.participants
  add column if not exists forfeiture_resolution text;
alter table public.participants
  add column if not exists forfeiture_replacement_id uuid references public.participants (id) on delete set null;
update public.participants
set prize_claim_status = case when prize_id is null then 'not_applicable' else 'pending' end
where prize_claim_status is null;
alter table public.participants
  alter column prize_claim_status set default 'not_applicable',
  alter column prize_claim_status set not null;
alter table public.participants
  drop constraint if exists participants_prize_claim_status_check;
alter table public.participants
  add constraint participants_prize_claim_status_check
  check (prize_claim_status in ('not_applicable', 'pending', 'collected', 'forfeited'));
alter table public.participants
  drop constraint if exists participants_forfeiture_resolution_check;
alter table public.participants
  add constraint participants_forfeiture_resolution_check
  check (forfeiture_resolution in ('available', 'reassigned'));

create table if not exists public.participant_contacts (
  participant_id uuid primary key references public.participants (id) on delete cascade,
  auth_user_id uuid not null unique references auth.users (id) on delete cascade,
  normalized_email text not null unique,
  created_at timestamptz not null default now()
);

create table if not exists public.participant_notification_outbox (
  id bigint generated always as identity primary key,
  event_type text not null,
  recipient_email text not null,
  participant_name text not null,
  prize_name text,
  prize_description text,
  prize_quantity integer,
  prize_image_path text,
  prize_list text,
  request_id bigint,
  cancelled_at timestamptz,
  attempts integer not null default 0,
  last_error text,
  created_at timestamptz not null default now()
);

alter table public.participant_notification_outbox
  add column if not exists prize_name text;
alter table public.participant_notification_outbox
  add column if not exists prize_description text;
alter table public.participant_notification_outbox
  add column if not exists prize_quantity integer;
alter table public.participant_notification_outbox
  add column if not exists prize_image_path text;
alter table public.participant_notification_outbox
  add column if not exists prize_list text;
alter table public.participant_notification_outbox
  add column if not exists cancelled_at timestamptz;
alter table public.participant_notification_outbox
  drop constraint if exists participant_notification_outbox_event_type_check;
alter table public.participant_notification_outbox
  add constraint participant_notification_outbox_event_type_check
  check (event_type in ('registration_confirmed', 'registration_closed', 'registration_reopened', 'participant_removed', 'workshop_reset', 'draw_result', 'prize_assignment_corrected', 'prize_collected', 'prize_forfeited', 'prize_collection_corrected', 'prize_added', 'prize_modified', 'prize_removed'));

create table if not exists public.participant_email_request_limits (
  normalized_email text primary key,
  last_requested_at timestamptz not null default now()
);

alter table public.participants
  alter column prize_id drop not null;

alter table public.prizes enable row level security;
alter table public.participants enable row level security;
alter table public.participant_contacts enable row level security;
alter table public.participant_notification_outbox enable row level security;
alter table public.participant_email_request_limits enable row level security;

create table if not exists public.event_settings (
  id smallint primary key default 1 check (id = 1),
  registrations_open boolean not null default false,
  draw_completed boolean not null default false,
  drawn_at timestamptz
);

alter table public.event_settings alter column registrations_open set default false;

insert into public.event_settings (id)
values (1)
on conflict (id) do nothing;

create or replace function public.escape_html(p_text text)
returns text
language sql
immutable
strict
set search_path = ''
as $$
  select replace(
    replace(
      replace(
        replace(
          replace(coalesce(p_text, ''), '&', '&amp;'),
          '<', '&lt;'
        ),
        '>', '&gt;'
      ),
      '"', '&quot;'
    ),
    '''', '&#39;'
  );
$$;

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

create or replace function public.send_participant_notification(p_notification_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_notification record;
  v_api_key text;
  v_from text;
  v_supabase_url text;
  v_request_id bigint;
  v_subject text;
  v_message text;
  v_html_message text;
  v_prize_description text;
  v_prize_quantity text;
  v_prize_image text;
  v_prize_image_url text;
  v_prize_table_html text;
  v_prize_list_html text;
begin
  select *
  into v_notification
  from public.participant_notification_outbox
  where id = p_notification_id
  for update;

  if not found then
    return;
  end if;

  if v_notification.request_id is not null or v_notification.cancelled_at is not null then
    return;
  end if;

  begin
    select
      max(secret.decrypted_secret) filter (where secret.name = 'resend_api_key'),
      max(secret.decrypted_secret) filter (where secret.name = 'notification_from'),
      max(secret.decrypted_secret) filter (where secret.name = 'supabase_url')
    into v_api_key, v_from, v_supabase_url
    from vault.decrypted_secrets as secret
    where secret.name in ('resend_api_key', 'notification_from', 'supabase_url');
  exception
    when undefined_table or invalid_schema_name then
      update public.participant_notification_outbox
      set attempts = attempts + 1,
          last_error = 'Abilita Supabase Vault e configura i segreti email'
      where id = p_notification_id;
      return;
  end;

  if coalesce(v_api_key, '') = '' or coalesce(v_from, '') = '' then
    update public.participant_notification_outbox
    set attempts = attempts + 1,
        last_error = 'Configura i segreti resend_api_key e notification_from in Supabase Vault'
    where id = p_notification_id;
    return;
  end if;

  if coalesce(v_supabase_url, '') = '' then
    begin
      v_supabase_url := regexp_replace(
        coalesce(auth.jwt()->>'iss', ''),
        '/auth/v1/?$',
        ''
      );
      if v_supabase_url !~ '^https://[^/]+$' then
        v_supabase_url := null;
      end if;
    exception
      when undefined_function or undefined_table then
        v_supabase_url := null;
    end;
  end if;

  v_prize_description := case
    when nullif(btrim(coalesce(v_notification.prize_description, '')), '') is null
      then ''
    else E'\nDescrizione: ' || v_notification.prize_description
  end;
  v_prize_quantity := case
    when v_notification.prize_quantity is null
      then ''
    else E'\nQuantità: ' || v_notification.prize_quantity::text
  end;
  v_prize_image := case
    when nullif(v_notification.prize_image_path, '') is null
      then ''
    when coalesce(v_supabase_url, '') <> ''
      then E'\nFoto: ' || rtrim(v_supabase_url, '/') || '/storage/v1/object/public/prize-images/' || v_notification.prize_image_path
    else E'\nFoto: ' || v_notification.prize_image_path
  end;

  v_prize_image_url := case
    when nullif(v_notification.prize_image_path, '') is null
      then null
    when coalesce(v_supabase_url, '') <> ''
      then rtrim(v_supabase_url, '/') || '/storage/v1/object/public/prize-images/' || v_notification.prize_image_path
    else null
  end;

  v_prize_table_html := '';
  if v_notification.prize_name is not null then
    v_prize_table_html :=
      '<table role="presentation" width="100%" cellpadding="12" cellspacing="0" style="border-collapse:collapse;background:#f7faf8;border:1px solid #d8e4df;border-radius:8px;margin:16px 0">' ||
      '<tr>' ||
      '<td width="140" align="center" valign="middle">' ||
      case
        when v_prize_image_url is not null
          then '<img src="' || public.escape_html(v_prize_image_url) || '" width="120" height="120" alt="" style="display:block;width:120px;height:120px;object-fit:cover;border-radius:8px">'
        else '<span style="display:block;width:120px;height:120px;line-height:120px;background:#eef3f0;color:#64746b;text-align:center;border-radius:8px">Nessuna foto</span>'
      end ||
      '</td>' ||
      '<td valign="middle">' ||
      '<strong style="font-size:16px">' || public.escape_html(v_notification.prize_name) || '</strong>' ||
      case
        when nullif(v_notification.prize_description, '') is not null
          then '<br><span>' || public.escape_html(v_notification.prize_description) || '</span>'
        else ''
      end ||
      '<br><span><strong>Quantità assegnata:</strong> ' ||
      case
        when v_notification.event_type in ('registration_confirmed', 'prize_added', 'prize_modified', 'prize_removed')
          then coalesce(v_notification.prize_quantity::text, '1')
        else '1'
      end ||
      '</span></td></tr></table>';
  end if;

  select coalesce(string_agg(
    '<tr>' ||
    '<td width="140" align="center" valign="middle">' ||
    case
      when prize.image_path is not null and coalesce(v_supabase_url, '') <> ''
        then '<img src="' || public.escape_html(rtrim(v_supabase_url, '/') || '/storage/v1/object/public/prize-images/' || prize.image_path) || '" width="120" height="120" alt="" style="display:block;width:120px;height:120px;object-fit:cover;border-radius:8px">'
      else '<span style="display:block;width:120px;height:120px;line-height:120px;background:#eef3f0;color:#64746b;text-align:center;border-radius:8px">Nessuna foto</span>'
    end ||
    '</td>' ||
    '<td valign="middle"><strong>' || public.escape_html(prize.name) || '</strong></td>' ||
    '<td valign="middle">' ||
    case when prize.description is not null then public.escape_html(prize.description) else '—' end ||
    '</td>' ||
    '<td valign="middle" align="center">' || prize.initial_stock::text || '</td></tr>',
    ''
    order by prize.name
  ), '')
  into v_prize_list_html
  from public.prizes as prize
  where prize.initial_stock > 0;

  case v_notification.event_type
    when 'prize_collected' then
      v_subject := 'Premio ritirato — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nIl ritiro del premio ' || v_notification.prize_name || E' è stato registrato. Grazie per aver partecipato a Santa Cloud.';
    when 'prize_forfeited' then
      v_subject := 'Aggiornamento sul tuo premio — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nIl premio ' || v_notification.prize_name || E' risulta non ritirato oppure rinunciato. Il diritto al premio è quindi decaduto. Grazie per aver partecipato a Santa Cloud.';
    when 'prize_collection_corrected' then
      v_subject := 'Correzione del ritiro — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nLa registrazione del ritiro del premio ' || v_notification.prize_name || E' era errata ed è stata corretta. Il premio risulta nuovamente in attesa di ritiro.';
    when 'prize_assignment_corrected' then
      v_subject := 'Correzione del risultato — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nA causa di un errore nella gestione del sorteggio, il premio ' || v_notification.prize_name || E' ti era stato assegnato per errore. L’assegnazione è stata annullata e al momento non risulti vincitore. Ci scusiamo per l’inconveniente.';
    when 'draw_result' then
      if v_notification.prize_name is null then
        v_subject := 'Esito del sorteggio — Santa Cloud';
        v_message := 'Ciao ' || v_notification.participant_name || E'\n\nIl sorteggio è concluso. Per il momento non hai vinto un premio.\n\nAttendi qualche minuto: se un premio non viene ritirato o qualcuno vi rinuncia, potresti essere ripescato/a. In tal caso riceverai un’altra email con il premio assegnato.\n\nGrazie per aver partecipato a Santa Cloud.';
      else
        v_subject := 'Complimenti, hai vinto! — Santa Cloud';
        v_message := 'Ciao ' || v_notification.participant_name || E'\n\nComplimenti! Hai vinto il seguente premio:\n\nNome: ' || v_notification.prize_name || v_prize_description || E'\nQuantità assegnata: 1' || v_prize_image || E'\n\nRitira il premio entro 5 minuti dalla ricezione di questa email. Trascorso il termine, perderai il diritto al premio.\n\nGrazie per aver partecipato a Santa Cloud.';
      end if;
    when 'registration_confirmed' then
      v_subject := 'Iscrizione confermata — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nLa tua iscrizione a Santa Cloud è stata confermata. Il nome assegnato alla tua iscrizione è "' || v_notification.participant_name || E'".\nConservalo per identificare la tua partecipazione e il risultato del sorteggio.';
      if coalesce(v_notification.prize_list, '') <> '' then
        v_message := v_message || E'\n\nPremi in palio:\n' || v_notification.prize_list;
      else
        v_message := v_message || E'\n\nAl momento non ci sono premi in palio.';
      end if;
    when 'registration_closed' then
      v_subject := 'Iscrizioni chiuse — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nLe iscrizioni al sorteggio sono state chiuse';
    when 'registration_reopened' then
      v_subject := 'Iscrizioni riaperte — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nLe iscrizioni sono state riaperte e la tua iscrizione è stata mantenuta';
    when 'participant_removed' then
      v_subject := 'Aggiornamento iscrizione — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nLa tua iscrizione è stata rimossa dall’amministratore.\n\nPer informazioni, scrivi a cloud@santa.ugolopez.it.\n\nGrazie per aver partecipato a Santa Cloud.';
    when 'workshop_reset' then
      v_subject := 'La lotteria è terminata — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nLa lotteria è terminata e l’evento è stato resettato.\n\nGrazie per aver partecipato a Santa Cloud.';
    when 'prize_added' then
      v_subject := 'Nuovo premio aggiunto — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nÈ stato aggiunto un nuovo premio:\n\nNome: ' || v_notification.prize_name || v_prize_description || v_prize_quantity || v_prize_image;
      if coalesce(v_notification.prize_list, '') <> '' then
        v_message := v_message || E'\n\nLista aggiornata dei premi:\n' || v_notification.prize_list;
      end if;
    when 'prize_modified' then
      v_subject := 'Premio modificato — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nUn premio è stato modificato. Nuovi dettagli:\n\nNome: ' || v_notification.prize_name || v_prize_description || v_prize_quantity || v_prize_image;
      if coalesce(v_notification.prize_list, '') <> '' then
        v_message := v_message || E'\n\nLista aggiornata dei premi:\n' || v_notification.prize_list;
      end if;
    when 'prize_removed' then
      v_subject := 'Premio rimosso — Santa Cloud';
      v_message := 'Ciao ' || v_notification.participant_name || E'\n\nÈ stato rimosso il premio:\n\nNome: ' || v_notification.prize_name || v_prize_description || v_prize_quantity || v_prize_image;
      if coalesce(v_notification.prize_list, '') <> '' then
        v_message := v_message || E'\n\nLista aggiornata dei premi:\n' || v_notification.prize_list;
      else
        v_message := v_message || E'\n\nAl momento non ci sono altri premi in palio.';
      end if;
    else
      raise exception 'Tipo di notifica non riconosciuto';
  end case;

  v_html_message :=
    '<!doctype html><html><body style="margin:0;padding:24px;background:#f2f5f3;font-family:Arial,sans-serif;color:#123c35">' ||
    '<div style="max-width:640px;margin:0 auto;background:#ffffff;padding:24px;border-radius:12px">' ||
    '<p>' || replace(public.escape_html(v_message), E'\n', '<br>') || '</p>';

  if v_notification.event_type = 'registration_confirmed' then
    v_html_message :=
      '<!doctype html><html><body style="margin:0;padding:24px;background:#f2f5f3;font-family:Arial,sans-serif;color:#123c35">' ||
      '<div style="max-width:640px;margin:0 auto;background:#ffffff;padding:24px;border-radius:12px">' ||
      '<p>Ciao ' || public.escape_html(v_notification.participant_name) || ',</p>' ||
      '<p>La tua iscrizione a Santa Cloud è stata confermata. Il nome assegnato alla tua iscrizione è <strong>' ||
      public.escape_html(v_notification.participant_name) ||
      '</strong>. Conservalo per identificare la tua partecipazione e il risultato del sorteggio.</p>' ||
      '<h2 style="font-size:18px;margin-bottom:8px">Premi in palio</h2>' ||
      case
        when v_prize_list_html <> ''
          then '<table role="presentation" width="100%" cellpadding="10" cellspacing="0" style="border-collapse:collapse;border:1px solid #d8e4df"><thead><tr style="background:#123c35;color:#f0d8a6"><th align="left">Foto</th><th align="left">Premio</th><th align="left">Descrizione</th><th align="left">Quantità</th></tr></thead><tbody>' || v_prize_list_html || '</tbody></table>'
        else '<p>Al momento non ci sono premi in palio.</p>'
      end ||
      '</div></body></html>';
  elsif v_notification.event_type = 'draw_result' and v_notification.prize_name is not null then
    v_html_message :=
      '<!doctype html><html><body style="margin:0;padding:24px;background:#f2f5f3;font-family:Arial,sans-serif;color:#123c35">' ||
      '<div style="max-width:640px;margin:0 auto;background:#ffffff;padding:24px;border-radius:12px">' ||
      '<p>Ciao ' || public.escape_html(v_notification.participant_name) || ',</p>' ||
      '<h1 style="color:#123c35;font-size:24px">Complimenti, hai vinto!</h1>' ||
      v_prize_table_html ||
      '<p><strong>Ritira il premio entro 5 minuti dalla ricezione di questa email.</strong><br>Trascorso il termine, perderai il diritto al premio.</p>' ||
      '<p>Grazie per aver partecipato a Santa Cloud.</p>' ||
      '</div></body></html>';
  elsif v_notification.event_type in (
    'prize_collected',
    'prize_forfeited',
    'prize_collection_corrected',
    'prize_assignment_corrected'
  ) then
    v_html_message :=
      '<!doctype html><html><body style="margin:0;padding:24px;background:#f2f5f3;font-family:Arial,sans-serif;color:#123c35">' ||
      '<div style="max-width:640px;margin:0 auto;background:#ffffff;padding:24px;border-radius:12px">' ||
      '<p>Ciao ' || public.escape_html(v_notification.participant_name) || ',</p>' ||
      case
        when v_notification.event_type = 'prize_collected' then '<h1 style="color:#123c35;font-size:24px">Ritiro registrato</h1>'
        when v_notification.event_type = 'prize_forfeited' then '<h1 style="color:#123c35;font-size:24px">Aggiornamento sul premio</h1>'
        when v_notification.event_type = 'prize_collection_corrected' then '<h1 style="color:#123c35;font-size:24px">Ritiro corretto</h1>'
        else '<h1 style="color:#123c35;font-size:24px">Assegnazione corretta</h1>'
      end ||
      v_prize_table_html ||
      '<p>' || replace(public.escape_html(
        case
          when v_notification.event_type = 'prize_collected' then 'Il ritiro del premio è stato registrato.'
          when v_notification.event_type = 'prize_forfeited' then 'Il premio risulta non ritirato oppure rinunciato.'
          when v_notification.event_type = 'prize_collection_corrected' then 'La registrazione del ritiro è stata corretta.'
          else 'L’assegnazione è stata corretta.'
        end
      ), E'\n', '<br>') || '</p>' ||
      '<p>Grazie per aver partecipato a Santa Cloud.</p>' ||
      '</div></body></html>';
  elsif v_notification.event_type in ('prize_added', 'prize_modified', 'prize_removed') then
    v_html_message :=
      '<!doctype html><html><body style="margin:0;padding:24px;background:#f2f5f3;font-family:Arial,sans-serif;color:#123c35">' ||
      '<div style="max-width:640px;margin:0 auto;background:#ffffff;padding:24px;border-radius:12px">' ||
      '<p>Ciao ' || public.escape_html(v_notification.participant_name) || ',</p>' ||
      case
        when v_notification.event_type = 'prize_added' then '<p>È stato aggiunto un nuovo premio.</p>'
        when v_notification.event_type = 'prize_modified' then '<p>Un premio è stato modificato. Ecco i nuovi dettagli.</p>'
        else '<p>È stato rimosso il seguente premio.</p>'
      end ||
      v_prize_table_html ||
      '<h2 style="font-size:18px;margin-bottom:8px">Lista aggiornata dei premi</h2>' ||
      case
        when v_prize_list_html <> ''
          then '<table role="presentation" width="100%" cellpadding="10" cellspacing="0" style="border-collapse:collapse;border:1px solid #d8e4df"><thead><tr style="background:#123c35;color:#f0d8a6"><th align="left">Foto</th><th align="left">Premio</th><th align="left">Descrizione</th><th align="left">Quantità</th></tr></thead><tbody>' || v_prize_list_html || '</tbody></table>'
        else '<p>Al momento non ci sono altri premi in palio.</p>'
      end ||
      '</div></body></html>';
  else
    v_html_message := v_html_message || '</div></body></html>';
  end if;

  begin
    v_request_id := net.http_post(
      url := 'https://api.resend.com/emails',
      body := jsonb_build_object(
        'from', v_from,
        'to', jsonb_build_array(v_notification.recipient_email),
        'subject', v_subject,
        'text', v_message,
        'html', v_html_message
      ),
      headers := jsonb_build_object(
        'Authorization', 'Bearer ' || v_api_key,
        'Content-Type', 'application/json'
      ),
      timeout_milliseconds := 10000
    );
  exception
    when undefined_function or invalid_schema_name then
      update public.participant_notification_outbox
      set attempts = attempts + 1,
          last_error = 'Abilita l’estensione pg_net in Supabase'
      where id = p_notification_id;
      return;
  end;

  update public.participant_notification_outbox
  set request_id = v_request_id,
      attempts = attempts + 1,
      last_error = null
  where id = p_notification_id;
end;
$$;

create or replace function public.dispatch_participant_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.send_participant_notification(new.id);
  return new;
end;
$$;

drop trigger if exists participant_notification_dispatch on public.participant_notification_outbox;
create trigger participant_notification_dispatch
after insert on public.participant_notification_outbox
for each row
execute function public.dispatch_participant_notification();

create or replace function public.request_registered_participant_notice(p_email text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text;
  v_allowed_email text;
begin
  v_email := lower(btrim(coalesce(p_email, '')));
  if v_email = '' or char_length(v_email) > 254 then
    raise exception 'Indirizzo email non valido';
  end if;

  if not exists (
    select 1
    from public.participant_contacts as contact
    where contact.normalized_email = v_email
  ) then
    return jsonb_build_object('action', 'send_otp');
  end if;

  insert into public.participant_email_request_limits as request_limit (
    normalized_email,
    last_requested_at
  )
  values (v_email, clock_timestamp())
  on conflict (normalized_email) do update
  set last_requested_at = excluded.last_requested_at
  where request_limit.last_requested_at
    <= clock_timestamp() - interval '1 minute'
  returning normalized_email into v_allowed_email;

  if v_allowed_email is null then
    return jsonb_build_object('action', 'rate_limited');
  end if;

  return jsonb_build_object(
    'action', 'send_notice'
  );
end;
$$;

create or replace function public.retry_participant_notifications()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_notification_id bigint;
  v_attempted integer := 0;
begin
  for v_notification_id in
    select id
    from public.participant_notification_outbox
    where request_id is null and cancelled_at is null
    order by id
  loop
    perform public.send_participant_notification(v_notification_id);
    v_attempted := v_attempted + 1;
  end loop;

  return v_attempted;
end;
$$;

create or replace function public.cancel_pending_result_notifications(p_email text)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.participant_notification_outbox
  set cancelled_at = pg_catalog.now()
  where recipient_email = p_email
    and event_type in ('draw_result', 'prize_assignment_corrected', 'prize_collected', 'prize_forfeited', 'prize_collection_corrected')
    and request_id is null
    and cancelled_at is null;
$$;

create or replace function public.notify_registration_state()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event_type text;
begin
  if old.registrations_open is not distinct from new.registrations_open then
    return new;
  end if;

  v_event_type := case
    when new.registrations_open then 'registration_reopened'
    else 'registration_closed'
  end;

  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name
  )
  select v_event_type, contact.normalized_email, attendee.display_name
  from public.participants as attendee
  join public.participant_contacts as contact
    on contact.participant_id = attendee.id;

  return new;
end;
$$;

drop trigger if exists event_registration_notifications on public.event_settings;
create trigger event_registration_notifications
after update of registrations_open on public.event_settings
for each row
when (old.registrations_open is distinct from new.registrations_open)
execute function public.notify_registration_state();

create or replace function public.notify_participant_removal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(pg_catalog.current_setting('app.resetting_workshop', true), 'false') = 'true' then
    return old;
  end if;

  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name
  )
  select 'participant_removed', contact.normalized_email, old.display_name
  from public.participant_contacts as contact
  where contact.participant_id = old.id;

  return old;
end;
$$;

drop trigger if exists participant_removal_notification on public.participants;
create trigger participant_removal_notification
before delete on public.participants
for each row
execute function public.notify_participant_removal();

create or replace function public.notify_all_participant_removal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name
  )
  select 'participant_removed', contact.normalized_email, attendee.display_name
  from public.participants as attendee
  join public.participant_contacts as contact
    on contact.participant_id = attendee.id;

  return null;
end;
$$;

drop trigger if exists participant_truncate_notification on public.participants;
create trigger participant_truncate_notification
before truncate on public.participants
for each statement
execute function public.notify_all_participant_removal();

revoke all on public.prizes, public.participants, public.event_settings, public.admin_users from anon, authenticated;
revoke all on public.participant_contacts, public.participant_notification_outbox, public.participant_email_request_limits from public, anon, authenticated;

create or replace function public.workshop_status()
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'remaining_gifts',
      (select coalesce(sum(p.remaining_stock), 0) from public.prizes as p)
      + case when s.draw_completed then (
        select count(*) from public.participants as attendee
        where attendee.prize_id is not null and attendee.prize_claim_status = 'pending'
      ) else 0 end,
    'participants_count', (select count(*) from public.participants),
    'total_gifts', (select coalesce(sum(p.initial_stock), 0) from public.prizes as p),
    'registrations_open', s.registrations_open,
    'draw_completed', s.draw_completed
  )
  from public.event_settings as s
  where s.id = 1;
$$;

drop function if exists public.prize_list();
create or replace function public.prize_list()
returns table(name text, quantity integer, available_quantity integer, pending_quantity integer, description text, image_path text)
language sql
security definer
set search_path = ''
as $$
  select prize.name,
         case when settings.draw_completed
           then prize.remaining_stock + pending.quantity
           else prize.initial_stock end,
         case when settings.draw_completed then prize.remaining_stock else prize.initial_stock end,
         case when settings.draw_completed then pending.quantity else 0 end,
         prize.description,
         prize.image_path
  from public.prizes as prize
  cross join public.event_settings as settings
  cross join lateral (
    select count(*)::integer as quantity
    from public.participants as attendee
    where attendee.prize_id = prize.id and attendee.prize_claim_status = 'pending'
  ) as pending
  where settings.id = 1
    and (case when settings.draw_completed
      then prize.remaining_stock + pending.quantity
      else prize.initial_stock end) > 0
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
  v_base_display_name text;
  v_normalized_name text;
  v_normalized_email text;
  v_email_confirmed_at timestamptz;
  v_existing boolean;
  v_name_suffix integer := 1;
  v_participant_id uuid;
begin
  v_display_name := btrim(regexp_replace(coalesce(p_name, ''), '[[:space:]]+', ' ', 'g'));
  v_base_display_name := v_display_name;
  v_normalized_name := lower(v_display_name);

  if char_length(v_display_name) < 2 or char_length(v_display_name) > 60 then
    raise exception 'Il nome deve contenere da 2 a 60 caratteri';
  end if;

  if auth.uid() is null then
    raise exception 'Verifica la tua email prima di iscriverti';
  end if;

  select lower(btrim(user_account.email)), user_account.email_confirmed_at
  into v_normalized_email, v_email_confirmed_at
  from auth.users as user_account
  where user_account.id = auth.uid();

  if v_normalized_email is null or v_email_confirmed_at is null then
    raise exception 'Verifica la tua email prima di iscriverti';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  if not exists (
    select 1 from public.event_settings
    where id = 1 and registrations_open and not draw_completed
  ) then
    raise exception 'Le iscrizioni sono chiuse';
  end if;

  select exists(
    select 1
    from public.participant_contacts as contact
    where contact.normalized_email = v_normalized_email
  ) into v_existing;

  if v_existing then
    return jsonb_build_object(
      'already_registered', true,
      'duplicate_reason', 'email',
      'participants_count', (select count(*) from public.participants),
      'total_gifts', (select coalesce(sum(initial_stock), 0) from public.prizes),
      'remaining_gifts', (select coalesce(sum(initial_stock), 0) from public.prizes),
      'registrations_open', true,
      'draw_completed', false
    );
  end if;

  while exists (
    select 1
    from public.participants as participant
    where participant.normalized_name = v_normalized_name
  ) loop
    v_name_suffix := v_name_suffix + 1;
    v_display_name := v_base_display_name || ' ' || v_name_suffix::text;
    v_normalized_name := lower(v_display_name);
  end loop;

  insert into public.participants (display_name, normalized_name)
  values (v_display_name, v_normalized_name)
  returning id into v_participant_id;

  insert into public.participant_contacts (participant_id, auth_user_id, normalized_email)
  values (v_participant_id, auth.uid(), v_normalized_email);

  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name,
    prize_list
  )
  values (
    'registration_confirmed',
    v_normalized_email,
    v_display_name,
    (
      select string_agg(
        '- ' || prize.name ||
        case when prize.description is not null then ' — ' || prize.description else '' end ||
        ' — Quantità: ' || prize.initial_stock::text,
        E'\n'
        order by prize.name
      )
      from public.prizes as prize
      where prize.initial_stock > 0
    )
  );

  return jsonb_build_object(
    'already_registered', false,
    'duplicate_reason', null,
    'display_name', v_display_name,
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

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('prize-images', 'prize-images', true, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types
where storage.buckets.id = excluded.id;

create or replace function public.can_manage_prizes()
returns boolean
language sql
security definer
set search_path = ''
as $$
  select public.is_platform_admin()
    and exists (select 1 from public.event_settings where id = 1 and not draw_completed);
$$;

create or replace function public.can_delete_prize_image(p_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then return false; end if;
  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);
  return public.can_manage_prizes()
    and not exists (select 1 from public.prizes where image_path = p_name);
end;
$$;

drop policy if exists prize_images_insert on storage.objects;
create policy prize_images_insert on storage.objects for insert to authenticated
with check (
  bucket_id = 'prize-images'
  and name ~ '^images/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|png|webp)$'
  and public.can_manage_prizes()
);

drop policy if exists prize_images_select on storage.objects;
create policy prize_images_select on storage.objects for select to authenticated
using (bucket_id = 'prize-images' and public.can_manage_prizes());

drop policy if exists prize_images_delete on storage.objects;
create policy prize_images_delete on storage.objects for delete to authenticated
using (
  bucket_id = 'prize-images'
  and public.can_delete_prize_image(name)
);

create or replace function public.admin_prizes()
returns table(id bigint, name text, description text, image_path text, quantity integer)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;
  return query select p.id, p.name, p.description, p.image_path, p.initial_stock
    from public.prizes as p order by p.name;
end;
$$;

create or replace function public.save_prize(
  p_id bigint, p_name text, p_description text, p_quantity integer, p_image_path text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id bigint;
  v_prize_list text;
  v_event_type text := case when p_id is null then 'prize_added' else 'prize_modified' end;
  v_name text := btrim(coalesce(p_name, ''));
  v_description text := nullif(btrim(coalesce(p_description, '')), '');
begin
  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);
  if not public.can_manage_prizes() then
    raise exception 'Puoi modificare i premi solo prima del sorteggio';
  end if;
  if char_length(v_name) < 1 or char_length(v_name) > 80
      or char_length(coalesce(v_description, '')) > 250
      or p_quantity is null or p_quantity < 1 then
    raise exception 'Inserisci un nome valido, una descrizione breve e una quantità positiva';
  end if;
  if p_image_path is not null and (
    p_image_path !~ '^images/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|png|webp)$'
    or not exists (select 1 from storage.objects where bucket_id = 'prize-images' and name = p_image_path)
  ) then
    raise exception 'Foto del premio non disponibile';
  end if;
  if p_id is null then
    insert into public.prizes (name, description, initial_stock, remaining_stock, image_path)
    values (v_name, v_description, p_quantity, p_quantity, p_image_path)
    returning id into v_id;
  else
    update public.prizes
    set name = v_name, description = v_description, initial_stock = p_quantity,
        remaining_stock = p_quantity, image_path = p_image_path
    where id = p_id returning id into v_id;
    if not found then raise exception 'Premio non trovato'; end if;
  end if;

  select string_agg(
    '- ' || prize.name ||
    case when prize.description is not null then ' — ' || prize.description else '' end ||
    ' — Quantità: ' || prize.initial_stock::text,
    E'\n'
    order by prize.name
  )
  into v_prize_list
  from public.prizes as prize
  where prize.initial_stock > 0;

  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name,
    prize_name,
    prize_description,
    prize_quantity,
    prize_image_path,
    prize_list
  )
  select
    v_event_type,
    contact.normalized_email,
    attendee.display_name,
    v_name,
    v_description,
    p_quantity,
    p_image_path,
    v_prize_list
  from public.participants as attendee
  join public.participant_contacts as contact
    on contact.participant_id = attendee.id;

  return v_id;
exception
  when unique_violation then
    raise exception 'Esiste già un premio con questo nome: modifica la sua quantità';
end;
$$;

create or replace function public.delete_prize(p_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_description text;
  v_quantity integer;
  v_image_path text;
  v_prize_list text;
begin
  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);
  if not public.can_manage_prizes() then
    raise exception 'Puoi modificare i premi solo prima del sorteggio';
  end if;
  select prize.name, prize.description, prize.initial_stock, prize.image_path
  into v_name, v_description, v_quantity, v_image_path
  from public.prizes as prize
  where prize.id = p_id;
  if not found then raise exception 'Premio non trovato'; end if;

  delete from public.prizes where id = p_id;
  if not found then raise exception 'Premio non trovato'; end if;

  select string_agg(
    '- ' || prize.name ||
    case when prize.description is not null then ' — ' || prize.description else '' end ||
    ' — Quantità: ' || prize.initial_stock::text,
    E'\n'
    order by prize.name
  )
  into v_prize_list
  from public.prizes as prize
  where prize.initial_stock > 0;

  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name,
    prize_name,
    prize_description,
    prize_quantity,
    prize_image_path,
    prize_list
  )
  select
    'prize_removed',
    contact.normalized_email,
    attendee.display_name,
    v_name,
    v_description,
    v_quantity,
    v_image_path,
    v_prize_list
  from public.participants as attendee
  join public.participant_contacts as contact
    on contact.participant_id = attendee.id;
end;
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
    private => false
  );
  return null;
end;
$$;

drop trigger if exists participants_realtime_broadcast on public.participants;
create trigger participants_realtime_broadcast
after insert or update or delete on public.participants
for each row
execute function public.broadcast_participant_changes();

drop trigger if exists prizes_realtime_broadcast on public.prizes;
create trigger prizes_realtime_broadcast
after insert or update or delete on public.prizes
for each row
execute function public.broadcast_participant_changes();

drop trigger if exists event_settings_realtime_broadcast on public.event_settings;
create trigger event_settings_realtime_broadcast
after insert or update or delete on public.event_settings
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

  if p_open and not exists (select 1 from public.prizes where initial_stock > 0) then
    raise exception 'Aggiungi almeno un premio prima di aprire le iscrizioni';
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

drop function if exists public.admin_results();
create or replace function public.admin_results()
returns table(
  participant_id uuid,
  display_name text,
  gift_name text,
  prize_claim_status text,
  forfeited_prize_name text,
  forfeiture_resolution text,
  forfeiture_replacement_name text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  return query
  select attendee.id,
         attendee.display_name,
         prize.name,
         attendee.prize_claim_status,
         forfeited_prize.name,
         attendee.forfeiture_resolution,
         replacement.display_name
  from public.participants as attendee
  left join public.prizes as prize on prize.id = attendee.prize_id
  left join public.prizes as forfeited_prize on forfeited_prize.id = attendee.forfeited_prize_id
  left join public.participants as replacement on replacement.id = attendee.forfeiture_replacement_id
  order by attendee.display_name;
end;
$$;

create or replace function public.set_prize_claim_status(
  p_participant_id uuid,
  p_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_participant public.participants%rowtype;
  v_prize_name text;
  v_prize_description text;
  v_prize_quantity integer;
  v_prize_image_path text;
  v_replacement_id uuid;
  v_replacement_name text;
  v_replacement_email text;
  v_participant_email text;
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  if p_status is null or p_status not in ('pending', 'collected', 'forfeited') then
    raise exception 'Stato del ritiro non valido';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  if not exists (
    select 1 from public.event_settings
    where id = 1 and draw_completed
  ) then
    raise exception 'Il sorteggio non è stato completato';
  end if;

  select *
  into v_participant
  from public.participants
  where id = p_participant_id
  for update;

  if not found then
    raise exception 'Partecipante non trovato';
  end if;

  select prize.name, prize.description, prize.initial_stock, prize.image_path
  into v_prize_name, v_prize_description, v_prize_quantity, v_prize_image_path
  from public.prizes as prize
  where prize.id = v_participant.prize_id;

  select normalized_email into v_participant_email
  from public.participant_contacts where participant_id = p_participant_id;

  if p_status = 'pending' and v_participant.prize_id is not null
      and v_participant.prize_claim_status = 'collected' then
    update public.participants
    set prize_claim_status = 'pending'
    where id = p_participant_id;

    if v_participant_email is not null then
      perform public.cancel_pending_result_notifications(v_participant_email);
      insert into public.participant_notification_outbox (
        event_type,
        recipient_email,
        participant_name,
        prize_name,
        prize_description,
        prize_quantity,
        prize_image_path
      )
      values (
        'prize_collection_corrected',
        v_participant_email,
        v_participant.display_name,
        v_prize_name,
        v_prize_description,
        v_prize_quantity,
        v_prize_image_path
      );
    end if;
    return jsonb_build_object('status', 'pending', 'participant_has_email', v_participant_email is not null);
  end if;

  if v_participant.prize_id is null or v_participant.prize_claim_status <> 'pending'
      or p_status = 'pending' then
    raise exception 'Il premio non è in attesa di ritiro';
  end if;

  if p_status = 'collected' then
    update public.participants
    set prize_claim_status = 'collected'
    where id = p_participant_id;

    if v_participant_email is not null then
      perform public.cancel_pending_result_notifications(v_participant_email);
      insert into public.participant_notification_outbox (
        event_type,
        recipient_email,
        participant_name,
        prize_name,
        prize_description,
        prize_quantity,
        prize_image_path
      )
      values (
        'prize_collected',
        v_participant_email,
        v_participant.display_name,
        v_prize_name,
        v_prize_description,
        v_prize_quantity,
        v_prize_image_path
      );
    end if;

    return jsonb_build_object('status', 'collected', 'participant_has_email', v_participant_email is not null);
  end if;

  if v_participant_email is not null then
    perform public.cancel_pending_result_notifications(v_participant_email);
    insert into public.participant_notification_outbox (
      event_type,
      recipient_email,
      participant_name,
      prize_name,
      prize_description,
      prize_quantity,
      prize_image_path
    )
    values (
      'prize_forfeited',
      v_participant_email,
      v_participant.display_name,
      v_prize_name,
      v_prize_description,
      v_prize_quantity,
      v_prize_image_path
    );
  end if;

  update public.participants
  set prize_id = null,
      prize_claim_status = 'forfeited',
      forfeited_prize_id = v_participant.prize_id
  where id = p_participant_id;

  select attendee.id, attendee.display_name, contact.normalized_email
  into v_replacement_id, v_replacement_name, v_replacement_email
  from public.participants as attendee
  left join public.participant_contacts as contact
    on contact.participant_id = attendee.id
  where attendee.prize_id is null
    and attendee.prize_claim_status = 'not_applicable'
  order by pg_catalog.random()
  limit 1
  for update of attendee;

  if v_replacement_id is not null then
    update public.participants
    set forfeiture_resolution = 'reassigned',
        forfeiture_replacement_id = v_replacement_id
    where id = p_participant_id;

    update public.participants
    set prize_id = v_participant.prize_id,
        prize_claim_status = 'pending',
        forfeited_prize_id = null
    where id = v_replacement_id;

    if v_replacement_email is not null then
      perform public.cancel_pending_result_notifications(v_replacement_email);
      insert into public.participant_notification_outbox (
        event_type,
        recipient_email,
        participant_name,
        prize_name,
        prize_description,
        prize_quantity,
        prize_image_path
      )
      values (
        'draw_result',
        v_replacement_email,
        v_replacement_name,
        v_prize_name,
        v_prize_description,
        v_prize_quantity,
        v_prize_image_path
      );
    end if;

    return jsonb_build_object(
      'status', 'forfeited',
      'outcome', 'reassigned',
      'prize_name', v_prize_name,
      'replacement_name', v_replacement_name,
      'participant_has_email', v_participant_email is not null,
      'replacement_has_email', v_replacement_email is not null
    );
  end if;

  update public.participants
  set forfeiture_resolution = 'available',
      forfeiture_replacement_id = null
  where id = p_participant_id;

  update public.prizes
  set remaining_stock = remaining_stock + 1
  where id = v_participant.prize_id;

  return jsonb_build_object(
    'status', 'forfeited',
    'outcome', 'available',
    'prize_name', v_prize_name,
    'replacement_name', null,
    'participant_has_email', v_participant_email is not null
  );
end;
$$;

create or replace function public.undo_prize_forfeiture(
  p_participant_id uuid,
  p_replacement_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_participant public.participants%rowtype;
  v_replacement public.participants%rowtype;
  v_replacement_id uuid;
  v_prize_name text;
  v_prize_description text;
  v_prize_quantity integer;
  v_prize_image_path text;
  v_replacement_email text;
  v_participant_email text;
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  if not exists (select 1 from public.event_settings where id = 1 and draw_completed) then
    raise exception 'Il sorteggio non è stato completato';
  end if;

  select * into v_participant
  from public.participants
  where id = p_participant_id
  for update;

  if not found or v_participant.prize_claim_status <> 'forfeited'
      or v_participant.forfeited_prize_id is null or v_participant.prize_id is not null then
    raise exception 'Nessuna rinuncia da correggere per questo partecipante';
  end if;

  if v_participant.forfeiture_resolution is not null and p_replacement_id is not null then
    raise exception 'La destinazione del premio è già registrata';
  end if;

  if v_participant.forfeiture_resolution = 'reassigned' then
    v_replacement_id := v_participant.forfeiture_replacement_id;
    if v_replacement_id is null then
      raise exception 'Il destinatario del premio riassegnato non è disponibile';
    end if;
  elsif v_participant.forfeiture_resolution is null then
    v_replacement_id := p_replacement_id;
  end if;

  select name, description, initial_stock, image_path
  into v_prize_name, v_prize_description, v_prize_quantity, v_prize_image_path
  from public.prizes where id = v_participant.forfeited_prize_id;

  if v_replacement_id is not null then
    select * into v_replacement
    from public.participants
    where id = v_replacement_id
    for update;

    if not found or v_replacement.id = p_participant_id
        or v_replacement.prize_id is distinct from v_participant.forfeited_prize_id
        or v_replacement.prize_claim_status <> 'pending' then
      raise exception 'Il premio riassegnato non è più in attesa di ritiro: correggi prima il suo stato';
    end if;

    if exists (
      select 1 from public.participants as other
      where other.id <> p_participant_id
        and other.prize_claim_status = 'forfeited'
        and other.forfeiture_resolution = 'reassigned'
        and other.forfeiture_replacement_id = v_replacement_id
    ) then
      raise exception 'Il premio è legato a un’altra rinuncia: correggi prima quella rinuncia';
    end if;

    update public.participants
    set prize_id = null, prize_claim_status = 'not_applicable'
    where id = v_replacement_id;

    select normalized_email into v_replacement_email
    from public.participant_contacts where participant_id = v_replacement_id;

    if v_replacement_email is not null then
      perform public.cancel_pending_result_notifications(v_replacement_email);
      insert into public.participant_notification_outbox (
        event_type,
        recipient_email,
        participant_name,
        prize_name,
        prize_description,
        prize_quantity,
        prize_image_path
      )
      values (
        'prize_assignment_corrected',
        v_replacement_email,
        v_replacement.display_name,
        v_prize_name,
        v_prize_description,
        v_prize_quantity,
        v_prize_image_path
      );
    end if;
  else
    update public.prizes
    set remaining_stock = remaining_stock - 1
    where id = v_participant.forfeited_prize_id and remaining_stock > 0;
    if not found then
      raise exception 'Il premio non è disponibile: verifica la destinazione della rinuncia';
    end if;
  end if;

  update public.participants
  set prize_id = v_participant.forfeited_prize_id,
      prize_claim_status = 'pending',
      forfeited_prize_id = null,
      forfeiture_resolution = null,
      forfeiture_replacement_id = null
  where id = p_participant_id;

  select normalized_email into v_participant_email
  from public.participant_contacts where participant_id = p_participant_id;

  if v_participant_email is not null then
    perform public.cancel_pending_result_notifications(v_participant_email);
    insert into public.participant_notification_outbox (
      event_type,
      recipient_email,
      participant_name,
      prize_name,
      prize_description,
      prize_quantity,
      prize_image_path
    )
    values (
      'draw_result',
      v_participant_email,
      v_participant.display_name,
      v_prize_name,
      v_prize_description,
      v_prize_quantity,
      v_prize_image_path
    );
  end if;

  return jsonb_build_object(
    'status', 'pending',
    'replacement_name', v_replacement.display_name,
    'replacement_has_email', v_replacement_email is not null,
    'participant_has_email', v_participant_email is not null
  );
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

  if v_units = 0 then
    raise exception 'Non ci sono premi da sorteggiare';
  end if;

  if exists (
    select 1 from public.event_settings
    where id = 1 and registrations_open
  ) then
    raise exception 'Chiudi le iscrizioni prima di effettuare il sorteggio';
  end if;

  update public.participants
  set prize_id = null,
      prize_claim_status = 'not_applicable',
      forfeited_prize_id = null,
      forfeiture_resolution = null,
      forfeiture_replacement_id = null
  where prize_id is not null
     or prize_claim_status is distinct from 'not_applicable'
     or forfeited_prize_id is not null
     or forfeiture_resolution is not null
     or forfeiture_replacement_id is not null;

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

  update public.participants
  set prize_claim_status = 'pending'
  where prize_id is not null;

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

  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name,
    prize_name,
    prize_description,
    prize_quantity,
    prize_image_path
  )
  select
    'draw_result',
    contact.normalized_email,
    attendee.display_name,
    prize.name,
    prize.description,
    prize.initial_stock,
    prize.image_path
  from public.participants as attendee
  join public.participant_contacts as contact
    on contact.participant_id = attendee.id
  left join public.prizes as prize
    on prize.id = attendee.prize_id;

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

drop function if exists public.reset_workshop();
drop function if exists public.reset_workshop(boolean);

create or replace function public.resend_participant_notification(
  p_participant_id uuid,
  p_event_type text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_participant public.participants%rowtype;
  v_email text;
  v_prize_name text;
  v_prize_description text;
  v_prize_quantity integer;
  v_prize_image_path text;
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;
  if p_participant_id is null or p_event_type not in ('registration_confirmed', 'draw_result') then
    raise exception 'Tipo di notifica non valido';
  end if;

  select *
  into v_participant
  from public.participants
  where id = p_participant_id;
  if not found then
    raise exception 'Partecipante non trovato';
  end if;

  select contact.normalized_email
  into v_email
  from public.participant_contacts as contact
  where contact.participant_id = p_participant_id;
  if v_email is null then
    raise exception 'Il partecipante non ha un indirizzo email verificato';
  end if;

  if p_event_type = 'registration_confirmed' then
    insert into public.participant_notification_outbox (
      event_type,
      recipient_email,
      participant_name,
      prize_list
    )
    values (
      'registration_confirmed',
      v_email,
      v_participant.display_name,
      (
        select string_agg(
          '- ' || prize.name ||
          case when prize.description is not null then ' — ' || prize.description else '' end ||
          ' — Quantità: ' || prize.initial_stock::text,
          E'\n'
          order by prize.name
        )
        from public.prizes as prize
        where prize.initial_stock > 0
      )
    );
  else
    if v_participant.prize_id is null then
      raise exception 'Il partecipante non ha vinto alcun premio';
    end if;

    select prize.name, prize.description, prize.initial_stock, prize.image_path
    into v_prize_name, v_prize_description, v_prize_quantity, v_prize_image_path
    from public.prizes as prize
    where prize.id = v_participant.prize_id;

    perform public.cancel_pending_result_notifications(v_email);
    insert into public.participant_notification_outbox (
      event_type,
      recipient_email,
      participant_name,
      prize_name,
      prize_description,
      prize_quantity,
      prize_image_path
    )
    values (
      'draw_result',
      v_email,
      v_participant.display_name,
      v_prize_name,
      v_prize_description,
      v_prize_quantity,
      v_prize_image_path
    );
  end if;

  return jsonb_build_object(
    'resent', true,
    'event_type', p_event_type,
    'participant_id', p_participant_id
  );
end;
$$;

create or replace function public.remove_participant(p_participant_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_prize_id bigint;
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;
  if p_participant_id is null then
    raise exception 'Partecipante non valido';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  select prize_id
  into v_prize_id
  from public.participants
  where id = p_participant_id
  for update;

  if not found then
    raise exception 'Partecipante non trovato';
  end if;

  if v_prize_id is not null then
    update public.prizes
    set remaining_stock = least(initial_stock, remaining_stock + 1)
    where id = v_prize_id;
  end if;

  delete from public.participants
  where id = p_participant_id;

  return jsonb_build_object(
    'removed', true,
    'participant_id', p_participant_id
  );
end;
$$;

create or replace function public.reset_workshop(p_reset_prizes boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_prize_images jsonb := '[]'::jsonb;
begin
  if not public.is_platform_admin() then
    raise exception 'Accesso amministratore richiesto';
  end if;
  if p_reset_prizes is null then
    raise exception 'Scegli se eliminare o mantenere i premi';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(194731021, 1);

  if not exists (
    select 1 from public.event_settings
    where id = 1 and draw_completed
  ) then
    raise exception 'Il reset è disponibile solo dopo il sorteggio';
  end if;

  perform pg_catalog.set_config('app.resetting_workshop', 'true', true);

  insert into public.participant_notification_outbox (
    event_type,
    recipient_email,
    participant_name
  )
  select 'workshop_reset', contact.normalized_email, attendee.display_name
  from public.participants as attendee
  join public.participant_contacts as contact
    on contact.participant_id = attendee.id;

  delete from public.participants
  where id is not null;

  if p_reset_prizes then
    select coalesce(jsonb_agg(image_path), '[]'::jsonb)
    into v_prize_images
    from public.prizes
    where image_path is not null;

    delete from public.prizes
    where id is not null;
  else
    update public.prizes
    set remaining_stock = initial_stock
    where remaining_stock is distinct from initial_stock;
  end if;

  update public.event_settings
  set registrations_open = false,
      draw_completed = false,
      drawn_at = null
  where id = 1;

  return jsonb_build_object(
    'registrations_open', false,
    'draw_completed', false,
    'participants_count', 0,
    'prizes_reset', p_reset_prizes,
    'prize_images', v_prize_images
  );
end;
$$;

revoke all on function public.workshop_status() from public, anon, authenticated;
revoke all on function public.prize_list() from public, anon, authenticated;
revoke all on function public.register_participant(text) from public, anon, authenticated;
revoke all on function public.send_participant_notification(bigint) from public, anon, authenticated;
revoke all on function public.request_registered_participant_notice(text) from public, anon, authenticated;
revoke all on function public.dispatch_participant_notification() from public, anon, authenticated;
revoke all on function public.retry_participant_notifications() from public, anon, authenticated;
revoke all on function public.cancel_pending_result_notifications(text) from public, anon, authenticated;
revoke all on function public.notify_registration_state() from public, anon, authenticated;
revoke all on function public.notify_participant_removal() from public, anon, authenticated;
revoke all on function public.notify_all_participant_removal() from public, anon, authenticated;
revoke all on function public.participant_result(text) from public, anon, authenticated;
revoke all on function public.is_platform_admin() from public, anon, authenticated;
revoke all on function public.can_manage_prizes() from public, anon, authenticated;
revoke all on function public.can_delete_prize_image(text) from public, anon, authenticated;
revoke all on function public.admin_prizes() from public, anon, authenticated;
revoke all on function public.save_prize(bigint, text, text, integer, text) from public, anon, authenticated;
revoke all on function public.delete_prize(bigint) from public, anon, authenticated;
revoke all on function public.admin_status() from public, anon, authenticated;
revoke all on function public.admin_results() from public, anon, authenticated;
revoke all on function public.run_draw() from public, anon, authenticated;
revoke all on function public.resend_participant_notification(uuid, text) from public, anon, authenticated;
revoke all on function public.remove_participant(uuid) from public, anon, authenticated;
revoke all on function public.reset_workshop(boolean) from public, anon, authenticated;
revoke all on function public.set_registration_state(boolean, boolean) from public, anon, authenticated;
revoke all on function public.set_prize_claim_status(uuid, text) from public, anon, authenticated;
revoke all on function public.undo_prize_forfeiture(uuid, uuid) from public, anon, authenticated;
drop function if exists public.register_and_assign(text);
grant execute on function public.workshop_status() to anon, authenticated;
grant execute on function public.prize_list() to anon, authenticated;
grant execute on function public.register_participant(text) to authenticated;
grant execute on function public.participant_result(text) to anon, authenticated;
grant execute on function public.admin_status() to authenticated;
grant execute on function public.can_manage_prizes() to authenticated;
grant execute on function public.can_delete_prize_image(text) to authenticated;
grant execute on function public.admin_prizes() to authenticated;
grant execute on function public.save_prize(bigint, text, text, integer, text) to authenticated;
grant execute on function public.delete_prize(bigint) to authenticated;
grant execute on function public.admin_results() to authenticated;
grant execute on function public.run_draw() to authenticated;
grant execute on function public.resend_participant_notification(uuid, text) to authenticated;
grant execute on function public.remove_participant(uuid) to authenticated;
grant execute on function public.reset_workshop(boolean) to authenticated;
grant execute on function public.set_registration_state(boolean, boolean) to authenticated;
grant execute on function public.set_prize_claim_status(uuid, text) to authenticated;
grant execute on function public.undo_prize_forfeiture(uuid, uuid) to authenticated;
grant execute on function public.request_registered_participant_notice(text) to service_role;
