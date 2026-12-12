# OmniSpace architecture

## How it fits together

- **Next.js (App Router)** on Vercel. Every push to `main` deploys.
- **Supabase** holds the data and handles sign-in.
- The browser talks to Supabase directly with the public URL and publishable key.
  **Row Level Security (RLS)** in the database decides what each user may read, so the
  app never needs a secret key.

## Folder map

| Path | What it is |
|---|---|
| `app/login/` | Sign-in page |
| `app/(app)/` | Every page that needs a signed-in user. `layout.js` adds the sidebar and the sign-in guard |
| `app/(app)/<route>/page.js` | One page each: dashboard, sales, inventory, returns, expenses |
| `app/api/health/` | Health check, returns `{"ok":true}` when Supabase is reachable |
| `components/` | Shared UI: `AppShell`, `PageHeader`, `ComingSoon`, `Dashboard`, `LoginForm` |
| `lib/config.js` | App name, organizations, sidebar navigation. **Start here when adjusting** |
| `lib/auth.js` | `AuthProvider` and `useAuth()` (session, user, org, role, signOut) |
| `lib/supabase.js` | The single browser Supabase client |
| `lib/data.js` | `orgDb()`, `fetchAll()` and `loadDashboardData()` |
| `lib/summary.js` | Pure functions that turn raw rows into dashboard numbers |
| `lib/format.js` | Peso, percent and date formatting |
| `app/globals.css` | All styles (light and dark mode) |

## Data model

Each organization (`psg`, `kph`, `zpu`) has its own API schema: `api_psg`, `api_kph`, `api_zpu`.
Each contains the same eight views (contract `v1`):

`contract_info`, `control_totals`, `expenses`, `inventory_snapshots`, `order_lines`,
`products`, `returns`, `targets`.

Money is PHP. Dates in `control_totals` are Asia/Manila business dates. Only completed
orders count toward net sales.

## Who can see what

A user's `app_metadata` decides it. Set it in Supabase (Authentication, Users) or with SQL:

```sql
update auth.users
set raw_app_meta_data = raw_app_meta_data || '{"org":"psg","role":"omnispace_sync"}'
where email = 'someone@example.com';
```

- `org`: which organization's data they can read (`psg`, `kph` or `zpu`).
- `role`: `omnispace_sync` is read-only. `org_admin` can also write to the underlying tables.

Changes to `app_metadata` take effect after the user signs out and back in.

## Adding a page

1. Create `app/(app)/reports/page.js`:

   ```js
   import Reports from "../../../components/Reports";
   export const metadata = { title: "Reports" };
   export default function ReportsPage() { return <Reports />; }
   ```

2. Add it to `NAV` in `lib/config.js`.
3. In the component, load data with the helpers:

   ```js
   "use client";
   import { useAuth } from "../lib/auth";
   import { getSupabase } from "../lib/supabase";
   import { orgDb, fetchAll } from "../lib/data";

   const { org } = useAuth();
   const rows = await fetchAll(() =>
     orgDb(getSupabase(), org).from("expenses").select("*").order("source_expense_id")
   );
   ```

   Always add a stable `.order()` when using `fetchAll`.

## Adding an organization

1. Add it to `ORGS` in `lib/config.js`.
2. Create its `api_<code>` schema in Supabase with the same eight views, expose the schema
   in the API settings, and add RLS policies matching the existing organizations.
3. Create or update users with `app_metadata.org` set to the new code.

## Environment variables (Vercel and `.env.local`)

| Name | Purpose |
|---|---|
| `NEXT_PUBLIC_SUPABASE_URL` | Supabase project URL |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | Public key, safe in the browser |

Never put a service role key or database password in a `NEXT_PUBLIC_` variable.

## Ideas for next steps

- Fill in the Sales, Inventory, Returns and Expenses pages (they are stubs).
- Move heavy calculations into SQL views if pages get slow.
- Add an all-organizations overview for admin users.
- Add tests for `lib/summary.js`.
