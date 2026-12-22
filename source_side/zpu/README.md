# ZPU Computers PH store patches

## Patch 050 (customer codes and masked names)

ZPU's link sent no customer code, so OmniSpace counted all its sales as walk-in or unknown and could not list its top
customers. Every ZPU order belongs to a signed-in account (`orders.user_id`), so patch 050 sends each order's customer as
`ZPU-CUST-` plus that account's id (an opaque code), and the name on the order masked in ZPU's own database before it
leaves: the first letter of each word, then one star per remaining letter (at most nine), at most five words, for
example `E******** S*`. The real name, e-mail, phone and address never leave the store. Needs OmniSpace database update 62.

1. Run `050_zpu_customer_ref_and_masked_names.sql` in the store's SQL editor (one transaction).
2. OmniSpace re-reads ZPU's order lines once (warehouse-sync, command `replay`, replay_orgs `ZPU`).
3. Undo: `050_zpu_customer_ref_and_masked_names_rollback.sql`.

Test locally: `createdb zpu050 && cd tests && psql -v ON_ERROR_STOP=1 -d zpu050 -f test_050.sql` (10 checks).
Checked read-only against the live store on 22 Dec 2026: all 5,003 lines keep every other field, 84 customers get a
masked name, none malformed.

## Patch 051 (city and province)

Sends each sale line's city and province, never the street (see the header of `051_zpu_customer_city_province.sql` for where they come from).
Run `051_zpu_customer_city_province.sql` in the store's SQL editor after 050, then OmniSpace re-reads the store's order lines once.
Undo: `051_zpu_customer_city_province_rollback.sql`. Test locally: `createdb t051 && cd tests && psql -v ON_ERROR_STOP=1 -d t051 -f test_051.sql`.
