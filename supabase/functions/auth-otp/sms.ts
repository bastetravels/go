// SMS providers for one-time codes. To change provider later, add a class here and pick it in pickProvider().
// Secrets live only in Supabase → Edge Functions → Secrets, never in the website code.

export interface SmsResult { ok: boolean; provider: string; ref: string; error?: string }
export interface OtpSms { name: string; sendOtp(phone10: string, code: string): Promise<SmsResult> }

// 2Factor.in: GET https://2factor.in/API/V1/{key}/SMS/{phone}/{otp}[/{template}]
// Answer: {"Status":"Success","Details":"<session id>"} or {"Status":"Error","Details":"<reason>"}.
export class TwoFactorSms implements OtpSms {
  name = '2factor';
  constructor(private key: string, private template = '') {}
  async sendOtp(phone10: string, code: string): Promise<SmsResult> {
    const parts = ['https://2factor.in/API/V1', encodeURIComponent(this.key), 'SMS', `91${phone10}`, code];
    if (this.template) parts.push(encodeURIComponent(this.template));
    try {
      const res = await fetch(parts.join('/'), { method: 'GET', signal: AbortSignal.timeout(10_000) });
      const body = await res.json().catch(() => ({}));
      const ok = res.ok && String(body?.Status || '').toLowerCase() === 'success';
      // Never pass the provider URL or key back: it contains the API key.
      return { ok, provider: this.name, ref: ok ? String(body?.Details || '').slice(0, 100) : '', error: ok ? undefined : String(body?.Details || res.status).slice(0, 120) };
    } catch (e) {
      return { ok: false, provider: this.name, ref: '', error: e instanceof Error ? e.name : 'network' };
    }
  }
}

export function pickProvider(env: (k: string) => string | undefined): OtpSms | null {
  const key = env('TWOFACTOR_API_KEY');
  if (key) return new TwoFactorSms(key, env('TWOFACTOR_TEMPLATE') || '');
  return null;
}
