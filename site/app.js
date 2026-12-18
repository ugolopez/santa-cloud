(() => {
  const config = window.SANTA_CLOUD_CONFIG ?? {};
  const participantArea = document.querySelector("#participant-area");
  const form = document.querySelector("#registration-form");
  const nameInput = document.querySelector("#attendee-name");
  const submitButton = document.querySelector("#submit-button");
  const formMessage = document.querySelector("#form-message");
  const resultCard = document.querySelector("#result-card");
  const giftName = document.querySelector("#gift-name");
  const resultNote = document.querySelector("#result-note");
  const remainingCount = document.querySelector("#remaining-count");
  const giftCountLabel = document.querySelector("#gift-count-label");
  const participantCount = document.querySelector("#participant-count");
  const prizeListTitle = document.querySelector("#prize-list-title");
  const stockBar = document.querySelector("#stock-bar");
  const statusMessage = document.querySelector("#status-message");
  const adminLoginButton = document.querySelector("#admin-login-button");
  const adminLogoutButton = document.querySelector("#admin-logout-button");
  const adminMessage = document.querySelector("#admin-message");
  const adminPanel = document.querySelector("#admin-panel");
  const adminStatus = document.querySelector("#admin-status");
  const refreshAdminButton = document.querySelector("#refresh-admin-button");
  const drawButton = document.querySelector("#draw-button");
  const resetButton = document.querySelector("#reset-button");
  const registrationToggleButton = document.querySelector("#registration-toggle-button");
  const adminResults = document.querySelector("#admin-results");
  const adminResultRows = document.querySelector("#admin-result-rows");
  const prizeList = document.querySelector("#prize-list");
  const consolationMessage = "Peccato, non hai vinto. Ritenta, sarai più fortunato!";
  let adminState = null;
  let realtimeClient = null;
  let participantRealtimeChannel = null;
  let participantRefreshTimeout = null;

  const isConfigured =
    typeof config.supabaseUrl === "string" &&
    config.supabaseUrl.startsWith("https://") &&
    !config.supabaseUrl.includes("YOUR_PROJECT_ID") &&
    typeof config.supabaseAnonKey === "string" &&
    config.supabaseAnonKey.length > 20 &&
    !config.supabaseAnonKey.includes("YOUR_SUPABASE_ANON_KEY");

  let totalGifts = 0;

  function getAccessToken() {
    try {
      return JSON.parse(localStorage.getItem("santa-cloud-session") ?? "null")?.access_token || null;
    } catch {
      return null;
    }
  }

  function storeOAuthSession() {
    const hash = window.location.hash;
    const params = new URLSearchParams(hash.startsWith("#") ? hash.slice(1) : "");
    const oauthError = params.get("error_description") || params.get("error");
    if (oauthError) {
      adminMessage.textContent = `Accesso GitHub non riuscito: ${oauthError}`;
      adminMessage.hidden = false;
      window.history.replaceState(null, "", window.location.pathname + window.location.search);
      return;
    }

    if (!hash.startsWith("#")) {
      if (new URLSearchParams(window.location.search).has("code")) {
        adminMessage.textContent = "Supabase ha restituito un codice OAuth invece della sessione attesa, verifica la configurazione del provider GitHub";
        adminMessage.hidden = false;
      }
      return;
    }

    const accessToken = params.get("access_token");
    if (!accessToken) {
      adminMessage.textContent = "Il ritorno da GitHub non contiene una sessione di accesso, verifica la configurazione OAuth in Supabase";
      adminMessage.hidden = false;
      window.history.replaceState(null, "", window.location.pathname + window.location.search);
      return;
    }
    localStorage.setItem("santa-cloud-session", JSON.stringify({
      access_token: accessToken,
      refresh_token: params.get("refresh_token"),
      expires_at: params.get("expires_at")
    }));
    window.history.replaceState(null, "", window.location.pathname + window.location.search);
  }

  storeOAuthSession();
  participantArea.hidden = Boolean(getAccessToken());

  function setStatus(message, isError = false) {
    statusMessage.textContent = message;
    statusMessage.classList.toggle("error", isError);
  }

  function setAdminStatus(message) {
    adminStatus.textContent = message;
    adminStatus.hidden = !message;
  }

  async function callRpc(functionName, payload = {}) {
    const accessToken = getAccessToken();
    const controller = new AbortController();
    const timeoutId = window.setTimeout(() => controller.abort(), 15_000);

    try {
      const response = await fetch(
        `${config.supabaseUrl.replace(/\/$/, "")}/rest/v1/rpc/${functionName}`,
        {
          method: "POST",
          headers: {
            apikey: config.supabaseAnonKey,
            Authorization: `Bearer ${accessToken || config.supabaseAnonKey}`,
            "Content-Type": "application/json"
          },
          body: JSON.stringify(payload),
          signal: controller.signal
        }
      );
      const result = await response.json().catch(() => null);
      if (!response.ok) {
        throw new Error(result?.message || result?.details || "Richiesta non riuscita");
      }
      return result;
    } catch (error) {
      if (controller.signal.aborted) {
        throw new Error("Supabase non ha risposto entro 15 secondi");
      }
      throw error;
    } finally {
      window.clearTimeout(timeoutId);
    }
  }

  function updateWorkshopStatus(status) {
    const participants = Number(status.participants_count);
    totalGifts = Number(status.total_gifts);
    const registrationsOpen = status.registrations_open;
    const drawCompleted = status.draw_completed;

    if (![participants, totalGifts].every(Number.isFinite)) {
      throw new Error("Il laboratorio ha restituito uno stato non valido");
    }

    remainingCount.textContent = drawCompleted
      ? String(status.remaining_gifts)
      : String(totalGifts);
    giftCountLabel.textContent = drawCompleted ? "premi ancora in palio" : "premi in palio";
    prizeListTitle.textContent = drawCompleted ? "Premi ancora in palio" : "Premi in palio";
    participantCount.textContent = String(participants);
    stockBar.style.width = "0%";

    if (drawCompleted) {
      setStatus("Sorteggio completato");
      submitButton.disabled = true;
      nameInput.disabled = true;
    } else if (!registrationsOpen) {
      setStatus("Le iscrizioni sono chiuse");
      submitButton.disabled = true;
      nameInput.disabled = true;
    } else {
      submitButton.disabled = false;
      nameInput.disabled = false;
      setStatus("Iscrizioni aperte");
    }
  }

  async function refreshWorkshopStatus() {
    try {
      const status = await callRpc("workshop_status");
      updateWorkshopStatus(status);
    } catch (error) {
      setStatus("Stato del laboratorio non disponibile, riprova tra poco", true);
      console.error("Could not load workshop status:", error);
    }
  }

  async function refreshPrizeList() {
    try {
      const prizes = await callRpc("prize_list");
      prizeList.innerHTML = prizes.length
        ? prizes.map((prize) =>
          `<li><span>${escapeHtml(prize.name)}</span><strong>× ${escapeHtml(prize.quantity)}</strong></li>`
        ).join("")
        : "<li>Nessun premio configurato</li>";
    } catch (error) {
      prizeList.innerHTML = `<li>Elenco premi non disponibile: ${escapeHtml(error.message)}</li>`;
      console.error("Could not load prize list:", error);
    }
  }

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    formMessage.hidden = true;
    resultCard.hidden = true;

    if (!isConfigured) {
      formMessage.textContent = "Il laboratorio non è ancora configurato, inserisci i dati Supabase nelle impostazioni del sito";
      formMessage.hidden = false;
      return;
    }

    submitButton.disabled = true;
    nameInput.disabled = true;
    submitButton.querySelector("span:first-child").textContent = "Mi iscrivo…";

    try {
      const attendeeName = nameInput.value.trim();
      const result = await callRpc("register_participant", {
        p_name: attendeeName
      });

      giftName.textContent = "Iscrizione confermata";
      resultNote.textContent = result.already_registered
        ? "Questo nome era già iscritto, il premio sarà visibile dopo il sorteggio"
        : "Sei nella lista, il premio sarà visibile dopo il sorteggio";
      resultCard.hidden = false;
      nameInput.value = "";
      updateWorkshopStatus(result);
    } catch (error) {
      formMessage.textContent = error.message || "Non è stato possibile completare l'iscrizione";
      formMessage.hidden = false;
      await refreshWorkshopStatus();
      console.error("Could not assign a gift:", error);
    } finally {
      submitButton.querySelector("span:first-child").textContent = "Iscrivimi al sorteggio";
    }
  });

  async function checkParticipantResult() {
    if (!nameInput.value.trim()) return;
    resultCard.hidden = true;
    try {
      const result = await callRpc("participant_result", { p_name: nameInput.value.trim() });
      if (result.draw_completed && result.gift_name) {
        giftName.textContent = result.gift_name;
        resultNote.textContent = "Questo è il premio assegnato al tuo nome";
        resultCard.hidden = false;
      }
    } catch (error) {
      console.error("Could not retrieve participant result:", error);
    }
  }

  nameInput.addEventListener("input", () => {
    resultCard.hidden = true;
    formMessage.hidden = true;
  });

  async function refreshAdmin() {
    const loggedIn = Boolean(getAccessToken());
    adminLoginButton.hidden = loggedIn;
    adminLogoutButton.hidden = !loggedIn;
    setAdminStatus("");
    if (!loggedIn) {
      stopAdminRealtime();
      adminPanel.hidden = true;
      participantArea.hidden = false;
      adminState = null;
      return;
    }

    try {
      const status = await callRpc("admin_status");
      adminState = status;
      adminMessage.hidden = true;
      participantArea.hidden = true;
      adminPanel.hidden = false;
      registrationToggleButton.hidden = status.draw_completed;
      resetButton.hidden = !status.draw_completed;
      registrationToggleButton.textContent = status.registrations_open
        ? "Chiudi iscrizioni"
        : "Apri iscrizioni";
      drawButton.disabled = status.draw_completed;
      drawButton.textContent = status.draw_completed
        ? "Sorteggio già completato"
        : "Effettua il sorteggio";
      await Promise.all([refreshWorkshopStatus(), refreshAdminResults()]);
      startAdminRealtime();
    } catch (error) {
      stopAdminRealtime();
      adminPanel.hidden = true;
      adminLoginButton.hidden = false;
      adminLogoutButton.hidden = true;
      participantArea.hidden = false;
      adminState = null;
      adminMessage.textContent = `Accesso amministratore non riuscito: ${error.message} Verifica che il database abbia lo schema aggiornato e che l'email GitHub in admin_users corrisponda a quella dell'account`;
      adminMessage.hidden = false;
      console.error("Administrator check failed:", error);
    }
  }

  async function refreshAdminResults() {
    try {
      const results = await callRpc("admin_results");
      adminResults.hidden = false;
      adminResultRows.innerHTML = results.length
        ? results.map((row) => {
          const result = row.gift_name
            || (adminState?.draw_completed ? consolationMessage : "Non ancora sorteggiato");
          return `<tr><td>${escapeHtml(row.display_name)}</td><td>${escapeHtml(result)}</td></tr>`;
        }).join("")
        : '<tr><td colspan="2">Nessun partecipante iscritto</td></tr>';
    } catch (error) {
      setAdminStatus(error.message);
    }
  }

  function scheduleAdminRefresh() {
    if (participantRefreshTimeout !== null) {
      window.clearTimeout(participantRefreshTimeout);
    }
    participantRefreshTimeout = window.setTimeout(async () => {
      participantRefreshTimeout = null;
      if (!getAccessToken()) return;
      await Promise.all([refreshAdmin(), refreshPrizeList()]);
    }, 250);
  }

  function startAdminRealtime() {
    if (participantRealtimeChannel) return;
    if (typeof window.supabase?.createClient !== "function") {
      setAdminStatus("Aggiornamenti automatici non disponibili, usa Aggiorna dati");
      console.error("Supabase Realtime client is unavailable");
      return;
    }

    try {
      realtimeClient = realtimeClient || window.supabase.createClient(
        config.supabaseUrl,
        config.supabaseAnonKey,
        {
          auth: {
            autoRefreshToken: false,
            detectSessionInUrl: false,
            persistSession: false
          }
        }
      );
      realtimeClient.realtime.setAuth(getAccessToken());

      const channel = realtimeClient
        .channel("participants", { config: { private: true } })
        .on(
          "broadcast",
          { event: "participant_change" },
          scheduleAdminRefresh
        )
        .on(
          "postgres_changes",
          { event: "*", schema: "public", table: "participants" },
          scheduleAdminRefresh
        );
      participantRealtimeChannel = channel;
      channel.subscribe((status, error) => {
        if (participantRealtimeChannel !== channel) return;
        if (status === "SUBSCRIBED") {
          setAdminStatus("");
          scheduleAdminRefresh();
        } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT") {
          setAdminStatus("Aggiornamento automatico non disponibile, usa Aggiorna dati");
          console.error("Supabase Realtime subscription failed:", error);
        }
      });
    } catch (error) {
      setAdminStatus("Aggiornamento automatico non disponibile, usa Aggiorna dati");
      console.error("Could not start Supabase Realtime:", error);
    }
  }

  function stopAdminRealtime() {
    if (participantRefreshTimeout !== null) {
      window.clearTimeout(participantRefreshTimeout);
      participantRefreshTimeout = null;
    }
    if (realtimeClient && participantRealtimeChannel) {
      const channel = participantRealtimeChannel;
      participantRealtimeChannel = null;
      realtimeClient.removeChannel(channel).catch((error) => {
        console.error("Could not stop Supabase Realtime:", error);
      });
    }
  }

  function escapeHtml(value) {
    const element = document.createElement("div");
    element.textContent = value ?? "";
    return element.innerHTML;
  }

  adminLoginButton.addEventListener("click", async () => {
    adminMessage.hidden = true;
    const redirectTo = encodeURIComponent(window.location.href.split(/[?#]/)[0]);
    window.location.assign(
      `${config.supabaseUrl.replace(/\/$/, "")}/auth/v1/authorize?provider=github&redirect_to=${redirectTo}`
    );
  });

  adminLogoutButton.addEventListener("click", async () => {
    const accessToken = getAccessToken();
    adminLogoutButton.disabled = true;
    let logoutError = null;

    try {
      if (accessToken) {
        const controller = new AbortController();
        const timeoutId = window.setTimeout(() => controller.abort(), 15_000);
        try {
          const response = await fetch(
            `${config.supabaseUrl.replace(/\/$/, "")}/auth/v1/logout`,
            {
              method: "POST",
              headers: {
                apikey: config.supabaseAnonKey,
                Authorization: `Bearer ${accessToken}`
              },
              signal: controller.signal
            }
          );
          if (!response.ok) {
            const result = await response.json().catch(() => null);
            throw new Error(result?.message || "Supabase non ha terminato la sessione");
          }
        } finally {
          window.clearTimeout(timeoutId);
        }
      }
    } catch (error) {
      logoutError = error.name === "AbortError"
        ? new Error("Supabase non ha risposto durante la disconnessione")
        : error;
    } finally {
      localStorage.removeItem("santa-cloud-session");
      stopAdminRealtime();
      adminMessage.hidden = true;
      await refreshAdmin();
      if (logoutError) {
        adminMessage.textContent = `Disconnessione locale completata, ma Supabase non ha revocato la sessione: ${logoutError.message}`;
        adminMessage.hidden = false;
      }
      adminLogoutButton.disabled = false;
    }
  });

  refreshAdminButton.addEventListener("click", async () => {
    refreshAdminButton.disabled = true;
    try {
      await refreshAdmin();
    } finally {
      refreshAdminButton.disabled = false;
    }
  });

  registrationToggleButton.addEventListener("click", async () => {
    if (!adminState || adminState.draw_completed) return;
    const openRegistrations = !adminState.registrations_open;
    let clearParticipants = false;

    if (openRegistrations) {
      clearParticipants = confirm(
        "Vuoi cancellare i partecipanti già iscritti? Premi OK per cancellarli oppure Annulla per mantenerli"
      );
      const choice = clearParticipants
        ? "riaprire le iscrizioni e cancellare tutti i partecipanti esistenti"
        : "riaprire le iscrizioni mantenendo i partecipanti esistenti";
      if (!confirm(`Confermi di ${choice}?`)) return;
    } else if (!confirm("Chiudere le iscrizioni ora?")) {
      return;
    }

    registrationToggleButton.disabled = true;
    try {
      await callRpc("set_registration_state", {
        p_open: openRegistrations,
        p_clear_participants: clearParticipants
      });
      await refreshAdmin();
    } catch (error) {
      setAdminStatus(error.message);
    } finally {
      registrationToggleButton.disabled = false;
    }
  });

  drawButton.addEventListener("click", async () => {
    if (!adminState || adminState.draw_completed) return;

    if (adminState.registrations_open) {
      if (!confirm("Le iscrizioni sono ancora aperte, vuoi chiuderle prima di effettuare il sorteggio?")) return;
      try {
        await callRpc("set_registration_state", {
          p_open: false,
          p_clear_participants: false
        });
        await refreshAdmin();
      } catch (error) {
        setAdminStatus(error.message);
        return;
      }
    }

    if (Number(adminState.participants_count) === 0) {
      alert("Il sorteggio non può essere effettuato: non ci sono iscritti");
      await refreshAdmin();
      return;
    }

    if (Number(adminState.participants_count) < Number(adminState.total_gifts)) {
      if (!confirm("Attenzione: ci sono meno iscritti dei premi disponibili, procedere comunque con il sorteggio?")) return;
    }

    if (!confirm("Effettuare il sorteggio ora?")) return;

    drawButton.disabled = true;
    try {
      const result = await callRpc("run_draw");
      await refreshAdmin();
      await Promise.all([refreshWorkshopStatus(), refreshPrizeList()]);
      const warning = result.warning ? ` · Attenzione: ${result.warning}` : "";
      setAdminStatus(`Sorteggio completato · ${result.assigned_count} assegnazioni${warning}`);
    } catch (error) {
      setAdminStatus(error.message);
      drawButton.disabled = false;
    }
  });

  resetButton.addEventListener("click", async () => {
    if (!adminState?.draw_completed) return;
    if (!confirm("Il reset cancellerà partecipanti e assegnazioni, ripristinerà i premi e riaprirà le iscrizioni, continuare?")) return;

    resetButton.disabled = true;
    try {
      await callRpc("reset_workshop");
      await Promise.all([refreshAdmin(), refreshWorkshopStatus(), refreshPrizeList()]);
    } catch (error) {
      setAdminStatus(error.message);
    } finally {
      resetButton.disabled = false;
    }
  });

  nameInput.addEventListener("change", checkParticipantResult);

  if (!isConfigured) {
    setStatus("Configura Supabase per aprire il laboratorio", true);
    submitButton.disabled = true;
  } else {
    refreshWorkshopStatus();
    refreshPrizeList();
    refreshAdmin();
  }
})();
