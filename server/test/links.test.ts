import { exports as workerExports } from "cloudflare:workers";
import { beforeAll, describe, expect, it } from "vitest";
import { defaultAvatar, defaultGroupLook } from "../src/db/appearance";

import type { ApiError } from "../src/schemas/common";
import type { GroupLink, Invite, Joined, LinkPreview, LinkRevocation, LiveLink, PlaceholderList } from "./api-types";
import { freshId } from "./group";
import { apiUrl, changes, type Guest, signInAsGuest } from "./session";

/** Arriving, over HTTP. */

async function call(path: string, guest: Guest | null, init: RequestInit = {}) {
  const headers = new Headers(init.headers);
  headers.set("Content-Type", "application/json");
  if (guest) headers.set("Authorization", `Bearer ${guest.token}`);

  return workerExports.default.fetch(apiUrl(path), { ...init, headers });
}

async function json<T>(response: Response): Promise<T> {
  return (await response.json()) as T;
}

/** A group with the caller in it and one placeholder waiting to be claimed. */
async function makeGroup(host: Guest, placeholder = "Priya") {
  const id = freshId("link");
  const memberId = `${id}-host`;

  const created = await call(`/groups/${id}`, host, {
    method: "PUT",
    body: JSON.stringify({ name: "Goa trip", defaultCurrency: "INR", isDirect: false, simplifyDebts: true, baseSeq: null, ...defaultGroupLook, creatorId: memberId, creatorName: "Ravi" }),
  });
  expect(created.status).toBe(200);

  const slotId = `${id}-slot`;
  const slot = await call(`/groups/${id}/members/${slotId}`, host, {
    method: "PUT",
    body: JSON.stringify({ displayName: placeholder, upiVpa: null, leftAt: null, baseSeq: null }),
  });
  expect(slot.status).toBe(200);

  return { id, memberId, slotId };
}

let ravi: Guest;
let priya: Guest;

beforeAll(async () => {
  ravi = await signInAsGuest();
  priya = await signInAsGuest();
});

describe("an invite", () => {
  it("is previewable by somebody with no session, and then spendable", async () => {
    const { id, slotId } = await makeGroup(ravi);

    const minted = await json<Invite>(await call(`/groups/${id}/members/${slotId}/invite`, ravi, { method: "POST" }));
    expect(minted.memberId).toBe(slotId);

    // No session.
    const preview = await call(`/links/${minted.token}`, null);
    expect(preview.status).toBe(200);

    const seen = await json<LinkPreview>(preview);
    expect(seen).toMatchObject({
      kind: "invite",
      groupId: id,
      groupName: "Goa trip",
      memberName: "Priya",
      inviterName: "Ravi",
      isRedeemed: false,
      isExpired: false,
      isRevoked: false,
      // False with no session, rather than unknown.
      isMember: false,
    });

    const joined = await json<Joined>(await call(`/links/${minted.token}/join`, priya, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) }));
    expect(joined.member.id).toBe(slotId);
    expect(joined.member.profileId).toBe(priya.id);

    // The place was claimed, not duplicated: one column changed on a row that
    // already existed, which is the entire payoff of members being group-scoped
    // rather than accounts.
    expect(joined.member.displayName).toBe("Priya");
  });

  it("says it is spent rather than saying nothing", async () => {
    const { id, slotId } = await makeGroup(ravi);
    const minted = await json<Invite>(await call(`/groups/${id}/members/${slotId}/invite`, ravi, { method: "POST" }));

    expect((await call(`/links/${minted.token}/join`, priya, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) })).status).toBe(200);

    const again = await signInAsGuest();
    const refused = await call(`/links/${minted.token}/join`, again, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) });
    expect(refused.status).toBe(409);
    expect((await json<ApiError>(refused)).error.code).toBe("invite_spent");

    // And the preview still describes it, so the screen can say which of the
    // three reasons it is rather than "invalid link".
    const preview = await json<LinkPreview>(await call(`/links/${minted.token}`, null));
    expect(preview.isRedeemed).toBe(true);
  });

  it("stops routing once a newer one replaces it", async () => {
    const { id, slotId } = await makeGroup(ravi);

    const first = await json<Invite>(await call(`/groups/${id}/members/${slotId}/invite`, ravi, { method: "POST" }));
    const second = await json<Invite>(await call(`/groups/${id}/members/${slotId}/invite`, ravi, { method: "POST" }));

    // The index has to forget it, or a URL sitting in a chat history still
    // resolves to a group even though the object would refuse to spend it.
    const stale = await call(`/links/${first.token}`, null);
    expect(stale.status).toBe(404);

    expect((await call(`/links/${second.token}`, null)).status).toBe(200);
  });
});

describe("an open link", () => {
  it("is mintable, readable, and revocable by a member", async () => {
    const { id } = await makeGroup(ravi);

    expect((await json<LiveLink>(await call(`/groups/${id}/link`, ravi))).link).toBeNull();

    const minted = await json<GroupLink>(await call(`/groups/${id}/link`, ravi, { method: "POST" }));

    const live = await json<LiveLink>(await call(`/groups/${id}/link`, ravi));
    expect(live.link?.token).toBe(minted.token);

    const revoked = await json<LinkRevocation>(await call(`/groups/${id}/link`, ravi, { method: "DELETE" }));
    expect(revoked.revoked).toBe(minted.token);

    expect((await json<LiveLink>(await call(`/groups/${id}/link`, ravi))).link).toBeNull();

    // Still describes itself, and says which kind of no this is.
    const preview = await json<LinkPreview>(await call(`/links/${minted.token}`, null));
    expect(preview.isRevoked).toBe(true);
  });

  it("is not a way for a stranger to get one", async () => {
    const { id } = await makeGroup(ravi);

    // The difference between reading a link and being handed one.
    for (const method of ["GET", "POST", "DELETE"]) {
      const refused = await call(`/groups/${id}/link`, priya, { method });
      expect(refused.status, method).toBe(403);
      expect((await json<ApiError>(refused)).error.code).toBe("not_member");
    }
  });

  it("offers the places already typed in, to somebody who has signed in", async () => {
    const { id, slotId } = await makeGroup(ravi);
    const minted = await json<GroupLink>(await call(`/groups/${id}/link`, ravi, { method: "POST" }));

    // Names are more than the link implies to whoever holds it, so this one
    // needs a session where the preview does not.
    const anonymous = await call(`/links/${minted.token}/placeholders`, null);
    expect(anonymous.status).toBe(401);

    const { placeholders } = await json<PlaceholderList>(await call(`/links/${minted.token}/placeholders`, priya));
    expect(placeholders).toEqual([{ id: slotId, displayName: "Priya" }]);

    // Claiming one is what stops a group of six becoming a group of twelve
    // when one link is pasted into a chat.
    const joined = await json<Joined>(await call(`/links/${minted.token}/join`, priya, { method: "POST", body: JSON.stringify({ memberId: slotId, displayName: null }) }));
    expect(joined.member.id).toBe(slotId);

    const after = await json<PlaceholderList>(await call(`/links/${minted.token}/placeholders`, ravi));
    expect(after.placeholders).toEqual([]);
  });

  it("lets somebody nobody typed in arrive under their own name", async () => {
    const { id } = await makeGroup(ravi);
    const minted = await json<GroupLink>(await call(`/groups/${id}/link`, ravi, { method: "POST" }));

    const zara = await signInAsGuest();
    const joined = await json<Joined>(await call(`/links/${minted.token}/join`, zara, { method: "POST", body: JSON.stringify({ memberId: null, displayName: "Zara" }) }));

    expect(joined.member.displayName).toBe("Zara");
    expect(joined.member.profileId).toBe(zara.id);

    // A name is the one thing this branch cannot do without, and the refusal is
    // the object's rather than the schema's: `displayName` is legitimately null
    // when a placeholder is being claimed instead.
    const nameless = await signInAsGuest();
    const refused = await call(`/links/${minted.token}/join`, nameless, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) });
    expect(refused.status).toBe(400);
    expect((await json<ApiError>(refused)).error.code).toBe("malformed");
  });

  it("uses the name already on the account when none is typed", async () => {
    const { id } = await makeGroup(ravi);
    const minted = await json<GroupLink>(await call(`/groups/${id}/link`, ravi, { method: "POST" }));

    // Anybody who signed in with Google or an email address has one, which is
    // most people arriving on a link.
    const known = await signInAsGuest();
    await call("/profile", known, { method: "PUT", body: JSON.stringify({ displayName: "Zara", upiVpa: null, ...defaultAvatar }) });

    const joined = await json<Joined>(await call(`/links/${minted.token}/join`, known, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) }));
    expect(joined.member.displayName).toBe("Zara");
  });
});

describe("the name, travelling the other way", () => {
  it("is adopted from the place a friend typed, when the account has none", async () => {
    const { id, slotId } = await makeGroup(ravi, "Priya");
    const minted = await json<Invite>(await call(`/groups/${id}/members/${slotId}/invite`, ravi, { method: "POST" }));

    const arriving = await signInAsGuest();
    await call(`/links/${minted.token}/join`, arriving, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) });

    // Somebody arriving on an invite signed in as a guest a moment earlier and
    // has no name at all, while the group already knows them as whatever was
    // typed on the placeholder.
    const { profiles } = await changes(ravi, id);
    expect(profiles).toContainEqual(expect.objectContaining({ id: arriving.id, displayName: "Priya" }));
  });

  it("never overwrites a name somebody chose with a friend's guess", async () => {
    const { id, slotId } = await makeGroup(ravi, "P");
    const minted = await json<Invite>(await call(`/groups/${id}/members/${slotId}/invite`, ravi, { method: "POST" }));

    const arriving = await signInAsGuest();
    await call("/profile", arriving, { method: "PUT", body: JSON.stringify({ displayName: "Priya Sharma", upiVpa: null, ...defaultAvatar }) });
    const claimed = await json<Joined>(await call(`/links/${minted.token}/join`, arriving, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) }));

    // The slot keeps the name the group knows, and the account keeps its own.
    expect(claimed.member.displayName).toBe("P");

    const { profiles } = await changes(ravi, id);
    expect(profiles.find((row) => row.id === arriving.id)?.displayName).toBe("Priya Sharma");
  });

  it("tells somebody already inside that they are, rather than offering to let them in", async () => {
    const { id } = await makeGroup(ravi);
    const minted = await json<GroupLink>(await call(`/groups/${id}/link`, ravi, { method: "POST" }));

    const preview = await json<LinkPreview>(await call(`/links/${minted.token}`, ravi));
    expect(preview.isMember).toBe(true);

    const refused = await call(`/links/${minted.token}/join`, ravi, { method: "POST", body: JSON.stringify({ memberId: null, displayName: "Ravi again" }) });
    expect(refused.status).toBe(409);
    expect((await json<ApiError>(refused)).error.code).toBe("already_member");
  });
});

describe("a token that names nothing", () => {
  it("is a 404 on every route that takes one", async () => {
    const unknown = freshId("nope");

    expect((await call(`/links/${unknown}`, null)).status).toBe(404);
    expect((await call(`/links/${unknown}/placeholders`, priya)).status).toBe(404);
    expect((await call(`/links/${unknown}/join`, priya, { method: "POST", body: JSON.stringify({ memberId: null, displayName: null }) })).status).toBe(404);

    // The same answer a wrong token gets, deliberately: telling the two apart
    // turns the endpoint into an oracle for which tokens exist.
    expect((await json<ApiError>(await call(`/links/${unknown}`, null))).error.code).toBe("invite_invalid");
  });
});

describe("a pasted link's preview", () => {
  const page = (token: string) => workerExports.default.fetch(`https://opensplit.test/app/join/${token}`);

  it("names the group and who is inviting, in place of the landing page's pitch", async () => {
    const { id, slotId } = await makeGroup(ravi);
    const minted = await json<Invite>(await call(`/groups/${id}/members/${slotId}/invite`, ravi, { method: "POST" }));

    const response = await page(minted.token);
    const body = await response.text();

    expect(response.status).toBe(200);
    expect(response.headers.get("Cache-Control")).toContain("no-store");
    expect(response.headers.has("ETag")).toBe(false);
    expect(body).toContain("Client shell");
    expect(body).toContain('property="og:title" content="Join Goa trip on OpenSplit"');
    expect(body).toContain("Ravi invited you to split expenses with 2 people.");
    expect(body).toContain(`content="https://opensplit.test/app/join/${minted.token}"`);
    expect(body).toContain('content="https://opensplit.test/store/og-invite.png"');
    expect(body).not.toContain("Free, open-source expense splitting");
  });

  it("escapes a group name rather than letting it write markup", async () => {
    const id = freshId("link");
    const created = await call(`/groups/${id}`, ravi, {
      method: "PUT",
      body: JSON.stringify({ name: 'Trip "><script>x</script>', defaultCurrency: "INR", isDirect: false, simplifyDebts: true, baseSeq: null, ...defaultGroupLook, creatorId: `${id}-host`, creatorName: "Ravi" }),
    });
    expect(created.status).toBe(200);
    const link = await json<GroupLink>(await call(`/groups/${id}/link`, ravi, { method: "POST" }));

    const body = await (await page(link.token)).text();

    // The quote is what would end the attribute; inside one, the rest is text.
    expect(body).toContain('content="Join Trip &quot;><script>x</script> on OpenSplit"');
    expect(body).not.toContain('content="Join Trip ">');
  });

  it("previews a reusable group link without naming the person who minted it", async () => {
    const { id, slotId } = await makeGroup(ravi);
    const link = await json<GroupLink>(await call(`/groups/${id}/link`, ravi, { method: "POST" }));
    const joined = await call(`/links/${link.token}/join`, priya, { method: "POST", body: JSON.stringify({ memberId: slotId, displayName: null }) });
    expect(joined.status).toBe(200);

    const forwarded = await json<{ link: GroupLink }>(await call(`/groups/${id}/link`, priya));
    expect(forwarded.link.token).toBe(link.token);
    const preview = await json<LinkPreview>(await call(`/links/${forwarded.link.token}`, null));
    expect(preview.inviterName).toBeNull();
    const path = `/app/join/${forwarded.link.token}?from=chat`;
    const moved = await workerExports.default.fetch(`https://opensplit.eigeninteractive.com${path}`, { redirect: "manual" });
    expect(moved.status).toBe(301);
    expect(moved.headers.get("location")).toBe(`https://opensplit.dev${path}`);
    const body = await (await workerExports.default.fetch(`https://opensplit.dev${path}`)).text();
    expect(body).toContain(`content="https://opensplit.dev/app/join/${link.token}"`);
    expect(body).toContain('property="og:title" content="Join Goa trip on OpenSplit"');
    expect(body).toContain("Split expenses with 2 people. Open the link to join.");
    expect(body).not.toContain("Ravi invited you");
  });

  it("leaves the document alone for a token nobody minted", async () => {
    const response = await page("no-such-token");

    expect(response.status).toBe(200);
    expect(await response.text()).toContain("Free, open-source expense splitting");
  });
});
