import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import plugin from "../openspec-context.mjs";

const prompts = {
  fixer: "implement",
  tester: "verify",
  councillor: "advise",
  council: "synthesize",
};
const text = (text) => ({ type: "text", text });

async function projectTree(t) {
  const root = await mkdtemp(join(tmpdir(), "openspec-context-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const child = join(root, "packages");
  const directory = join(child, "app");
  await mkdir(directory, { recursive: true });
  return { root, child, directory };
}

async function context(directory, project) {
  let handler;
  await plugin.setup({
    options: { prompts },
    location: { directory, project },
    session: {
      hook(name, callback) {
        assert.equal(name, "context");
        handler = callback;
      },
    },
  });
  return async (agent, system = []) => {
    const event = { agent, system };
    await handler(event);
    return event.system;
  };
}

test("a nested session rechecks project opt-in and preserves context without duplicates", async (t) => {
  const { root, directory } = await projectTree(t);
  const run = await context(directory, { directory: root });
  const spec = join(root, "openspec");
  assert.deepEqual(await run("fixer"), []);
  await mkdir(spec);
  const system = await run("fixer", [text("existing")]);
  const expected = [text("existing"), text("implement")];
  assert.deepEqual(system, expected);
  assert.deepEqual(await run("fixer", system), expected);
  await rm(spec, { recursive: true });
  assert.deepEqual(await run("fixer"), []);
});

test("a project marker enables only the exact role or a known council seat", async (t) => {
  const { root, directory } = await projectTree(t);
  await mkdir(join(root, ".opencode"));
  await writeFile(join(root, ".opencode", "openspec"), "");
  const run = await context(directory, { canonical: root });
  assert.deepEqual(await run("tester"), [text("verify")]);
  assert.deepEqual(await run("council"), [text("synthesize")]);
  for (const seat of [
    "councillor-alpha",
    "councillor-beta",
    "councillor-gamma",
  ]) {
    assert.deepEqual(await run(seat), [text("advise")], seat);
  }
  for (const agent of [
    "Tester",
    "councillor-delta",
    "unknown",
    "constructor",
  ]) {
    assert.deepEqual(await run(agent), [], agent);
  }
});

test("an ancestor's opt-in cannot cross a project or nested Git boundary", async (t) => {
  const { root, child, directory } = await projectTree(t);
  await mkdir(join(root, "openspec"));
  const separate = await context(directory, { directory: child });
  assert.deepEqual(await separate("fixer"), []);
  await mkdir(join(child, ".git"));
  const nested = await context(directory, { directory: root });
  assert.deepEqual(await nested("fixer"), []);
});
