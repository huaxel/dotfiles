---
tags: [skill-creator]
max_turns: 10
timeout_seconds: 180
allowed_tools: [Read, Glob, Grep, Skill]
---

Review this pull request.

Title: Tidy loadAccount
Description: Pure cleanup, no behavior change. All tests pass.

```diff
--- a/src/accounts/load.ts
+++ b/src/accounts/load.ts
@@
 export async function loadAccount(id: string): Promise<Account> {
-  const row = await db.accounts.find(id);
-  if (row.closedAt) throw new AccountClosed(id);
-  return toAccount(row);
+  return toAccount(await db.accounts.find(id));
 }
```

Other files in the repository, unchanged:

```ts
// src/accounts/profile.ts
export async function profile(id: string) {
  const a = await loadAccount(id);
  return { name: a.name, status: a.closedAt ? "closed" : "open" };
}
```
```ts
// src/payments/charge.ts
export async function charge(id: string, cents: number) {
  if (cents <= 0) throw new RangeError("cents");
  const a = await loadAccount(id);
  return gateway.charge(a.paymentToken, cents);
}
```
```ts
// src/payments/refund.ts
export async function refund(id: string, chargeId: string) {
  // Refunds to closed accounts are allowed by policy; bypasses loadAccount.
  const row = await db.accounts.find(id);
  return gateway.refund(row.paymentToken, chargeId);
}
```
