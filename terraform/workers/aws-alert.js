// AWS alert: receives AWS Budgets and Cost Anomaly Detection notifications from
// an SNS topic over HTTPS and forwards them to Discord.

const DISCORD_CONTENT_LIMIT = 2000;

// Why messages older than this are dropped: the signature stays valid forever,
// so a captured request could otherwise be replayed into Discord at will. SNS
// retries for up to about an hour on the default HTTPS delivery policy.
const MAX_AGE_MS = 60 * 60 * 1000;

// Why the certificate host is pinned to this pattern: the URL comes from the
// message itself, so without the check anyone could sign with their own key.
const SNS_HOST = /^sns\.[a-z0-9-]+\.amazonaws\.com$/;

const SIGNED_FIELDS = {
  Notification: ["Message", "MessageId", "Subject", "Timestamp", "TopicArn", "Type"],
  SubscriptionConfirmation: ["Message", "MessageId", "SubscribeURL", "Timestamp", "Token", "TopicArn", "Type"],
  UnsubscribeConfirmation: ["Message", "MessageId", "SubscribeURL", "Timestamp", "Token", "TopicArn", "Type"],
};

const keyCache = new Map();

function isSnsUrl(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    return false;
  }
  return url.protocol === "https:" && SNS_HOST.test(url.hostname);
}

function base64ToBytes(b64) {
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}

// Minimal DER reader: returns the tag, the content bounds and the end offset of
// the element starting at `offset`.
function readDer(bytes, offset) {
  const tag = bytes[offset];
  let len = bytes[offset + 1];
  let start = offset + 2;
  if (len & 0x80) {
    const n = len & 0x7f;
    len = 0;
    for (let i = 0; i < n; i++) {
      len = len * 256 + bytes[start + i];
    }
    start += n;
  }
  return { tag, start, end: start + len };
}

// Why the certificate is unpacked by hand: WebCrypto imports keys, not X.509
// certificates, so the SubjectPublicKeyInfo has to be cut out of the DER.
function spkiFromCertificate(der) {
  const cert = readDer(der, 0);
  const tbs = readDer(der, cert.start);
  let pos = tbs.start;
  let field = readDer(der, pos);
  if (field.tag === 0xa0) {
    pos = field.end; // explicit version
  }
  // serialNumber, signature, issuer, validity, subject
  for (let i = 0; i < 5; i++) {
    pos = readDer(der, pos).end;
  }
  field = readDer(der, pos);
  return der.slice(pos, field.end);
}

async function signingKey(certUrl) {
  if (!keyCache.has(certUrl)) {
    const res = await fetch(certUrl);
    if (!res.ok) {
      throw new Error(`certificate HTTP ${res.status}`);
    }
    const pem = await res.text();
    const b64 = pem.replace(/-----(BEGIN|END) CERTIFICATE-----/g, "").replace(/\s+/g, "");
    const key = await crypto.subtle.importKey(
      "spki",
      spkiFromCertificate(base64ToBytes(b64)),
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"],
    );
    keyCache.set(certUrl, key);
  }
  return keyCache.get(certUrl);
}

function stringToSign(msg) {
  return SIGNED_FIELDS[msg.Type]
    .filter((f) => msg[f] !== undefined)
    .map((f) => `${f}\n${msg[f]}\n`)
    .join("");
}

async function verify(msg, env) {
  if (!SIGNED_FIELDS[msg.Type]) return "unknown type";
  if (msg.TopicArn !== env.TOPIC_ARN) return "unexpected topic";
  // Why only version 2: version 1 is SHA1withRSA, and the topic is created
  // with SignatureVersion 2.
  if (msg.SignatureVersion !== "2") return "unexpected signature version";
  if (!isSnsUrl(msg.SigningCertURL)) return "unexpected certificate host";
  const age = Date.now() - Date.parse(msg.Timestamp);
  if (!(age < MAX_AGE_MS)) return "stale or undated message";
  const ok = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    await signingKey(msg.SigningCertURL),
    base64ToBytes(msg.Signature),
    new TextEncoder().encode(stringToSign(msg)),
  );
  return ok ? null : "bad signature";
}

function formatMessage(msg, userId) {
  // Cost Anomaly Detection publishes JSON; Budgets publishes plain text.
  let body = msg.Message;
  let title = msg.Subject ?? "AWS notification";
  try {
    const anomaly = JSON.parse(msg.Message);
    const impact = anomaly.impact?.totalImpact ?? anomaly.impact?.totalActualSpend;
    const causes = (anomaly.rootCauses ?? [])
      .map((c) => [c.service, c.region, c.usageType].filter(Boolean).join(" / "))
      .join("; ");
    body = [
      `Impact: ${impact ?? "?"} USD`,
      anomaly.anomalyStartDate && `From: ${anomaly.anomalyStartDate}`,
      causes && `Root causes: ${causes}`,
      anomaly.anomalyDetailsLink && `Details: ${anomaly.anomalyDetailsLink}`,
    ]
      .filter(Boolean)
      .join("\n");
    title = msg.Subject ?? "Cost anomaly detected";
  } catch {
    // plain text from Budgets
  }
  const content = `<@${userId}> :money_with_wings: **${title}**\n${body}`;
  return content.length > DISCORD_CONTENT_LIMIT ? `${content.slice(0, DISCORD_CONTENT_LIMIT - 15)}\n…(truncated)` : content;
}

async function postToDiscord(env, content) {
  const res = await fetch(env.DISCORD_WEBHOOK_URL, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    // Why an explicit users list: the message text comes from AWS and is not
    // ours to trust with @everyone or other mentions.
    body: JSON.stringify({ content, allowed_mentions: { users: [env.DISCORD_MENTION_USER_ID] } }),
  });
  if (!res.ok) {
    throw new Error(`Discord webhook HTTP ${res.status}`);
  }
}

export default {
  async fetch(request, env) {
    if (request.method !== "POST") {
      return new Response("method not allowed", { status: 405 });
    }
    let msg;
    try {
      msg = JSON.parse(await request.text());
    } catch {
      return new Response("bad request", { status: 400 });
    }
    const problem = await verify(msg, env);
    if (problem) {
      // Why 403 and not 5xx: SNS retries 5xx and 429, and a forged or stale
      // message must not be retried.
      return new Response(problem, { status: 403 });
    }
    if (msg.Type === "SubscriptionConfirmation") {
      if (!isSnsUrl(msg.SubscribeURL)) {
        return new Response("unexpected subscribe host", { status: 403 });
      }
      const res = await fetch(msg.SubscribeURL);
      return new Response(null, { status: res.ok ? 204 : 502 });
    }
    if (msg.Type === "Notification") {
      await postToDiscord(env, formatMessage(msg, env.DISCORD_MENTION_USER_ID));
    }
    return new Response(null, { status: 204 });
  },
};
