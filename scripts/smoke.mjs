// Checks a running store app from the outside, the way a visitor would.
//   DEMO_PASSWORD=… node scripts/smoke.mjs https://example.com

const base = process.argv[2]?.replace(/\/$/, "");
const password = process.env.DEMO_PASSWORD;
if (!base || !password) {
  console.error("Usage: DEMO_PASSWORD=… node scripts/smoke.mjs https://example.com");
  process.exit(2);
}

const get = (path, headers = {}) =>
  fetch(base + path, { headers, redirect: "manual", signal: AbortSignal.timeout(30_000) });

function expect(ok, message) {
  if (!ok) throw new Error(message);
}

/** A new address can take a few minutes to work everywhere. */
async function waitUntilUp(minutes) {
  const end = Date.now() + minutes * 60_000;
  for (;;) {
    let seen;
    try {
      const response = await get("/api/health");
      if (response.status === 200 && (await response.json()).ok === true) return;
      seen = `status ${response.status}`;
    } catch (error) {
      seen = error.cause?.code ?? error.message;
    }
    if (Date.now() > end) throw new Error(`still not healthy: ${seen}`);
    await new Promise((resolve) => setTimeout(resolve, 5_000));
  }
}

let cookie;
const checks = {
  "the app and its database answer": () => waitUntilUp(Number(process.env.WAIT_MINUTES ?? 5)),

  "store pages need a login": async () => {
    const response = await get("/s/northwind-coffee/orders");
    const page = response.status < 300 ? await response.text() : "";
    expect(!page.includes("Order #") && !/#\d{4}/.test(page), "orders are visible without signing in");
  },

  "a wrong password is refused": async () => {
    const response = await signIn("not-the-password");
    expect(response.status === 401, `got status ${response.status}`);
  },

  "the demo manager can sign in": async () => {
    const response = await signIn(password);
    expect(response.status === 200, `got status ${response.status}`);
    cookie = response.headers.getSetCookie().map((item) => item.split(";")[0]).join("; ");
    expect(cookie, "no login cookie was set");
  },

  "their store has its orders": async () => {
    const response = await get("/s/northwind-coffee/orders", { cookie });
    expect(response.status === 200, `got status ${response.status}`);
    expect(/#(<!-- -->)?\d{4}/.test(await response.text()), "the page lists no orders");
  },

  "they can't open another store": async () => {
    const response = await get("/s/harbor-books/orders", { cookie });
    const page = await response.text();
    expect(response.status === 404, `got status ${response.status}`);
    expect(!page.includes("Harbor Books"), "the other store's name is on the page");
  },
};

function signIn(secret) {
  return fetch(`${base}/api/auth/sign-in/email`, {
    method: "POST",
    headers: { "content-type": "application/json", origin: base },
    body: JSON.stringify({ email: "manager@demo.storeops.example", password: secret }),
    signal: AbortSignal.timeout(30_000),
  });
}

for (const [name, check] of Object.entries(checks)) {
  try {
    await check();
    console.log(`ok    ${name}`);
  } catch (error) {
    // Later checks build on earlier ones, so stop at the first problem.
    console.error(`FAIL  ${name}: ${error.message}`);
    process.exit(1);
  }
}
