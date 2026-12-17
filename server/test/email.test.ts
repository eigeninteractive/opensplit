import { afterEach, describe, expect, it, vi } from "vitest";

import { sendEmail } from "../src/email/sender";
import { signInCodeMessage } from "../src/email/sign-in-code";

afterEach(() => vi.unstubAllGlobals());

describe("the sign-in code email", () => {
  const message = signInCodeMessage("ana@example.com", "12345678");

  it("sends through Resend from the OpenSplit subdomain", async () => {
    const send = vi.fn(async (_url: string, _init: RequestInit) => Response.json({ id: "test" }));
    vi.stubGlobal("fetch", send);
    await sendEmail("test-only", message);
    const [url, init] = send.mock.calls[0] ?? [];
    expect(url).toBe("https://api.resend.com/emails");
    expect(JSON.parse(String(init?.body))).toMatchObject({
      from: "OpenSplit <no-reply@support.opensplit.dev>",
      to: [message.to],
    });
  });

  it("fails without a key before attempting delivery", async () => {
    const send = vi.fn();
    vi.stubGlobal("fetch", send);
    await expect(sendEmail("", message)).rejects.toThrow("RESEND_API_KEY");
    expect(send).not.toHaveBeenCalled();
  });

  it("does not include provider response bodies in errors", async () => {
    vi.stubGlobal("fetch", async () => new Response(message.to, { status: 403 }));
    await expect(sendEmail("test-only", message)).rejects.toThrow(/^Resend refused the message \(HTTP 403\)\.$/);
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
