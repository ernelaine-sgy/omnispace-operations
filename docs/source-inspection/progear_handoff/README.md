# ProGear Sports Center — SQL Schema Handoff

## Purpose
This package contains the nine SQL migration files for the ProGear Sports Center database schema and its initial security configuration.

The migrations are intended for a **Supabase project**. They use Supabase Auth objects such as `auth.users` and `auth.uid()`.

## Contents and execution order

Run the SQL files in this exact order:

1. `202611260001_create_departments.sql`
   - Creates the departments table and seeds 8 departments.
2. `202611260002_create_activities.sql`
   - Creates activity classifications, activities, their mapping table, and initial taxonomy data.
3. `202611260003_create_product_catalog.sql`
   - Creates brands, products, product activities, product audiences, and product variants.
4. `202611260004_create_inventory_purchasing.sql`
   - Creates suppliers, purchases, purchase items, and inventory movements.
5. `202611260005_create_sales_customers_returns.sql`
   - Creates customers, sales, sale items, returns, and return items.
6. `202611260006_create_staff.sql`
   - Creates the staff table.
7. `202612060007_link_staff_to_auth_users.sql`
   - Adds the optional unique Auth user reference to staff.
8. `202612060008_link_customers_to_auth_users.sql`
   - Adds the optional unique Auth user reference to customers.
9. `202612060009_enable_rls_and_policies.sql`
   - Creates security helper functions, enables RLS on all 19 tables, creates SELECT policies, and configures table and sequence privileges.

## Setup instructions

1. Create or select the recipient's Supabase project.
2. Open **SQL Editor** in the Supabase Dashboard.
3. Run each migration file separately, following the numbered order above.
4. Confirm each migration completes successfully before proceeding to the next.
5. After migration 009, verify that all 19 public tables have RLS enabled and review the policies and grants.

Do not run these migrations out of order. These files are intended to initialize a new schema. If applying them to a database that already contains some of these objects, review the existing schema first.

## Included seed data

The migrations seed:
- 8 product departments
- 6 activity classifications
- 46 activities
- Activity-to-classification mappings

They do **not** include actual brands, products, product variants, stock quantities, suppliers, customers, sales, returns, or staff records.

## Important implementation notes

- This schema is designed for Supabase, not plain PostgreSQL without Supabase Auth.
- Migrations 007 and 008 reference `auth.users`.
- Migration 009 enables RLS and grants client roles SELECT access according to the configured policies. It does not provide direct client INSERT, UPDATE, or DELETE privileges.
- The application backend must implement and validate operational writes using an appropriately protected server-side credential. Never expose a Supabase service-role/secret key in frontend code.
- The current security migration configures existing objects. Future migrations that create tables, sequences, or functions must explicitly review and revoke unnecessary privileges; default privileges for future objects were not changed in the original project.
- Migration 001 includes an explicit SELECT grant on `public.departments` to `service_role`.

## Validation status

The migration files were reviewed for ordering, table coverage, relationships, and consistency with the existing ProGear schema/security setup.

The original project's live database was verified to have:
- 19 tables with RLS enabled
- 25 SELECT policies
- SELECT grants on 9 public catalog tables for `anon`
- SELECT grants on all 19 tables for `authenticated`
- No direct table write privileges for `anon` or `authenticated`
- Helper-function execution denied to `anon` and allowed to `authenticated`

**Important:** The nine files have not yet been independently executed as a complete clean-install sequence against a separate, empty Supabase project. The recipient should validate the setup in a fresh project before using it for production.

## Scope

This package contains SQL schema/security migrations only. It does not contain:
- Backend API implementation
- Frontend application
- Actual product catalog data
- Environment variables, API keys, or credentials
