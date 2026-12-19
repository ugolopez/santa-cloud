# Santa Cloud

Una piccola app per registrare i partecipanti a un evento e distribuire i premi con un sorteggio controllato dall'amministratore. Il sito è statico su GitHub Pages; Supabase conserva le registrazioni, verifica le email dei partecipanti con OTP, autentica l'amministratore tramite GitHub e esegue il sorteggio nel database.

## Avvio rapido

1. Crea un progetto gratuito su [Supabase](https://supabase.com/).
2. In **SQL Editor**, esegui [`supabase/schema.sql`](supabase/schema.sql). I progetti nuovi partono senza premi e con le iscrizioni chiuse; i premi già presenti nei database esistenti vengono conservati. Lo schema configura anche il bucket pubblico `prize-images` di Supabase Storage per le foto. Per un database già esistente, esegui la migrazione [`supabase/admin-draw-migration.sql`](supabase/admin-draw-migration.sql) se non l'hai già fatto, poi riesegui `schema.sql` per applicare le impostazioni Realtime, il flusso OTP e le notifiche.
   Associa l'email dell'account GitHub dell'amministratore nel database (non inserirla nel repository):

   ```sql
   update public.admin_users
   set github_email = 'EMAIL_ASSOCIATA_ALL_ACCOUNT_GITHUB'
   where github_username = 'USERNAME_ACCOUNT_GITHUB_AMMINISTRATORE';
   ```
3. In Supabase, abilita **Authentication → Providers → Email**. Imposta il template email di accesso per mostrare `{{ .Token }}` come codice OTP. Configura un server SMTP personalizzato per la consegna affidabile dei codici; con Resend, usa `smtp.resend.com`, la porta `465` o `587`, username `resend` e la chiave API come password. Il mittente deve appartenere a un dominio verificato.
4. Abilita l'estensione **Vault** da **Database → Extensions**. `schema.sql` abilita `pg_net` e invia le notifiche di evento tramite l'API Resend. Crea nel Vault due segreti, senza inserirli nel repository:

   ```sql
   select vault.create_secret('CHIAVE_API_RESEND', 'resend_api_key', 'Chiave per le notifiche email');
   select vault.create_secret('Santa Cloud <notifiche@tuo-dominio.it>', 'notification_from', 'Mittente delle notifiche');
   select vault.create_secret('https://IL_TUO_PROJECT_REF.supabase.co', 'supabase_url', 'URL pubblico Supabase per i link delle foto dei premi');
   ```

   Se i segreti vengono aggiunti dopo le prime notifiche, rilancia gli invii rimasti in coda:

   ```sql
   select public.retry_participant_notifications();
   ```

5. Pubblica la Edge Function per gestire le richieste email senza esporre al browser se un indirizzo è già iscritto:

   ```sh
   supabase link --project-ref IL_TUO_PROJECT_REF
   supabase secrets set RESEND_API_KEY='LA_TUA_CHIAVE_API' RESEND_FROM='Santa Cloud <notifiche@tuo-dominio-verificato.it>'
   supabase functions deploy request-registration-email
   ```

   Sostituisci i valori segnaposto; `RESEND_FROM` deve corrispondere al mittente verificato. Usa gli stessi valori dei segreti Vault: i segreti Vault usati dalle notifiche SQL non sono accessibili automaticamente alla Edge Function. La chiave resta nei segreti della Edge Function e non va inserita nel sito o nel repository.
6. In **Project Settings → API**, copia il Project URL e la chiave **anon/public** in `site/config.js`. La chiave `service_role` non deve mai essere inserita nel sito.
7. In locale, servi la cartella `site` con un server statico (ad esempio `python3 -m http.server 8000 --directory site`) e apri `http://localhost:8000`.
8. In Supabase, abilita il provider GitHub in **Authentication → Providers** e inserisci la Callback URL mostrata da Supabase nella GitHub OAuth App.
9. Imposta l'URL del sito come autorizzato in Supabase: **Authentication → URL Configuration → Redirect URLs**.
10. Per pubblicare, abilita **Settings → Pages → Build and deployment → GitHub Actions**. Il workflow pubblica `site/` a ogni push su `main`.

## Come funziona

L'iscrizione richiede nome, email e un codice OTP inviato da Supabase Auth. Una Edge Function controlla lato server se l'email è già iscritta: in tal caso invia un avviso via Resend senza inviare un OTP; altrimenti richiede il codice OTP. La risposta del browser non rivela quale caso si è verificato. Le email di avviso sono limitate a una ogni minuto per indirizzo. Se il codice non arriva, l'utente può richiedere un'altra email dopo 30 secondi, nel rispetto dei limiti di invio di Supabase. La funzione `register_participant` rifinisce e normalizza gli spazi nel nome, verifica lato database che la sessione appartenga a un utente con email confermata, assegna un numero progressivo ai nomi duplicati e impedisce iscrizioni duplicate per email. Gli indirizzi sono conservati in `participant_contacts`, una tabella privata senza accesso diretto dal browser; `admin_results()` restituisce nomi, premi e stato del ritiro, mai gli indirizzi email. Nessun premio viene assegnato durante l'iscrizione.

Un outbox privato registra gli invii email. I trigger inviano una conferma via Resend dopo una nuova iscrizione verificata, includendo il nome assegnato; notificano quando le iscrizioni vengono chiuse, riaperte mantenendo i partecipanti o quando un partecipante viene rimosso; e, al termine del sorteggio, comunicano a ciascun iscritto verificato il premio vinto oppure che non ha vinto. La mail dei vincitori ricorda che il premio va ritirato entro cinque minuti. Dopo il sorteggio, l'amministratore può indicare per ogni vincitore se il premio è stato ritirato oppure se non si è presentato/ha rinunciato; il partecipante riceve una mail con l'esito registrato e il nome del premio. La seconda scelta richiede una conferma aggiuntiva e riassegna casualmente il premio a un partecipante che non aveva vinto. Se non ci sono partecipanti idonei, il premio torna tra quelli disponibili. Per i partecipanti registrati prima dell'attivazione dell'OTP non è disponibile un indirizzo verificato, quindi non possono ricevere queste notifiche; l'area admin segnala l'assenza dell'indirizzo.

Un ritiro registrato per errore può essere riportato in attesa: viene inviata una rettifica al partecipante. Per correggere una rinuncia, l'amministratore usa **Correggi rinuncia** e conferma l'operazione: il premio torna al vincitore originario e, se era stato riassegnato, viene tolto al nuovo vincitore, che riceve una rettifica. Il vincitore originario riceve una nuova notifica. Se il nuovo vincitore ha già ritirato o rinunciato, occorre correggere prima il suo stato. Per le rinunce registrate prima di questa funzione non è nota automaticamente la destinazione: l'amministratore deve scegliere se il premio era tornato disponibile o a chi era stato riassegnato, verificando la scelta prima di confermare. Le notifiche di risultato e ritiro superate e non ancora inviate vengono annullate; quelle già inoltrate al servizio email non sono revocabili. Gli invii restano soggetti alla disponibilità dell'indirizzo verificato e del servizio email.

L'amministratore è l'account GitHub configurato in `admin_users`, con username e email GitHub corrispondenti. L'amministratore visualizza il numero di iscritti e può aprire o chiudere le iscrizioni indipendentemente dal sorteggio. Quando le riapre, può scegliere se mantenere o cancellare i partecipanti già registrati. Può inoltre rimuovere manualmente un partecipante dalla tabella risultati: il partecipante riceverà una mail che lo informa della rimozione da parte dell'amministratore e lo invita a scrivere a cloud@santa.ugolopez.it. Dalla stessa tabella può rimandare manualmente la mail di avvenuta iscrizione oppure, per i vincitori, la mail del premio assegnato. Dopo il sorteggio può resettare l'evento: il reset cancella partecipanti e assegnazioni, invia a tutti una mail che informa che la lotteria è terminata e ringrazia i partecipanti, lascia le iscrizioni chiuse e chiede se eliminare tutti i premi oppure mantenerli ripristinandone lo stock iniziale. Il sorteggio viene avviato dall'amministratore; se le iscrizioni sono ancora aperte, il sito chiede prima di chiuderle. La funzione `run_draw` usa un lock transazionale per assegnare casualmente i premi disponibili. Se i partecipanti sono più dei premi, vengono scelti casualmente i vincitori e agli altri viene mostrato un messaggio di consolazione. Se sono meno dei premi, viene mostrato un avviso prima di procedere.

Il sito mostra a tutti l'elenco dei premi e il numero di partecipanti; dopo il sorteggio, il totale e l'elenco dei premi non ancora ritirati comprendono quelli non assegnati e quelli assegnati in attesa di ritiro, distinguendoli per tipo. Un premio in attesa resta riservato al suo vincitore e non può essere assegnato a un altro partecipante fino alla rinuncia. Un broadcast Supabase Realtime senza dati personali aggiorna i dati pubblici e la lista admin senza polling. L'area d'iscrizione non viene mostrata all'amministratore autenticato. Solo l'amministratore autenticato vede la tabella dei partecipanti, il premio assegnato a ciascuno e i controlli per registrare il ritiro o la rinuncia; resta disponibile anche l'aggiornamento manuale. Ogni partecipante può digitare di nuovo il proprio nome per vedere il proprio risultato.

Il frontend non richiede una build né pacchetti da installare; usa HTML, CSS e JavaScript nativi e carica il client Supabase JS da CDN per gli aggiornamenti Realtime. La dashboard non mostra gli indirizzi email; applica comunque una politica di conservazione dei dati adeguata e informa i partecipanti sull'uso dei loro dati. Per eventi aperti al pubblico, aggiungi protezioni anti-abuso (per esempio CAPTCHA e rate limiting) prima di affidarle un inventario di valore.

## Gestire l'inventario

Nella dashboard usa **Gestione premi → Aggiungi premio**. Inserisci il nome, la quantità e, se disponibili, una descrizione e una foto JPEG, PNG o WebP fino a 2 MB. La foto può essere scelta come file, incollata mentre il modulo è aperto o trascinata nell'apposita area. Puoi aggiungere, modificare o eliminare premi anche con iscrizioni aperte e partecipanti già iscritti, fino al sorteggio. Serve almeno un premio per aprire le iscrizioni e per effettuare il sorteggio. Dopo il sorteggio la lista è bloccata fino al reset. Le foto sono pubbliche: non caricare immagini riservate.
