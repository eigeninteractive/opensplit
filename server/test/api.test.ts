import { env, exports as workerExports } from "cloudflare:workers";
import { beforeAll, describe, expect, it } from "vitest";
import { defaultGroupLook } from "../src/db/appearance";

import type { ApiError } from "../src/schemas/common";
import type { Entry, Group, Member } from "./api-types";
import { freshId } from "./group";
import { apiUrl, changes, type Guest, pull, pullResponse, signInAsGuest } from "./session";

/** The sync surface over HTTP. */

async function call(path: string, guest: Guest | null, init: RequestInit = {}) {
  const headers = new Headers(init.headers);
  headers.set("Content-Type", "application/json");
  if (guest) headers.set("Authorization", `Bearer ${guest.token}`);

  return workerExports.default.fetch(apiUrl(path), { ...init, headers });
}

async function json<T>(response: Response): Promise<T> {
  return (await response.json()) as T;
}

async function makeGroup(guest: Guest, name = "Goa trip") {
  const id = freshId("api");
  const response = await call(`/groups/${id}`, guest, {
    method: "PUT",
    body: JSON.stringify({ name, defaultCurrency: "INR", isDirect: false, simplifyDebts: true, baseSeq: null, ...defaultGroupLook, creatorId: `${id}-me`, creatorName: "Ravi" }),
  });

  expect(response.status).toBe(200);
  return { id, group: await json<Group>(response) };
}

function expense(overrides: Record<string, unknown> = {}): { id: string } & Record<string, unknown> {
  return {
    id: freshId("api-e"),
    kind: "expense",
    description: "",
    categoryId: null,
    currency: "INR",
    amountMinor: 1000,
    entryDate: "2026-09-23",
    occurredAt: null,
    timeZone: null,
    splitKind: "exact",
    fxRate: null,
    fxSource: null,
    notes: null,
    deletedAt: null,
    baseSeq: null,
    payers: [],
    shares: [],
    ...overrides,
  };
}

let ravi: Guest;
let zara: Guest;

/** Writes an expense at its own id, as Ravi. */
function putEntry(groupId: string, { id, ...body }: { id: string } & Record<string, unknown>) {
  return call(`/groups/${groupId}/entries/${id}`, ravi, { method: "PUT", body: JSON.stringify(body) });
}

beforeAll(async () => {
  ravi = await signInAsGuest();
  zara = await signInAsGuest();
});

it("keeps account data and API refusals out of caches while reference data stays public", async () => {
  const profiles = await call("/profiles", ravi);
  expect(profiles.status).toBe(200);
  expect(profiles.headers.get("Cache-Control")).toBe("no-store");
  const denied = await call("/profiles", null);
  expect(denied.status).toBe(401);
  expect(denied.headers.get("Cache-Control")).toBe("no-store");

  const reference = await call("/reference", null);
  expect(reference.status).toBe(200);
  const policy = reference.headers.get("Cache-Control");
  expect(policy).toContain("public");
  const unchanged = await call("/reference", null, { headers: { "If-None-Match": reference.headers.get("ETag") ?? "" } });
  expect(unchanged.status).toBe(304);
  expect(unchanged.headers.get("Cache-Control")).toBe(policy);
});

describe("without a session", () => {
  it("refuses every route in the sync surface", async () => {
    const pulled = await pullResponse(null, [{ groupId: freshId(), since: 0 }]);
    expect(pulled.status).toBe(401);
    expect((await json<ApiError>(pulled)).error.code).toBe("no_session");

    const write = await call(`/groups/${freshId()}`, null, { method: "PUT", body: JSON.stringify({}) });
    expect(write.status).toBe(401);
  });
});

describe("finding the account's groups", () => {
  it("names the groups the account is still in, though none was asked for", async () => {
    const { id } = await makeGroup(ravi);
    const body = await pull(ravi, []);

    expect(body.groupIds).toContain(id);
    expect(body.pages).toEqual([]);
  });

  it("does not name somebody else's groups", async () => {
    const { id } = await makeGroup(ravi);
    const body = await pull(zara, []);

    expect(body.groupIds).not.toContain(id);
  });
});

describe("the change feed", () => {
  it("answers with a cursor, and pages on it", async () => {
    const { id, group } = await makeGroup(ravi);
    const page = await changes(ravi, id);

    expect(page.group?.id).toBe(group.id);
    expect(page.members).toHaveLength(1);
    expect(page.hasMore).toBe(false);

    const nothing = await changes(ravi, id, page.seq);
    expect(nothing.seq).toBe(page.seq);
    expect(nothing.members).toHaveLength(0);
  });

  it("refuses a stranger one group, and still answers the rest of the pull", async () => {
    const { id } = await makeGroup(ravi);
    const { id: zaras } = await makeGroup(zara);
    const body = await pull(zara, [
      { groupId: id, since: 0 },
      { groupId: zaras, since: 0 },
    ]);

    expect(body.refusals).toEqual([{ groupId: id, code: "not_member", message: expect.any(String) }]);
    expect(body.pages.map((page) => page.groupId)).toEqual([zaras]);
  });

  it("tells a device that a group id names nothing", async () => {
    const ghost = freshId("ghost");
    const body = await pull(ravi, [{ groupId: ghost, since: 0 }]);

    expect(body.refusals).toEqual([{ groupId: ghost, code: "no_group", message: expect.any(String) }]);
  });

  it("reads many groups in one request, each past its own cursor", async () => {
    const first = await makeGroup(ravi);
    const second = await makeGroup(ravi);
    const read = await changes(ravi, first.id);

    const body = await pull(ravi, [
      { groupId: first.id, since: read.seq },
      { groupId: second.id, since: 0 },
    ]);

    expect(body.pages.map((page) => [page.groupId, page.members.length])).toEqual([
      [first.id, 0],
      [second.id, 1],
    ]);
  });

  it("refuses a pull that asks for one group twice", async () => {
    const { id } = await makeGroup(ravi);
    const response = await pullResponse(ravi, [
      { groupId: id, since: 0 },
      { groupId: id, since: 0 },
    ]);
    expect(response.status).toBe(400);
  });
});

describe("recording an expense over HTTP", () => {
  it("lands, and comes back in the feed", async () => {
    const { id } = await makeGroup(ravi);
    const page = await changes(ravi, id);
    const me = page.members[0];
    if (!me) expect.unreachable("The group has no members.");

    const response = await putEntry(id, expense({ payers: [{ memberId: me.id, amountMinor: 1000 }], shares: [{ memberId: me.id, amountMinor: 1000, weightMicros: null }] }));

    expect(response.status).toBe(200);
    const entry = await json<Entry>(response);
    expect(entry.amountMinor).toBe(1000);
    expect(entry.createdBy).toBe(me.id);

    const after = await changes(ravi, id, page.seq);
    expect(after.entries.map((row) => row.id)).toContain(entry.id);
  });

  /**
   * 422 rather than 400, because the request is well formed and the *expense*
   * is not. The distinction matters to a device deciding whether it sent
   * something malformed or computed a split wrongly.
   */
  it("is refused with 422 when it does not add up", async () => {
    const { id } = await makeGroup(ravi);
    const page = await changes(ravi, id);
    const me = page.members[0];
    if (!me) expect.unreachable("The group has no members.");

    const response = await putEntry(id, expense({ payers: [{ memberId: me.id, amountMinor: 999 }], shares: [{ memberId: me.id, amountMinor: 1000, weightMicros: null }] }));

    expect(response.status).toBe(422);
    const body = await json<ApiError>(response);
    expect(body.error.code).toBe("unbalanced");
    expect(body.error.retry).toBe("permanent");
  });

  /**
   * The one refusal a device should act on by re-reading and composing again,
   * and the only one of six 409s that says so.
   */
  it("is refused with 409 and retry 'stale' when somebody else changed it first", async () => {
    const { id } = await makeGroup(ravi);
    const page = await changes(ravi, id);
    const me = page.members[0];
    if (!me) expect.unreachable("The group has no members.");

    const body = (amount: number) => expense({ id: entryId, amountMinor: amount, payers: [{ memberId: me.id, amountMinor: amount }], shares: [{ memberId: me.id, amountMinor: amount, weightMicros: null }] });
    const entryId = freshId("api-e");

    const first = await json<Entry>(await putEntry(id, body(1000)));
    await putEntry(id, { ...body(2000), baseSeq: first.seq });

    const stale = await putEntry(id, { ...body(1500), baseSeq: first.seq });

    expect(stale.status).toBe(409);
    const refusal = await json<ApiError>(stale);
    expect(refusal.error.code).toBe("stale_base");
    expect(refusal.error.retry).toBe("stale");
  });

  it("is refused with 400 before a Durable Object is ever woken, when the shape is wrong", async () => {
    const { id } = await makeGroup(ravi);
    const response = await putEntry(id, { id: freshId("api-e"), currency: "rupees", amountMinor: -5, entryDate: "yesterday", payers: [], shares: [] });

    expect(response.status).toBe(400);
    expect((await json<ApiError>(response)).error.code).toBe("malformed");
  });

  it("keeps when and where it happened, both or neither", async () => {
    const { id } = await makeGroup(ravi);
    const page = await changes(ravi, id);
    const me = page.members[0];
    if (!me) expect.unreachable("The group has no members.");
    const post = (moment: Record<string, unknown>) => putEntry(id, expense({ payers: [{ memberId: me.id, amountMinor: 1000 }], shares: [{ memberId: me.id, amountMinor: 1000, weightMicros: null }], ...moment }));

    const snack = { occurredAt: "2026-09-23T19:30:00.000Z", timeZone: "Asia/Kolkata", entryDate: "2026-09-24" };
    expect(await json<Entry>(await post(snack))).toMatchObject(snack);

    expect((await post({ ...snack, timeZone: null })).status).toBe(400);
    expect((await post({ ...snack, timeZone: "Goa/Beach" })).status).toBe(400);
  });

  it("soft-deletes and restores by writing the row, and stamps the server's own time", async () => {
    const { id } = await makeGroup(ravi);
    const page = await changes(ravi, id);
    const me = page.members[0];
    if (!me) expect.unreachable("The group has no members.");

    const draft = expense({ payers: [{ memberId: me.id, amountMinor: 1000 }], shares: [{ memberId: me.id, amountMinor: 1000, weightMicros: null }] });
    const entry = await json<Entry>(await putEntry(id, draft));

    // The version is part of the body, and leaving it out is malformed rather than a licence.
    const { baseSeq: _, ...unversioned } = { ...draft, deletedAt: "2000-01-01T00:00:00.000Z", baseSeq: entry.seq };
    expect((await putEntry(id, unversioned)).status).toBe(400);

    const deleted = await putEntry(id, { ...draft, deletedAt: "2000-01-01T00:00:00.000Z", baseSeq: entry.seq });
    expect(deleted.status).toBe(200);
    const gone = await json<Entry>(deleted);
    expect(gone.deletedAt).not.toBeNull();
    expect(gone.deletedAt).not.toBe("2000-01-01T00:00:00.000Z");

    const restored = await json<Entry>(await putEntry(id, { ...draft, deletedAt: null, baseSeq: gone.seq }));
    expect(restored.deletedAt).toBeNull();
  });
});

describe("the roster over HTTP", () => {
  it("adds a placeholder and edits it", async () => {
    const { id } = await makeGroup(ravi);
    const memberId = freshId("api-m");

    const added = await call(`/groups/${id}/members/${memberId}`, ravi, { method: "PUT", body: JSON.stringify({ displayName: "Priya", upiVpa: null, leftAt: null, baseSeq: null }) });
    expect(added.status).toBe(200);
    const member = await json<Member>(added);
    expect(member.profileId).toBeNull();

    const patched = await call(`/groups/${id}/members/${memberId}`, ravi, { method: "PUT", body: JSON.stringify({ displayName: "Priya", upiVpa: "priya@okaxis", leftAt: null, baseSeq: member.seq }) });
    expect(patched.status).toBe(200);
    expect((await json<Member>(patched)).upiVpa).toBe("priya@okaxis");
  });

  it("refuses a payment handle that is not one, before the object sees it", async () => {
    const { id } = await makeGroup(ravi);
    const memberId = freshId("api-m");
    await call(`/groups/${id}/members/${memberId}`, ravi, { method: "PUT", body: JSON.stringify({ displayName: "Priya", upiVpa: null, leftAt: null, baseSeq: null }) });

    const response = await call(`/groups/${id}/members/${memberId}`, ravi, { method: "PUT", body: JSON.stringify({ displayName: "Priya", upiVpa: "not a handle", leftAt: null, baseSeq: null }) });
    expect(response.status).toBe(400);
  });

  it("changes how a group looks without telling the activity feed", async () => {
    const { id } = await makeGroup(ravi);
    const look = async (look: Record<string, unknown>) =>
      call(`/groups/${id}`, ravi, { method: "PUT", body: JSON.stringify({ name: "Goa trip", defaultCurrency: "INR", isDirect: false, simplifyDebts: true, baseSeq: (await changes(ravi, id)).group?.seq, ...defaultGroupLook, creatorId: "unused", creatorName: "Ravi", ...look }) });

    const events = async () => (await changes(ravi, id)).events.length;
    const before = await events();

    const iconed = await look({ avatarKind: "icon", avatarIcon: "beach_access", avatarColor: "amber" });
    expect(await json<Group>(iconed)).toMatchObject({ avatarKind: "icon", avatarIcon: "beach_access", avatarColor: "amber", coverKind: "generated" });
    expect(await events()).toBe(before);

    expect((await look({ avatarKind: "icon" })).status).toBe(400);
    expect((await look({ coverKind: "photo" })).status).toBe(400);
    expect((await look({ coverKind: "photo", coverPhoto: "covers/goa/1.webp" })).status).toBe(400);
  });

  it("renames a group, and refuses a blank name", async () => {
    const { id } = await makeGroup(ravi);

    const renamed = await call(`/groups/${id}`, ravi, { method: "PUT", body: JSON.stringify({ name: "Goa, take two", defaultCurrency: "INR", isDirect: false, simplifyDebts: true, baseSeq: (await changes(ravi, id)).group?.seq, ...defaultGroupLook, creatorId: "unused", creatorName: "Ravi" }) });
    expect((await json<Group>(renamed)).name).toBe("Goa, take two");

    const blank = await call(`/groups/${id}`, ravi, { method: "PUT", body: JSON.stringify({ name: "   ", defaultCurrency: "INR", isDirect: false, simplifyDebts: true, baseSeq: (await changes(ravi, id)).group?.seq, ...defaultGroupLook, creatorId: "unused", creatorName: "Ravi" }) });
    expect(blank.status).toBe(400);
  });
});

describe("which group a page is about", () => {
  /**
   * Stated by the server rather than assumed from the request. A device writes
   * these rows into a local database that is multi-group, so it needs the id —
   * and taking it from the response is what makes a page answering for the
   * wrong group detectable instead of silently merged into the right one.
   */
  it("is on the page, and not repeated on every row", async () => {
    const { id } = await makeGroup(ravi);
    const page = await changes(ravi, id);

    expect(page.groupId).toBe(id);

    const rows = [...page.members, ...page.entries, ...page.events] as Record<string, unknown>[];
    expect(rows.length).toBeGreaterThan(0);
    for (const row of rows) expect(row).not.toHaveProperty("groupId");
  });

  it("is still stated by a group that has been collected", async () => {
    const { id } = await makeGroup(ravi);
    await env.GROUP.getByName(id).forgetProfile(ravi.id, null);

    const page = await changes(ravi, id);
    expect(page.groupId).toBe(id);
    expect(page.purgedAt).not.toBeNull();
    expect(page.group).toBeNull();
  });
});
