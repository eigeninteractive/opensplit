import { env, exports as workerExports } from "cloudflare:workers";
import { describe, expect, it, vi } from "vitest";
import { SESSION_LIFETIME } from "../src/auth";
import { authBasePath } from "../src/paths";
import { googleIdToken } from "./google";
import { apiUrl, randomIp, signInAsGuest } from "./session";

/** The branches that decide whether somebody's ledger survives. */

interface Outcome {
  outcome: "kept" | "replaced";
  account: { id: string; isAnonymous: boolean; email: string | null };
  token: string | null;

  /** Present and null on a `kept` outcome, rather than absent. */
  strandedUserId: string | null;
}

/** Every field the generated client declares required, actually there. */
function everyOutcomeCarriesTheField(body: Outcome) {
  expect(Object.keys(body).sort()).toEqual(["account", "outcome", "strandedUserId", "token"]);
}

async function continueWithGoogle(idToken: string, options: { token?: string; allowSignIn?: boolean; nonce?: string } = {}): Promise<Response> {
  return workerExports.default.fetch(apiUrl("/identity/google"), {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      ...(options.token ? { Authorization: `Bearer ${options.token}` } : {}),
    },
    body: JSON.stringify({
      idToken,
      nonce: options.nonce ?? null,
      allowSignIn: options.allowSignIn ?? false,
    }),
  });
}

describe("continuing with Google", () => {
  /** What the app does: Google is given the nonce, and the server the same value. */
  describe("with the nonce the token is bound to", () => {
    const nonce = "a-nonce-only-this-device-has";

    it("signs in when the token carries that nonce", async () => {
      const token = await googleIdToken({ sub: "google-nonce", email: "nonce@example.com", nonce });

      const response = await continueWithGoogle(token, { nonce });
      expect(response.status).toBe(200);
    });

    it("refuses a nonce the token was not bound to", async () => {
      const token = await googleIdToken({ sub: "google-other-nonce", email: "other-nonce@example.com", nonce });

      const response = await continueWithGoogle(token, { nonce: "somebody-else's" });
      expect(response.status).toBe(401);
      expect(((await response.json()) as { error: { code: string } }).error.code).toBe("auth_failed");
    });
  });

  it("signs in when there is no session to attach to", async () => {
    const token = await googleIdToken({
      sub: "google-new",
      email: "new@example.com",
    });

    const response = await continueWithGoogle(token);
    expect(response.status).toBe(200);

    const body = (await response.json()) as Outcome;
    // Nothing was at stake, so nothing was left behind.
    expect(body.outcome).toBe("kept");
    everyOutcomeCarriesTheField(body);
    expect(body.strandedUserId).toBeNull();
    expect(body.account.email).toBe("new@example.com");
    expect(body.account.isAnonymous).toBe(false);
  });

  /** The case the whole design turns on. */
  it("links to a guest session, keeping the account id", async () => {
    const guest = await signInAsGuest();
    const token = await googleIdToken({
      sub: "google-linker",
      email: "linker@example.com",
    });

    const response = await continueWithGoogle(token, { token: guest.token });
    expect(response.status).toBe(200);

    const body = (await response.json()) as Outcome;
    expect(body.outcome).toBe("kept");
    expect(body.account.id).toBe(guest.id);
  });

  it("stops being a guest once an identity is attached", async () => {
    const guest = await signInAsGuest();
    const token = await googleIdToken({
      sub: "google-settles",
      email: "settles@example.com",
    });

    await continueWithGoogle(token, { token: guest.token });

    const row = await env.DB.prepare("select is_anonymous as anon from user where id = ?1").bind(guest.id).first<{ anon: number }>();

    // Still a guest here would mean destructive actions stay gated and the
    // account reads as throwaway despite having a real identity on it.
    expect(row?.anon).toBeFalsy();
  });

  /** The refusal that has to happen before anything moves. */
  it("refuses when the Google account is already somebody else's", async () => {
    const owner = await googleIdToken({
      sub: "google-taken",
      email: "taken@example.com",
    });
    await continueWithGoogle(owner);

    const guest = await signInAsGuest();
    const response = await continueWithGoogle(await googleIdToken({ sub: "google-taken", email: "taken@example.com" }), { token: guest.token });

    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({
      error: { code: "identity_already_in_use" },
    });
  });

  it("signs in and names the stranded account once told the cost is accepted", async () => {
    const first = await continueWithGoogle(await googleIdToken({ sub: "google-owner", email: "owner@example.com" }));
    const owner = (await first.json()) as Outcome;

    const guest = await signInAsGuest();
    const response = await continueWithGoogle(await googleIdToken({ sub: "google-owner", email: "owner@example.com" }), { token: guest.token, allowSignIn: true });

    expect(response.status).toBe(200);
    const body = (await response.json()) as Outcome;

    // The session moved to the account that owns the identity, and the caller
    // is told which local database was left behind — the only part of the
    // transition it can act on.
    expect(body.outcome).toBe("replaced");
    everyOutcomeCarriesTheField(body);
    expect(body.account.id).toBe(owner.account.id);
    expect(body.strandedUserId).toBe(guest.id);
  });

  it("hands back a bearer token for Android to store", async () => {
    const response = await continueWithGoogle(await googleIdToken({ sub: "google-token", email: "token@example.com" }));

    const body = (await response.json()) as Outcome;
    expect(body.token).toBeTruthy();
  });
});

describe("the email code flow", () => {
  async function startEmail(email: string, token?: string): Promise<{ flow: string }> {
    const response = await workerExports.default.fetch(apiUrl("/identity/email"), {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
      },
      body: JSON.stringify({ email }),
    });
    expect(response.status).toBe(200);
    return (await response.json()) as { flow: string };
  }

  it("starts a sign-in when nobody is signed in", async () => {
    expect(await startEmail("arriving@example.com")).toEqual({
      flow: "signInPending",
    });
  });

  /**
   * Attaching, not authenticating. Verifying this code keeps the account id,
   * so the groups on this device stay with it.
   */
  it("attaches a free address to a guest session", async () => {
    const guest = await signInAsGuest();

    expect(await startEmail("free@example.com", guest.token)).toEqual({
      flow: "linkPending",
    });
  });

  /**
   * The address belongs to somebody else, so there is nothing to attach it to.
   * Reporting a sign-in is what lets the app warn that continuing leaves this
   * device's ledger behind — rather than discovering it afterwards.
   */
  it("falls back to signing in when the address is already somebody's", async () => {
    await continueWithGoogle(await googleIdToken({ sub: "google-mail", email: "mine@example.com" }));

    const guest = await signInAsGuest();
    expect(await startEmail("mine@example.com", guest.token)).toEqual({
      flow: "signInPending",
    });
  });

  it("refuses a wrong code as a refusal, not a crash", async () => {
    await startEmail("wrong-code@example.com");
    const response = await workerExports.default.fetch(apiUrl("/identity/email/verify"), {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: "wrong-code@example.com", code: "00000000", flow: "signInPending" }),
    });

    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({ error: { code: "auth_failed", retry: "permanent" } });
  });

  it("refuses a malformed address with the standard error shape", async () => {
    const response = await workerExports.default.fetch(apiUrl("/identity/email"), {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: "not-an-address" }),
    });

    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({
      error: { code: "malformed" },
    });
  });
});

describe("the session", () => {
  const session = (token?: string) => workerExports.default.fetch(apiUrl("/identity/session"), { headers: token ? { Authorization: `Bearer ${token}` } : {} });

  it("is none without a credential", async () => {
    expect(await (await session()).json()).toEqual({ account: null, token: null });
  });

  it("names a guest as a guest, with no invented name or address", async () => {
    const guest = await signInAsGuest();
    const body = (await (await session(guest.token)).json()) as { account: unknown };
    expect(body.account).toEqual({ id: guest.id, isAnonymous: true, email: null });
  });

  it("ends on sign-out", async () => {
    const guest = await signInAsGuest();
    const out = await workerExports.default.fetch(apiUrl("/identity/sign-out"), { method: "POST", headers: { Authorization: `Bearer ${guest.token}` } });

    expect(out.status).toBe(204);
    expect(await (await session(guest.token)).json()).toEqual({ account: null, token: null });
  });
});

describe("browser session credentials", () => {
  const browser = { Origin: env.APP_ORIGIN, "Sec-Fetch-Mode": "cors", "Sec-Fetch-Site": "same-origin" };

  function cookieOnly(response: Response): string {
    expect(response.status).toBe(200);
    expect(response.headers.get("Cache-Control")).toBe("no-store");
    expect(response.headers.get("set-auth-token")).toBeNull();
    const cookie = response.headers.getSetCookie().find((value) => value.includes("better-auth.session_token="));
    expect(cookie).toMatch(/; HttpOnly(?:;|$)/i);
    return cookie?.split(";", 1)[0] ?? "";
  }

  it("starts a guest session and refreshes its cookie without exposing a bearer token", async () => {
    const guest = await workerExports.default.fetch(apiUrl("/identity/guest"), { method: "POST", headers: { ...browser, "CF-Connecting-IP": randomIp() } });
    const cookie = cookieOnly(guest);
    const { account, token } = (await guest.json()) as Outcome;
    expect(token).toBeNull();
    const expiresAt = Date.now() + SESSION_LIFETIME * 1000 - 2 * 24 * 60 * 60 * 1000;
    await env.DB.prepare("update session set expires_at = ? where user_id = ?").bind(expiresAt, account.id).run();

    // The cookie is enough to identify this as a browser session even on a
    // same-origin GET from a browser that does not send Fetch Metadata.
    const refreshed = await workerExports.default.fetch(apiUrl("/identity/session"), { headers: { Cookie: cookie } });
    cookieOnly(refreshed);
    expect(await refreshed.json()).toEqual({ account, token: null });
  });

  it("issues cookies for email sign-in and reauthentication", async () => {
    const send = vi.spyOn(globalThis, "fetch").mockResolvedValue(Response.json({ id: "test" }));
    const email = "browser-cookie@example.com";
    const post = (path: string, body: unknown, cookie?: string) =>
      workerExports.default.fetch(apiUrl(`/identity/${path}`), {
        method: "POST",
        headers: { Origin: browser.Origin, "Content-Type": "application/json", "CF-Connecting-IP": randomIp(), ...(cookie ? { Cookie: cookie } : {}) },
        body: JSON.stringify(body),
      });
    const latestCode = () => JSON.parse(String(send.mock.lastCall?.[1]?.body)).subject.slice(0, 8);
    try {
      const started = await post("email", { email });
      expect(await started.json()).toEqual({ flow: "signInPending" });
      const signedIn = await post("email/verify", { email, code: latestCode(), flow: "signInPending" });
      const cookie = cookieOnly(signedIn);
      const { account, token } = (await signedIn.json()) as Outcome;
      expect(account.email).toBe(email);
      expect(token).toBeNull();

      expect((await post("reauth", {}, cookie)).status).toBe(200);
      const reauthenticated = await post("reauth/verify", { code: latestCode() }, cookie);
      expect(cookieOnly(reauthenticated)).not.toBe(cookie);
      expect(await reauthenticated.json()).toEqual({ account, token: null });
    } finally {
      send.mockRestore();
    }
  });
});

describe("the browser flow to Google", () => {
  it("returns an unmatched callback to OpenSplit without creating a session", async () => {
    const response = await workerExports.default.fetch(`${env.APP_ORIGIN}${authBasePath}/callback/google?state=unknown&code=invalid`, {
      redirect: "manual",
    });

    expect(response.status).toBe(302);
    const location = new URL(response.headers.get("location") ?? "");
    expect(location.origin).toBe(env.APP_ORIGIN);
    expect(location.pathname).toBe("/app/welcome");
    expect(location.searchParams.get("error")).toBe("state_mismatch");
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it("answers with a Google URL and the state cookie the callback will check", async () => {
    const response = await workerExports.default.fetch(apiUrl("/identity/google/redirect"), {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ callbackUrl: "http://localhost:8787/app/welcome", allowSignIn: false }),
    });

    expect(response.status).toBe(200);
    const { url } = (await response.json()) as { url: string };
    expect(new URL(url).hostname).toBe("accounts.google.com");
    expect(new URL(url).searchParams.get("redirect_uri")).toBe(`${env.APP_ORIGIN}${authBasePath}/callback/google`);
    expect(response.headers.getSetCookie().length).toBeGreaterThan(0);
  });
});
