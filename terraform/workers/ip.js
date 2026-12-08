// Why DoH for the FQDN: Workers have no resolver API, and request.cf carries no
// reverse DNS. A PTR lookup through Cloudflare's DoH endpoint is the only source.
// Why RDAP for the organization: request.cf only knows the AS owner, which for an
// MVNO or a leased line is the upstream carrier. RDAP is the RIRs' own registry,
// free and keyless; a third-party IP database would be sent every visitor's IP.
// Both lookups are best effort: a slow or missing answer must not delay or fail the page.
const LOOKUP_TIMEOUT_MS = 2000;

function ptrName(ip) {
  if (ip.includes(":")) {
    const [head, tail = ""] = ip.split("::");
    const left = head ? head.split(":") : [];
    const right = tail ? tail.split(":") : [];
    const groups = ip.includes("::")
      ? [...left, ...Array(8 - left.length - right.length).fill("0"), ...right]
      : left;
    const nibbles = groups.map((g) => g.padStart(4, "0")).join("");
    return [...nibbles].reverse().join(".") + ".ip6.arpa";
  }
  return ip.split(".").reverse().join(".") + ".in-addr.arpa";
}

async function reverseLookup(ip) {
  try {
    const res = await fetch(
      `https://cloudflare-dns.com/dns-query?name=${ptrName(ip)}&type=PTR`,
      {
        headers: { accept: "application/dns-json" },
        signal: AbortSignal.timeout(LOOKUP_TIMEOUT_MS),
      },
    );
    const answer = (await res.json()).Answer?.find((a) => a.type === 12);
    return answer ? answer.data.replace(/\.$/, "") : "";
  } catch {
    return "";
  }
}

function entityName(entity) {
  const fn = entity.vcardArray?.[1]?.find((p) => p[0] === "fn");
  return fn ? fn[3] : "";
}

// Only the registrant counts: administrative / technical contacts are usually
// individuals (APNIC lists persons there), which would be shown as an organization.
// Registries nest entities differently, so search the tree.
function findRegistrant(entities = []) {
  for (const e of entities) {
    if (e.roles?.includes("registrant") && entityName(e)) return entityName(e);
    const nested = findRegistrant(e.entities);
    if (nested) return nested;
  }
  return "";
}

async function rdapLookup(ip) {
  try {
    const res = await fetch(`https://rdap.org/ip/${ip}`, {
      headers: { accept: "application/rdap+json" },
      signal: AbortSignal.timeout(LOOKUP_TIMEOUT_MS),
      cf: { cacheTtl: 86400, cacheEverything: true },
    });
    if (!res.ok) return { organization: "", network: "" };
    const data = await res.json();
    return {
      organization:
        findRegistrant(data.entities) ||
        data.remarks?.[0]?.description?.[0] ||
        "",
      network: data.name || "",
    };
  } catch {
    return { organization: "", network: "" };
  }
}

const escapeHtml = (s) =>
  String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

export default {
  async fetch(request) {
    // Why 404 for everything else instead of answering every path: scanners probing
    // /.env or /.git/config would get 200 (tripping leak-alert as a false positive)
    // and each probe would also cost a PTR and an RDAP lookup.
    const { pathname } = new URL(request.url);
    if (pathname !== "/" && pathname !== "/json") {
      return new Response("Not Found\n", {
        status: 404,
        headers: { "content-type": "text/plain;charset=UTF-8" },
      });
    }

    const ip = request.headers.get("cf-connecting-ip") || "";
    const cf = request.cf || {};
    const [fqdn, rdap] = ip
      ? await Promise.all([reverseLookup(ip), rdapLookup(ip)])
      : ["", { organization: "", network: "" }];

    const info = {
      ip,
      version: ip.includes(":") ? "IPv6" : "IPv4",
      isp: cf.asOrganization || "",
      asn: cf.asn ? `AS${cf.asn}` : "",
      organization: rdap.organization,
      network: rdap.network,
      fqdn,
      country: cf.country || "",
      region: cf.region || "",
      city: cf.city || "",
      timezone: cf.timezone || "",
      colo: cf.colo || "",
      httpProtocol: cf.httpProtocol || "",
      tlsVersion: cf.tlsVersion || "",
      tlsCipher: cf.tlsCipher || "",
      clientTcpRtt: cf.clientTcpRtt ?? null,
      acceptLanguage: request.headers.get("accept-language") || "",
      userAgent: request.headers.get("user-agent") || "",
    };

    const headers = { "cache-control": "no-store" };

    if (pathname === "/json") {
      return Response.json(info, { headers });
    }

    // Plain text for curl and friends; browsers advertise text/html.
    if (!(request.headers.get("accept") || "").includes("text/html")) {
      return new Response(info.ip + "\n", {
        headers: { ...headers, "content-type": "text/plain;charset=UTF-8" },
      });
    }

    const location = [info.country, info.region, info.city].filter(Boolean).join(" / ");
    const connection = [
      info.httpProtocol,
      info.tlsVersion,
      info.tlsCipher,
      info.clientTcpRtt === null ? "" : `RTT ${info.clientTcpRtt} ms`,
    ]
      .filter(Boolean)
      .join(" / ");

    const fields = [
      ["IP", `${info.ip} (${info.version})`],
      ["FQDN", info.fqdn],
      ["ISP", [info.isp, info.asn].filter(Boolean).join(" / ")],
      ["Organization", info.organization],
      ["Network", info.network],
      ["Location", location],
      ["Timezone", info.timezone],
      ["Connection", connection],
      ["Colo", info.colo],
      ["Accept-Language", info.acceptLanguage],
      ["User-Agent", info.userAgent],
    ];
    // Keys are ASCII on purpose: padEnd aligns by code units, which would
    // misalign the colon after a double-width Japanese label.
    const keyWidth = Math.max(...fields.map(([k]) => k.length));
    const text = fields
      .map(([k, v]) => `${k.padEnd(keyWidth)}  ${escapeHtml(v) || "-"}`)
      .join("\n");

    // Why in the browser: the Worker's own fetch would test Cloudflare's resolver,
    // not the visitor's. The raw body is shown as-is, without interpreting it.
    // Why a random label instead of test.nextdns.io: that host answers with a 302 to
    // a random subdomain and the redirect carries no CORS header, so the browser
    // rejects the fetch. The random label also keeps resolver caches out of the result.
    const html = `<!DOCTYPE html>
<html lang="ja">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
</head>
<body>
  <pre>${text}

NextDNS
<span id="nextdns">loading...</span>

curl ip.m1sk9.dev  /  <a href="/json">/json</a></pre>
<script>
  const label = Array.from(crypto.getRandomValues(new Uint8Array(10)),
    (b) => b.toString(16).padStart(2, '0')).join('');
  const out = document.getElementById('nextdns');
  fetch('https://' + label + '.test.nextdns.io/', { cache: 'no-store' })
    .then((r) => r.text())
    .then((t) => { out.textContent = t; })
    .catch((e) => { out.textContent = 'error: ' + e; });
</script>
</body>
</html>
`;
    return new Response(html, {
      headers: { ...headers, "content-type": "text/html;charset=UTF-8" },
    });
  },
};
