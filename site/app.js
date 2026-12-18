(() => {
  const config = window.SANTA_CLOUD_CONFIG ?? {};
  const form = document.querySelector("#registration-form");
  const nameInput = document.querySelector("#attendee-name");
  const submitButton = document.querySelector("#submit-button");
  const formMessage = document.querySelector("#form-message");
  const resultCard = document.querySelector("#result-card");
  const giftName = document.querySelector("#gift-name");
  const resultNote = document.querySelector("#result-note");
  const remainingCount = document.querySelector("#remaining-count");
  const participantCount = document.querySelector("#participant-count");
  const stockBar = document.querySelector("#stock-bar");
  const statusMessage = document.querySelector("#status-message");

  const isConfigured =
    typeof config.supabaseUrl === "string" &&
    config.supabaseUrl.startsWith("https://") &&
    !config.supabaseUrl.includes("YOUR_PROJECT_ID") &&
    typeof config.supabaseAnonKey === "string" &&
    config.supabaseAnonKey.length > 20 &&
    !config.supabaseAnonKey.includes("YOUR_SUPABASE_ANON_KEY");

  let totalGifts = 0;

  function setStatus(message, isError = false) {
    statusMessage.textContent = message;
    statusMessage.classList.toggle("error", isError);
  }

  async function callRpc(functionName, payload = {}) {
    const response = await fetch(
      `${config.supabaseUrl.replace(/\/$/, "")}/rest/v1/rpc/${functionName}`,
      {
        method: "POST",
        headers: {
          apikey: config.supabaseAnonKey,
          Authorization: `Bearer ${config.supabaseAnonKey}`,
          "Content-Type": "application/json"
        },
        body: JSON.stringify(payload)
      }
    );

    const result = await response.json().catch(() => null);
    if (!response.ok) {
      const message = result?.message || result?.details || "Richiesta non riuscita.";
      throw new Error(message);
    }

    return result;
  }

  function updateWorkshopStatus(status) {
    const remaining = Number(status.remaining_gifts);
    const participants = Number(status.participants_count);
    totalGifts = Number(status.total_gifts);

    if (![remaining, participants, totalGifts].every(Number.isFinite)) {
      throw new Error("Il laboratorio ha restituito uno stato non valido.");
    }

    remainingCount.textContent = String(remaining);
    participantCount.textContent = String(participants);
    const claimed = Math.max(0, totalGifts - remaining);
    const percentClaimed = totalGifts > 0 ? Math.min(100, (claimed / totalGifts) * 100) : 0;
    stockBar.style.width = `${percentClaimed}%`;

    if (remaining === 0) {
      setStatus("Tutti i regali sono stati assegnati.");
      submitButton.disabled = true;
      nameInput.disabled = true;
    } else {
      setStatus("Laboratorio connesso · aggiornato ogni 10 s");
      submitButton.disabled = false;
      nameInput.disabled = false;
    }
  }

  async function refreshWorkshopStatus() {
    try {
      const status = await callRpc("workshop_status");
      updateWorkshopStatus(status);
    } catch (error) {
      setStatus("Stato del laboratorio non disponibile. Riprova tra poco.", true);
      console.error("Could not load workshop status:", error);
    }
  }

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    formMessage.hidden = true;
    resultCard.hidden = true;

    if (!isConfigured) {
      formMessage.textContent = "Il laboratorio non è ancora configurato. Inserisci i dati Supabase in site/config.js.";
      formMessage.hidden = false;
      return;
    }

    submitButton.disabled = true;
    nameInput.disabled = true;
    submitButton.querySelector("span:first-child").textContent = "Un momento…";

    try {
      const result = await callRpc("register_and_assign", {
        p_name: nameInput.value.trim()
      });

      giftName.textContent = result.gift_name;
      resultNote.textContent = result.already_registered
        ? "Questo nome era già registrato: ritrovi la stessa assegnazione."
        : "Il tuo regalo è stato riservato. Buone feste!";
      resultCard.hidden = false;
      updateWorkshopStatus(result);
    } catch (error) {
      formMessage.textContent = error.message || "Non è stato possibile assegnare il regalo.";
      formMessage.hidden = false;
      await refreshWorkshopStatus();
      console.error("Could not assign a gift:", error);
    } finally {
      submitButton.querySelector("span:first-child").textContent = "Pesca il mio regalo";
      if (totalGifts > 0 && Number(remainingCount.textContent) > 0) {
        submitButton.disabled = false;
        nameInput.disabled = false;
      }
    }
  });

  if (!isConfigured) {
    setStatus("Configura Supabase per aprire il laboratorio.", true);
    submitButton.disabled = true;
  } else {
    refreshWorkshopStatus();
    window.setInterval(refreshWorkshopStatus, 10_000);
  }
})();
