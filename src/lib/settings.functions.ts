import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { accountActionSchema, accountSettingsSchema, activeLocationSchema, locationSchema, notificationSettingsSchema, productThresholdSchema, profileSettingsSchema, receiptSettingsSchema, ownerAlertClock, resolveStockThresholds, stockSettingsSchema } from "@/lib/settings-schema";

export const getSettings = createServerFn({ method: "GET" }).middleware([requireSupabaseAuth]).handler(async ({ context }) => {
  const [profile, settings] = await Promise.all([
    context.supabase.from("profiles").select("business_name,business_address,phone,additional_phones,business_email,tax_registration_number,currency,receipt_header,logo_path,full_name,business_type,sector").eq("id", context.userId).single(),
    context.supabase.from("business_settings").select("setting_key,setting_value").eq("user_id", context.userId).in("setting_key", ["settings.receipts", "settings.stock", "settings.notifications"]),
  ]);
  if (profile.error || settings.error) throw new Error("Could not load your business settings.");
  const read = (key: string) => { try { return JSON.parse(settings.data.find((r) => r.setting_key === key)?.setting_value ?? "{}"); } catch { return {}; } };
  return { profile: profile.data, receipts: receiptSettingsSchema.parse(read("settings.receipts")), stock: stockSettingsSchema.parse(read("settings.stock")), notifications: notificationSettingsSchema.parse(read("settings.notifications")) };
});
export const saveSettingsProfile = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(profileSettingsSchema).handler(async ({ data, context }) => {
  const { data: updated, error } = await context.supabase.from("profiles").update(data).eq("id", context.userId).select("id").single();
  if (error || !updated) throw new Error("Could not save the business profile.");
  return { saved: true };
});
const preferencesSchema = z.discriminatedUnion("section", [
  z.object({ section: z.literal("receipts"), value: receiptSettingsSchema }),
  z.object({ section: z.literal("stock"), value: stockSettingsSchema }),
  z.object({ section: z.literal("notifications"), value: notificationSettingsSchema }),
]);
export const saveSettingsPreferences = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(preferencesSchema).handler(async ({ data, context }) => {
  const { error } = await context.supabase.from("business_settings").upsert({ user_id: context.userId, setting_key: `settings.${data.section}`, setting_value: JSON.stringify(data.value), description: `${data.section} preferences` }, { onConflict: "user_id,setting_key" });
  if (error) throw new Error("Could not save these preferences.");
  return { saved: true };
});
export const getSettingsLocations = createServerFn({ method: "GET" }).middleware([requireSupabaseAuth]).inputValidator(z.object({ page: z.number().int().min(1) })).handler(async ({ data, context }) => {
  const from = (data.page - 1) * 20;
  const { data: rows, error, count } = await context.supabase.from("business_locations").select("id,name,address,phone,active", { count: "exact" }).eq("user_id", context.userId).order("name").order("id").range(from, from + 19);
  if (error) throw new Error("Could not load locations.");
  return { rows, count: count ?? 0 };
});
export const saveSettingsLocation = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(locationSchema).handler(async ({ data, context }) => {
  const { id, ...values } = data;
  const query = id ? context.supabase.from("business_locations").update(values).eq("id", id).eq("user_id", context.userId) : context.supabase.from("business_locations").insert({ ...values, user_id: context.userId });
  const { data: row, error } = await query.select("id").single();
  if (error || !row) throw new Error("Could not save this location.");
  return { saved: true };
});
export const deleteSettingsLocation = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(z.object({ id: z.uuid() })).handler(async ({ data, context }) => {
  const { data: row, error } = await context.supabase.from("business_locations").delete().eq("id", data.id).eq("user_id", context.userId).select("id").single();
  if (error || !row) throw new Error("Could not delete this location.");
  return { saved: true };
});
export const findSettingsProducts = createServerFn({ method: "GET" }).middleware([requireSupabaseAuth]).inputValidator(z.object({ search: z.string().max(100), page: z.number().int().min(1) })).handler(async ({ data, context }) => {
  const from = (data.page - 1) * 20;
  let query = context.supabase.from("products").select("id,name,stock_quantity,low_stock_threshold,out_of_stock_threshold,expiry_warning_days", { count: "exact" }).eq("user_id", context.userId).order("name").order("id");
  if (data.search) query = query.ilike("name", `%${data.search.replace(/[%_\\]/g, "\\$&")}%`);
  const { data: rows, error, count } = await query.range(from, from + 19);
  if (error) throw new Error("Could not load product alert thresholds.");
  return { rows, count: count ?? 0 };
});
export const saveProductThresholds = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(productThresholdSchema).handler(async ({ data, context }) => {
  const { data: stored, error: readError } = await context.supabase.from("business_settings").select("setting_value").eq("user_id", context.userId).eq("setting_key", "settings.stock").maybeSingle();
  if (readError) throw new Error("Could not load global thresholds.");
  const global = stockSettingsSchema.parse(stored ? JSON.parse(stored.setting_value) : {});
  const resolved = resolveStockThresholds(data, global);
  if (resolved.lowStock < resolved.outOfStock) throw new Error("Low-stock threshold must be at least the out-of-stock threshold.");
  const { id, ...patch } = data;
  const { data: row, error } = await context.supabase.from("products").update(patch).eq("id", id).eq("user_id", context.userId).select("id").single();
  if (error || !row) throw new Error("Could not save product thresholds.");
  return { saved: true };
});

export const getOwnerAlerts = createServerFn({ method: "GET" }).middleware([requireSupabaseAuth]).handler(async ({ context }) => {
  const { data: rows, error } = await context.supabase.from("business_settings").select("setting_key,setting_value").eq("user_id", context.userId).in("setting_key", ["settings.stock", "settings.notifications"]);
  if (error) throw new Error("Could not load notification preferences.");
  const read = (key: string) => { try { return JSON.parse(rows.find((r) => r.setting_key === key)?.setting_value ?? "{}"); } catch { return {}; } };
  const stock = stockSettingsSchema.parse(read("settings.stock"));
  const notifications = notificationSettingsSchema.parse(read("settings.notifications"));
  const clock = ownerAlertClock(new Date(), notifications.timezone, notifications.dailyTime);
  const { data: metrics, error: metricsError } = await context.supabase.rpc("owner_alert_metrics", { _day: clock.day, _low: stock.lowStock, _out: stock.outOfStock });
  if (metricsError) throw new Error("Could not calculate owner alerts.");
  const m = metrics as { low_stock: number; out_of_stock: number; sales_count: number; sales_total: number; cash_received: number };
  const { data: profile } = await context.supabase.from("profiles").select("currency").eq("id",context.userId).single();
  return { metrics: m, stock, notifications, ...clock, currency: profile?.currency ?? "TZS" };
});

export const getSettingsAccount = createServerFn({ method: "GET" }).middleware([requireSupabaseAuth]).handler(async ({ context }) => {
  const [subscription, active, role] = await Promise.all([
    context.supabase.from("business_subscription").select("plan,status,expires_at").eq("business_id", context.userId).maybeSingle(),
    context.supabase.from("business_settings").select("setting_value").eq("user_id", context.userId).eq("setting_key", "settings.activeLocation").maybeSingle(),
    context.supabase.rpc("has_role", { _user_id: context.userId, _role: "admin" }),
  ]);
  if (subscription.error || active.error || role.error) throw new Error("Could not load account settings.");
  return { subscription: subscription.data, activeLocationId: active.data?.setting_value || null, canManageAccount: role.data === true };
});
export const saveSettingsAccount = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(accountSettingsSchema).handler(async ({ data, context }) => {
  const { error } = await context.supabase.from("profiles").update(data).eq("id", context.userId).select("id").single();
  if (error) throw new Error("Could not save your profile.");
  return { saved: true };
});
export const saveActiveLocation = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(activeLocationSchema).handler(async ({ data, context }) => {
  if (data.locationId) {
    const { data: location, error } = await context.supabase.from("business_locations").select("id").eq("id", data.locationId).eq("user_id", context.userId).eq("active", true).maybeSingle();
    if (error || !location) throw new Error("Choose an active location belonging to your business.");
  }
  const { error } = await context.supabase.from("business_settings").upsert({ user_id: context.userId, setting_key: "settings.activeLocation", setting_value: data.locationId ?? "", description: "Preferred active branch" }, { onConflict: "user_id,setting_key" });
  if (error) throw new Error("Could not save your active location.");
  return { saved: true };
});

export const performAccountAction = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator(accountActionSchema).handler(async ({ data, context }) => {
  const { getRequestHeader } = await import("@tanstack/react-start/server");
  const token = (getRequestHeader("authorization") ?? "").replace(/^Bearer /, "");
  const { verifyAccountPassword } = await import("@/lib/account-actions.server");
  await verifyAccountPassword(context.supabase, context.userId, token, data.password);
  const { supabaseAdmin } = await import("@/integrations/supabase/client.server");
  const { error } = await supabaseAdmin.rpc(data.action === "reset" ? "reset_account_transactions" : "deactivate_own_account", { _user_id: context.userId });
  if (error) throw new Error(data.action === "reset" ? "Account reset could not complete. No transactions were changed." : "Account deactivation could not complete. Please try again.");
  return { completed: true, action: data.action };
});
