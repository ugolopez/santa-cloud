# Santa Cloud

Una piccola app per registrare i partecipanti a un evento e distribuire i premi con un sorteggio controllato dall'amministratore. Il sito è statico su GitHub Pages; Supabase conserva le registrazioni, autentica l'amministratore tramite GitHub e esegue il sorteggio nel database.

## Avvio rapido

1. Crea un progetto gratuito su [Supabase](https://supabase.com/).
2. In **SQL Editor**, esegui [`supabase/schema.sql`](supabase/schema.sql). L'inventario iniziale contiene Zaino, Felpa, Polo e T-shirt (1 ciascuno) e Penna (2). Per un database già esistente, esegui la migrazione [`supabase/admin-draw-migration.sql`](supabase/admin-draw-migration.sql) se non l'hai già fatto, poi riesegui `schema.sql` per applicare anche le impostazioni Realtime.
   Associa l'email dell'account GitHub dell'amministratore nel database (non inserirla nel repository):

   ```sql
   update public.admin_users
   set github_email = 'EMAIL_ASSOCIATA_ALL_ACCOUNT_GITHUB'
   where github_username = 'ugolopez';
   ```
3. In **Project Settings → API**, copia il Project URL e la chiave **anon/public** in `site/config.js`. La chiave `service_role` non deve mai essere inserita nel sito.
4. In locale, servi la cartella `site` con un server statico (ad esempio `python3 -m http.server 8000 --directory site`) e apri `http://localhost:8000`.
5. In Supabase, abilita il provider GitHub in **Authentication → Providers** e inserisci la Callback URL mostrata da Supabase nella GitHub OAuth App.
6. Imposta l'URL del sito come autorizzato in Supabase: **Authentication → URL Configuration → Redirect URLs**.
7. Per pubblicare, abilita **Settings → Pages → Build and deployment → GitHub Actions**. Il workflow pubblica `site/` a ogni push su `main`.

## Come funziona

Le iscrizioni vengono raccolte dalla funzione `register_participant`, che normalizza i nomi e impedisce duplicati. Nessun premio viene assegnato durante l'iscrizione.

L'unico amministratore è l'account GitHub con username `ugolopez` e email corrispondente a `admin_users.github_email`. L'amministratore visualizza il numero di iscritti e può aprire o chiudere le iscrizioni indipendentemente dal sorteggio. Quando le riapre, può scegliere se mantenere o cancellare i partecipanti già registrati. Dopo il sorteggio può resettare l'evento: il reset cancella partecipanti e assegnazioni, ripristina le quantità iniziali dei premi e riapre le iscrizioni. Il sorteggio viene avviato dall'amministratore; se le iscrizioni sono ancora aperte, il sito chiede prima di chiuderle. La funzione `run_draw` usa un lock transazionale per assegnare casualmente i premi disponibili. Se i partecipanti sono più dei premi, vengono scelti casualmente i vincitori e agli altri viene mostrato un messaggio di consolazione. Se sono meno dei premi, viene mostrato un avviso prima di procedere.

Il sito mostra a tutti l'elenco dei premi e il numero di partecipanti; dopo il sorteggio, l'elenco mostra solo i premi rimasti non assegnati. Un broadcast Supabase Realtime senza dati personali aggiorna i dati pubblici e la lista admin senza polling. L'area d'iscrizione non viene mostrata all'amministratore autenticato. Solo l'amministratore autenticato vede la tabella completa dei partecipanti e, dopo il sorteggio, il premio assegnato a ciascuno; resta disponibile anche l'aggiornamento manuale. Ogni partecipante può digitare di nuovo il proprio nome per vedere il proprio risultato.

Il frontend non richiede una build né pacchetti da installare; usa HTML, CSS e JavaScript nativi e carica il client Supabase JS da CDN per gli aggiornamenti Realtime. È pensato per una demo/evento; essendo una pagina pubblica senza account, non raccogliere dati sensibili. Per eventi aperti al pubblico, aggiungi protezioni anti-abuso (per esempio CAPTCHA e rate limiting) prima di affidarle un inventario di valore.

## Gestire l'inventario

Per vedere o modificare le quantità, usa il SQL Editor di Supabase. Ad esempio:

```sql
update public.prizes
set initial_stock = 1, remaining_stock = 1
where name = 'Zaino';
```

Le modifiche delle quantità azzerano la disponibilità assegnata per quel premio: esegui gli aggiornamenti solo prima dell'evento o dopo aver deciso di azzerare le assegnazioni.
