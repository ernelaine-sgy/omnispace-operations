// Every statement the runner sends runs inside its own transaction as omnispace_worker (SET LOCAL ROLE), never as
// the connecting owner role. `sql` is a postgres.js client (npm:postgres in Deno, the "postgres" package in Node).
import type { Db } from "./runner.ts";

export function workerDb(sql: any): Db {
  return {
    call: (text: string, params: unknown[] = []) =>
      sql.begin(async (tx: any) => {
        await tx.unsafe("set local role omnispace_worker");
        return await tx.unsafe(text, params as any[]);
      }),
  };
}
