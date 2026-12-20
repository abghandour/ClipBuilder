// send-team-invite (docs/Team-Join-Plan.md): a team member invites an
// address. Creates (or renews) the invite as the caller, so the database's
// own membership check applies, then emails the join link through SMTP.
//
// Secrets (supabase secrets set ...): SMTP_HOST, SMTP_PORT (465; Edge
// Functions refuse 25 and 587), SMTP_USER, SMTP_PASS, SMTP_FROM, and
// optionally INVITE_PAGE_URL. SUPABASE_URL, SUPABASE_ANON_KEY and
// SUPABASE_SERVICE_ROLE_KEY are provided by the platform.
//
// Reply: { status, id, code, email, email_sent, error? }. When the email
// cannot be sent the invite still exists and the app offers Copy Link.
import { createClient } from "npm:@supabase/supabase-js@2";
import nodemailer from "npm:nodemailer@6";

const pageURL = Deno.env.get("INVITE_PAGE_URL") ?? "https://abghandour.github.io/ClipBuilder/join/";

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

function escapeHTML(text: string) {
  return text.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
}

Deno.serve(async (request) => {
  if (request.method !== "POST") return json({ error: "POST only" }, 405);
  const authorization = request.headers.get("Authorization") ?? "";
  if (!authorization.startsWith("Bearer ")) return json({ error: "Sign in first" }, 401);
  let input: { team_id?: unknown; email?: unknown } | null;
  try { input = await request.json(); } catch { return json({ error: "Bad request" }, 400); }
  if (!input || typeof input.team_id !== "string" || typeof input.email !== "string") {
    return json({ error: "team_id and email are required" }, 400);
  }

  // The session first: a signed-out token makes no invite.
  const jwt = authorization.slice("Bearer ".length);
  const { data: user } = await createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    auth: { persistSession: false },
  }).auth.getUser(jwt);
  if (!user?.user) return json({ error: "Sign in first" }, 401);

  // As the caller: create_invite_v2 checks membership with auth.uid().
  const caller = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false },
  });
  const { data: created, error } = await caller.rpc("create_invite_v2", { team_id: input.team_id, email: input.email });
  if (error) return json({ error: error.message }, 400);
  if (created.status === "already_member") return json({ ...created, email_sent: false });
  // create_invite_v2 accepts one plain address only; check again before SMTP.
  if (!/^[^\s@,;:<>"'()\[\]\\]+@[^\s@,;:<>"'()\[\]\\]+\.[^\s@,;:<>"'()\[\]\\]+$/.test(created.email)) {
    return json({ error: "Enter one email address" }, 400);
  }
  if (!Deno.env.get("SMTP_HOST") || !Deno.env.get("SMTP_USER") || !Deno.env.get("SMTP_PASS")) {
    return json({ ...created, email_sent: false, error: "email_unavailable" });
  }

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });
  // The claim stamps email_sent_at before sending: one email per address
  // every ten minutes and a daily cap per sender, even for requests at once.
  const { data: claim, error: claimError } = await admin.rpc("claim_invite_email",
    { invite_id: created.id, sender: user.user.id });
  if (claimError) {
    console.error("send-team-invite: claim failed", claimError);
    return json({ ...created, email_sent: false, error: "email_failed" });
  }
  if (claim?.status !== "claimed") return json({ ...created, email_sent: false, error: claim?.status ?? "email_failed" });
  const { data: team } = await caller.from("teams").select("name").eq("id", input.team_id).single();
  const teamName: string = team?.name ?? "your team";
  const inviter: string = user.user.email ?? "A teammate";
  const link = `${pageURL}#code=${created.code}&email=${encodeURIComponent(created.email).replace(/%40/g, "@")}`;

  try {
    const transport = nodemailer.createTransport({
      host: Deno.env.get("SMTP_HOST"),
      port: Number(Deno.env.get("SMTP_PORT") ?? "465"),
      secure: true,
      auth: { user: Deno.env.get("SMTP_USER"), pass: Deno.env.get("SMTP_PASS") },
    });
    await transport.sendMail({
      from: Deno.env.get("SMTP_FROM") ?? Deno.env.get("SMTP_USER"),
      to: { name: "", address: created.email },
      subject: `Join ${teamName} in Clip Builder`,
      text: `${inviter} invited you to join ${teamName} in Clip Builder.\n\nOpen this link on your Mac: ${link}\n\n` +
        `Sign in with this address (${created.email}); the invite works only for it and expires in 7 days.\n` +
        `Invite code, if you need to paste it: ${created.code}`,
      html: `<p>${escapeHTML(inviter)} invited you to join <strong>${escapeHTML(teamName)}</strong> in Clip Builder.</p>` +
        `<p><a href="${link}" style="display:inline-block;padding:10px 18px;background:#2F6FE0;color:#fff;` +
        `border-radius:8px;text-decoration:none;font-weight:600">Join in Clip Builder</a></p>` +
        `<p>Sign in with this address (${escapeHTML(created.email)}). The invite works only for it and expires in 7 days.</p>` +
        `<p style="color:#666;font-size:13px">Invite code, if you need to paste it: ${created.code}</p>`,
    });
  } catch (sendError) {
    console.error("send-team-invite: SMTP failed", sendError);
    await admin.rpc("release_invite_email", { send_id: claim.send_id });
    return json({ ...created, email_sent: false, error: "email_failed" });
  }
  return json({ ...created, email_sent: true });
});
