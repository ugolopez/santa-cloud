# Santa Cloud

Una piccola app per distribuire regali in modo casuale durante un evento. Il sito è statico e gratuito su GitHub Pages; Supabase Free conserva le registrazioni e assegna ogni regalo con una transazione nel database.

## Avvio rapido

1. Crea un progetto gratuito su [Supabase](https://supabase.com/).
2. In **SQL Editor**, esegui [`supabase/schema.sql`](supabase/schema.sql). L'inventario iniziale contiene Zaino, Felpa, Polo e T-shirt (1 ciascuno) e Penna (2). Se avevi già eseguito la versione precedente dello schema, esegui invece [`supabase/update-inventory.sql`](supabase/update-inventory.sql), prima di qualsiasi registrazione.
3. In **Project Settings → API**, copia il Project URL e la chiave **anon/public** in `site/config.js`. La chiave `service_role` non deve mai essere inserita nel sito.
4. In locale, servi la cartella `site` con un server statico (ad esempio `python3 -m http.server 8000 --directory site`) e apri `http://localhost:8000`.
5. Per pubblicare, abilita **Settings → Pages → Build and deployment → GitHub Actions**. Il workflow pubblica `site/` a ogni push su `main`; l'URL sarà indicato in **Settings → Pages**.

## Come funziona

La funzione `register_and_assign` normalizza i nomi, consente una sola registrazione per nome e usa un lock transazionale per assegnare un'unità casuale tra quelle ancora disponibili. In caso di nome già registrato, restituisce lo stesso regalo; se l'inventario è esaurito, non crea una registrazione. Il sito mostra il numero di partecipanti e i regali rimasti, aggiornati ogni 10 secondi, senza pubblicare i nomi dei partecipanti.

Il frontend usa solo HTML, CSS e JavaScript nativi: non serve installare dipendenze. È pensato per una demo/evento; essendo una pagina pubblica senza account, non raccogliere dati sensibili. Per eventi aperti al pubblico, aggiungi protezioni anti-abuso (per esempio CAPTCHA e rate limiting) prima di affidarle un inventario di valore.

## Gestire l'inventario

Per vedere o modificare le quantità, usa il SQL Editor di Supabase. Ad esempio:

```sql
update public.prizes
set initial_stock = 1, remaining_stock = 1
where name = 'Zaino';
```

Le modifiche delle quantità azzerano la disponibilità assegnata per quel regalo: esegui gli aggiornamenti solo prima dell'evento o dopo aver deciso di azzerare le assegnazioni.
