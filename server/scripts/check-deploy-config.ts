import { readFile } from "node:fs/promises";
import path from "node:path";

import { type ParseError, parse, printParseErrorCode } from "jsonc-parser";

/**
 * Refuses a deploy whose D1 or KV binding still names the committed
 * placeholder. Wrangler binds to an id without checking it exists, so such a
 * deploy succeeds, passes the health check (which touches neither), and fails
 * on the first real request. Only the top level is checked: `env.test` is
 * local-only and keeps the placeholders on purpose.
 */

interface Binding {
  binding: string;
  database_id?: string;
  id?: string;
}

const file = path.join(import.meta.dirname, "..", "wrangler.jsonc");
const errors: ParseError[] = [];
const config = parse(await readFile(file, "utf8"), errors, { allowTrailingComma: true });
if (errors.length > 0) throw new Error(`wrangler.jsonc: ${errors.map(({ error, offset }) => `${printParseErrorCode(error)} at offset ${offset}`).join("; ")}`);

const bindings: Binding[] = [...(config.d1_databases ?? []), ...(config.kv_namespaces ?? [])];
const isPlaceholder = (id: string | undefined) => id === undefined || /^0+f?$/.test(id.replaceAll("-", ""));
const unset = bindings.filter((binding) => isPlaceholder(binding.database_id ?? binding.id)).map((binding) => binding.binding);

if (unset.length > 0) {
  console.error(`wrangler.jsonc still names placeholder resources for ${unset.join(", ")}. Create them and commit their ids; see "Production setup, once", step 1, in docs/runbook.md.`);
  process.exit(1);
}

// A stale production environment would keep minting legacy Android invites
// and could pass a health check against the old API after the move.
const origin = new URL(config.vars.APP_ORIGIN);
if (process.env.API_BASE_URL !== origin.origin || process.env.LINK_HOST !== origin.host) {
  throw new Error(`Set production API_BASE_URL to ${origin.origin} and LINK_HOST to ${origin.host} before deploying.`);
}
console.log(`Deploying to real resources: ${bindings.map((binding) => binding.binding).join(", ")}.`);
