// Supabase Edge Function: livekit-token
// Mints a signed LiveKit SFU JWT token after verifying authenticated Supabase user
// and confirming the user belongs to the active call_sessions / call_participants.
//
// Required Supabase Edge Function Secrets:
//   LIVEKIT_API_KEY
//   LIVEKIT_API_SECRET
//   LIVEKIT_URL

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { create, getNumericDate } from "https://deno.land/x/djwt@v2.8/mod.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    const authHeader = req.headers.get("Authorization") ?? "";
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";

    const supabase = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
    });

    const { data: { user }, error: authErr } = await supabase.auth.getUser();
    if (authErr || !user) {
      return new Response(JSON.stringify({ error: "Unauthorized" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const { callId, roomName } = await req.json();
    const { data: participant } = await supabase
      .from("call_participants")
      .select("user_id, role")
      .eq("call_id", callId)
      .eq("user_id", user.id)
      .maybeSingle();

    if (!participant) {
      return new Response(JSON.stringify({ error: "Not a participant in this call" }), {
        status: 403,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const apiKey = Deno.env.get("LIVEKIT_API_KEY");
    const apiSecret = Deno.env.get("LIVEKIT_API_SECRET");
    const livekitUrl = Deno.env.get("LIVEKIT_URL");

    if (!apiKey || !apiSecret || !livekitUrl) {
      return new Response(
        JSON.stringify({
          mode: "webrtc_mesh",
          message: "LiveKit SFU secrets not set; client falls back to WebRTC multi-peer mode.",
        }),
        { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    const cryptoKey = await crypto.subtle.importKey(
      "raw",
      new TextEncoder().encode(apiSecret),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"],
    );

    const token = await create(
      { alg: "HS256", typ: "JWT" },
      {
        iss: apiKey,
        sub: user.id,
        nbf: getNumericDate(0),
        exp: getNumericDate(60 * 60 * 2),
        video: {
          room: roomName,
          roomJoin: true,
          canPublish: true,
          canSubscribe: true,
        },
      },
      cryptoKey,
    );

    return new Response(
      JSON.stringify({ mode: "sfu", url: livekitUrl, token }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } },
    );
  } catch (err) {
    return new Response(JSON.stringify({ error: String(err) }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
