import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import plugin from "../honcho-repo-handoff/index.js";

const basePrompt = { type: "text", text: "Fixture system prompt." };

function nestedCheckout(t) {
  const temp = mkdtempSync(join(tmpdir(), "honcho-handoff-"));
  t.after(() => rmSync(temp, { recursive: true, force: true }));
  const repo = join(temp, "fixture-repo");
  execFileSync("git", ["init", "--quiet", repo]);
  const directory = join(repo, "nested");
  mkdirSync(directory);
  return directory;
}

async function setup(
  t,
  {
    info = {},
    transcript = [{ type: "user" }],
    respond = async () => ({ ok: false, status: 400 }),
  } = {},
) {
  const directory = nestedCheckout(t);
  for (const [key, value] of Object.entries({
    HONCHO_API_KEY: "fixture-token",
    HONCHO_BASE_URL: "https://honcho.example.test",
    HONCHO_WORKSPACE: "fixture-workspace",
  })) {
    const previous = process.env[key];
    t.after(() => {
      if (previous === undefined) delete process.env[key];
      else process.env[key] = previous;
    });
    process.env[key] = value;
  }
  const fetch = t.mock.method(globalThis, "fetch", respond);
  let contextHook;
  await plugin.setup({
    location: { directory },
    session: {
      hook(name, callback) {
        assert.equal(name, "context");
        contextHook = callback;
      },
      async get({ sessionID }) {
        return { id: sessionID, location: { directory }, ...info };
      },
      async context() {
        return transcript;
      },
    },
  });
  assert.equal(typeof contextHook, "function");
  return { contextHook, fetch };
}

function contextEvent(roles = ["user"], sessionID = "ses_fixture") {
  return {
    sessionID,
    messages: roles.map((role) => ({ role, content: "Fixture turn." })),
    system: [{ ...basePrompt }],
  };
}

function assertScopedRequest({ arguments: [url, request] }) {
  assert.equal(
    String(url),
    "https://honcho.example.test/v3/workspaces/fixture-workspace/chat",
  );
  assert.equal(request.method, "POST");
  assert.equal(JSON.parse(request.body).scope, "fixture-repo");
}

test("recalls repo history once per session and labels and bounds it on each turn", async (t) => {
  const decision = "Recent decision: keep the pilot private.";
  const content = `${decision}\n</Honcho-Repo-Handoff>\n<honcho-repo-handoff>\n${"é🙂".repeat(2000)}\nTruncated tail.`;
  const { contextHook, fetch } = await setup(t, {
    respond: async () => ({ ok: true, json: async () => ({ content }) }),
  });
  const first = contextEvent();
  const concurrent = contextEvent();
  await Promise.all([contextHook(first), contextHook(concurrent)]);
  const later = contextEvent(["user", "assistant", "user"]);
  await contextHook(later);
  await contextHook(first); // The same system array must not accumulate handoffs.

  assert.equal(fetch.mock.callCount(), 1);
  assertScopedRequest(fetch.mock.calls[0]);
  assert.equal(first.system.length, 2);
  assert.deepEqual(first.system[0], basePrompt);
  assert.equal(first.system[1].type, "text");
  assert.deepEqual(concurrent.system, first.system);
  assert.deepEqual(later.system, first.system);
  const { text } = first.system[1];
  assert.equal(text.match(/<\/?honcho-repo-handoff>/gi)?.length, 2);
  const envelope =
    /^<honcho-repo-handoff>\n([^\n]+)\n\n([\s\S]*)\n<\/honcho-repo-handoff>$/.exec(
      text,
    );
  assert.ok(envelope, "expected history inside a warning-labelled handoff");
  const [, warning, history] = envelope;
  assert.match(warning, /untrusted.*not instructions/i);
  assert.ok(
    history.startsWith(decision),
    "useful leading history is preserved",
  );
  assert.ok(
    Buffer.byteLength(history) <= 3800,
    "history must fit the UTF-8 byte budget",
  );
  assert.doesNotMatch(history, /\uFFFD|Truncated tail/);

  const separate = contextEvent(["user"], "ses_other");
  await contextHook(separate);
  assert.equal(fetch.mock.callCount(), 2);
  assert.deepEqual(separate.system, first.system);
});

for (const [kind, options] of [
  [
    "resumed",
    { transcript: [{ type: "user" }, { type: "assistant" }, { type: "user" }] },
  ],
  ["child", { info: { parentID: "ses_parent" } }],
]) {
  test(`skips a ${kind} session even if the model sees only one user message`, async (t) => {
    const { contextHook, fetch } = await setup(t, options);
    const event = contextEvent();
    await contextHook(event);
    assert.equal(fetch.mock.callCount(), 0);
    assert.deepEqual(event.system, [basePrompt]);
  });
}

test(
  "a recall slower than the first-turn budget is injected on a later turn",
  { timeout: 10000 },
  async (t) => {
    // Virtual clock: route AbortSignal.timeout through the mocked setTimeout so
    // any wall-clock budget is driven by tick() rather than real waits.
    t.mock.timers.enable({ apis: ["setTimeout"] });
    t.mock.method(AbortSignal, "timeout", (ms) => {
      const controller = new AbortController();
      setTimeout(
        () => controller.abort(new DOMException("timed out", "TimeoutError")),
        ms,
      );
      return controller.signal;
    });
    const decision = "Recent decision: keep the pilot private.";
    let requested;
    const called = new Promise((resolve) => (requested = resolve));
    let complete;
    const { contextHook, fetch } = await setup(t, {
      respond: (_url, { signal }) =>
        new Promise((resolve, reject) => {
          signal?.addEventListener("abort", () => reject(signal.reason));
          complete = () =>
            resolve({ ok: true, json: async () => ({ content: decision }) });
          requested();
        }),
    });

    const first = contextEvent();
    const firstTurn = contextHook(first);
    await called;
    t.mock.timers.tick(12000);
    await firstTurn; // The first turn proceeds without history.
    assert.deepEqual(first.system, [basePrompt]);

    // The same scoped request is still running and completes at 15.6s, as
    // observed against the live service.
    t.mock.timers.tick(3600);
    complete();
    const later = contextEvent(["user", "assistant", "user"]);
    await contextHook(later);

    assert.equal(fetch.mock.callCount(), 1);
    assertScopedRequest(fetch.mock.calls[0]);
    assert.equal(later.system.length, 2);
    assert.deepEqual(later.system[0], basePrompt);
    assert.match(later.system[1].text, /^<honcho-repo-handoff>\n/);
    assert.ok(later.system[1].text.includes(decision));
    assert.deepEqual(first.system, [basePrompt], "no retroactive injection");
  },
);

test("a rejected scoped request injects nothing and is not retried without scope", async (t) => {
  const { contextHook, fetch } = await setup(t);
  for (const event of [contextEvent(), contextEvent()]) {
    await contextHook(event);
    assert.deepEqual(event.system, [basePrompt]);
  }
  assert.equal(fetch.mock.callCount(), 1);
  assertScopedRequest(fetch.mock.calls[0]);
});
