// Stable path for client settings. Follow the verified bundle after each upgrade.
import { readFileSync } from "node:fs";
const root = new URL("../../../bundled/", import.meta.url);
let selected = "mcp-hub";
try {
  selected = readFileSync(new URL("current", root), "utf8").trim();
} catch (error) {
  if (error.code !== "ENOENT") throw error;
}
if (!/^mcp-hub(?:-\d+\.\d+\.\d+-[a-zA-Z0-9]+)?$/.test(selected)) {
  throw new Error("Rebuild the MCPHub bundle before connecting.");
}
await import(new URL(selected + "/node_modules/mcp-hub/dist/cli.js", root));
