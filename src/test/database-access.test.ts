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

test("uploaded business files remain private and their owner can access them", { skip }, async () => {
  assert.ok(url && key && token);
  const path = `test-restore/${crypto.randomUUID()}.txt`;
  const headers = { apikey: key, Authorization: `Bearer ${token}` };
  const upload = await fetch(`${url}/storage/v1/object/product-images/${path}`, {
    method: "POST", headers: { ...headers, "Content-Type": "text/plain" }, body: "Temporary restoration check",
  });
  assert.equal(upload.status, 200);
  try {
    const signed = await fetch(`${url}/storage/v1/object/sign/product-images/${path}`, {
      method: "POST", headers: { ...headers, "Content-Type": "application/json" }, body: JSON.stringify({ expiresIn: 60 }),
    });
    assert.equal(signed.status, 200);
    const result = await signed.json() as { signedURL: string };
    assert.equal(typeof result.signedURL, "string");
    const publicRead = await fetch(`${url}/storage/v1/object/public/product-images/${path}`);
    assert.equal(publicRead.ok, false);
  } finally {
    const removed = await fetch(`${url}/storage/v1/object/product-images`, {
      method: "DELETE", headers: { ...headers, "Content-Type": "application/json" }, body: JSON.stringify({ prefixes: [path] }),
    });
    assert.equal(removed.status, 200);
  }
});
test("reset and deactivation RPCs cannot bypass current-password verification", { skip }, async () => {
  for (const name of ["reset_account_transactions", "deactivate_own_account"]) {
    const response = await request(`rpc/${name}`, { method: "POST", body: JSON.stringify({ _user_id: userId }) });
    assert.ok([401, 403, 404].includes(response.status), `${name} unexpectedly callable: ${response.status}`);
  }
});
