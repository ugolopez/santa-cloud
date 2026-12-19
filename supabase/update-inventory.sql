-- Script storico: usa la gestione premi nella dashboard invece di eseguirlo.
begin;

do $$
begin
  if exists (select 1 from public.participants) then
    raise exception 'Non aggiornare l''inventario dopo le registrazioni: azzera o migra prima i dati dei partecipanti.';
  end if;
end;
$$;

delete from public.prizes
where name in (
  'Buono cioccolata calda',
  'Decorazione natalizia',
  'Un mese di musica',
  'Calzini festivi'
);

insert into public.prizes (name, initial_stock, remaining_stock)
values
  ('Zaino', 1, 1),
  ('Felpa', 1, 1),
  ('Polo', 1, 1),
  ('T-shirt', 1, 1),
  ('Penna', 2, 2)
on conflict (name) do update
set initial_stock = excluded.initial_stock,
    remaining_stock = excluded.remaining_stock;

commit;
