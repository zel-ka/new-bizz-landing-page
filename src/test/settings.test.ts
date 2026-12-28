import { test } from "node:test";
import assert from "node:assert/strict";
import { visibleOwnerAlerts, accountActionSchema, accountSettingsSchema, activeLocationSchema, profileSettingsSchema, classifyStock, ownerAlertClock, resolveStockThresholds, stockSettingsSchema, receiptSettingsSchema, notificationSettingsSchema } from "../lib/settings-schema";

test("per-product thresholds override global defaults while null inherits", () => {
  const global = stockSettingsSchema.parse({ lowStock: 5, outOfStock: 0, expiryDays: 30 });
  assert.deepEqual(resolveStockThresholds({ low_stock_threshold: 12, out_of_stock_threshold: null, expiry_warning_days: 7 }, global), { lowStock: 12, outOfStock: 0, expiryDays: 7 });
});
test("stock boundaries classify out of stock and low stock inclusively", () => {
  assert.equal(classifyStock(0, { lowStock: 5, outOfStock: 0 }), "Out of Stock");
  assert.equal(classifyStock(5, { lowStock: 5, outOfStock: 0 }), "Low Stock");
  assert.equal(classifyStock(6, { lowStock: 5, outOfStock: 0 }), "In Stock");
});
test("reject negative, fractional and inverted stock thresholds", () => {
  assert.equal(stockSettingsSchema.safeParse({ lowStock: -1 }).success, false);
  assert.equal(stockSettingsSchema.safeParse({ lowStock: 1.5 }).success, false);
  assert.equal(stockSettingsSchema.safeParse({ lowStock: 2, outOfStock: 3 }).success, false);
});
test("receipt sizes support 80mm, 58mm and A4 only", () => {
  for (const paperSize of ["80mm", "58mm", "A4"]) assert.equal(receiptSettingsSchema.parse({ paperSize }).paperSize, paperSize);
  assert.equal(receiptSettingsSchema.safeParse({ paperSize: "100mm" }).success, false);
});
test("evening summary appears at the chosen local time, not before", () => {
  assert.deepEqual(ownerAlertClock(new Date("2026-12-28T14:59:00Z"), "Africa/Dar_es_Salaam", "18:00"), { day: "2026-12-28", due: false });
  assert.deepEqual(ownerAlertClock(new Date("2026-12-28T15:00:00Z"), "Africa/Dar_es_Salaam", "18:00"), { day: "2026-12-28", due: true });
  assert.equal(notificationSettingsSchema.safeParse({ dailyTime: "25:00" }).success, false);
  assert.equal(notificationSettingsSchema.safeParse({ timezone: "Invalid/Zone" }).success, false);
});

test("personal profile requires a nonblank name and never accepts ownership fields", () => {
  assert.equal(accountSettingsSchema.safeParse({ full_name: "  " }).success, false);
  assert.deepEqual(accountSettingsSchema.parse({ full_name: " Shop Owner ", id: "another-owner", role: "admin" }), { full_name: "Shop Owner" });
});
test("active branch can be cleared and malformed branch identifiers are rejected", () => {
  assert.deepEqual(activeLocationSchema.parse({ locationId: null }), { locationId: null });
  assert.equal(activeLocationSchema.safeParse({ locationId: "other-shop" }).success, false);
});
test("business form saves type and sector without accepting role or owner changes", () => {
  const parsed = profileSettingsSchema.parse({ business_name: "Shop", business_address: "", phone: "", additional_phones: "", business_email: "", tax_registration_number: "", currency: "TZS", receipt_header: "", business_type: " Retail ", sector: " Trade ", role: "admin" });
  assert.equal(parsed.business_type, "Retail"); assert.equal(parsed.sector, "Trade");
  assert.equal("role" in parsed, false);
});

test("destructive actions require the exact confirmation word and a password", () => {
  for (const [action, confirmation] of [["reset", "RESET"], ["delete", "DELETE"]]) {
    assert.equal(accountActionSchema.safeParse({ action, confirmation, password: "current-password" }).success, true);
    assert.equal(accountActionSchema.safeParse({ action, confirmation: confirmation?.toLowerCase(), password: "current-password" }).success, false);
    assert.equal(accountActionSchema.safeParse({ action, confirmation, password: "" }).success, false);
    assert.equal(accountActionSchema.safeParse({ action, confirmation: action === "reset" ? "DELETE" : "RESET", password: "current-password" }).success, false);
  }
});

test("owner alerts respect system, daily and individual stock switches", () => {
  const notifications = notificationSettingsSchema.parse({ dailySummary: true, criticalStock: true });
  const stock = stockSettingsSchema.parse({});
  const input = { due: true, notifications, stock, metrics: { low_stock: 2, out_of_stock: 1 } };
  assert.deepEqual(visibleOwnerAlerts(input), ["daily", "low", "out"]);
  assert.deepEqual(visibleOwnerAlerts({ ...input, notifications: { ...notifications, system: false } }), []);
  assert.deepEqual(visibleOwnerAlerts({ ...input, due: false, stock: { ...stock, lowEnabled: false } }), ["out"]);
});
