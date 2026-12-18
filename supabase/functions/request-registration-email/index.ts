const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json"
};

function jsonResponse(status: number, body: Record<string, string>): Response {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}

async function delayedJsonResponse(
  startedAt: number,
  status: number,
  body: Record<string, string>
): Promise<Response> {
  const remainingDelay = 800 - (Date.now() - startedAt);
  if (remainingDelay > 0) {
    await new Promise((resolve) => setTimeout(resolve, remainingDelay));
  }
  return jsonResponse(status, body);
}

Deno.serve(async (request: Request): Promise<Response> => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (request.method !== "POST") {
    return jsonResponse(405, { error: "Metodo non consentito" });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    console.error("Supabase function environment is incomplete");
    return jsonResponse(503, { error: "Servizio email non disponibile" });
  }

  let payload: { email?: unknown };
  try {
    payload = await request.json();
  } catch {
    return jsonResponse(400, { error: "Richiesta non valida" });
  }

  if (typeof payload.email !== "string") {
    return jsonResponse(400, { error: "Indirizzo email non valido" });
  }

  const email = payload.email.trim().toLowerCase();
  if (
    email.length > 254 ||
    !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)
  ) {
    return jsonResponse(400, { error: "Indirizzo email non valido" });
  }

  const startedAt = Date.now();
  try {
    const decisionResponse = await fetch(
      `${supabaseUrl.replace(/\/$/, "")}/rest/v1/rpc/request_registered_participant_notice`,
      {
        method: "POST",
        headers: {
          apikey: serviceRoleKey,
          Authorization: `Bearer ${serviceRoleKey}`,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({ p_email: email })
      }
    );

    if (!decisionResponse.ok) {
      console.error("Could not check participant email", decisionResponse.status);
      return delayedJsonResponse(startedAt, 503, {
        error: "Non è stato possibile inviare l’email"
      });
    }

    const decision = await decisionResponse.json() as { action?: string };
    if (decision.action === "rate_limited") {
      return delayedJsonResponse(startedAt, 429, {
        error: "Attendi prima di richiedere un’altra email"
      });
    }

    if (decision.action === "send_notice") {
      const resendApiKey = Deno.env.get("RESEND_API_KEY");
      const resendFrom = Deno.env.get("RESEND_FROM");
      if (!resendApiKey || !resendFrom) {
        console.error("Resend function secrets are incomplete");
        return delayedJsonResponse(startedAt, 503, {
          error: "Non è stato possibile inviare l’email"
        });
      }

      const noticeResponse = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${resendApiKey}`,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({
          from: resendFrom,
          to: [email],
          subject: "Iscrizione già attiva — Santa Cloud",
          text: "La tua email risulta già iscritta a Santa Cloud. Non occorre inserire un nuovo codice né completare un’altra iscrizione. Se non hai richiesto questa comunicazione, ignora questa email."
        })
      });
      if (!noticeResponse.ok) {
        console.error("Resend rejected an already-registered notice", noticeResponse.status);
        return delayedJsonResponse(startedAt, 503, {
          error: "Non è stato possibile inviare l’email"
        });
      }

      return delayedJsonResponse(startedAt, 202, {
        message: "Se l’indirizzo è idoneo, riceverai un’email con le istruzioni"
      });
    }

    if (decision.action !== "send_otp") {
      console.error("Unexpected participant email decision");
      return delayedJsonResponse(startedAt, 503, {
        error: "Non è stato possibile inviare l’email"
      });
    }

    const otpResponse = await fetch(`${supabaseUrl.replace(/\/$/, "")}/auth/v1/otp`, {
      method: "POST",
      headers: {
        apikey: anonKey,
        Authorization: `Bearer ${anonKey}`,
        "Content-Type": "application/json"
      },
      body: JSON.stringify({ email, create_user: true })
    });

    if (!otpResponse.ok) {
      console.error("Supabase Auth rejected an OTP email request", otpResponse.status);
      const status = otpResponse.status === 429 ? 429 : 503;
      return delayedJsonResponse(startedAt, status, {
        error: status === 429
          ? "Attendi prima di richiedere un’altra email"
          : "Non è stato possibile inviare l’email"
      });
    }

    return delayedJsonResponse(startedAt, 202, {
      message: "Se l’indirizzo è idoneo, riceverai un’email con le istruzioni"
    });
  } catch (error) {
    console.error("Participant email request failed", error);
    return delayedJsonResponse(startedAt, 503, {
      error: "Non è stato possibile inviare l’email"
    });
  }
});
