// Run against the packaged (patched) plugin: node honcho_automation_test.mjs PLUGIN_DIR
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";

const pluginDir = process.argv[2];
assert.ok(pluginDir, "pass the packaged OpenCode Honcho plugin directory");
const load = (file) => import(pathToFileURL(resolve(pluginDir, file)));

const sessionID = "ses_fixture";
const text = "Summarize the updates since yesterday.";
const created = Date.now();
const metadata = {
  automation: {
    id: "auto_fixture",
    name: "Daily updates",
    run: "run_fixture",
    dueAt: created,
    late: false,
  },
};
const automatic = {
  id: "msg_automatic",
  type: "user",
  text,
  time: { created },
  metadata,
};
const human = {
  id: "msg_human",
  type: "user",
  text,
  time: { created: created + 1 },
};
const expected = [[human.id, text]];

function offlineHoncho(t) {
  const directory = mkdtempSync(join(tmpdir(), "honcho-automation-"));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const origin = "https://honcho.example.test";
  for (const [key, value] of Object.entries({
    HONCHO_API_KEY: "fixture-token",
    HONCHO_BASE_URL: origin,
    HONCHO_WORKSPACE: "fixture",
    HONCHO_PEER_NAME: "human",
    HONCHO_AI_PEER: "assistant",
    HONCHO_IMPORT_STATE_PATH: join(directory, "import-state.json"),
    OPENCODE_HONCHO_CONFIG_PATH: join(directory, "config.json"),
    OPENCODE_CONFIG_DIR: directory,
    OPENCODE_CONFIG: "",
    OPENCODE_CONFIG_CONTENT: "",
  })) {
    const previous = process.env[key];
    t.after(() => {
      if (previous === undefined) delete process.env[key];
      else process.env[key] = previous;
    });
    process.env[key] = value;
  }

  const writes = [];
  const workspace = "/v3/workspaces/fixture";
  const messages = `${workspace}/sessions/${sessionID}/messages`;
  t.mock.method(globalThis, "fetch", async (url, request) => {
    const target = new URL(url);
    assert.equal(target.origin, origin);
    assert.equal(request.method, "POST");
    switch (target.pathname) {
      case "/v3/workspaces":
        return Response.json({ id: "fixture" });
      case `${workspace}/sessions/list`:
        return Response.json({ items: [{ id: sessionID }] });
      case `${workspace}/sessions`:
        return Response.json({ id: sessionID });
      case `${messages}/list`:
        return Response.json({ items: [] });
      case messages:
        for (const message of JSON.parse(request.body).messages)
          writes.push([message.metadata.messageId, message.content]);
        return Response.json([]);
      default:
        assert.fail(`unexpected Honcho request: ${target.pathname}`);
    }
  });
  return { directory, writes };
}

const page = (data) => ({ data, cursor: { next: null } });
const transcriptClient = (directory) => ({
  session: {
    list: async () =>
      page([
        {
          id: sessionID,
          location: { directory },
          time: { updated: human.time.created },
        },
      ]),
  },
  message: {
    list: async (input) => {
      assert.equal(input.sessionID, sessionID);
      return page([automatic, human]);
    },
  },
});

test("live V2 sync saves the human prompt but not the identical automation prompt", async (t) => {
  const { directory, writes } = offlineHoncho(t);
  const { default: plugin } = await load("server.js");
  let prompt;
  const dispose = await plugin.setup({
    app: { version: "2.5.1" },
    location: { directory },
    session: {
      hook(name, callback) {
        if (name === "prompt") prompt = callback;
      },
      get: async () => ({ id: sessionID, location: { directory } }),
    },
    tool: { transform() {} },
    event: { async *subscribe() {} },
  });
  t.after(dispose);
  await prompt({
    sessionID,
    messageID: automatic.id,
    prompt: { text },
    metadata,
  });
  await prompt({ sessionID, messageID: human.id, prompt: { text } });
  assert.deepEqual(writes, expected);
});

test("the V2 TUI import uploads the human turn but not the identical automation turn", async (t) => {
  const { directory, writes } = offlineHoncho(t);
  const { default: plugin } = await load("tui.js");
  const alerts = [];
  let commands;
  await plugin.setup({
    client: transcriptClient(directory),
    keymap: {
      layer(layer) {
        commands = layer().commands;
      },
    },
    ui: {
      slot: ({ render }) => render(),
      dialog: {
        select: async () => "upload",
        async alert({ message }) {
          alerts.push(message);
        },
      },
    },
  });
  await commands
    .find((command) => command.slash.name === "honcho:import")
    .run();
  assert.deepEqual(writes, expected, alerts.join("\n"));
});

test("the standalone V2 import source selects only the human turn", async () => {
  const { transcriptSourceFromV2Client } = await load("dist/import.js");
  const source = transcriptSourceFromV2Client(transcriptClient());
  const transcript = await source.readTranscript(sessionID);
  assert.deepEqual(
    transcript.map(({ id, content }) => [id, content]),
    expected,
  );
});
