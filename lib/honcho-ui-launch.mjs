// Fail-closed launcher for the pinned honcho-dashboard image (Node 24).
// `run` reads the read-only credential mounts, refuses anything but the exact
// expected shape, then loads the upstream standalone server in this process,
// so no listener exists until every check has passed. `health` probes the
// unauthenticated liveness route on loopback.
import { readFileSync } from "node:fs";

const ADMIN_JWT = "/run/honcho-ui/admin.jwt";
const LOGIN_ENV = "/run/honcho-ui/login.env";
const SERVER = "/app/server.js";

function fail(message) {
  // Fixed messages only: never echo credential content.
  console.error(`honcho-ui: ${message}`);
  process.exit(1);
}

function readText(path) {
  try {
    return readFileSync(path, "utf8");
  } catch {
    fail(`cannot read ${path}`);
  }
}

// Exactly one raw compact JWS, optional single trailing newline. The payload
// must be a Honcho admin token (`ad: true`); the signing key never comes here.
function readAdminJwt() {
  const raw = readText(ADMIN_JWT).replace(/\n$/, "");
  const segment = "[A-Za-z0-9_-]+";
  if (!new RegExp(`^${segment}\\.${segment}\\.${segment}$`).test(raw)) {
    fail("admin.jwt is not a single compact JWT");
  }
  let payload;
  try {
    payload = JSON.parse(
      Buffer.from(raw.split(".")[1], "base64url").toString("utf8"),
    );
  } catch {
    fail("admin.jwt payload is not JSON");
  }
  if (payload === null || typeof payload !== "object" || payload.ad !== true) {
    fail("admin.jwt is not an admin token");
  }
  return raw;
}

// Exactly DASHBOARD_PASSWORD and DASHBOARD_SESSION_SECRET as bare NAME=value
// lines: no comments, blanks, quoting, expansion, duplicates or extra keys.
function readLogin() {
  const wanted = ["DASHBOARD_PASSWORD", "DASHBOARD_SESSION_SECRET"];
  const lines = readText(LOGIN_ENV).replace(/\n$/, "").split("\n");
  const values = {};
  for (const line of lines) {
    const index = line.indexOf("=");
    const name = index > 0 ? line.slice(0, index) : "";
    const value = index > 0 ? line.slice(index + 1) : "";
    if (
      !wanted.includes(name) ||
      name in values ||
      !/^[\x21-\x7e]+$/.test(value)
    ) {
      fail(
        "login.env must hold exactly DASHBOARD_PASSWORD and DASHBOARD_SESSION_SECRET",
      );
    }
    values[name] = value;
  }
  if (lines.length !== wanted.length) {
    fail(
      "login.env must hold exactly DASHBOARD_PASSWORD and DASHBOARD_SESSION_SECRET",
    );
  }
  if (values.DASHBOARD_SESSION_SECRET.length < 32) {
    fail("DASHBOARD_SESSION_SECRET is shorter than 32 characters");
  }
  return values;
}

// The proxy must have exactly one upstream origin and no other data source.
function checkEnvironment(env) {
  const origin = env.HONCHO_PROXY_BASE_URL;
  if (!/^http:\/\/127\.0\.0\.1:[0-9]+$/.test(origin ?? "")) {
    fail("HONCHO_PROXY_BASE_URL must be a single loopback origin");
  }
  if (env.HONCHO_PROXY_ALLOWED_BASES !== origin) {
    fail("HONCHO_PROXY_ALLOWED_BASES must equal the proxy origin");
  }
  // Credentials arrive only from the mounts below; nothing browser-visible.
  const forbidden = [
    "HONCHO_PROXY_TOKEN",
    "DASHBOARD_PASSWORD",
    "DASHBOARD_SESSION_SECRET",
    "NEXT_PUBLIC_HONCHO_BASE_URL",
    "NEXT_PUBLIC_HONCHO_TOKEN",
    "HONCHO_DATABASE_URL",
    "HONCHO_OPERATOR_WRITES",
    "HONCHO_LOG_FILE",
    "HONCHO_TRACE_FILE",
    "HONCHO_OPERATOR_CONFIG_KEYS",
  ];
  for (const key of forbidden) {
    if (key in env) fail(`${key} must not be set in the container environment`);
  }
}

async function health(port) {
  if (!/^[0-9]+$/.test(port ?? "")) fail("health needs a port");
  try {
    const response = await fetch(`http://127.0.0.1:${port}/api/healthz`, {
      redirect: "error",
      signal: AbortSignal.timeout(4000),
    });
    const body = await response.json();
    if (response.status !== 200 || body?.ok !== true) process.exit(1);
  } catch {
    process.exit(1);
  }
}

const [mode, ...args] = process.argv.slice(2);
if (mode === "health") {
  await health(args[0]);
} else if (mode === "run" && args.length === 0) {
  checkEnvironment(process.env);
  const token = readAdminJwt();
  const login = readLogin();
  process.env.HONCHO_PROXY_TOKEN = token;
  Object.assign(process.env, login);
  process.chdir("/app");
  await import(SERVER);
} else {
  fail("usage: honcho-ui-launch.mjs run | health PORT");
}
