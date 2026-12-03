// Email OTP delivery adapter: Resend HTTP API, generic webhook, or injectable test sender.
// Never logs the OTP code in production.

function buildOtpEmail({ email, code, ttlMinutes = 10, purpose = "login" }) {
  const actionZh = purpose === "link" ? "绑定邮箱" : "登录 TAO";
  const actionEn = purpose === "link" ? "link your email" : "sign in to TAO";
  const subject = `TAO 验证码：${code} / Your TAO code: ${code}`;
  const text = [
    `你的 TAO ${actionZh}验证码是：${code}`,
    `该验证码将在 ${ttlMinutes} 分钟后失效。如果不是你本人操作，请忽略此邮件。`,
    "",
    `Your TAO verification code to ${actionEn} is: ${code}`,
    `This code expires in ${ttlMinutes} minutes. If you did not request this, you can safely ignore this email.`,
  ].join("\n");
  const html = `<!doctype html><html><body style="font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;background:#f5f5f7;padding:32px 16px;color:#111827;">
  <div style="max-width:460px;margin:0 auto;background:#ffffff;border-radius:14px;padding:28px;border:1px solid #e5e7eb;">
    <div style="font-size:16px;font-weight:700;margin-bottom:16px;">TAO</div>
    <p style="font-size:14px;line-height:1.6;margin:0 0 12px;">你正在${actionZh}，请在应用中输入以下 6 位验证码：</p>
    <div style="font-size:32px;font-weight:700;letter-spacing:8px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;background:#f3f4f6;border-radius:10px;padding:16px 20px;text-align:center;margin:16px 0;">${code}</div>
    <p style="font-size:13px;color:#6b7280;line-height:1.5;margin:0 0 16px;">验证码 ${ttlMinutes} 分钟内有效。如非本人操作，请直接忽略。</p>
    <hr style="border:none;border-top:1px solid #e5e7eb;margin:16px 0;" />
    <p style="font-size:13px;color:#6b7280;line-height:1.5;margin:0;">Use verification code <strong>${code}</strong> to ${actionEn}. It expires in ${ttlMinutes} minutes.</p>
  </div></body></html>`;
  return { to: email, subject, text, html };
}

export function createOtpMailer({ env = {}, fetchImpl = globalThis.fetch, customSender = null } = {}) {
  const resendKey = env.RESEND_API_KEY?.trim() || "";
  const webhookUrl = env.AUTH_EMAIL_WEBHOOK_URL?.trim() || "";
  const webhookSecret = env.AUTH_EMAIL_WEBHOOK_SECRET?.trim() || "";
  const fromAddress = env.AUTH_EMAIL_FROM?.trim() || "TAO <auth@9vibe.cc>";
  const devExpose = env.AUTH_DEV_EXPOSE_OTP === "1";

  const isConfigured = Boolean(customSender || resendKey || webhookUrl || devExpose);

  async function sendOtp({ email, code, ttlMinutes = 10, purpose = "login" }) {
    const message = buildOtpEmail({ email, code, ttlMinutes, purpose });
    if (customSender) {
      await customSender({ email, code, ttlMinutes, purpose, message });
      return { delivered: true, devCode: devExpose ? code : undefined };
    }
    if (resendKey) {
      const res = await fetchImpl("https://api.resend.com/emails", {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${resendKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          from: fromAddress,
          to: [email],
          subject: message.subject,
          html: message.html,
          text: message.text,
        }),
      });
      if (!res.ok) {
        const body = await res.text().catch(() => "");
        throw new Error(`Resend error HTTP ${res.status}: ${body.slice(0, 200)}`);
      }
      return { delivered: true };
    }
    if (webhookUrl) {
      const headers = { "Content-Type": "application/json" };
      if (webhookSecret) headers["Authorization"] = `Bearer ${webhookSecret}`;
      const res = await fetchImpl(webhookUrl, {
        method: "POST",
        headers,
        body: JSON.stringify({ from: fromAddress, to: email, subject: message.subject, text: message.text, html: message.html }),
      });
      if (!res.ok) throw new Error(`Email webhook HTTP ${res.status}`);
      return { delivered: true };
    }
    if (devExpose) {
      return { delivered: true, devCode: code };
    }
    throw Object.assign(new Error("Email delivery is not configured on this server"), { status: 503 });
  }

  return { isConfigured, sendOtp };
}
