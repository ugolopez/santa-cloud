(() => {
  const config = window.SANTA_CLOUD_CONFIG ?? {};
  const participantArea = document.querySelector("#participant-area");
  const form = document.querySelector("#registration-form");
  const nameInput = document.querySelector("#attendee-name");
  const emailInput = document.querySelector("#attendee-email");
  const verificationFields = document.querySelector("#verification-fields");
  const verificationCodeInput = document.querySelector("#verification-code");
  const emailRequestMessage = document.querySelector("#email-request-message");
  const resendCodeButton = document.querySelector("#resend-code-button");
  const changeEmailButton = document.querySelector("#change-email-button");
  const cancelVerificationButton = document.querySelector("#cancel-verification-button");
  const submitButton = document.querySelector("#submit-button");
  const submitButtonLabel = submitButton.querySelector("span:first-child");
  const formMessage = document.querySelector("#form-message");
  const resultCard = document.querySelector("#result-card");
  const resultKicker = document.querySelector("#result-kicker");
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
  const prizeEditor = document.querySelector("#prize-editor");
  const prizeEditorLocked = document.querySelector("#prize-editor-locked");
  const adminPrizeList = document.querySelector("#admin-prize-list");
  const prizeForm = document.querySelector("#prize-form");
  const prizeName = document.querySelector("#prize-name");
  const prizeDescription = document.querySelector("#prize-description");
  const prizeQuantity = document.querySelector("#prize-quantity");
  const prizeImage = document.querySelector("#prize-image");
  const prizeImageDrop = document.querySelector("#prize-image-drop");
  const prizeImageSelection = document.querySelector("#prize-image-selection");
  const prizeImagePreview = document.querySelector("#prize-image-preview");
  const prizeImageName = document.querySelector("#prize-image-name");
  const prizeImageClear = document.querySelector("#prize-image-clear");
  const prizeRemoveImage = document.querySelector("#prize-remove-image");
  const prizeRemoveImageLabel = document.querySelector("#prize-remove-image-label");
  const prizeFormMessage = document.querySelector("#prize-form-message");
  const addPrizeButton = document.querySelector("#add-prize-button");
  const prizeFormCancel = document.querySelector("#prize-form-cancel");
  const consolationMessage = "Peccato, non hai vinto. Ritenta, sarai più fortunato!";
  let adminState = null;
  let realtimeClient = null;
  let participantAuthClient = null;
  let participantRealtimeChannel = null;
  let participantRefreshTimeout = null;
  let participantStatusPollingInterval = null;
  let signupStep = "details";
  let pendingRegistration = null;
  let resendAvailableAt = 0;
  let resendCountdownInterval = null;
  let registrationAllowed = true;
  let registrationSubmitting = false;
  let adminPrizes = [];
  let editingPrize = null;
  let savingPrize = false;
  let selectedPrizeImage = null;
  let prizeImagePreviewUrl = null;
  let invalidPrizeImage = false;
  const prizeImageExtensions = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
  const pendingRegistrationStorageKey = "santa-cloud-pending-registration";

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

  function getParticipantAuthClient() {
    if (typeof window.supabase?.createClient !== "function") {
      throw new Error("Il servizio di verifica email non è disponibile");
    }

    participantAuthClient = participantAuthClient || window.supabase.createClient(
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
    return participantAuthClient;
  }

  function updateSignupControls() {
    const detailsStep = signupStep === "details";
    nameInput.disabled = !registrationAllowed || registrationSubmitting || !detailsStep;
    emailInput.disabled = !registrationAllowed || registrationSubmitting || !detailsStep;
    verificationCodeInput.disabled = !registrationAllowed || registrationSubmitting || detailsStep;
    submitButton.disabled = !registrationAllowed || registrationSubmitting;
    updateResendButton();
    changeEmailButton.disabled = registrationSubmitting;
    cancelVerificationButton.disabled = registrationSubmitting || detailsStep;
  }

  function updateResendButton() {
    const secondsRemaining = Math.max(0, Math.ceil((resendAvailableAt - Date.now()) / 1000));
    resendCodeButton.disabled =
      !registrationAllowed ||
      registrationSubmitting ||
      signupStep !== "verification" ||
      !pendingRegistration ||
      secondsRemaining > 0;
    resendCodeButton.textContent = secondsRemaining > 0
      ? `Invia di nuovo l’email tra ${secondsRemaining} ${secondsRemaining === 1 ? "secondo" : "secondi"}`
      : "Invia di nuovo l’email";

    if (secondsRemaining === 0 && resendCountdownInterval !== null) {
      window.clearInterval(resendCountdownInterval);
      resendCountdownInterval = null;
    }
  }

  function savePendingRegistration() {
    if (!pendingRegistration) return;

    try {
      window.sessionStorage.setItem(pendingRegistrationStorageKey, JSON.stringify({
        ...pendingRegistration,
        resendAvailableAt
      }));
    } catch (error) {
      console.error("Could not save pending participant registration:", error);
    }
  }

  function clearPendingRegistration() {
    pendingRegistration = null;
    resendAvailableAt = 0;
    if (resendCountdownInterval !== null) {
      window.clearInterval(resendCountdownInterval);
      resendCountdownInterval = null;
    }
    try {
      window.sessionStorage.removeItem(pendingRegistrationStorageKey);
    } catch (error) {
      console.error("Could not clear pending participant registration:", error);
    }
    updateResendButton();
  }

  function startResendCooldown() {
    resendAvailableAt = Date.now() + 30_000;
    savePendingRegistration();
    updateResendButton();
    if (resendCountdownInterval !== null) {
      window.clearInterval(resendCountdownInterval);
    }
    resendCountdownInterval = window.setInterval(updateResendButton, 250);
  }

  function restorePendingRegistration() {
    try {
      const saved = JSON.parse(
        window.sessionStorage.getItem(pendingRegistrationStorageKey) ?? "null"
      );
      if (
        !saved ||
        typeof saved.name !== "string" ||
        typeof saved.email !== "string" ||
        !saved.email.includes("@")
      ) {
        return;
      }

      pendingRegistration = { name: saved.name, email: saved.email };
      resendAvailableAt = Number(saved.resendAvailableAt) || 0;
      nameInput.value = saved.name;
      emailInput.value = saved.email;
      setSignupStep("verification");
      if (resendAvailableAt > Date.now()) {
        resendCountdownInterval = window.setInterval(updateResendButton, 250);
      }
    } catch (error) {
      console.error("Could not restore pending participant registration:", error);
    }
  }

  function setSignupStep(step) {
    signupStep = step;
    const verifying = step === "verification";
    verificationFields.hidden = !verifying;
    if (!verifying) emailRequestMessage.hidden = true;
    verificationCodeInput.required = verifying;
    submitButtonLabel.textContent = verifying
      ? "Conferma email e iscrivimi"
      : "Invia email";
    updateSignupControls();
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

  function readAdminSession() {
    try {
      return JSON.parse(localStorage.getItem("santa-cloud-session") ?? "null");
    } catch {
      return null;
    }
  }

  function saveAdminSession(session) {
    const expiresIn = Number(session.expires_in);
    const expiresAt = Number(session.expires_at)
      || (Number.isFinite(expiresIn) ? Math.floor(Date.now() / 1000) + expiresIn : null);
    localStorage.setItem("santa-cloud-session", JSON.stringify({
      access_token: session.access_token,
      refresh_token: session.refresh_token || readAdminSession()?.refresh_token || null,
      expires_at: expiresAt
    }));
  }

  async function refreshAdminSession(force = false) {
    const session = readAdminSession();
    if (!session?.access_token) return null;

    const expiresAt = Number(session.expires_at);
    if (!force && Number.isFinite(expiresAt) && expiresAt > Math.floor(Date.now() / 1000) + 60) {
      return session.access_token;
    }
    if (!session.refresh_token) {
      localStorage.removeItem("santa-cloud-session");
      throw new Error("Sessione scaduta. Accedi di nuovo.");
    }

    const controller = new AbortController();
    const timeoutId = window.setTimeout(() => controller.abort(), 15_000);
    try {
      const response = await fetch(
        `${config.supabaseUrl.replace(/\/$/, "")}/auth/v1/token?grant_type=refresh_token`,
        {
          method: "POST",
          headers: {
            apikey: config.supabaseAnonKey,
            Authorization: `Bearer ${config.supabaseAnonKey}`,
            "Content-Type": "application/json"
          },
          body: JSON.stringify({ refresh_token: session.refresh_token }),
          signal: controller.signal
        }
      );
      const refreshed = await response.json().catch(() => null);
      if (!response.ok || !refreshed?.access_token) {
        localStorage.removeItem("santa-cloud-session");
        throw new Error("Sessione scaduta. Accedi di nuovo.");
      }
      saveAdminSession(refreshed);
      return refreshed.access_token;
    } catch (error) {
      if (controller.signal.aborted) {
        throw new Error("Supabase non ha risposto durante il rinnovo della sessione");
      }
      throw error;
    } finally {
      window.clearTimeout(timeoutId);
    }
  }

  async function callRpc(functionName, payload = {}, accessToken = null) {
    let token = accessToken;
    let retriedExpiredJwt = false;

    if (token === null) {
      token = getAccessToken()
        ? await refreshAdminSession(false)
        : null;
    }

    while (true) {
      const controller = new AbortController();
      const timeoutId = window.setTimeout(() => controller.abort(), 15_000);

      try {
        const response = await fetch(
          `${config.supabaseUrl.replace(/\/$/, "")}/rest/v1/rpc/${functionName}`,
          {
            method: "POST",
            headers: {
              apikey: config.supabaseAnonKey,
              Authorization: `Bearer ${token || config.supabaseAnonKey}`,
              "Content-Type": "application/json"
            },
            body: JSON.stringify(payload),
            signal: controller.signal
          }
        );
        const result = await response.json().catch(() => null);
        if (!response.ok) {
          const message = String(result?.message || result?.details || "");
          const jwtExpired = response.status === 401
            || /JWT expired|jwt expired|token is expired/i.test(message);
          if (jwtExpired && token && accessToken === null && !retriedExpiredJwt) {
            retriedExpiredJwt = true;
            token = await refreshAdminSession(true);
            continue;
          }
          throw new Error(message || "Richiesta non riuscita");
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
  }

  async function requestParticipantEmail(email) {
    const controller = new AbortController();
    const timeoutId = window.setTimeout(() => controller.abort(), 15_000);

    try {
      const response = await fetch(
        `${config.supabaseUrl.replace(/\/$/, "")}/functions/v1/request-registration-email`,
        {
          method: "POST",
          headers: {
            apikey: config.supabaseAnonKey,
            Authorization: `Bearer ${config.supabaseAnonKey}`,
            "Content-Type": "application/json"
          },
          body: JSON.stringify({ email }),
          signal: controller.signal
        }
      );
      const result = await response.json().catch(() => null);
      if (!response.ok) {
        throw new Error(result?.error || "Non è stato possibile inviare l’email");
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
    giftCountLabel.textContent = drawCompleted ? "premi non ancora ritirati" : "premi in palio";
    prizeListTitle.textContent = drawCompleted ? "Premi non ancora ritirati" : "Premi in palio";
    participantCount.textContent = String(participants);
    stockBar.style.width = "0%";
    registrationAllowed = !drawCompleted && registrationsOpen;
    updateSignupControls();

    if (drawCompleted) {
      setStatus("Sorteggio completato");
    } else if (!registrationsOpen) {
      setStatus("Le iscrizioni sono chiuse");
    } else {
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
        ? prizes.map((prize) => {
          const available = prize.available_quantity == null ? "—" : escapeHtml(prize.available_quantity);
          const pending = prize.pending_quantity == null ? "—" : escapeHtml(prize.pending_quantity);
          const image = prizeImageMarkup(prize.image_path);
          const description = prize.description ? `<span class="prize-description">${escapeHtml(prize.description)}</span>` : "";
          return `<tr><td class="prize-photo">${image}</td><th scope="row" class="prize-name"><span>${escapeHtml(prize.name)}</span>${description}</th><td>${available}</td><td>${pending}</td><td>${escapeHtml(prize.quantity)}</td></tr>`;
        }).join("")
        : '<tr><td colspan="5">Nessun premio da assegnare o ritirare</td></tr>';
    } catch (error) {
      prizeList.innerHTML = `<tr><td colspan="5">Elenco premi non disponibile: ${escapeHtml(error.message)}</td></tr>`;
      console.error("Could not load prize list:", error);
    }
  }

  function prizeImageMarkup(path) {
    if (!path) return "";
    if (!/^images\/[0-9a-f-]{36}\.(jpg|png|webp)$/.test(path)) {
      console.error("Invalid prize image path:", path);
      return "";
    }
    const url = `${config.supabaseUrl.replace(/\/$/, "")}/storage/v1/object/public/prize-images/${path}`;
    return `<img class="prize-image" src="${escapeAttribute(url)}" alt="" loading="lazy">`;
  }

  async function refreshAdminPrizes() {
    adminPrizes = await callRpc("admin_prizes");
    const canEdit = !adminState.draw_completed;
    adminPrizeList.innerHTML = adminPrizes.length
      ? adminPrizes.map((prize) => `<li>${prizeImageMarkup(prize.image_path)}<span><strong>${escapeHtml(prize.name)}</strong> × ${escapeHtml(prize.quantity)}${prize.description ? `<span class="admin-prize-description">${escapeHtml(prize.description)}</span>` : ""}</span>${canEdit ? `<button type="button" data-edit-prize="${escapeAttribute(prize.id)}">Modifica</button><button type="button" data-delete-prize="${escapeAttribute(prize.id)}">Elimina</button>` : ""}</li>`).join("")
      : "<li>Nessun premio aggiunto.</li>";
  }

  function clearPrizeImage() {
    if (prizeImagePreviewUrl) URL.revokeObjectURL(prizeImagePreviewUrl);
    prizeImagePreviewUrl = null;
    selectedPrizeImage = null;
    invalidPrizeImage = false;
    prizeImage.value = "";
    prizeImagePreview.removeAttribute("src");
    prizeImageSelection.hidden = true;
    prizeImageName.textContent = "";
  }

  function selectPrizeImage(files) {
    const selectedFiles = Array.from(files);
    const file = selectedFiles[0];
    if (selectedFiles.length !== 1 || !file || !Object.hasOwn(prizeImageExtensions, file.type) || file.size === 0 || file.size > 2 * 1024 * 1024) {
      invalidPrizeImage = true;
      prizeImage.value = "";
      if (!selectedPrizeImage) {
        prizeImagePreview.hidden = true;
        prizeImageName.textContent = "Foto non valida";
      }
      prizeImageSelection.hidden = false;
      prizeFormMessage.textContent = "Scegli una sola foto JPEG, PNG o WebP non vuota, di massimo 2 MB.";
      return;
    }
    clearPrizeImage();
    selectedPrizeImage = file;
    prizeRemoveImage.checked = false;
    prizeImagePreviewUrl = URL.createObjectURL(file);
    prizeImagePreview.src = prizeImagePreviewUrl;
    prizeImagePreview.hidden = false;
    prizeImageName.textContent = file.name || "Foto incollata";
    prizeImageSelection.hidden = false;
    prizeFormMessage.textContent = "";
  }

  function openPrizeForm(prize = null) {
    editingPrize = prize;
    prizeForm.reset();
    clearPrizeImage();
    prizeName.value = prize?.name || "";
    prizeDescription.value = prize?.description || "";
    prizeQuantity.value = prize?.quantity ?? 1;
    prizeRemoveImageLabel.hidden = !prize?.image_path;
    prizeFormMessage.textContent = "";
    prizeForm.hidden = false;
    addPrizeButton.hidden = true;
    prizeName.focus();
  }

  async function storageRequest(path, options) {
    const controller = new AbortController();
    const timeoutId = window.setTimeout(() => controller.abort(), 30_000);
    try {
      const response = await fetch(`${config.supabaseUrl.replace(/\/$/, "")}/storage/v1/object/prize-images${path}`, {
        ...options,
        headers: { apikey: config.supabaseAnonKey, Authorization: `Bearer ${getAccessToken()}`, ...options.headers },
        signal: controller.signal
      });
      const result = await response.json();
      if (!response.ok) throw new Error(result.message || result.error || "Operazione sulla foto non riuscita");
      return result;
    } catch (error) {
      if (controller.signal.aborted) throw new Error("Il servizio foto non ha risposto entro 30 secondi");
      throw error;
    } finally {
      window.clearTimeout(timeoutId);
    }
  }

  async function deletePrizeImage(path) {
    const deleted = await storageRequest("", {
      method: "DELETE",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ prefixes: [path] })
    });
    if (!Array.isArray(deleted) || !deleted.some((item) => item.name === path)) {
      throw new Error("Non è stato possibile rimuovere la vecchia foto");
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

    registrationSubmitting = true;
    updateSignupControls();
    let verifiedAuthClient = null;
    let otpVerified = false;

    try {
      if (signupStep === "details") {
        const attendeeName = nameInput.value.trim();
        const attendeeEmail = emailInput.value.trim().toLowerCase();
        await requestParticipantEmail(attendeeEmail);

        pendingRegistration = { name: attendeeName, email: attendeeEmail };
        startResendCooldown();
        verificationCodeInput.value = "";
        setSignupStep("verification");
        emailRequestMessage.textContent =
          "Controlla la posta: riceverai un codice OTP oppure, se sei già iscritto, un avviso. Inserisci il codice solo se lo hai ricevuto.";
        emailRequestMessage.hidden = false;
        return;
      }

      if (!pendingRegistration) {
        throw new Error("Inserisci di nuovo nome ed email per ricevere un codice");
      }

      verifiedAuthClient = getParticipantAuthClient();
      const { data, error } = await verifiedAuthClient.auth.verifyOtp({
        email: pendingRegistration.email,
        token: verificationCodeInput.value.trim(),
        type: "email"
      });
      if (error) throw error;
      otpVerified = true;

      const accessToken = data.session?.access_token;
      if (!accessToken) {
        throw new Error("La verifica email non ha restituito una sessione valida");
      }

      const result = await callRpc(
        "register_participant",
        { p_name: pendingRegistration.name },
        accessToken
      );

      resultKicker.hidden = !result.already_registered;
      resultKicker.textContent = result.already_registered
        ? "ISCRIZIONE GIÀ PRESENTE"
        : "";
      giftName.textContent = result.already_registered
        ? "Sei già iscritto"
        : "Iscrizione confermata";
      resultNote.textContent = result.already_registered
        ? result.duplicate_reason === "email"
          ? "Questa email è già iscritta: non è stata creata una seconda iscrizione."
          : "Questo nome è già iscritto: non è stata creata una seconda iscrizione."
        : "Attendi il sorteggio per sapere se hai vinto";
      resultCard.hidden = false;
      nameInput.value = "";
      emailInput.value = "";
      verificationCodeInput.value = "";
      clearPendingRegistration();
      setSignupStep("details");
      updateWorkshopStatus(result);
    } catch (error) {
      if (otpVerified) {
        clearPendingRegistration();
        verificationCodeInput.value = "";
        setSignupStep("details");
      }
      formMessage.textContent = error.message || "Non è stato possibile completare l'iscrizione";
      formMessage.hidden = false;
      await refreshWorkshopStatus();
      console.error("Could not assign a gift:", error);
    } finally {
      if (verifiedAuthClient) {
        try {
          await verifiedAuthClient.auth.signOut({ scope: "local" });
        } catch (error) {
          console.error("Could not clear participant authentication:", error);
        }
      }
      registrationSubmitting = false;
      updateSignupControls();
    }
  });

  resendCodeButton.addEventListener("click", async () => {
    if (
      !pendingRegistration ||
      Date.now() < resendAvailableAt ||
      registrationSubmitting ||
      !registrationAllowed
    ) {
      return;
    }

    formMessage.hidden = true;
    registrationSubmitting = true;
    startResendCooldown();
    updateSignupControls();

    try {
      await requestParticipantEmail(pendingRegistration.email);

      emailRequestMessage.textContent =
        "Richiesta inviata. Controlla la posta per il codice OTP o l’avviso di iscrizione già attiva.";
      emailRequestMessage.hidden = false;
    } catch (error) {
      formMessage.textContent = error.message || "Non è stato possibile inviare l’email";
      formMessage.hidden = false;
      console.error("Could not resend participant verification code:", error);
    } finally {
      registrationSubmitting = false;
      updateSignupControls();
    }
  });

  async function checkParticipantResult() {
    if (!nameInput.value.trim()) return;
    resultCard.hidden = true;
    try {
      const result = await callRpc("participant_result", { p_name: nameInput.value.trim() });
      if (result.draw_completed && result.gift_name) {
        resultKicker.hidden = false;
        resultKicker.textContent = "IL TUO RISULTATO È…";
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

  emailInput.addEventListener("input", () => {
    resultCard.hidden = true;
    formMessage.hidden = true;
  });

  verificationCodeInput.addEventListener("input", () => {
    formMessage.hidden = true;
  });

  changeEmailButton.addEventListener("click", () => {
    clearPendingRegistration();
    verificationCodeInput.value = "";
    formMessage.hidden = true;
    setSignupStep("details");
  });

  cancelVerificationButton.addEventListener("click", () => {
    clearPendingRegistration();
    nameInput.value = "";
    emailInput.value = "";
    verificationCodeInput.value = "";
    formMessage.hidden = true;
    setSignupStep("details");
  });

  restorePendingRegistration();

  async function refreshAdmin() {
    const loggedIn = Boolean(getAccessToken());
    adminLoginButton.hidden = loggedIn;
    adminLogoutButton.hidden = !loggedIn;
    setAdminStatus("");
    if (!loggedIn) {
      clearPrizeImage();
      prizeForm.hidden = true;
      addPrizeButton.hidden = false;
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
      const canEditPrizes = !status.draw_completed;
      prizeEditor.hidden = !canEditPrizes;
      prizeEditorLocked.hidden = canEditPrizes;
      if (!canEditPrizes) {
        clearPrizeImage();
        prizeForm.hidden = true;
        addPrizeButton.hidden = false;
        prizeEditorLocked.textContent = "I premi non sono modificabili dopo il sorteggio. Per un nuovo evento, usa il reset.";
      }
      registrationToggleButton.hidden = status.draw_completed;
      resetButton.hidden = !status.draw_completed;
      refreshAdminButton.disabled = status.draw_completed;
      registrationToggleButton.textContent = status.registrations_open
        ? "Chiudi iscrizioni"
        : "Apri iscrizioni";
      drawButton.disabled = status.draw_completed;
      drawButton.textContent = status.draw_completed
        ? "Sorteggio già completato"
        : "Effettua il sorteggio";
      await Promise.all([refreshWorkshopStatus(), refreshAdminResults(), refreshAdminPrizes()]);
    } catch (error) {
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
            || (row.forfeited_prize_name
              ? `Premio non ritirato: ${row.forfeited_prize_name}`
              : adminState?.draw_completed ? consolationMessage : "Non ancora sorteggiato");
          let claimStatus = "—";
          if (row.prize_claim_status === "pending" || row.prize_claim_status === "collected") {
            claimStatus = `<select class="prize-claim-select" data-participant-id="${escapeAttribute(row.participant_id)}" data-previous-status="${row.prize_claim_status}" aria-label="Ritiro del premio per ${escapeAttribute(row.display_name)}">
              <option value="pending" ${row.prize_claim_status === "pending" ? "selected" : ""}>In attesa</option>
              <option value="collected" ${row.prize_claim_status === "collected" ? "selected" : ""}>Ritirato</option>
              ${row.prize_claim_status === "pending" ? '<option value="forfeited">Non ritirato / rinunciato</option>' : ""}
            </select>`;
          } else if (row.prize_claim_status === "forfeited") {
            const candidates = results.filter((candidate) =>
              candidate.gift_name === row.forfeited_prize_name && candidate.prize_claim_status === "pending"
            );
            const legacySource = row.forfeiture_resolution == null
              ? `<label>Destinazione della rinuncia precedente
                  <select class="legacy-prize-source">
                    <option value="">Scegli la destinazione</option>
                    <option value="available">Premio rimesso tra i disponibili</option>
                    ${candidates.map((candidate) => `<option value="${escapeAttribute(candidate.participant_id)}">Riassegnato a ${escapeHtml(candidate.display_name)}</option>`).join("")}
                  </select>
                </label>`
              : "";
            claimStatus = `Non ritirato / rinunciato ${legacySource}
              <button type="button" class="undo-forfeiture-button" data-participant-id="${escapeAttribute(row.participant_id)}"
                data-resolution="${escapeAttribute(row.forfeiture_resolution)}" data-replacement-name="${escapeAttribute(row.forfeiture_replacement_name)}">Correggi rinuncia</button>`;
          }
          return `<tr>
            <td>${escapeHtml(row.display_name)}</td>
            <td>${escapeHtml(result)}</td>
            <td>${claimStatus}</td>
            <td>
              <button type="button" class="reset-button" data-resend-participant="${escapeAttribute(row.participant_id)}" data-resend-type="registration_confirmed" data-participant-name="${escapeAttribute(row.display_name)}">Rimanda iscrizione</button>
              ${row.gift_name ? `<button type="button" class="draw-button" data-resend-participant="${escapeAttribute(row.participant_id)}" data-resend-type="draw_result" data-participant-name="${escapeAttribute(row.display_name)}">Rimanda premio</button>` : ""}
              <button type="button" class="remove-participant-button reset-button" data-remove-participant="${escapeAttribute(row.participant_id)}" data-participant-name="${escapeAttribute(row.display_name)}">Rimuovi</button>
            </td>
          </tr>`;
        }).join("")
        : '<tr><td colspan="4">Nessun partecipante iscritto</td></tr>';
    } catch (error) {
      setAdminStatus(error.message);
    }
  }

  adminResultRows.addEventListener("click", async (event) => {
    const resendButton = event.target.closest("[data-resend-participant]");
    if (resendButton) {
      const participantName = resendButton.dataset.participantName || "questo partecipante";
      const eventType = resendButton.dataset.resendType;
      const label = eventType === "draw_result" ? "il premio" : "l'iscrizione";
      if (!confirm(`Rimandare ${label} a ${participantName}?`)) return;

      resendButton.disabled = true;
      try {
        await callRpc("resend_participant_notification", {
          p_participant_id: resendButton.dataset.resendParticipant,
          p_event_type: eventType
        });
        setAdminStatus(`Email rimandata a ${participantName}`);
      } catch (error) {
        setAdminStatus(error.message);
        resendButton.disabled = false;
      }
      return;
    }

    const button = event.target.closest("[data-remove-participant]");
    if (!button) return;

    const participantName = button.dataset.participantName || "questo partecipante";
    if (!confirm(`Rimuovere ${participantName} dall'elenco? Riceverà una mail con l'indirizzo cloud@santa.ugolopez.it.`)) return;

    button.disabled = true;
    try {
      await callRpc("remove_participant", {
        p_participant_id: button.dataset.removeParticipant
      });
      await Promise.all([refreshAdmin(), refreshWorkshopStatus(), refreshPrizeList()]);
      setAdminStatus(`${participantName} rimosso; email di notifica accodata`);
    } catch (error) {
      setAdminStatus(error.message);
      button.disabled = false;
    }
  });

  function scheduleParticipantRefresh() {
    if (participantRefreshTimeout !== null) {
      window.clearTimeout(participantRefreshTimeout);
    }
    participantRefreshTimeout = window.setTimeout(async () => {
      participantRefreshTimeout = null;
      if (getAccessToken()) {
        await Promise.all([refreshAdmin(), refreshPrizeList()]);
      } else {
        await Promise.all([refreshWorkshopStatus(), refreshPrizeList()]);
      }
    }, 250);
  }

  function startParticipantRealtime() {
    if (participantRealtimeChannel) return;
    if (participantStatusPollingInterval === null) {
      participantStatusPollingInterval = window.setInterval(scheduleParticipantRefresh, 15_000);
    }
    if (typeof window.supabase?.createClient !== "function") {
      if (getAccessToken()) {
        setAdminStatus("Aggiornamenti automatici non disponibili, usa Aggiorna dati");
      }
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
      const channel = realtimeClient
        .channel("participants", { config: { private: false } })
        .on(
          "broadcast",
          { event: "participant_change" },
          scheduleParticipantRefresh
        );
      participantRealtimeChannel = channel;
      channel.subscribe((status, error) => {
        if (participantRealtimeChannel !== channel) return;
        if (status === "SUBSCRIBED") {
          if (getAccessToken()) setAdminStatus("");
          scheduleParticipantRefresh();
        } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT") {
          const reason = error?.message || status;
          if (getAccessToken()) {
            setAdminStatus(`Aggiornamento automatico non disponibile: ${reason}`);
          }
          console.error("Supabase Realtime subscription failed:", error);
        }
      });
    } catch (error) {
      if (getAccessToken()) {
        setAdminStatus(`Aggiornamento automatico non disponibile: ${error.message}`);
      }
      console.error("Could not start Supabase Realtime:", error);
    }
  }

  function escapeHtml(value) {
    const element = document.createElement("div");
    element.textContent = value ?? "";
    return element.innerHTML;
  }

  function escapeAttribute(value) {
    return escapeHtml(value).replace(/"/g, "&quot;");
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
      refreshAdminButton.disabled = Boolean(adminState?.draw_completed);
    }
  });

  addPrizeButton.addEventListener("click", () => openPrizeForm());
  prizeFormCancel.addEventListener("click", () => {
    clearPrizeImage();
    prizeForm.hidden = true;
    addPrizeButton.hidden = false;
    prizeFormMessage.textContent = "";
  });

  prizeImage.addEventListener("change", () => {
    if (prizeImage.files.length) selectPrizeImage(prizeImage.files);
    else {
      clearPrizeImage();
      prizeFormMessage.textContent = "";
    }
  });

  prizeImageClear.addEventListener("click", () => {
    clearPrizeImage();
    prizeFormMessage.textContent = "";
  });

  prizeImageDrop.addEventListener("dragover", (event) => {
    if (savingPrize || !event.dataTransfer.types.includes("Files")) return;
    event.preventDefault();
    event.dataTransfer.dropEffect = "copy";
    prizeImageDrop.classList.add("is-dragging");
  });

  prizeImageDrop.addEventListener("dragleave", () => {
    prizeImageDrop.classList.remove("is-dragging");
  });

  prizeImageDrop.addEventListener("drop", (event) => {
    event.preventDefault();
    prizeImageDrop.classList.remove("is-dragging");
    if (!savingPrize) selectPrizeImage(event.dataTransfer.files);
  });

  document.addEventListener("dragover", (event) => {
    if (!adminPanel.hidden && !prizeEditor.hidden && !prizeForm.hidden && Array.from(event.dataTransfer.types).includes("Files")) {
      event.preventDefault();
    }
  });

  document.addEventListener("drop", (event) => {
    if (!adminPanel.hidden && !prizeEditor.hidden && !prizeForm.hidden && Array.from(event.dataTransfer.types).includes("Files")) {
      event.preventDefault();
      if (!prizeImageDrop.contains(event.target)) {
        prizeFormMessage.textContent = "Trascina la foto nell'apposita area.";
      }
    }
  });

  document.addEventListener("paste", (event) => {
    if (savingPrize || adminPanel.hidden || prizeEditor.hidden || prizeForm.hidden) return;
    const images = Array.from(event.clipboardData?.items || [])
      .filter((item) => item.kind === "file")
      .map((item) => item.getAsFile())
      .filter(Boolean);
    if (!images.length) return;
    event.preventDefault();
    selectPrizeImage(images);
  });

  adminPrizeList.addEventListener("click", async (event) => {
    if (savingPrize) return;
    const edit = event.target.closest("[data-edit-prize]");
    const remove = event.target.closest("[data-delete-prize]");
    const id = edit?.dataset.editPrize || remove?.dataset.deletePrize;
    const prize = adminPrizes.find((item) => String(item.id) === id);
    if (!prize) return;
    if (edit) {
      openPrizeForm(prize);
      return;
    }
    if (!confirm(`Eliminare il premio "${prize.name}"?`)) return;
    savingPrize = true;
    remove.disabled = true;
    try {
      await callRpc("delete_prize", { p_id: prize.id });
      if (String(editingPrize?.id) === String(prize.id)) {
        editingPrize = null;
        clearPrizeImage();
        prizeForm.hidden = true;
        addPrizeButton.hidden = false;
      }
      if (prize.image_path) {
        try {
          await deletePrizeImage(prize.image_path);
        } catch (error) {
          setAdminStatus(`Premio eliminato, ma la foto non è stata rimossa: ${error.message}`);
        }
      }
      await Promise.all([refreshAdminPrizes(), refreshPrizeList(), refreshWorkshopStatus()]);
    } catch (error) {
      setAdminStatus(error.message);
    } finally {
      savingPrize = false;
      remove.disabled = false;
    }
  });

  prizeForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (savingPrize) return;
    const file = selectedPrizeImage;
    if (invalidPrizeImage) {
      prizeFormMessage.textContent = "Scegli una sola foto JPEG, PNG o WebP non vuota, di massimo 2 MB.";
      return;
    }
    if (file && prizeRemoveImage.checked) {
      prizeFormMessage.textContent = "Scegli se sostituire la foto oppure rimuoverla.";
      return;
    }
    savingPrize = true;
    for (const button of prizeForm.querySelectorAll("button")) button.disabled = true;
    prizeImage.disabled = true;
    prizeFormMessage.textContent = "Salvataggio in corso…";
    let uploadedPath = null;
    let saved = false;
    try {
      if (file) {
        uploadedPath = `images/${crypto.randomUUID()}.${prizeImageExtensions[file.type]}`;
        await storageRequest(`/${uploadedPath}`, {
          method: "POST",
          headers: { "Content-Type": file.type, "x-upsert": "false" },
          body: file
        });
      }
      const oldPath = editingPrize?.image_path || null;
      const imagePath = uploadedPath || (prizeRemoveImage.checked ? null : oldPath);
      await callRpc("save_prize", {
        p_id: editingPrize?.id ?? null,
        p_name: prizeName.value,
        p_description: prizeDescription.value,
        p_quantity: Number(prizeQuantity.value),
        p_image_path: imagePath
      });
      saved = true;
      let cleanupWarning = "";
      if (oldPath && oldPath !== imagePath) {
        try {
          await deletePrizeImage(oldPath);
        } catch (error) {
          cleanupWarning = ` Foto precedente non rimossa: ${error.message}`;
        }
      }
      await Promise.all([refreshAdminPrizes(), refreshPrizeList(), refreshWorkshopStatus()]);
      if (event.submitter?.value === "add") {
        openPrizeForm();
        prizeFormMessage.textContent = `Premio salvato.${cleanupWarning}`;
      } else {
        clearPrizeImage();
        prizeForm.hidden = true;
        addPrizeButton.hidden = false;
        setAdminStatus(`Premio salvato.${cleanupWarning}`);
      }
    } catch (error) {
      let message = error.message;
      if (uploadedPath && !saved) {
        try {
          await deletePrizeImage(uploadedPath);
        } catch (cleanupError) {
          message += ` Foto caricata non rimossa: ${cleanupError.message}`;
        }
      }
      prizeFormMessage.textContent = saved ? `Premio salvato, ma aggiornamento non riuscito: ${message}` : message;
    } finally {
      savingPrize = false;
      for (const button of prizeForm.querySelectorAll("button")) button.disabled = false;
      prizeImage.disabled = false;
    }
  });

  adminResultRows.addEventListener("change", async (event) => {
    const select = event.target;
    if (!(select instanceof HTMLSelectElement) || !select.matches(".prize-claim-select")) return;

    const status = select.value;
    const previousStatus = select.dataset.previousStatus;
    if (status === "forfeited" && !confirm(
      "Confermi che sono trascorsi 5 minuti senza ritiro o che il vincitore ha rinunciato? Il premio verrà riassegnato oppure rimesso tra quelli disponibili."
    )) {
      select.value = previousStatus;
      return;
    }

    select.disabled = true;
    try {
      const result = await callRpc("set_prize_claim_status", {
        p_participant_id: select.dataset.participantId,
        p_status: status
      });
      await Promise.all([refreshAdminResults(), refreshWorkshopStatus(), refreshPrizeList()]);
      let message;
      if (result.status === "collected") {
        message = "Ritiro del premio registrato";
      } else if (result.status === "pending") {
        message = "Premio riportato in attesa di ritiro";
      } else if (result.outcome === "reassigned") {
        message = `Premio ${result.prize_name} riassegnato a ${result.replacement_name}`;
      } else {
        message = `Premio ${result.prize_name} rimesso tra quelli disponibili`;
      }
      if (result.participant_has_email === false || result.replacement_has_email === false) {
        message += " · Attenzione: almeno un partecipante non ha un indirizzo email verificato";
      }
      setAdminStatus(message);
    } catch (error) {
      select.value = previousStatus;
      setAdminStatus(error.message);
      await refreshAdminResults();
    } finally {
      select.disabled = false;
    }
  });

  adminResultRows.addEventListener("click", async (event) => {
    const button = event.target.closest(".undo-forfeiture-button");
    if (!button) return;

    let replacementId = null;
    let destination;
    if (button.dataset.resolution === "") {
      const source = button.closest("td").querySelector(".legacy-prize-source");
      if (!source.value) {
        setAdminStatus("Per una rinuncia precedente, scegli dove era finito il premio");
        return;
      }
      if (source.value !== "available") replacementId = source.value;
      destination = source.selectedOptions[0].textContent;
    } else {
      destination = button.dataset.resolution === "available"
        ? "Premio rimesso tra i disponibili"
        : `Riassegnato a ${button.dataset.replacementName || "un altro partecipante"}`;
    }

    if (!confirm(`Confermi la correzione della rinuncia? ${destination}. Se il premio è stato riassegnato, verrà tolto al nuovo vincitore e gli verrà accodata una email di rettifica.`)) return;

    button.disabled = true;
    try {
      const result = await callRpc("undo_prize_forfeiture", {
        p_participant_id: button.dataset.participantId,
        p_replacement_id: replacementId
      });
      await Promise.all([refreshAdminResults(), refreshWorkshopStatus(), refreshPrizeList()]);
      const missingEmail = (result.replacement_name && !result.replacement_has_email) || !result.participant_has_email;
      setAdminStatus(missingEmail
        ? "Rinuncia corretta. Attenzione: almeno un partecipante non ha un indirizzo email verificato"
        : "Rinuncia corretta; notifiche accodate");
    } catch (error) {
      setAdminStatus(error.message);
      await refreshAdminResults();
    } finally {
      button.disabled = false;
    }
  });

  registrationToggleButton.addEventListener("click", async () => {
    if (!adminState || adminState.draw_completed) return;
    const openRegistrations = !adminState.registrations_open;
    let clearParticipants = false;

    if (openRegistrations) {
      if (Number(adminState.participants_count) > 0) {
        clearParticipants = confirm(
          "Vuoi cancellare i partecipanti già iscritti? Premi OK per cancellarli oppure Annulla per mantenerli"
        );
        const choice = clearParticipants
          ? "riaprire le iscrizioni e cancellare tutti i partecipanti esistenti"
          : "riaprire le iscrizioni mantenendo i partecipanti esistenti";
        if (!confirm(`Confermi di ${choice}?`)) return;
      } else if (!confirm("Aprire le iscrizioni ora?")) {
        return;
      }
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
    if (!prizeForm.hidden || savingPrize) {
      setAdminStatus("Salva o chiudi il modulo del premio prima di effettuare il sorteggio");
      return;
    }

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
    if (!confirm("Il reset cancellerà partecipanti e assegnazioni e lascerà le iscrizioni chiuse, continuare?")) return;

    const resetPrizes = confirm(
      "Vuoi eliminare anche tutti i premi configurati? OK = elimina i premi; Annulla = mantiene i premi e ripristina lo stock"
    );

    resetButton.disabled = true;
    try {
      let result;
      try {
        result = await callRpc("reset_workshop", { p_reset_prizes: resetPrizes });
      } catch (error) {
        const schemaNotUpdated = /Could not find the function|does not exist|PGRST202|schema cache/i.test(error.message);
        if (!schemaNotUpdated || resetPrizes) throw error;
        result = await callRpc("reset_workshop");
      }
      let cleanupWarning = "";
      if (resetPrizes && Array.isArray(result.prize_images)) {
        for (const imagePath of result.prize_images) {
          try {
            await deletePrizeImage(imagePath);
          } catch (error) {
            cleanupWarning = cleanupWarning
              ? `${cleanupWarning} ${error.message}`
              : ` Foto non rimossa: ${error.message}`;
          }
        }
      }
      await Promise.all([refreshAdmin(), refreshWorkshopStatus(), refreshPrizeList()]);
      if (cleanupWarning) setAdminStatus(cleanupWarning);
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
    startParticipantRealtime();
    refreshWorkshopStatus();
    refreshPrizeList();
    refreshAdmin();
  }
})();
