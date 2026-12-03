// Email Worker for valorant@relay.m1sk9.dev: forwards Riot Games mail to the
// owner and a friend, and anything else to the owner only.

const RIOT_FROM_DOMAINS = ["mail.accounts.riotgames.com"];

// Why the raw message is read only below this size: message.raw is buffered
// whole to reach the headers, and Riot's login and password-reset mails are a
// few KB. Anything larger is not one of those, so it takes the owner-only path.
const MAX_RAW_BYTES = 1024 * 1024;

// Cloudflare is the MX for this subdomain and prepends its own result before
// invoking the Worker; the authserv-id pins that header to Cloudflare's, so a
// forged Authentication-Results from the sender is never trusted.
const CLOUDFLARE_AUTHSERV_ID = "mx.cloudflare.net";

function headerBlock(raw) {
  const end = raw.search(/\r?\n\r?\n/);
  return end === -1 ? raw : raw.slice(0, end);
}

// Why not message.headers.get("authentication-results"): Headers joins repeated
// fields, which would mix Cloudflare's line with any the sender supplied.
function firstAuthenticationResults(raw) {
  const unfolded = headerBlock(raw).replace(/\r?\n[ \t]+/g, " ");
  for (const line of unfolded.split(/\r?\n/)) {
    const match = line.match(/^authentication-results:\s*(.*)$/i);
    if (match) return match[1];
  }
  return null;
}

function dmarcPassed(authResults) {
  if (authResults === null) return false;
  const [authservId, ...results] = authResults.split(";").map((s) => s.trim());
  return (
    authservId.toLowerCase() === CLOUDFLARE_AUTHSERV_ID &&
    results.some((r) => /^dmarc=pass(\s|$)/i.test(r))
  );
}

function fromDomain(headers) {
  const from = headers.get("from") ?? "";
  const address = from.match(/<([^<>]+)>/)?.[1] ?? from.trim();
  return address.split("@").pop().toLowerCase();
}

async function isFromRiot(message) {
  if (message.rawSize > MAX_RAW_BYTES) return false;
  if (!RIOT_FROM_DOMAINS.includes(fromDomain(message.headers))) return false;
  const raw = await new Response(message.raw).text();
  // DMARC pass also proves the From domain is the one that authenticated, which
  // SPF or DKIM alone would not.
  return dmarcPassed(firstAuthenticationResults(raw));
}

export default {
  async email(message, env) {
    const fromRiot = await isFromRiot(message);
    await message.forward(env.ME_ADDRESS);
    if (fromRiot) {
      await message.forward(env.FRIEND_ADDRESS);
    }
  },
};
