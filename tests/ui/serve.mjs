// Manual demo: build the local world and keep the stand-in running on 127.0.0.1:54321.
//   node serve.mjs /tmp/pgsock 5432     then build/start the app with NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:54321
import { makeWorld, USERS, CENTRAL_DB } from "./setup.mjs";
import { startStandIn } from "./stand_in.mjs";
export const PUBLISHABLE_KEY = "sb_publishable_UIlocalSTANDINkey0000";
const [SOCK = "/tmp/pgsock", PORT = "5432"] = process.argv.slice(2);
const world = makeWorld(SOCK, PORT);
const w = await world.build();
const si = await startStandIn(world.connect(CENTRAL_DB), { publishableKey: PUBLISHABLE_KEY, port: 54321,
  passwords: Object.fromEntries(Object.values(USERS).map((u) => [u.email, u.password])) });
si.controls["run-runner"] = async () => (await w.runOnce()).organizations;
console.log(`STAND-IN READY on http://127.0.0.1:${si.port}`);
for (const [k, u] of Object.entries(USERS)) console.log(`  ${k}: ${u.email} / ${u.password}`);
