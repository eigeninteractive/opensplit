export interface EmailMessage {
  to: string;
  subject: string;
  text: string;
  html: string;
}

/** Send through Resend. Only email authentication needs a configured key. */
export async function sendEmail(apiKey: string, message: EmailMessage): Promise<void> {
  if (!apiKey) throw new Error("Email delivery requires RESEND_API_KEY.");

  const response = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${apiKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      from: "OpenSplit <no-reply@support.opensplit.dev>",
      to: [message.to],
      subject: message.subject,
      text: message.text,
      html: message.html,
    }),
  });

  // Provider error bodies can include personal information.
  if (!response.ok) throw new Error(`Resend refused the message (HTTP ${response.status}).`);
}
