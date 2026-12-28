import { test } from "node:test";
import assert from "node:assert/strict";

// Run against an isolated test account, never against a restored business owner.
const url = process.env["VITE_SUPABASE_URL"];
const key = process.env["VITE_SUPABASE_PUBLISHABLE_KEY"];
const token = process.env["TEST_DATABASE_ACCESS_TOKEN"];
const userId = process.env["TEST_DATABASE_USER_ID"];
const skip = !(url && key && token && userId);

async function request(path: string, init: RequestInit = {}) {
  assert.ok(url && key && token);
  return fetch(`${url}/rest/v1/${path}`, {
    ...init,
    headers: { apikey: key, Authorization: `Bearer ${token}`, "Content-Type": "application/json", ...init.headers },
  });
}

test("a new account cannot read restored owners' products", { skip }, async () => {
  const response = await request("products?select=id");
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), []);
});

test("a new account cannot promote itself to administrator", { skip }, async () => {
  const response = await request("user_roles", {
    method: "POST", body: JSON.stringify({ user_id: userId, role: "admin" }),
  });
  assert.equal(response.status, 403);
});

test("owner settings save and update using the restored composite key", { skip }, async () => {
  const settingKey = `test.restore.${crypto.randomUUID()}`;
  const path = "business_settings?on_conflict=user_id,setting_key";
  try {
    for (const value of ["first", "updated"]) {
      const response = await request(path, {
        method: "POST", headers: { Prefer: "resolution=merge-duplicates,return=representation" },
        body: JSON.stringify({ user_id: userId, setting_key: settingKey, setting_value: value }),
      });
      assert.equal(response.status, value === "first" ? 201 : 200);
      const rows = await response.json() as Array<{ setting_value: string }>;
      assert.equal(rows.length, 1);
      assert.equal(rows[0]?.setting_value, value);
    }
  } finally {
    const response = await request(`business_settings?user_id=eq.${userId}&setting_key=eq.${settingKey}`, { method: "DELETE" });
    assert.equal(response.status, 204);
  }
});