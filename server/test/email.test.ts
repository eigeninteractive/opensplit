import { env } from "cloudflare:workers";
import { describe, expect, it, vi } from "vitest";

import { createEmailSender } from "../src/email/sender";

import { signInCodeMessage } from "../src/email/sign-in-code";

describe("the sign-in code email", () => {
  const message = signInCodeMessage("ana@example.com", "12345678");

  it("sends through Resend from the OpenSplit subdomain", async () => {
    const send = vi.fn(async (_url: string, _init: RequestInit) => Response.json({ id: "test" }));
    vi.stubGlobal("fetch", send);
    try {
      await createEmailSender({ ...env, RESEND_API_KEY: "test-only" }).send(message);
      const [url, init] = send.mock.calls[0] ?? [];
      expect(url).toBe("https://api.resend.com/emails");
      expect(JSON.parse(String(init?.body))).toMatchObject({
        from: "OpenSplit <no-reply@support.opensplit.dev>",
        to: [message.to],
      });
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("puts the code in the subject, the text and the HTML", () => {
    expect(message.to).toBe("ana@example.com");
    expect(message.subject).toBe("12345678 is your OpenSplit code");
    expect(message.text).toContain("Your OpenSplit code is 12345678");
    expect(message.html).toContain(">12345678</div>");
  });

  it("loads its lockup from the public site, since a mail client cannot reach anything else", () => {
    expect(message.html).toContain('src="https://opensplit.dev/email/wordmark.png"');
  });
});
