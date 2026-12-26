import { stat } from "node:fs/promises";
import { dirname, isAbsolute, join, relative, resolve, sep } from "node:path";

const seats = new Set([
  "councillor-alpha",
  "councillor-beta",
  "councillor-gamma",
]);

async function inspect(path) {
  try {
    return await stat(path);
  } catch {
    return undefined;
  }
}

function boundary(directory, project) {
  // V2 versions differ on the project path field. Never ascend to a global root.
  const path = project?.directory ?? project?.canonical;
  if (typeof path !== "string" || !isAbsolute(path)) return directory;
  const root = resolve(path);
  const below = relative(root, directory);
  if (
    root === dirname(root) ||
    isAbsolute(below) ||
    below === ".." ||
    below.startsWith(`..${sep}`)
  ) {
    return directory;
  }
  return root;
}

async function optedIn({ directory, project }) {
  if (typeof directory !== "string" || !isAbsolute(directory)) return false;
  let current = resolve(directory);
  const root = boundary(current, project);
  while (current !== dirname(current)) {
    if ((await inspect(join(current, "openspec")))?.isDirectory()) return true;
    if ((await inspect(join(current, ".opencode", "openspec")))?.isFile())
      return true;
    if (current === root || (await inspect(join(current, ".git")))) break;
    current = dirname(current);
  }
  return false;
}

export default {
  id: "infra.openspec-context",
  async setup(ctx) {
    const { prompts } = ctx.options;
    await ctx.session.hook("context", async (event) => {
      const role = seats.has(event.agent) ? "councillor" : event.agent;
      if (typeof role !== "string" || !Object.hasOwn(prompts, role)) return;
      const text = prompts[role];
      if (!text || !(await optedIn(ctx.location))) return;
      if (
        event.system.some((part) => part.type === "text" && part.text === text)
      )
        return;
      event.system.push({ type: "text", text });
    });
  },
};
