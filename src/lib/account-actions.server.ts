import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/integrations/supabase/types";

/** Verify the current owner, not a phone/name supplied by the browser. */
export async function verifyAccountPassword(client: SupabaseClient<Database>, userId: string, token: string, password: string) {
  const [role, active, identity] = await Promise.all([
    client.rpc("has_role", { _user_id: userId, _role: "admin" }),
    client.rpc("is_account_active"),
    client.auth.getUser(token),
  ]);
  if (role.error || role.data !== true || active.error || active.data !== true) throw new Error("Only an active business administrator can perform this action.");
  if (identity.error || identity.data.user?.id !== userId || !identity.data.user.email) throw new Error("Could not verify your account identity.");
  const url = process.env["SUPABASE_URL"];
  const key = process.env["SUPABASE_PUBLISHABLE_KEY"];
  if (!url || !key) throw new Error("Account verification is unavailable.");
  const verifier = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { fetch: (input, init) => {
      const headers = new Headers(init?.headers);
      if (key.startsWith("sb_") && headers.get("Authorization") === `Bearer ${key}`) headers.delete("Authorization");
      headers.set("apikey", key);
      return fetch(input, { ...init, headers });
    } },
  });
  const checked = await verifier.auth.signInWithPassword({ email: identity.data.user.email, password });
  if (checked.error || checked.data.user?.id !== userId) throw new Error("Your current password is incorrect.");
  // This temporary verification session must not remain active.
  await verifier.auth.signOut({ scope: "local" });
}
